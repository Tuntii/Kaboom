module sim

import ecs
import memory
import physics
import vscript

pub enum ScriptErrorKind as u8 {
	error
	info // log(değer) kaydı
}

// Çalışma zamanı hatası ya da log kaydı. message sabit şablondur, script yüklü betiğin adıdır:
// halkaya yazmak tahsis yapmaz. value yalnız .info için anlamlıdır.
pub struct ScriptError {
pub:
	tick    u64
	script  string
	kind    ScriptErrorKind
	line    u32
	col     u32
	entity  ecs.EntityID
	code    vscript.ErrCode
	message string
	value   vscript.Value
}

struct LoadedScript {
	name  string
	chunk vscript.Chunk
}

// Betik çalışma zamanı. scripts V heap'tedir (yükleme tick dışında); diğer tamponlar region'dadır (B2):
// ilk load_script ayırır, Sim.free bırakır. Betik yüklemeyen Sim için hepsi sıfırdır ve bellek tutmaz.
struct ScriptRt {
mut:
	region     &u8 = unsafe { nil }
	scripts    []LoadedScript
	has_spawn  bool
	has_coll   bool
	vm         vscript.Vm
	fuel       u32
	args       []vscript.Value // 2 eleman, arena belleği; her çağrıda yerinde doldurulur
	events     &u64 = unsafe { nil }
	ev_cap     u32
	spawns     &u64 = unsafe { nil }
	sp_cap     u32
	sp_n       u32 // önceki adımın betik aşamasından beri uygulanan spawn'lar
	sp_dropped u64
	scratch    &u64        = unsafe { nil }
	ring       &ScriptError = unsafe { nil }
	ring_cap   u32
	ring_head  u32 // en eski kayıt
	ring_len   u32
	dropped    u64
	input_mask u8 // son betik aşamasının tuş maskesi (bit i = vscript.input_keys[i])
}

fn scratch_cap(c Config) u32 {
	return if c.event_capacity > c.queue_capacity { c.event_capacity } else { c.queue_capacity }
}

// Betik bölgesinin boyutu: olay tamponu, spawn listesi, sıralama karalaması, args, hata halkası ve VM;
// her tahsis 64 bayt payı.
fn scripts_bytes_needed(c Config) u64 {
	words := u64(c.event_capacity) + u64(c.queue_capacity) + u64(scratch_cap(c)) + 2
	return words * 8 + u64(c.error_ring) * u64(sizeof(ScriptError)) +
		vscript.Vm.bytes_needed(c.error_ring) + 5 * 64
}

// Betik bölgesinin ayrılmış bayt sayısı; çalışma zamanı kurulmadıysa 0.
pub fn (s &Sim) script_region_bytes() u64 {
	return if s.rt.ready() { scripts_bytes_needed(s.cfg) } else { 0 }
}

fn take_u64(mut a memory.LinearArena, n u32) ?&u64 {
	p := a.alloc_aligned(u64(n) * 8, 8)?
	return unsafe { &u64(p) }
}

// Çağıran hata durumunda arenayı geri sarar.
fn ScriptRt.new(mut a memory.LinearArena, c Config) ?ScriptRt {
	events := take_u64(mut a, c.event_capacity)?
	spawns := take_u64(mut a, c.queue_capacity)?
	scratch := take_u64(mut a, scratch_cap(c))?
	args_p := take_u64(mut a, 2)?
	ring := a.alloc_aligned(u64(c.error_ring) * u64(sizeof(ScriptError)), 8)?
	vm := vscript.Vm.new(mut a, c.error_ring)?
	mut args := []vscript.Value{}
	unsafe {
		args.data = args_p
		args.len = 2
		args.cap = 2
		args.flags = .nogrow | .nofree
	}
	return ScriptRt{
		vm:       vm
		fuel:     c.script_fuel
		args:     args
		events:   events
		ev_cap:   c.event_capacity
		spawns:   spawns
		sp_cap:   c.queue_capacity
		scratch:  scratch
		ring:     unsafe { &ScriptError(ring) }
		ring_cap: c.error_ring
	}
}

fn (rt &ScriptRt) ready() bool {
	return rt.region != unsafe { nil }
}

