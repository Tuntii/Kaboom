module sim

import ecs
import cmd
import memory
import kernels
import physics
import time

#flag -ffp-contract=off

// Sabit adım: 120 Hz. f32 sabiti; FMA ve f64 kullanılmaz.
pub const dt = f32(1.0) / f32(120.0)

pub struct Config {
pub:
	capacity        u32 = 100_000
	queue_capacity  u32 = 65_536
	record_capacity u32 = 1_048_576
	history_capacity u32 = 65_536
	history_groups   u32 = 4_096
	iterations       u32 = 4
	// 0 ise 8 × capacity.
	contact_capacity u32
	static_capacity  u32 = 1024
	simd             kernels.Simd = .auto
	// Betikler (M6a): tick başına çarpışma olayı tamponu, handler çağrısı başına buyruk bütçesi, hata halkası.
	// Bu tamponlar bytes_needed'a girmez: ilk load_script kendi bölgesini ayırır (B2).
	event_capacity u32 = 65_536
	script_fuel    u32 = 10_000
	error_ring     u32 = 256
	// Betik bileşenlerinin depoları için arena (M6b); ilk define_component'te ayrılır, bytes_needed'a girmez.
	script_component_bytes u64 = 64 * 1024 * 1024
}

fn (c Config) contact_cap() u32 {
	return if c.contact_capacity == 0 { 8 * c.capacity } else { c.contact_capacity }
}

// Üst sınır: her tahsis en fazla 63 bayt hizalama boşluğu yer; tahsis başına 64 bayt bunu karşılar.
pub fn (c Config) bytes_needed(reg &ecs.Registry) u64 {
	mut total := u64(0)
	mut allocs := u64(0)
	// EntityAllocator: nesil u16, boş liste u32, canlı bit dizisi u64 kelimeleri.
	words := (u64(c.capacity) + 63) / 64
	total += u64(c.capacity) * 6 + words * 8
	allocs += 3
	for id in u16(0) .. reg.static_count() {
		schema := reg.component(id) or { break }
		// Sparse ve dense dizileri u32.
		total += u64(c.capacity) * 8
		allocs += 2
		for f in schema.fields {
			total += u64(c.capacity) * u64(f.typ.size())
			allocs++
		}
	}
	total += u64(c.queue_capacity) * (u64(sizeof(cmd.Command)) + u64(sizeof(cmd.ApplyResult)))
	allocs += 2
	total += u64(c.record_capacity) * u64(sizeof(cmd.RecordEntry))
	allocs++
	// Geçmiş kendi ayırma payını (7 tahsis) içinde hesaplar.
	total += cmd.History.bytes_needed(reg, c.history_capacity, c.history_groups)
	total += physics.Physics.bytes_needed(c.capacity, c.contact_cap(), c.static_capacity)
	return total + allocs * 64
}

// Sim tüm belleğini parent arenadan alır; tick yolu tahsis yapmaz.
pub struct Sim {
pub mut:
	world    ecs.World
	queue    cmd.CommandQueue
	recorder cmd.Recorder
	history  cmd.History
mut:
	// Alan adı tick() metoduyla çakışmasın diye current_tick.
	current_tick u64
	// Alan indeksleri Sim.new'de registry'den çözülür; sabit koda gömülmez.
	tr_x      u16
	tr_y      u16
	tr_prev_x u16
	tr_prev_y u16
	phys      physics.Physics
	iterations u32
	simd       kernels.Simd
	// Betik çalışma zamanı ilk load_script'te bu ayarlarla kurulur; registry alan tiplerini doğrular.
	cfg        Config
	reg        ecs.Registry
	rt         ScriptRt
	// Betik bileşeni arenası (M6b): ilk define'da ayrılır, free bırakır.
	comp_region &u8 = unsafe { nil }
	comp_arena  memory.LinearArena
	// Betik aşaması süresi (ns); script_timing açıkken son tick için doldurulur.
	script_timing bool
	script_ns     u64
	// Bariyer (kuyruk uygulama) süresi (ns); flush_timing açıkken son tick için doldurulur.
	flush_timing bool
	flush_ns     u64
}

