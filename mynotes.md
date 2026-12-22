# Technical Design Document (TDD): V-Core Scalable Game Engine and VScript Virtual Machine

**Document version:** 1.0.0-RC1

**Target language and standards:** V (0.4+, `-gc none` / manual memory mode), ISO C11, C++20 (with an `extern "C"` ABI boundary)

**Architectural paradigm:** Data-Oriented Design (DOD), Zero-Allocation Runtime, Register-Based Bytecode Virtual Machine

This technical design document defines the engineering specifications of a high-frequency, deterministic game engine, built directly on operating system kernel interfaces and plain C/V interoperability, without any third-party abstraction layer (SDL, GLFW, Raylib, Sokol, Lua, etc.).

## 1. System Architecture, Design Constraints and Performance Budget

The engine's primary design goal is not visual photorealism but **maximum simulation density and deterministic scalability**. On a single standard desktop processor (8 cores, AVX2 support), the goal is to update the physical, spatial and script (VScript) state of **100,000 active entities** at the same time, in **120 fixed steps per second (120 Hz fixed timestep)**.

### 1.1 Architectural Invariants

1. **Zero runtime heap allocation:** Once the game loop (`tick`) has started, requesting memory from the operating system through `malloc`, `calloc`, `realloc` or `free` is strictly forbidden. All memory blocks are reserved from the virtual address space while the engine starts up (in the `init` phase).
2. **Cache-line alignment:** All component arrays (SoA) and thread communication queues are aligned to 64-byte L1 cache line boundaries, to prevent false sharing and to feed SIMD instruction sets (`SSE4.2` / `AVX2`).
3. **No pointer chasing:** Objects refer to each other through 64-bit **generational handles**, not through raw memory addresses (raw pointers).
4. **One-way data flow:** The script layer (VScript) cannot change the engine's memory state at will; it can only run read-only queries, or leave state-changing orders (mutation commands) in the lock-free command queue.

### 1.2 Frame Time Budget (120 Hz = 8.33 ms / Tick)

| Subsystem | Target time (ms) | Budget share (%) | Memory access model | Execution model |
| --- | --- | --- | --- | --- |
| Platform and input | 0.15 | 1.8 | Sequential read | Main thread |
| Spatial hash and physics | 2.40 | 28.8 | SoA SIMD scan | Multi-threaded (job) |
| VScript VM and event bus | 3.10 | 37.2 | Ring buffer + register | Multi-threaded (partitioned) |
| ECS command merging | 0.68 | 8.2 | Linear write | Barrier-synchronized |
| GPU DMA and draw call | 1.20 | 14.4 | Persistent mapped buffer | Main / render thread |

The total active run time of **7.53 ms** given in Table 1.2 leaves a safety margin of **0.80 ms** per frame for operating system scheduler jitter.

## 2. Deterministic Memory Management Subsystem

The V compiler's default Boehm GC is fully disabled with the `-gc none` flag. The engine calls the operating system's virtual memory APIs (`VirtualAlloc` on Windows, `mmap` on Linux/POSIX) directly to reserve one huge contiguous memory block and splits it among three sub-allocators.

### 2.1 Memory Alignment Mathematics

Given any memory address $p \in \mathbb{N}$ and an alignment boundary $k = 2^m$ that is a power of 2 (for example $k = 64$ for SIMD and cache lines), the forward-aligned address $A(p, k)$ is computed with this bitwise function:

$$A(p, k) = (p + (k - 1)) \land \sim(k - 1)$$

The amount of forward padding at the given address is:

$$\Delta_{\text{pad}}(p, k) = (-p) \land (k - 1)$$

This operation contains no branch and completes in a single CPU cycle.

### 2.2 Three-Layer Memory Architecture

1. **Persistent linear arena:** Used for ECS component arrays, compiled VScript bytecode blocks and entity lookup tables. Reset only on level transitions.
2. **Double-buffered epoch arena:** Event payloads produced within a frame that must be consumed in the next frame, collision pairs and temporary query lists are stored here. While frame $N$ writes to `Arena[N & 1]`, `Arena[(N - 1) & 1]` is read. At the end of the frame the write pointer (`offset`) is reset to zero in $O(1)$ time.
3. **Bitmapped slab / pool allocator:** Used for fixed-size structures that are added and removed dynamically (for example active sound channels or timers). Free blocks are kept in a bit array of 64-bit words (`u64` bitset), and the first free slot is found in $O(1)$ time with the hardware **Count Trailing Zeros (`ctz` / `tzcnt`)** instruction:

$$\text{FreeIndex} = (\text{BlockWordIndex} \times 64) + \operatorname{ctz}(\sim\text{Bitmask}_{i})$$

```v
module memory

// Binding to the operating system virtual memory at the C level
#include <stdlib.h>
#include <stdint.h>

@[aligned: 64]
pub struct LinearArena {
pub mut:
	base_ptr &u8 = unsafe { nil }
	capacity u64
	offset   u64
}

pub fn LinearArena.new(base &u8, cap u64) LinearArena {
	return LinearArena{
		base_ptr: base
		capacity: cap
		offset:   0
	}
}

@[inline]
pub fn (mut a LinearArena) alloc_aligned(size u64, alignment u64) &u8 {
	curr_addr := u64(a.base_ptr) + a.offset
	mask := alignment - 1
	aligned_addr := (curr_addr + mask) & ~mask
	padding := aligned_addr - curr_addr
	new_offset := a.offset + padding + size

	if new_offset > a.capacity {
		panic('Critical error: LinearArena capacity exceeded (zero-allocation violation)')
	}

	a.offset = new_offset
	return unsafe { &u8(aligned_addr) }
}

@[inline]
pub fn (mut a LinearArena) reset() {
	a.offset = 0
}

```