// Bölgeyi bırakır; tamponlar ve sayaçlar sıfırlanır, yüklü betik listesi korunur.
fn (mut rt ScriptRt) release() {
	if !rt.ready() {
		return
	}
	memory.release(rt.region)
	rt = ScriptRt{
		scripts: rt.scripts
	}
}

// load_script'in bölge ayıramama hatasının kodu (çağıran bunu iç hata olarak ayırır).
pub const err_script_region = 1
// define_component hata kodları: arena/üst sınır aşımı, farklı düzenle çakışma.
pub const err_component_budget = 2
pub const err_component_conflict = 3
// migrate_components: kayıt açıkken düzen değişemez (protokolde 1008).
pub const err_record_active = 4

// Çalışma zamanını ilk kez kurar (B2). Tick dışında, yalnız load_script'ten çağrılır; zaten varsa bir şey yapmaz.
fn (mut s Sim) ensure_rt() ! {
	if s.rt.ready() {
		return
	}
	need := scripts_bytes_needed(s.cfg)
	region := memory.reserve(need) or { return error_with_code('betik çalışma zamanı için ${need} bayt ayrılamadı', err_script_region) }
	mut a := memory.LinearArena.new(region, need)
	mut rt := ScriptRt.new(mut a, s.cfg) or {
		memory.release(region)
		return error_with_code('betik çalışma zamanı kurulamadı (${need} bayt)', err_script_region)
	}
	rt.region = region
	rt.scripts = s.rt.scripts
	s.rt = rt
}

// Değiştirilen ya da kaldırılan chunk'ın dizilerini bırakır (tick dışında). keep ile aynı diziyi paylaşan
// (aynı chunk ya da ortak dizili yeniden yükleme) dizi bırakılmaz. Ad bırakılmaz: halka kayıtları onu gösterir.
fn free_chunk(ch vscript.Chunk, keep vscript.Chunk) {
	unsafe {
		if ch.handlers.data != keep.handlers.data {
			for h in ch.handlers {
				h.with.free()
			}
			ch.handlers.free()
		}
		if ch.code.data != keep.code.data {
			ch.code.free()
		}
		if ch.consts.data != keep.consts.data {
			ch.consts.free()
		}
		if ch.fields.data != keep.fields.data {
			ch.fields.free()
		}
		if ch.lines.data != keep.lines.data {
			ch.lines.free()
		}
		if ch.cols.data != keep.cols.data {
			ch.cols.free()
		}
		if ch.redefined.data != keep.redefined.data {
			for cs in ch.redefined {
				cs.fields.free()
			}
			ch.redefined.free()
		}
	}
}

fn (mut rt ScriptRt) refresh_flags() {
	rt.has_spawn = false
	rt.has_coll = false
	for s in rt.scripts {
		for h in s.chunk.handlers {
			rt.has_spawn = rt.has_spawn || h.event == .on_spawn
			rt.has_coll = rt.has_coll || h.event == .on_collision
		}
	}
}

// Chunk'ın reg'e göre yüklenebilirliğini denetler (bileşen id'leri, alan indeksi ve tipi); Sim'i değiştirmez.
// Göç öncesi, önerilen kayıtla (proposed) çağrılır: yükleme hatası göçten sonraya kalmasın.
pub fn (s &Sim) check_chunk(name string, chunk vscript.Chunk, reg &ecs.Registry) ! {
	if name == '' {
		return error('betik adı boş olamaz')
	}
	n := reg.count()
	for h in chunk.handlers {
		for c in h.with {
			if c >= n {
				return error('betik ${name}: bileşen id ${c} dünyada yok')
			}
		}
	}
	for f in chunk.fields {
		if f.comp >= n {
			return error('betik ${name}: bileşen id ${f.comp} dünyada yok')
		}
		schema := reg.component(f.comp) or {
			return error('betik ${name}: bileşen id ${f.comp} registry\'de yok')
		}
		if int(f.field) >= schema.fields.len {
			return error('betik ${name}: ${schema.name} bileşeninde alan ${f.field} yok')
		}
		if schema.fields[f.field].typ != f.typ {
			return error('betik ${name}: ${schema.name}.${schema.fields[f.field].name} tipi ${schema.fields[f.field].typ.name()}, chunk ${f.typ.name()} diyor')
		}
	}
}