// Hata olursa parent başladığı konuma geri sarılır. Transform ya da Body alanı registry'de yoksa none.
pub fn Sim.new(mut parent memory.LinearArena, reg &ecs.Registry, cfg Config) ?Sim {
	tr := reg.component(ecs.transform_id) or { return none }
	tr_x := tr.field_index('x') or { return none }
	tr_y := tr.field_index('y') or { return none }
	tr_prev_x := tr.field_index('prev_x') or { return none }
	tr_prev_y := tr.field_index('prev_y') or { return none }
	m := parent.mark()
	world := ecs.World.new(mut parent, reg, cfg.capacity) or {
		parent.rewind(m)
		return none
	}
	queue := cmd.CommandQueue.new(mut parent, cfg.queue_capacity) or {
		parent.rewind(m)
		return none
	}
	recorder := cmd.Recorder.new(mut parent, cfg.record_capacity) or {
		parent.rewind(m)
		return none
	}
	history := cmd.History.new(mut parent, reg, cfg.history_capacity, cfg.history_groups) or {
		parent.rewind(m)
		return none
	}
	phys := physics.Physics.new(mut parent, reg, cfg.capacity, cfg.contact_cap(), cfg.static_capacity) or {
		parent.rewind(m)
		return none
	}
	mut my_reg := reg.clone()
	mut world2 := world
	mut comp_region := &u8(unsafe { nil })
	mut comp_arena := memory.LinearArena.new(unsafe { nil }, 0)
	if my_reg.static_count() < my_reg.count() {
		comp_region = memory.reserve(cfg.script_component_bytes) or {
			my_reg.free()
			parent.rewind(m)
			return none
		}
		comp_arena = memory.LinearArena.new(comp_region, cfg.script_component_bytes)
		for id in my_reg.static_count() .. my_reg.count() {
			schema := my_reg.component(id) or { break }
			mut types := field_types(schema.fields)
			world2.add_store(mut comp_arena, types) or {
				unsafe { types.free() }
				my_reg.free()
				world2.free()
				memory.release(comp_region)
				parent.rewind(m)
				return none
			}
			unsafe { types.free() }
		}
	}
	return Sim{
		comp_region: comp_region
		comp_arena:  comp_arena
		world:      world2
		queue:      queue
		recorder:   recorder
		history:    history
		tr_x:       tr_x
		tr_y:       tr_y
		tr_prev_x:  tr_prev_x
		tr_prev_y:  tr_prev_y
		phys:       phys
		iterations: cfg.iterations
		simd:       cfg.simd
		cfg:        cfg
		reg:        my_reg
	}
}

// Motorun V heap'teki ayırmalarını (dünya bileşen dizisi) ve betik bölgesini serbest bırakır; geri kalan bellek
// parent arenadadır. Yüklü chunk'lar bırakılmaz (sim.reset onları yeni motora taşır). İkinci çağrı bölgeyi yeniden bırakmaz.
pub fn (mut s Sim) free() {
	s.world.free()
	s.rt.release()
	s.reg.free()
	if s.comp_region != unsafe { nil } {
		memory.release(s.comp_region)
		s.comp_region = unsafe { nil }
		s.comp_arena = memory.LinearArena.new(unsafe { nil }, 0)
	}
	// Açık kaydın dünya görüntüsü de bırakılır; sunucu kayıt ortasında kapanabilir.
	s.recorder.stop()
}

// Motorun kendi kaydı (script bileşenleri dahil); Sim.free sonrası geçersizdir.
pub fn (s &Sim) registry() &ecs.Registry {
	return &s.reg
}

pub fn (mut s Sim) push(c cmd.Command) cmd.PushResult {
	return s.queue.push(c)
}

// Kuyruğu o anki tick numarasıyla uygular.
// Uygulanan spawn'lar on_spawn için biriktirilir (P8: önceki adımın betik aşamasından beri); betik çalışma
// zamanı ilk load_script'te kurulduğundan, ondan önceki flush'ların spawn'ları toplanmaz (B2).
pub fn (mut s Sim) flush() u32 {
	rej0 := s.queue.script_rejected()
	ok := s.queue.flush(mut s.world, s.current_tick, mut s.recorder, mut s.history)
	if (ok > 0 || s.queue.script_rejected() != rej0) && s.rt.ready() {
		s.note_spawns()
	}
	return ok
}