## 3. Data-Oriented ECS Core (Paginated Sparse-Set & SoA)

Virtual function table (`vtable`) lookups in classic object-oriented architectures and fragmented heap layout cause L1/L2 cache misses with 100,000 entities. Our engine combines **paginated sparse-set** indexing with the **Struct of Arrays (SoA)** data layout.

### 3.1 64-Bit Generational Entity Handle

Each `EntityID` is encoded as a 64-bit integer so that, when a new entity takes over a deleted entity's index, references to the old entity cannot accidentally modify the new one (the ABA problem):

* **Bits 0..31 (32 bits - `Index`):** Position in the dense and sparse arrays. Maximum $2^{32} - 1$ entities.
* **Bits 32..55 (24 bits - `Generation`):** Counter showing how many times the index has been reused.
* **Bits 56..63 (8 bits - `Flags`):** Flags for the entity's active state, static state and network synchronization.

Bit packing and unpacking functions:

$$\operatorname{Pack}(I, G, F) = (I \land \text{0xFFFFFFFF}) \lor ((G \land \text{0xFFFFFF}) \ll 32) \lor ((F \land \text{0xFF}) \ll 56)$$

$$\operatorname{Index}(E) = E \land \text{0xFFFFFFFF}, \quad \operatorname{Gen}(E) = (E \gg 32) \land \text{0xFFFFFF}$$

### 3.2 Paginated Sparse-Set Mathematics

Keeping a flat `sparse` array of $N$ elements for each component pool wastes memory. Instead, the `sparse` array is split into pages of $P = 4096$ ($2^{12}$) elements. For an entity index $i = \operatorname{Index}(E)$, the page number and the offset within the page are:

$$\text{PageIndex}(i) = i \gg 12, \quad \text{PageOffset}(i) = i \land \text{0xFFF}$$

### 3.3 O(1) Deletion Algorithm with Swap-and-Pop

To delete the component of the entity with index $i$ without breaking the contiguity of the dense array, the last element of the dense array ($last$) is moved to the position of the deleted element ($d_i = \text{sparse}[i]$), and the dense array size is decreased by $1$:

$$\text{dense}[d_i] \leftarrow \text{dense}[N_{\text{dense}} - 1]$$

$$\text{sparse}[\operatorname{Index}(\text{entities}[N_{\text{dense}} - 1])] \leftarrow d_i$$

```v
module ecs

pub type EntityID = u64

pub const max_entities_per_page = 4096
pub const page_shift = 12
pub const page_mask = 0xFFF
pub const null_index = u32(0xFFFFFFFF)

@[inline]
pub fn make_entity(index u32, gen u32, flags u8) EntityID {
	return u64(index) | (u64(gen & 0xFFFFFF) << 32) | (u64(flags) << 56)
}

@[inline]
pub fn (e EntityID) index() u32 {
	return u32(e & 0xFFFFFFFF)
}

@[inline]
pub fn (e EntityID) generation() u32 {
	return u32((e >> 32) & 0xFFFFFF)
}

// SIMD-friendly SoA kinematics and transform data layout
// Each array is aligned to a 64-byte boundary (AVX2 processes 8xf32 in a single instruction)
@[aligned: 64]
pub struct TransformKinematicsSoA {
pub mut:
	count        u32
	capacity     u32
	dense_to_ent &EntityID = unsafe { nil }
	sparse_pages &&u32     = unsafe { nil } // Page table [page_id][offset]

	// SoA component channels
	pos_x &f32 = unsafe { nil }
	pos_y &f32 = unsafe { nil }
	vel_x &f32 = unsafe { nil }
	vel_y &f32 = unsafe { nil }
	acc_x &f32 = unsafe { nil }
	acc_y &f32 = unsafe { nil }
	rad   &f32 = unsafe { nil } // Collision radius
	mass_inv &f32 = unsafe { nil } // 1.0 / mass (0.0 for static objects)
}

@[inline]
pub fn (mut soa TransformKinematicsSoA) remove_dense_at(dense_idx u32, ent_idx u32) {
	last_idx := soa.count - 1
	if dense_idx != last_idx {
		unsafe {
			moved_ent := soa.dense_to_ent[last_idx]
			moved_ent_idx := moved_ent.index()

			soa.pos_x[dense_idx] = soa.pos_x[last_idx]
			soa.pos_y[dense_idx] = soa.pos_y[last_idx]
			soa.vel_x[dense_idx] = soa.vel_x[last_idx]
			soa.vel_y[dense_idx] = soa.vel_y[last_idx]
			soa.acc_x[dense_idx] = soa.acc_x[last_idx]
			soa.acc_y[dense_idx] = soa.acc_y[last_idx]
			soa.rad[dense_idx] = soa.rad[last_idx]
			soa.mass_inv[dense_idx] = soa.mass_inv[last_idx]
			soa.dense_to_ent[dense_idx] = moved_ent

			page := moved_ent_idx >> page_shift
			offset := moved_ent_idx & page_mask
			soa.sparse_pages[page][offset] = dense_idx
		}
	}
	unsafe {
		del_page := ent_idx >> page_shift
		del_offset := ent_idx & page_mask
		soa.sparse_pages[del_page][del_offset] = null_index
	}
	soa.count--
}

```

