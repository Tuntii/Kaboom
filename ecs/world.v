module ecs

import memory

// Dünya mutasyon ve sorgu sonucu. Protokol bu değerleri ajana olduğu gibi bildirir; sıra ve değerler sabittir.
pub enum Status as u8 {
	ok
	dead_entity
	unknown_component
	unknown_field
	already_has
	missing_component
	capacity_full
	invalid_command
}

// Varlık tahsisatçısı ve her bileşen için bir store. Store'lar kurulumda bir kez açılır, tick yolunda büyümez.
pub struct World {
mut:
	alloc  EntityAllocator
	stores []ComponentStore
}

// Kayıtlı her bileşen için bir store açar; store id'si bileşen id'sine eşittir. Hata olursa parent geri sarılır.
pub fn World.new(mut parent memory.LinearArena, reg &Registry, capacity u32) ?World {
	m := parent.mark()
	alloc := EntityAllocator.new(mut parent, capacity) or {
		parent.rewind(m)
		return none
	}
	mut stores := []ComponentStore{cap: int(reg.static_count())}
	for id in u16(0) .. reg.static_count() {
		schema := reg.component(id) or {
			parent.rewind(m)
			return none
		}
		store := new_component_store(mut parent, schema.fields, capacity) or {
			parent.rewind(m)
			return none
		}
		stores << store
	}
	return World{
		alloc:  alloc
		stores: stores
	}
}

// Tip dizisi yalnız kurulum süresince yaşar: ComponentStore tipleri kopyalar.
fn new_component_store(mut parent memory.LinearArena, fields []FieldSchema, capacity u32) ?ComponentStore {
	mut types := []FieldType{cap: fields.len}
	defer {
		unsafe { types.free() }
	}
	for f in fields {
		types << f.typ
	}
	return ComponentStore.new(mut parent, types, capacity)
}

// Çalışma zamanı tanımlı bileşen için store ekler; id döner. Sığmazsa hata verir ve dizi değişmez.
pub fn (mut w World) add_store(mut arena memory.LinearArena, fields []FieldType) !u16 {
	if w.stores.len >= max_components {
		return error('depo üst sınırı aşıldı: ${max_components}')
	}
	store := ComponentStore.new(mut arena, fields, w.capacity()) or {
		return error('bileşen deposu arenaya sığmadı')
	}
	// Büyüme eski tamponu bırakmaz (V, GC'siz sızdırır): elle büyütülür, eski tampon serbest bırakılır.
	if w.stores.len == w.stores.cap {
		mut bigger := []ComponentStore{cap: w.stores.cap * 2 + 4}
		bigger << w.stores
		unsafe { w.stores.free() }
		w.stores = bigger
	}
	w.stores << store
	return u16(w.stores.len - 1)
}

// Her betik store'unu (static_count()..<count()) yeni düzenle arenada yeniden kurar. Alan, eski düzende aynı ad ve
// aynı tipte varsa kopyalanır; yoksa insert varsayılanı (0, entity için null_entity) kalır. Dense sıra ve sparse
// eşlemesi aynı kalır (satırlar dense sırasıyla eklenir). Statik store'lara dokunulmaz. new_reg, old_reg'den fazla
// bileşen taşıyabilir: fazlalar aynı arenada boş store olarak eklenir (bütçe hepsini kapsar). Hata olursa w değişmez.
pub fn (mut w World) migrate_script_stores(old_reg &Registry, new_reg &Registry, mut arena memory.LinearArena) ! {
	oldn := w.stores.len
	total := int(new_reg.count())
	if int(old_reg.count()) != oldn || total < oldn || total > max_components || old_reg.static_count() != new_reg.static_count() {
		return error('göç: kayıtlar depolarla uyuşmuyor')
	}
	first := int(new_reg.static_count())
	mut built := []ComponentStore{cap: total - first}
	defer {
		unsafe { built.free() }
	}
	for id in first .. total {
		nc := new_reg.component(u16(id)) or { return error('göç: yeni bileşen yok') }
		mut types := []FieldType{cap: nc.fields.len}
		for f in nc.fields {
			types << f.typ
		}
		made := ComponentStore.new(mut arena, types, w.capacity())
		unsafe { types.free() }
		mut ns := made or { return error('bileşen deposu arenaya sığmadı') }
		if id < oldn {
			oc := old_reg.component(u16(id)) or { return error('göç: eski bileşen yok') }
			// Yeni alan -> eski alan (-1: eşleşme yok).
			mut fmap := [max_fields]int{}
			for fi, nf in nc.fields {
				fmap[fi] = -1
				for oi, ofd in oc.fields {
					if ofd.name == nf.name && ofd.typ == nf.typ {
						fmap[fi] = oi
						break
					}
				}
			}
			old := &w.stores[id]
			for row in u32(0) .. old.len() {
				nrow := ns.insert(old.index_at(row)) or { return error('göç: satır eklenemedi') }
				for fi in 0 .. nc.fields.len {
					if fmap[fi] >= 0 {
						ns.set_raw(nrow, u16(fi), old.get_raw(row, u16(fmap[fi])))
					}
				}
			}
		}
		built << ns
	}
	// Büyüme eski tamponu bırakmaz (V, GC'siz sızdırır): elle büyütülür.
	if total > w.stores.cap {
		mut bigger := []ComponentStore{cap: total}
		bigger << w.stores
		unsafe { w.stores.free() }
		w.stores = bigger
	}
	for i, ns in built {
		if first + i < oldn {
			w.stores[first + i] = ns
		} else {
			w.stores << ns
		}
	}
}