// Sıra (spec §7): komutlar, prev_* yazımı, fizik (+ çarpışma olayları), betikler, tick++.
pub fn (mut s Sim) step() {
	t1 := if s.flush_timing { time.sys_mono_now() } else { u64(0) }
	s.flush()
	if s.flush_timing {
		s.flush_ns = time.sys_mono_now() - t1
	}
	scripted := s.rt.scripts.len > 0
	nsp := if scripted && s.rt.has_spawn { s.sorted_spawns() } else { u32(0) }
	tr := s.world.store(ecs.transform_id)
	x := tr.column_f32(s.tr_x)
	y := tr.column_f32(s.tr_y)
	px := tr.column_f32(s.tr_prev_x)
	py := tr.column_f32(s.tr_prev_y)
	for row in 0 .. tr.len() {
		unsafe {
			px[row] = x[row]
			py[row] = y[row]
		}
	}
	s.phys.step(mut s.world, s.simd, s.iterations, dt)
	if scripted {
		// Hiçbir betikte on_collision yoksa olay üretimi atlanır (M5 benchmark değişmez).
		nev := if s.rt.has_coll {
			s.phys.collision_events(s.rt.events, s.rt.scratch, s.rt.ev_cap)
		} else {
			u32(0)
		}
		t0 := if s.script_timing { time.sys_mono_now() } else { u64(0) }
		s.run_scripts(nsp, nev)
		if s.script_timing {
			s.script_ns = time.sys_mono_now() - t0
		}
	}
	// Betik olsun olmasın her adımda sıfırlanır: sonradan yüklenen on_spawn eski spawn'ları görmez.
	s.rt.sp_n = 0
	s.current_tick++
}

// Aşama zamanlayıcısını açar/kapatır (benchmark); kapalıyken maliyeti yoktur.
pub fn (mut s Sim) set_physics_timing(on bool) {
	s.phys.timing = on
}

// Betik aşaması zamanlayıcısını açar/kapatır (benchmark); kapalıyken maliyeti bir dal.
pub fn (mut s Sim) set_script_timing(on bool) {
	s.script_timing = on
}

// Son tick'in betik aşaması süresi (ns); set_script_timing açıkken.
pub fn (s &Sim) script_phase_ns() u64 {
	return s.script_ns
}

// Bariyer zamanlayıcısını açar/kapatır (benchmark); kapalıyken maliyeti bir dal.
pub fn (mut s Sim) set_flush_timing(on bool) {
	s.flush_timing = on
}

// Son tick'in bariyer (kuyruk uygulama) süresi (ns); set_flush_timing açıkken.
pub fn (s &Sim) flush_phase_ns() u64 {
	return s.flush_ns
}

// Son tick'in aşama süreleri (set_physics_timing açıkken).
pub fn (s &Sim) physics_timings() physics.Timings {
	return s.phys.timings
}

// Son tick'in fizik sayaçları.
pub fn (s &Sim) physics_stats() physics.Stats {
	return s.phys.stats()
}

pub fn (s &Sim) tick() u64 {
	return s.current_tick
}

// Tekrar oynatma: kayıt başlangıç tick'ine çekilir. Tick yolunda kullanılmaz.
pub fn (mut s Sim) set_tick(t u64) {
	s.current_tick = t
}

// Kaydı o anki dünyanın görüntüsü ve tick'iyle başlatır (D2: her dünyada çalışır). Tahsis yapar; tick yolunda değildir.
pub fn (mut s Sim) start_recording() {
	s.phys.clear_warm()
	s.recorder.start(s.world.snapshot(), s.current_tick)
}

pub fn (s &Sim) state_hash() u64 {
	return state_hash(&s.world, s.current_tick)
}

fn field_types(fields []ecs.FieldSchema) []ecs.FieldType {
	return fields.map(it.typ)
}