// Betiği yükler; aynı ad varsa yerinde değiştirir (yükleme sırası korunur) ve eski chunk'ı bırakır. Tick dışında çağrılır.
// Sim chunk'ın sahibi olur: bir chunk tek ad, tek Sim (başka adla ya da başka Sim'e yüklenirse çift bırakma olur). Chunk başka bir registry'ye göre derlenmişse
// (bileşen id'si, alan indeksi ya da alan tipi uymuyorsa) reddedilir.
// İlk yükleme betik bölgesini ayırır; spawn'lar ancak bundan sonraki flush'lardan toplanır (B2).
pub fn (mut s Sim) load_script(name string, chunk vscript.Chunk) ! {
	s.check_chunk(name, chunk, &s.reg)!
	for sc in s.rt.scripts {
		// Yalnız bileşen bildiren betiğin kodu boştur (data nil): iki boş chunk aynı diziyi paylaşmaz.
		same_chunk := (chunk.code.data != unsafe { nil } && sc.chunk.code.data == chunk.code.data)
			|| (chunk.redefined.data != unsafe { nil } && sc.chunk.redefined.data == chunk.redefined.data)
		if sc.name != name && same_chunk {
			return error('betik ${name}: chunk zaten ${sc.name} adıyla yüklü')
		}
	}
	s.ensure_rt()!
	ls := LoadedScript{
		name:  name
		chunk: chunk
	}
	for i, sc in s.rt.scripts {
		if sc.name == name {
			s.rt.scripts[i] = ls
			s.rt.refresh_flags()
			free_chunk(sc.chunk, chunk)
			return
		}
	}
	s.rt.scripts << ls
	s.rt.refresh_flags()
}

// Betiği kaldırır ve chunk dizilerini bırakır; yoksa false. Tick dışında çağrılır.
// Ad bırakılmaz: hata halkası kayıtları betik adını gösterir.
pub fn (mut s Sim) unload_script(name string) bool {
	for i, sc in s.rt.scripts {
		if sc.name == name {
			ch := sc.chunk
			s.rt.scripts.delete(i)
			s.rt.refresh_flags()
			free_chunk(ch, vscript.Chunk{})
			return true
		}
	}
	return false
}

// Yüklü betik adları, yükleme sırasıyla.
pub fn (s &Sim) scripts() []string {
	return s.rt.scripts.map(it.name)
}

// Yüklü betik sayısı ve i. betiğin adı (yükleme sırası): scripts()'in dizi ayırmayan karşılığı (Sim'in sakladığı dize döner).
pub fn (s &Sim) script_count() int {
	return s.rt.scripts.len
}

pub fn (s &Sim) script_name_at(i int) string {
	return s.rt.scripts[i].name
}

// Yüklü betiğin chunk'ı (V heap'te; Sim.free'den sonra da geçerli, unload ya da aynı adla yeniden yüklemeden sonra değil).
// sim.reset yeni motora yeniden yüklemek için kullanır.
pub fn (s &Sim) script_chunk(name string) ?vscript.Chunk {
	for sc in s.rt.scripts {
		if sc.name == name {
			return sc.chunk
		}
	}
	return none
}

// tick >= since_tick olan halka kayıtları, eskiden yeniye. Kopyalar; tick dışında çağrılır.
pub fn (s &Sim) runtime_errors(since_tick u64) []ScriptError {
	// Tam kapasite: büyüyen dizi -gc none altında her adımda bir tamponu sızdırırdı.
	mut out := []ScriptError{cap: int(s.rt.ring_len)}
	for i in 0 .. s.rt.ring_len {
		r := unsafe { s.rt.ring[(s.rt.ring_head + i) % s.rt.ring_cap] }
		if r.tick >= since_tick {
			out << r
		}
	}
	return out
}

// Halka taşması ve VM log taşmasıyla düşen kayıt sayısı (toplam).
pub fn (s &Sim) runtime_errors_dropped() u64 {
	return s.rt.dropped
}

// Bariyerde reddedilen script komutu sayısı (ör. despawn'dan sonra aynı varlığa yazma).
pub fn (s &Sim) script_rejected() u64 {
	return s.queue.script_rejected()
}