## 4. Deterministic Simulation, Kinematics and Spatial Indexing

For game speed to be independent of the frame rate (FPS) and deterministic, physics and game logic run in fixed steps of $\Delta t = \frac{1}{120}\text{ s} \approx 0.008333\text{ s}$.

### 4.1 Fixed Time-Step Accumulator and Visual Interpolation

The real frame time $\Delta t_{\text{frame}}$ is added to the accumulator ($A$). A simulation step is run as long as $A \ge \Delta t$. In the drawing stage, to prevent jitter (temporal aliasing), linear interpolation is done between the previous state ($\mathbf{x}_{n-1}$) and the current state ($\mathbf{x}_n$):

$$\alpha = \frac{A}{\Delta t} \in [0, 1)$$

$$\mathbf{x}_{\text{render}} = \mathbf{x}_{n-1} + \alpha (\mathbf{x}_n - \mathbf{x}_{n-1})$$

### 4.2 Symplectic (Semi-Implicit) Euler Integration

The standard explicit Euler method adds artificial energy to the system over time, which makes orbits blow up. The engine uses a **first-order semi-implicit Euler** integrator, which preserves volume in phase space (symplectic). With damping coefficient $\gamma$ and inverse mass $w = m^{-1}$:

$$\mathbf{v}_{n+1} = \left( \mathbf{v}_n + (\mathbf{F}_{\text{ext}} \cdot w) \Delta t \right) \cdot \frac{1}{1 + \gamma \Delta t}$$

$$\mathbf{x}_{n+1} = \mathbf{x}_n + \mathbf{v}_{n+1} \Delta t$$

The velocity damping factor above, $\frac{1}{1 + \gamma \Delta t}$, is the first-order Padé approximation of the exponential damping $e^{-\gamma \Delta t}$, and it remains unconditionally stable even when $\Delta t$ grows.

### 4.3 Unbounded Spatial Hash Grid

Checking collisions between 100,000 entities with $O(N^2)$ complexity ($10^{10}$ operations) is impossible. Tree structures such as quadtrees cause cache misses because they are rebalanced every frame. Instead, a **counting-sort-based spatial hash table** that works on flat arrays is used.

Discrete cell coordinates for world coordinate $(x, y) \in \mathbb{R}^2$ and grid cell size $s$ (2 times the largest entity diameter):

$$c_x = \left\lfloor \frac{x}{s} \right\rfloor, \quad c_y = \left\lfloor \frac{y}{s} \right\rfloor$$

Hash function mapping to a table with $M = 2^{17} = 131072$ buckets, using the large primes $p_1 = 73856093$ and $p_2 = 19349663$:

$$H(c_x, c_y) = \left( (c_x \cdot p_1) \oplus (c_y \cdot p_2) \right) \land (M - 1)$$

**Zero-allocation grid construction in three passes:**

1. **Pass 1 (frequency count):** For each entity, $h = H(c_x, c_y)$ is computed and `cell_counts[h]` is incremented atomically.
2. **Pass 2 (prefix sum):** A running total is taken over the `cell_offsets` array, which gives the starting index of each cell in the flat `grid_entities` array:

$$\text{offset}[k] = \sum_{j=0}^{k-1} \text{count}[j]$$


3. **Pass 3 (placement):** Entity indices are placed into the `grid_entities` array. This way all entities in the same spatial cell are laid out side by side (contiguously) in memory!

### 4.4 Narrow-Phase Elastic Collision Resolution

For two circular/spherical entities $A$ and $B$, let $\mathbf{d} = \mathbf{x}_B - \mathbf{x}_A$ be the difference vector between their centers and $R = r_A + r_B$ the sum of their radii. To avoid the cost of a square root (`sqrt`), the squared distance is checked first:

$$\Vert{}\mathbf{d}\Vert{}^2 = d_x^2 + d_y^2 \le R^2$$

If a collision has occurred, the scalar impulse magnitude $j$ is computed using the normal vector $\mathbf{n} = \frac{\mathbf{d}}{\Vert{}\mathbf{d}\Vert{}}$, the relative velocity $\mathbf{v}_{\text{rel}} = \mathbf{v}_B - \mathbf{v}_A$ and the restitution coefficient $e \in [0, 1]$:

$$j = \frac{-(1 + e)(\mathbf{v}_{\text{rel}} \cdot \mathbf{n})}{w_A + w_B}$$

Velocities are updated immediately:

$$\mathbf{v}_A' = \mathbf{v}_A - j w_A \mathbf{n}, \quad \mathbf{v}_B' = \mathbf{v}_B + j w_B \mathbf{n}$$

**Positional correction (Baumgarte stabilization):** To prevent objects from sinking into each other, the positions are separated using penetration depth $\delta = R - \Vert{}\mathbf{d}\Vert{}$, correction ratio $\beta = 0.8$ and tolerance threshold $\epsilon_{\text{slop}} = 0.01$:

$$\mathbf{p}_{\text{corr}} = \frac{\max(\delta - \epsilon_{\text{slop}}, 0)}{w_A + w_B} \beta \mathbf{n}$$

```c
// C11 AVX2-based kinematic integration and spatial hash kernel (physics_kernel.c)
#include <stdint.h>
#include <immintrin.h>

void integrate_symplectic_avx2(
    float* restrict pos_x, float* restrict pos_y,
    float* restrict vel_x, float* restrict vel_y,
    const float* restrict acc_x, const float* restrict acc_y,
    uint32_t count, float dt, float damping_factor
) {
    __m256 v_dt = _mm256_set1_ps(dt);
    __m256 v_damp = _mm256_set1_ps(damping_factor); // 1.0f / (1.0f + gamma * dt)

    uint32_t i = 0;
    uint32_t vec_limit = count & ~7U; // round down to a multiple of 8

    for (; i < vec_limit; i += 8) {
        __m256 px = _mm256_load_ps(&pos_x[i]);
        __m256 py = _mm256_load_ps(&pos_y[i]);
        __m256 vx = _mm256_load_ps(&vel_x[i]);
        __m256 vy = _mm256_load_ps(&vel_y[i]);
        __m256 ax = _mm256_load_ps(&acc_x[i]);
        __m256 ay = _mm256_load_ps(&acc_y[i]);

        // v = (v + a * dt) * damp
        vx = _mm256_mul_ps(_mm256_fmadd_ps(ax, v_dt, vx), v_damp);
        vy = _mm256_mul_ps(_mm256_fmadd_ps(ay, v_dt, vy), v_damp);

        // p = p + v * dt
        px = _mm256_fmadd_ps(vx, v_dt, px);
        py = _mm256_fmadd_ps(vy, v_dt, py);

        _mm256_store_ps(&vel_x[i], vx);
        _mm256_store_ps(&vel_y[i], vy);
        _mm256_store_ps(&pos_x[i], px);
        _mm256_store_ps(&pos_y[i], py);
    }

    // Remaining elements (tail loop)
    for (; i < count; ++i) {
        vel_x[i] = (vel_x[i] + acc_x[i] * dt) * damping_factor;
        vel_y[i] = (vel_y[i] + acc_y[i] * dt) * damping_factor;
        pos_x[i] += vel_x[i] * dt;
        pos_y[i] += vel_y[i] * dt;
    }
}

```

## 5. VScript: Register-Based Bytecode Virtual Machine

**VScript**, which manages the game engine's events and entity rules, uses a **256-virtual-register (register-based)** architecture to avoid the slowness of interpreted (AST-walking) languages and the heavy `PUSH`/`POP` instruction overhead of stack-based VMs.

### 5.1 64-Bit Polymorphic Value Representation with NaN-Boxing

In the virtual machine each register (`R0`..`R255`) is exactly 64 bits (`u64`) wide. Without boxing on the heap, the unused bits of the **IEEE 754 Quiet NaN (qNaN)** standard are used so that the same 64-bit slot can hold a double-precision floating-point number (`f64`), a 32-bit integer (`i32`), a boolean, or an `EntityID` reference.

In IEEE 754, when all exponent bits are 1 (11 bits) and the most significant mantissa bit (bit 51) and the sign bit are both 1, the value is not a valid `f64` but a `qNaN` value. The remaining **51 bits** are entirely free for the data payload and the type tag:

$$\text{QNaN\_Mask} = \text{0x7FF8000000000000}$$

A value $V \in \mathbb{B}^{64}$ is a hardware `f64` number directly if $(V \land \text{QNaN\_Mask}) \neq \text{QNaN\_Mask}$. Otherwise, the 3-bit field at bits 48..50 carries the data type, and the lower 48 bits carry the data:

| Type tag | Top 16-bit mask (Hex) | Lower 48-bit payload | Description |
| --- | --- | --- | --- |
| `f64` (number) | `< 0xFFF8` | Standard IEEE 754 | Direct FPU/SIMD operation |
| `Nil` (empty) | `0xFFF8` | `0x000000000000` | Undefined / empty value |
| `Bool` | `0xFFF9` | `0` or `1` | Logical true/false |
| `i32` (integer) | `0xFFFA` | 32-bit signed integer | Counters and indices |
| `EntityHandle` | `0xFFFB` | 32-bit Index + 16-bit Gen | ECS entity reference |
| `StringSymbol` | `0xFFFC` | 32-bit interned string ID | Constant table text index |

### 5.2 32-Bit Fixed-Width Instruction Encoding

Every VScript instruction is exactly 32 bits (`u32`) long and fits in the CPU cache in one go. There are three basic instruction formats:

1. **iABC format:** `[ C: 8 bit (24..31) | B: 8 bit (16..23) | A: 8 bit (8..15) | Opcode: 8 bit (0..7) ]`
* Example: `ADD R[A], R[B], R[C]` $\rightarrow R_A \leftarrow R_B + R_C$


2. **iABx format:** `[ Bx: 16-bit unsigned (16..31) | A: 8 bit (8..15) | Opcode: 8 bit (0..7) ]`
* Example: `LOADK R[A], K[Bx]` $\rightarrow R_A \leftarrow \text{Constants}[Bx]$