// Betik bileşeni arenasının kullanılan baytı; hiç tanım yoksa 0.
pub fn (s &Sim) script_component_bytes_used() u64 {
	return s.comp_arena.used()
}

// Betik bileşenlerinin düzen değişikliğini (proposed: değişmiş alanlar ve sonda yeni bileşenler) uygular (tick dışında).
// Kayıt açıksa kod 4. Yeni bölgeye sığma ÖNCEDEN denenir: sığmazsa kod 2 ve hiçbir şey (kuyruk dahil) değişmez.
// Sonra bekleyen komutlar eski (comp, alan) indekslerini taşıdığından uygulanır ve tüm betik store'ları (yeniler dahil)
// yeni bölgede kurulur. Başarıda geçmiş temizlenir. Yüklü betiklerin FieldRef tabloları burada yenilenmez; çağıran
// onları proposed'a göre yeniden derler (Görev 3).
pub fn (mut s Sim) migrate_components(proposed &ecs.Registry) ! {
	if s.recorder.is_active() {
		return error_with_code('kayıt açıkken bileşen düzeni değişemez', err_record_active)
	}
	if s.comp_region == unsafe { nil } {
		return error('göç edecek betik bileşeni yok')
	}
	region := memory.reserve(s.cfg.script_component_bytes) or {
		return error_with_code('betik bileşen arenası için ${s.cfg.script_component_bytes} bayt ayrılamadı', err_component_budget)
	}
	mut arena := memory.LinearArena.new(region, s.cfg.script_component_bytes)
	m0 := arena.mark()
	if !s.world.script_stores_fit(proposed, mut arena) {
		memory.release(region)
		return error_with_code('bileşen göçü betik arenasına sığmadı', err_component_budget)
	}
	arena.rewind(m0)
	s.flush()
	s.world.migrate_script_stores(&s.reg, proposed, mut arena) or {
		memory.release(region)
		return error_with_code('bileşen göçü betik arenasına sığmadı: ${err.msg()}', err_component_budget)
	}
	memory.release(s.comp_region)
	s.comp_region = region
	s.comp_arena = arena
	// Önce klonlanır, sonra eski kayıt bırakılır: proposed &s.reg ise de güvenli.
	nreg := proposed.clone()
	s.reg.free()
	s.reg = nreg
	s.history.clear()
}

// Çalışma zamanında bileşen tanımlar ve deposunu arenadan açar (tick dışında). Aynı düzenle yeniden tanım mevcut id'yi
// döner; farklı düzen ya da statik adla çakışma kod 3, arena/üst sınır aşımı kod 2.
pub fn (mut s Sim) define_component(name string, fields []ecs.FieldSchema) !u16 {
	if id := s.reg.find(name) {
		old := s.reg.component(id) or { return error('bileşen okunamadı: ${name}') }
		if old.script && ecs.same_layout(old, ecs.ComponentSchema{ name: name, fields: fields }) {
			return id
		}
		return error_with_code('bileşen ${name} farklı düzenle zaten tanımlı', err_component_conflict)
	}
	if s.comp_region == unsafe { nil } {
		s.comp_region = memory.reserve(s.cfg.script_component_bytes) or {
			return error_with_code('betik bileşen arenası için ${s.cfg.script_component_bytes} bayt ayrılamadı', err_component_budget)
		}
		s.comp_arena = memory.LinearArena.new(s.comp_region, s.cfg.script_component_bytes)
	}
	m := s.comp_arena.mark()
	n := s.reg.count()
	if n >= ecs.max_components {
		return error_with_code('bileşen üst sınırı aşıldı: ${ecs.max_components}', err_component_budget)
	}
	id := s.reg.define(name, fields)!
	mut types := field_types(fields)
	defer {
		unsafe { types.free() }
	}
	s.world.add_store(mut s.comp_arena, types) or {
		s.comp_arena.rewind(m)
		s.reg.truncate(n)
		return error_with_code('bileşen ${name} deposu betik arenasına sığmadı', err_component_budget)
	}
	return id
}