// Halka doluysa en eskinin üstüne yazar ve düşeni sayar.
fn (mut rt ScriptRt) push_error(r ScriptError) {
	if rt.ring_cap == 0 {
		rt.dropped++
		return
	}
	if rt.ring_len < rt.ring_cap {
		unsafe {
			rt.ring[(rt.ring_head + rt.ring_len) % rt.ring_cap] = r
		}
		rt.ring_len++
		return
	}
	unsafe {
		rt.ring[rt.ring_head] = r
	}
	rt.ring_head = (rt.ring_head + 1) % rt.ring_cap
	rt.dropped++
}

// Son flush'ın uygulanan spawn'larını biriktirir; anahtar index << 16 | nesil. Tampon doluysa düşer ve sayılır.
fn (mut s Sim) note_spawns() {
	for i in 0 .. s.queue.len() {
		k := s.queue.command(i).kind
		if k != .spawn && k != .clone {
			continue
		}
		r := s.queue.result(i)
		if r.status != .ok {
			s.note_clone_rejected(i, r.status)
			continue
		}
		if s.rt.sp_n >= s.rt.sp_cap {
			s.rt.sp_dropped++
			continue
		}
		unsafe {
			s.rt.spawns[s.rt.sp_n] = (u64(r.entity.index()) << 16) | u64(r.entity.generation())
		}
		s.rt.sp_n++
	}
}

// Reddedilen script clone'unu (ölü şablon, dolu dünya) hata tamponuna yazar; script_rejected sayacı kuyrukta zaten arttı.
fn (mut s Sim) note_clone_rejected(i u32, st ecs.Status) {
	c := s.queue.command(i)
	if c.source != .script || c.kind != .clone {
		return
	}
	code := if st == .dead_entity { vscript.ErrCode.e_dead_entity } else { vscript.ErrCode.e_capacity }
	s.rt.push_error(ScriptError{
		tick:    s.current_tick
		kind:    .error
		entity:  c.entity
		code:    code
		message: vscript.err_message(code)
		value:   vscript.val_nil
	})
}

// Birikmiş spawn'lar indeks sırasıyla (P8); step sonunda sp_n sıfırlanır.
fn (mut s Sim) sorted_spawns() u32 {
	physics.radix_sort_u64(s.rt.spawns, s.rt.scratch, s.rt.sp_n)
	return s.rt.sp_n
}

// Tampon (queue_capacity) dolduğu için on_spawn'ı kaçıran spawn sayısı (toplam).
pub fn (s &Sim) spawn_events_dropped() u64 {
	return s.rt.sp_dropped
}

fn passes(w &ecs.World, e ecs.EntityID, with []u16) bool {
	for c in with {
		if !w.has(e, c) {
			return false
		}
	}
	return true
}

// Tek handler çağrısı; hata ve log kayıtları halkaya yazılır.
fn (mut s Sim) call(si int, h &vscript.Handler) {
	sc := &s.rt.scripts[si]
	r := s.rt.vm.run(&sc.chunk, h, s.rt.args, &s.world, mut s.queue, s.rt.fuel)
	if err := r.err {
		s.rt.push_error(ScriptError{
			tick:    s.current_tick
			script:  sc.name
			kind:    .error
			line:    err.line
			col:     err.col
			entity:  err.entity
			code:    err.code
			message: err.message
			value:   vscript.val_nil
		})
	}
	if s.rt.vm.log_len > 0 || s.rt.vm.log_dropped > 0 {
		for i in 0 .. s.rt.vm.log_len {
			l := s.rt.vm.log_at(i)
			s.rt.push_error(ScriptError{
				tick:    s.current_tick
				script:  sc.name
				kind:    .info
				line:    l.line
				entity:  vscript.as_entity(s.rt.args[0])
				message: 'log'
				value:   l.value
			})
		}
		s.rt.dropped += s.rt.vm.log_dropped
		s.rt.vm.clear_log()
	}
}