3. **iAsBx format:** `[ sBx: 16-bit signed branch offset (16..31) | A: 8 bit (8..15) | Opcode: 8 bit (0..7) ]`
* Signed offset bias: $sBx = Bx - 32767$



Instruction decoding functions:

$$\operatorname{Op}(I) = I \land \text{0xFF}, \quad \operatorname{ArgA}(I) = (I \gg 8) \land \text{0xFF}$$

$$\operatorname{ArgB}(I) = (I \gg 16) \land \text{0xFF}, \quad \operatorname{ArgC}(I) = (I \gg 24) \land \text{0xFF}, \quad \operatorname{ArgBx}(I) = I \gg 16$$

### 5.3 VScript Core Opcode Table

| Opcode (Hex) | Mnemonic | Format | Mathematical / operational semantics |
| --- | --- | --- | --- |
| `0x01` | `MOVE` | iABC | $R[A] \leftarrow R[B]$ |
| `0x02` | `LOADK` | iABx | $R[A] \leftarrow K[Bx]$ |
| `0x03` | `ADD_F` | iABC | $R[A] \leftarrow \text{f64}(R[B]) + \text{f64}(R[C])$ |
| `0x04` | `SUB_F` | iABC | $R[A] \leftarrow \text{f64}(R[B]) - \text{f64}(R[C])$ |
| `0x05` | `MUL_F` | iABC | $R[A] \leftarrow \text{f64}(R[B]) \times \text{f64}(R[C])$ |
| `0x06` | `LT_F` | iABC | $\text{if } (\text{f64}(R[B]) \lt \text{f64}(R[C])) \neq A \text{ then } PC \leftarrow PC + 1$ |
| `0x07` | `JMP` | iAsBx | $PC \leftarrow PC + sBx$ |
| `0x10` | `GET_COMP` | iABC | $R[A] \leftarrow \text{ECS\_SoA}[C][\operatorname{Index}(R[B])]$ |
| `0x11` | `SET_COMP` | iABC | $\text{CmdQueue.push}(\text{Entity}: R[A], \text{Comp}: B, \text{Val}: R[C])$ |
| `0x12` | `EMIT_EVT` | iABC | $\text{EventBus.publish}(\text{EventID}: A, \text{Src}: R[B], \text{Arg}: R[C])$ |
| `0x13` | `VEC_SYS` | iABx | Vectorized batch update loop over an SoA channel |
| `0xFF` | `RET` | iABC | Exit from the event handler |

### 5.4 Single-Pass Pratt Parser and Zero-Copy Lexer

The VScript compiler does not build an abstract syntax tree (AST) or allocate nodes on the heap. The source code is loaded into memory as a single plain-text block; the lexer only produces `(offset, length)` slices that mark the start and length. Expressions are read with the **Top-Down Operator Precedence (Vaughan Pratt) algorithm** and written directly into the bytecode array.

For each operator token $t$, a **left binding power ($\text{lbp}$)** and a **right binding power ($\text{rbp}$)** are defined. The expression parser $\operatorname{parse\_expr}(\text{min\_bp})$ works with the following recursive relation:

$$\text{Read the left primary expression (nud) and assign it to register } R_{\text{left}}\text{.}$$

$$\text{Loop condition: } \operatorname{lbp}(\text{peek\_token}()) \gt \text{min\_bp} \implies \text{parse the right expression with } \operatorname{parse\_expr}(\operatorname{rbp}(\text{op})) \text{ and generate bytecode.}$$