// Göçün arenaya sığıp sığmayacağını denemek için: new_reg'in her betik store'unu arenada kurar (satır kopyalamadan).
// Çağıran arenayı geri sarar. Boyut yalnız kapasiteye ve alan tiplerine bağlıdır, satırlara değil.
pub fn (w &World) script_stores_fit(new_reg &Registry, mut arena memory.LinearArena) bool {
	for id in int(new_reg.static_count()) .. int(new_reg.count()) {
		nc := new_reg.component(u16(id)) or { return false }
		mut types := []FieldType{cap: nc.fields.len}
		for f in nc.fields {
			types << f.typ
		}
		made := ComponentStore.new(mut arena, types, w.capacity())
		unsafe { types.free() }
		if made == none {
			return false
		}
	}
	return true
}

// World'ün V heap'teki bileşen dizisini serbest bırakır (arena belleği region'la birlikte gider).
pub fn (mut w World) free() {
	unsafe { w.stores.free() }
}

pub fn (mut w World) spawn() ?EntityID {
	return w.alloc.create()
}

// src'nin bütün bileşenlerini ve alan bitlerini (prev_* ve entity alanları dahil, olduğu gibi) yeni bir varlığa kopyalar.
// src ölüyse ya da kapasite doluysa none döner ve hiçbir şey değişmez. Tahsis yapmaz.
pub fn (mut w World) clone_entity(src EntityID) ?EntityID {
	if !w.alloc.is_alive(src) {
		return none
	}
	dup := w.alloc.create()?
	for i in 0 .. w.stores.len {
		srow := w.stores[i].row_of(src.index()) or { continue }
		// Kapasite iki store'da da aynı ve dup yeni (hiçbir store'da yok): insert başarısız olamaz.
		drow := w.stores[i].insert(dup.index()) or { continue }
		for f in u16(0) .. w.stores[i].field_count() {
			w.stores[i].set_raw(drow, f, w.stores[i].get_raw(srow, f))
		}
	}
	return dup
}

// Önce ayırıcıdan siler, sonra her store'dan çıkarır. Canlı değilse false.
pub fn (mut w World) despawn(e EntityID) bool {
	if !w.alloc.destroy(e) {
		return false
	}
	for i in 0 .. w.stores.len {
		w.stores[i].remove(e.index())
	}
	return true
}

pub fn (mut w World) add_component(e EntityID, comp u16) Status {
	if !w.is_alive(e) {
		return .dead_entity
	}
	if comp >= w.store_count() {
		return .unknown_component
	}
	if w.stores[comp].has(e.index()) {
		return .already_has
	}
	_ = w.stores[comp].insert(e.index()) or { return .capacity_full }
	return .ok
}

pub fn (mut w World) remove_component(e EntityID, comp u16) Status {
	if !w.is_alive(e) {
		return .dead_entity
	}
	if comp >= w.store_count() {
		return .unknown_component
	}
	if !w.stores[comp].remove(e.index()) {
		return .missing_component
	}
	return .ok
}

pub fn (mut w World) set_field(e EntityID, comp u16, field u16, bits u64) Status {
	if !w.is_alive(e) {
		return .dead_entity
	}
	if comp >= w.store_count() {
		return .unknown_component
	}
	row := w.stores[comp].row_of(e.index()) or { return .missing_component }
	// set_raw alan doğrulamaz; sınır burada kontrol edilir.
	if field >= w.stores[comp].field_count() {
		return .unknown_field
	}
	w.stores[comp].set_raw(row, field, bits)
	return .ok
}

pub fn (w &World) is_alive(e EntityID) bool {
	return w.alloc.is_alive(e)
}

// Bayat handle, aynı indeksi yeniden kullanan varlığın bileşenini gösteremez; is_alive bunu engeller.
pub fn (w &World) has(e EntityID, comp u16) bool {
	return w.is_alive(e) && comp < w.store_count() && w.stores[comp].has(e.index())
}

pub fn (w &World) get_field(e EntityID, comp u16, field u16) ?u64 {
	if !w.is_alive(e) || comp >= w.store_count() {
		return none
	}
	s := w.store(comp)
	if field >= s.field_count() {
		return none
	}
	row := s.row_of(e.index()) or { return none }
	return s.get_raw(row, field)
}

pub fn (w &World) store_count() u16 {
	return u16(w.stores.len)
}

// Çağıran comp < store_count() garantiler; bu sınır dışında dizi sınırı dışına okunur.
pub fn (w &World) store(comp u16) &ComponentStore {
	return &w.stores[comp]
}

pub fn (w &World) entities() &EntityAllocator {
	return &w.alloc
}

// Varlık kapasitesi (scene.save başlığındaki capacity).
pub fn (w &World) capacity() u32 {
	return w.alloc.capacity
}

pub fn (w &World) alive_count() u32 {
	return w.alloc.alive_count()
}