// Betik aşaması (spec §7 adım 4): yükleme sırasıyla betikler, betik içinde dosya sırasıyla handler'lar.
// Okumalar tick başı durumu görür; yazmalar kuyruğa gider (sonraki tick'in bariyeri).
fn (mut s Sim) run_scripts(nsp u32, nev u32) {
	s.rt.input_mask = s.build_input_mask()
	s.rt.vm.input_mask = s.rt.input_mask
	s.rt.vm.dt = f64(dt)
	s.rt.vm.tick = s.current_tick
	alloc := s.world.entities()
	for si in 0 .. s.rt.scripts.len {
		for hi in 0 .. s.rt.scripts[si].chunk.handlers.len {
			h := &s.rt.scripts[si].chunk.handlers[hi]
			match h.event {
				.on_spawn {
					for k in 0 .. nsp {
						key := unsafe { s.rt.spawns[k] }
						e := ecs.make_entity(u32(key >> 16), u16(key & 0xFFFF))
						// Aynı flush'ta doğup ölen (indeksi yeniden kullanılan) varlık atlanır.
						if !s.world.is_alive(e) || !passes(&s.world, e, h.with) {
							continue
						}
						s.rt.args[0] = vscript.val_entity(e)
						s.call(si, h)
					}
				}
				.on_collision {
					for k in 0 .. nev {
						key := unsafe { s.rt.events[k] }
						a := alloc.handle_at(u32(key >> 32)) or { continue }
						b := alloc.handle_at(u32(key & 0xFFFFFFFF)) or { continue }
						// P3: (a, b) sonra (b, a); filtre her yönde ilk parametreye.
						if passes(&s.world, a, h.with) {
							s.rt.args[0] = vscript.val_entity(a)
							s.rt.args[1] = vscript.val_entity(b)
							s.call(si, h)
						}
						if passes(&s.world, b, h.with) {
							s.rt.args[0] = vscript.val_entity(b)
							s.rt.args[1] = vscript.val_entity(a)
							s.call(si, h)
						}
					}
				}
				.on_tick {
					if h.with.len == 0 {
						// Boş with: bütün canlı varlıklar, indeks sırasıyla.
						for idx in 0 .. alloc.high_water() {
							e := alloc.handle_at(idx) or { continue }
							s.rt.args[0] = vscript.val_entity(e)
							s.call(si, h)
						}
						continue
					}
					st := s.world.store(h.with[0])
					for row in 0 .. st.len() {
						e := alloc.handle_at(st.index_at(row)) or { continue }
						if !passes(&s.world, e, h.with) {
							continue
						}
						s.rt.args[0] = vscript.val_entity(e)
						s.call(si, h)
					}
				}
			}
		}
	}
}

// Girdi bileşenini tanımlar (yoksa) ve kimliğini döner; aynı düzenle tanımlıysa o kimliği, farklıysa err_component_conflict verir.
// Input çekirdek değildir (kimlikler kaymasın): betik bileşeni olarak dünyaya eklenir. Betik yeniden yükleme/kaldırma ve
// göç bileşenleri silmez, derleyici de Input düzenini yeniden tanımlamaz; bu yüzden id ve değerler yerinde kalır. Tick dışında.
pub fn (mut s Sim) ensure_input() !u16 {
	return s.define_component(ecs.input_name, ecs.input_fields())
}

// Son betik aşamasında key() için kullanılan maske (bit i = vscript.input_keys[i]); testler içindir.
pub fn (s &Sim) input_mask() u8 {
	return s.rt.input_mask
}

// Girdi varlığı = Input taşıyan canlı varlıklardan en küçük indeksli; tuş alanları tick başı durumdan okunur.
// Tahsis yapmaz; Input tanımsızsa ya da düzeni beklenenden farklıysa 0.
fn (s &Sim) build_input_mask() u8 {
	id := s.reg.find(ecs.input_name) or { return 0 }
	if id >= s.world.store_count() {
		return 0
	}
	st := s.world.store(id)
	n := u16(vscript.input_keys.len)
	if st.field_count() < n {
		return 0
	}
	mut best_row := u32(0)
	mut best_idx := u32(0xFFFFFFFF)
	for row in 0 .. st.len() {
		ix := st.index_at(row)
		if ix < best_idx {
			best_idx = ix
			best_row = row
		}
	}
	if best_idx == 0xFFFFFFFF {
		return 0
	}
	mut m := u8(0)
	for i in u16(0) .. n {
		if st.get_raw(best_row, i) != 0 {
			m |= u8(1) << i
		}
	}
	return m
}