```v
module vscript

// NaN-boxing constants and helper functions
pub type Value = u64

pub const qnan_mask   = u64(0x7FF8000000000000)
pub const sign_bit    = u64(0x8000000000000000)
pub const tag_nil     = u64(0xFFF8000000000000)
pub const tag_bool    = u64(0xFFF9000000000000)
pub const tag_i32     = u64(0xFFFA000000000000)
pub const tag_entity  = u64(0xFFFB000000000000)

@[inline]
pub fn val_from_f64(n f64) Value {
	return unsafe { *(&u64(&n)) }
}

@[inline]
pub fn val_to_f64(v Value) f64 {
	return unsafe { *(&f64(&v)) }
}

@[inline]
pub fn val_from_i32(i i32) Value {
	return tag_i32 | u64(u32(i))
}

@[inline]
pub fn val_from_entity(index u32, gen u16) Value {
	payload := u64(index) | (u64(gen) << 32)
	return tag_entity | payload
}

// Instruction encoding
pub enum Opcode as u8 {
	op_move     = 0x01
	op_loadk    = 0x02
	op_add_f    = 0x03
	op_sub_f    = 0x04
	op_mul_f    = 0x05
	op_lt_f     = 0x06
	op_jmp      = 0x07
	op_get_comp = 0x10
	op_set_comp = 0x11
	op_emit_evt = 0x12
	op_ret      = 0xFF
}

@[inline]
pub fn encode_abc(op Opcode, a u8, b u8, c u8) u32 {
	return u32(op) | (u32(a) << 8) | (u32(b) << 16) | (u32(c) << 24)
}

@[inline]
pub fn encode_abx(op Opcode, a u8, bx u16) u32 {
	return u32(op) | (u32(a) << 8) | (u32(bx) << 16)
}

@[aligned: 64]
pub struct VMState {
pub mut:
	registers [256]Value
	constants &Value = unsafe { nil }
	code      &u32   = unsafe { nil }
	pc        u32
	fuel      i32 // Deterministic instruction counter to cut off infinite loops
}

pub fn (mut vm VMState) execute_event_handler(entry_pc u32, max_fuel i32, mut soa ecs.TransformKinematicsSoA) bool {
	vm.pc = entry_pc
	vm.fuel = max_fuel

	for vm.fuel > 0 {
		vm.fuel--
		instr := unsafe { vm.code[vm.pc] }
		vm.pc++

		op := unsafe { Opcode(instr & 0xFF) }
		a := u8((instr >> 8) & 0xFF)

		match op {
			.op_move {
				b := u8((instr >> 16) & 0xFF)
				vm.registers[a] = vm.registers[b]
			}
			.op_loadk {
				bx := u16(instr >> 16)
				vm.registers[a] = unsafe { vm.constants[bx] }
			}
			.op_add_f {
				b := u8((instr >> 16) & 0xFF)
				c := u8((instr >> 24) & 0xFF)
				res := val_to_f64(vm.registers[b]) + val_to_f64(vm.registers[c])
				vm.registers[a] = val_from_f64(res)
			}
			.op_sub_f {
				b := u8((instr >> 16) & 0xFF)
				c := u8((instr >> 24) & 0xFF)
				res := val_to_f64(vm.registers[b]) - val_to_f64(vm.registers[c])
				vm.registers[a] = val_from_f64(res)
			}
			.op_mul_f {
				b := u8((instr >> 16) & 0xFF)
				c := u8((instr >> 24) & 0xFF)
				res := val_to_f64(vm.registers[b]) * val_to_f64(vm.registers[c])
				vm.registers[a] = val_from_f64(res)
			}
			.op_lt_f {
				b := u8((instr >> 16) & 0xFF)
				c := u8((instr >> 24) & 0xFF)
				cmp := val_to_f64(vm.registers[b]) < val_to_f64(vm.registers[c])
				expected := a != 0
				if cmp != expected {
					vm.pc++
				}
			}
			.op_jmp {
				sbx := i32(instr >> 16) - 32767
				vm.pc = u32(i32(vm.pc) + sbx)
			}
			.op_get_comp {
				b := u8((instr >> 16) & 0xFF)
				comp_channel := u8((instr >> 24) & 0xFF)
				ent_idx := u32(vm.registers[b] & 0xFFFFFFFF)
				unsafe {
					page := ent_idx >> ecs.page_shift
					offset := ent_idx & ecs.page_mask
					dense_idx := soa.sparse_pages[page][offset]
					val := match comp_channel {
						0 { f64(soa.pos_x[dense_idx]) }
						1 { f64(soa.pos_y[dense_idx]) }
						2 { f64(soa.vel_x[dense_idx]) }
						else { f64(soa.vel_y[dense_idx]) }
					}
					vm.registers[a] = val_from_f64(val)
				}
			}
			.op_set_comp {
				b := u8((instr >> 16) & 0xFF)
				c := u8((instr >> 24) & 0xFF)
				ent_idx := u32(vm.registers[a] & 0xFFFFFFFF)
				new_val := f32(val_to_f64(vm.registers[c]))
				unsafe {
					page := ent_idx >> ecs.page_shift
					offset := ent_idx & ecs.page_mask
					dense_idx := soa.sparse_pages[page][offset]
					match b {
						0 { soa.pos_x[dense_idx] = new_val }
						1 { soa.pos_y[dense_idx] = new_val }
						2 { soa.vel_x[dense_idx] = new_val }
						else { soa.vel_y[dense_idx] = new_val }
					}
				}
			}
			.op_ret {
				return true
			}
			else {
				return false
			}
		}
	}
	return false // Fuel exhausted (timeout protection)
}

```

### 5.5 Dual Execution Mode of the VScript Language

VScript files (`.vs`) contain two different kinds of blocks:

1. **`@event` blocks:** Run on the bytecode VM above, in a single event context, only when the physics engine or game logic raises an event (`on_collision`, `on_spawn`, `on_timer`).
2. **`@system` blocks:** Rules that must run over thousands of entities every frame (for example, homing missiles steering toward their targets) are converted by the VScript compiler at compile time into **vectorized bytecode loops (`OP_VEC_SYS`)** or directly into C/V function pointers. So no separate VM call is made for each entity; the SoA array is scanned from start to end within a single VM call.

## 6. Lock-Free Event Bus and Parallel Job System

While detecting collisions, the physics threads produce thousands of `CollisionEvent`s at the same time. Writing these events to a shared list guarded by a mutex (lock) makes the threads wait for each other (contention). The engine uses **Dmitry Vyukov's bounded MPMC (Multi-Producer Multi-Consumer) lock-free ring buffer** algorithm.

### 6.1 Ring Buffer Mathematics

In a circular buffer with capacity $N = 2^k$ (for example $N = 65536$), the atomic write counter $W$ and the read counter $R$ are continuously increasing 64-bit integers. For any value of $W$, the physical slot index in the array is found by bit masking instead of modulo (`%`) division:

$$\text{Slot}(W) = W \land (N - 1)$$

Each slot holds its own atomic `sequence` counter. When a producer thread wants to write to position $W$, it reads the slot's sequence number $S = \text{Slot}[W \land (N-1)].\text{seq}$ and computes this difference:

$$\Delta_{\text{seq}} = S - W$$

* If $\Delta_{\text{seq}} = 0$: the slot is ready to write. The producer tries the atomic `CAS(enqueue_pos, W, W + 1)` operation. If it succeeds, it writes the data and updates the slot's sequence number to $W + 1$ (with `memory_order_release`).
* If $\Delta_{\text{seq}} \lt 0$: the buffer is completely full (backpressure state).
* If $\Delta_{\text{seq}} \gt 0$: another thread has already taken this slot; $W$ is read again.

```v
module eventbus

// 32-byte fixed-size event packet (two events fit in one cache line)
@[packed]
pub struct EngineEvent {
pub mut:
	sequence   u64 // Atomic sequence number
	event_type u16
	flags      u16
	timestamp  u32
	source_ent u64 // EntityID
	target_ent u64 // EntityID or payload
}

// Lock-free ring buffer header (64-byte padding to prevent false sharing)
@[aligned: 64]
pub struct EventRingBuffer {
pub mut:
	capacity_mask u64
	slots         &EngineEvent = unsafe { nil }
	pad0          [48]u8
	enqueue_pos   u64 // Atomic write cursor (separate cache line)
	pad1          [56]u8
	dequeue_pos   u64 // Atomic read cursor (separate cache line)
	pad2          [56]u8
}

```

### 6.2 Dependency Graph (DAG) Between Systems and Work-Stealing

Before running, ECS systems declare the component channels they read (`ReadMask`) and write (`WriteMask`) as 64-bit bit masks. The conflict condition between two systems $S_A$ and $S_B$ is checked with the Bernstein conditions:

$$\operatorname{Conflict}(S_A, S_B) = (W_A \land R_B) \lor (R_A \land W_B) \lor (W_A \land W_B) \neq 0$$

All systems with $\operatorname{Conflict}(S_A, S_B) = 0$ run at the same time in the thread pool, without needing any locking mechanism.

## 7. Pure C/OS Platform Layer and Single-Call Graphics Pipeline

The engine uses no window or graphics library (SDL/GLFW/GLEW). The platform layer binds directly to operating system core libraries (`kernel32.dll`, `user32.dll`, `gdi32.dll`, `opengl32.dll` or, on Linux, `libX11.so`, `libGL.so`).

### 7.1 High-Resolution Hardware Timer

Standard time functions are not adequate for a deterministic 120 Hz loop. Operating system counters that rely directly on the CPU's `TSC` (Time Stamp Counter) hardware are used:

$$t_{\text{ns}} = \left\lfloor \frac{C_{\text{current}} - C_{\text{start}}}{F_{\text{freq}}} \times 10^9 \right\rfloor$$

Here $C_{\text{current}}$ is the output of `QueryPerformanceCounter` on Windows and of `clock_gettime(CLOCK_MONOTONIC_RAW)` on Linux.

### 7.2 Zero Driver Overhead (AZDO) and Persistent Mapped GPU Buffer

Calling `glDrawArrays` for each entity when drawing 100,000 entities locks up the CPU-GPU data path. Instead, a **persistent mapped buffer (OpenGL 4.4 / `GL_ARB_buffer_storage`)** and **hardware instancing** are used:

1. At startup, a **triple-buffered** memory region on GPU VRAM is allocated with the flags `GL_MAP_WRITE_BIT | GL_MAP_PERSISTENT_BIT | GL_MAP_COHERENT_BIT` and mapped directly to a V/C pointer (`&InstanceData`).
2. Every frame, the CPU copies the data of active entities $(x, y, \text{radius}, \text{color\_rgba}, \text{sprite\_id})$ directly to this memory address using SIMD, without calling any driver function such as `glBindBuffer` or `glBufferSubData`.
3. The whole scene is drawn with a single **`glDrawArraysInstanced(GL_TRIANGLE_STRIP, 0, 4, active_entity_count)`** call.

### 7.3 2D Orthographic Projection and Vertex Transform Mathematics

Sending a 4x4 matrix (64 bytes) to the GPU for each entity consumes bandwidth. Instead, only a compressed 16-byte structure per entity is sent to the GPU:

```c
// 16-byte compressed instance data sent to the GPU (instance payload)
typedef struct {
    float pos_x;       // 4 bytes: world X coordinate
    float pos_y;       // 4 bytes: world Y coordinate
    uint16_t scale_x;  // 2 bytes: half-float or fixed-point scale X
    uint16_t scale_y;  // 2 bytes: half-float or fixed-point scale Y
    uint16_t rot_sin;  // 2 bytes: normalized angle or sprite UV ID
    uint16_t color_id; // 2 bytes: RGBA5551 or palette index
} InstancePayload;     // Total = 16 bytes (100,000 objects = only 1.6 MB/frame!)

```

In the vertex shader, the world coordinate $\mathbf{w}$ of a unit quad corner $\mathbf{q} \in [-0.5, 0.5]^2$, using rotation angle $\theta$, scale $\mathbf{s} = (s_x, s_y)$ and position $\mathbf{p} = (p_x, p_y)$, is computed with this transform:

$$\mathbf{w} = \begin{bmatrix} \cos\theta & -\sin\theta \\ \sin\theta & \cos\theta \end{bmatrix} \begin{bmatrix} s_x & 0 \\ 0 & s_y \end{bmatrix} \begin{bmatrix} q_x \\ q_y \end{bmatrix} + \begin{bmatrix} p_x \\ p_y \end{bmatrix}$$

Then, applying the orthographic projection matrix for the camera view area $[L, R] \times [B, T]$ gives the normalized device coordinates ($\mathbf{x}_{\text{NDC}} \in [-1, 1]^2$):

$$\mathbf{x}_{\text{NDC}} = \begin{bmatrix} \frac{2}{R - L} & 0 & 0 & -\frac{R + L}{R - L} \\ 0 & \frac{2}{T - B} & 0 & -\frac{T + B}{T - B} \\ 0 & 0 & -1 & 0 \\ 0 & 0 & 0 & 1 \end{bmatrix} \begin{bmatrix} w_x \\ w_y \\ 0 \\ 1 \end{bmatrix}$$

```v
module platform

// Plain Win32 and OpenGL C declarations (no external wrapper)
#flag windows -luser32 -lgdi32 -lopengl32 -lkernel32

#include <windows.h>
#include <GL/gl.h>

fn C.QueryPerformanceFrequency(freq &i64) bool
fn C.QueryPerformanceCounter(counter &i64) bool
fn C.SwapBuffers(hdc voidptr) bool

// OpenGL 3.3+ function pointer loader
fn C.wglGetProcAddress(name &char) voidptr

pub type PFNGLDRAWARRAYSINSTANCEDPROC = fn (mode u32, first i32, count i32, primcount i32)

pub struct RawTimer {
pub mut:
	freq       i64
	start_tick i64
}

pub fn RawTimer.new() RawTimer {
	mut t := RawTimer{}
	C.QueryPerformanceFrequency(&t.freq)
	C.QueryPerformanceCounter(&t.start_tick)
	return t
}

@[inline]
pub fn (t &RawTimer) elapsed_nanos() u64 {
	mut now := i64(0)
	C.QueryPerformanceCounter(&now)
	diff := u64(now - t.start_tick)
	return (diff * 1_000_000_000) / u64(t.freq)
}

```

## 8. State-Preserving Hot-Reload

The most critical part of the fast game development vision is that changes made to `.vs` (VScript) or `.vdata` (entity configuration) files while the game is running reach the engine **in under 1 millisecond**, without closing the game.

### 8.1 Symbol Table Patching (Atomic Bytecode Patching)

1. A low-priority watcher thread running in the background (`ReadDirectoryChangesW` on Windows, `inotify_init1` on Linux) catches file save signals (`FILE_NOTIFY_CHANGE_LAST_WRITE`) in the `scripts/` folder.
2. The changed `.vs` file is compiled into a new `BytecodeChunk` structure in the **Staging Arena**.
3. If compilation completes without errors, the main thread places a **memory barrier** at the end of the current frame (`tick`).
4. The entry addresses (`entry_pc`) of the relevant events in the event dispatch table (`EventDispatchTable`) are redirected from the old bytecode array to the new one with an atomic pointer swap (`atomic_exchange`).
5. Because the position, velocity, health and state data of the 100,000 entities in the ECS are kept in `TransformKinematicsSoA` (not inside the VM), **the game state continues to flow with the new logic rules without any loss**.

## 9. Master Tick Orchestration

The main execution loop, where all subsystems come together in a single deterministic frame, is as follows:

```v
module main

import memory
import ecs
import vscript
import eventbus
import platform

pub const fixed_dt_ns = u64(8_333_333) // 120 Hz = 8.333 ms
pub const fixed_dt_sec = f32(1.0 / 120.0)

pub fn run_engine_loop(mut soa ecs.TransformKinematicsSoA, mut vm vscript.VMState, mut ev_bus eventbus.EventRingBuffer) {
	timer := platform.RawTimer.new()
	mut prev_time := timer.elapsed_nanos()
	mut accumulator := u64(0)

	for {
		curr_time := timer.elapsed_nanos()
		mut frame_time := curr_time - prev_time
		prev_time = curr_time

		// Spiral of death protection: allow at most 250 ms of accumulation
		if frame_time > 250_000_000 {
			frame_time = 250_000_000
		}
		accumulator += frame_time

		// 1. Consume OS window and input messages (zero-allocation)
		// platform.pump_os_messages()

		// 2. Deterministic 120 Hz simulation steps
		for accumulator >= fixed_dt_ns {
			// A. Build the spatial hash grid (3-pass)
			// physics.build_spatial_hash(mut soa)

			// B. Symplectic Euler integration and collision detection with the AVX2 C kernel
			// C.integrate_symplectic_avx2(soa.pos_x, soa.pos_y, soa.vel_x, soa.vel_y, soa.acc_x, soa.acc_y, soa.count, fixed_dt_sec, 0.995)

			// C. Run all events in the lock-free queue on the VScript VM
			// for ev in ev_bus.poll() { vm.execute_event_handler(ev.handler_pc, 10000, mut soa) }

			// D. If a hot-reload signal is present, atomically swap the bytecode table
			// hotreload.swap_if_pending(mut vm)

			accumulator -= fixed_dt_ns
		}

		// 3. Visual interpolation factor (alpha) and drawing with a single draw call
		alpha := f32( f64(accumulator) / f64(fixed_dt_ns) )
		_ = alpha
		// renderer.submit_instanced_dma(soa, alpha)
	}
}

```
