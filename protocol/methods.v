module protocol

import math
import ecs
import cmd
import memory
import os
import sim
import vscript

// Entity id JSON'da tamsayıdır ve 2^48 altında kalir (index 32 bit, nesil 16 bit).
const entity_id_limit = 281474976710656.0
const max_f32 = 3.4028234663852886e38
const symbol_limit = 4294967296.0

// Doğrulanmış bir bileşen yazımı: alan indeksi ve f32 bit deseni.
struct FieldWrite {
	field u16
mut:
	bits u64
}

// Bir bileşen ve yazimlari; spawn ve component.add bunu kuyruga çevirir.
struct Plan {
	comp u16
mut:
	writes []FieldWrite
}

// schema.commands tablosu: her metot icin params ve result açıklamasi.
struct CommandDoc {
	method string
	params string
	result string
}

// Yol alan altı metodun (scene.load, scene.save, script.load {path}, record.stop, replay.run, capture.screenshot) ortak kuralı.
const root_rule = '--root verilmişse path kökün içinde olmalı (mutlak ya da düz göreli, .. çözülmüş, Windows\'ta büyük/küçük harf duyarsız), yoksa 1014 path_outside_root; reddedilenler: sürücüye göreli yol (C:x), sürücüsüz kök-göreli yol (\\x; geçerli sürücüye çözülür, kökün içine düşmedikçe reddedilir), Windows\'ta ayrılmış aygıt adları (CON, NUL, COM1 ...) ve ilk iki karakterden sonra ":" içeren yol; sembolik bağlar ve birleşim noktaları çözülmez; başarılı sonuçta dönen path, io_error data.path ve derleme hatası file normal mutlak yoldur (1014 data.path gönderilen ham yolu gösterir); kök yoksa kısıt yok'

// Alan değerlerinin JSON biçimi; değer alan komutlarının docs satırlarında ortaktır.
const value_forms = 'value: f32 sayı (yazarken sonlu olmalı; entity.get ve .vscene sonsuz/NaN için "inf", "-inf", "nan" metnini kullanır), i32 tamsayı, bool true/false, entity tamsayı id ya da null, symbol 0..4294967295 tamsayı'

const command_docs = [
	CommandDoc{
		method: 'entity.spawn'
		params: '{"components"?: {"<Comp>": {"<field>": value}}}; ${value_forms}'
		result: '{"entity": id}; id değerleri yalnız mevcut dünya için geçerlidir; scene.load/sim.reset sonrası eski id değerleri geçersizdir ve başka bir varlığa denk gelebilir; Editör karşılığı: Hiyerarşi → Ekle'
	},
	CommandDoc{
		method: 'entity.clone'
		params: '{"entity": id}'
		result: '{"entity": id}; şablonun bütün bileşen ve alan değerleri yeni bir varlığa kopyalanır (tek geçmiş bloğu, entity.spawn gibi geri alınır); şablon ölüyse -32602; Editör karşılığı: Hiyerarşi → Çoğalt (Ctrl+D)'
	},
	CommandDoc{
		method: 'entity.despawn'
		params: '{"entity": id}'
		result: '{}; Editör karşılığı: Hiyerarşi → Sil (Delete)'
	},
	CommandDoc{
		method: 'component.add'
		params: '{"entity": id, "component": "<Comp>", "values"?: {"<field>": value}}; ${value_forms}'
		result: '{}; Editör karşılığı: Inspector → Bileşen ekle'
	},
	CommandDoc{
		method: 'component.remove'
		params: '{"entity": id, "component": "<Comp>"}'
		result: '{}; Editör karşılığı: Inspector → bileşen başlığı, çöp kutusu'
	},
	CommandDoc{
		method: 'component.set'
		params: '{"entity": id, "component": "<Comp>", "field": "<field>", "value": value}; ${value_forms}'
		result: '{}; Editör karşılığı: Inspector → alanlar; sahne gizmosu'
	},
	CommandDoc{
		method: 'entity.get'
		params: '{"entity": id}'
		result: '{"entity": id, "index": n, "generation": n, "components": {"<Comp>": {"<field>": value}}}; ${value_forms}; sonlu olmayan f32 değerler metin olarak döner; Editör karşılığı: Inspector'
	},
	CommandDoc{
		method: 'query.entities'
		params: '{"with": ["<Comp>", ...], "limit"?: n}'
		result: '{"entities": [id, ...], "count": n}; index artan sırada; count limit oncesi toplam; Editör karşılığı: Hiyerarşi'
	},
	CommandDoc{
		method: 'schema.components'
		params: 'none'
		result: '{"components": [{"id", "name", "script": bool, "fields": [{"name", "type": "f32"|"i32"|"bool"|"entity"|"symbol", "unit", "min", "max", "desc", "readonly"}]}]}; script true olan bileşenler component.define ile tanımlanmıştır; bool, entity ve symbol alanlarında min ve max null; Editör karşılığı: Inspector → bileşen şeması'
	},
	CommandDoc{
		method: 'schema.commands'
		params: 'none'
		result: '{"commands": [{"method", "params", "result"}]}; Editör karşılığı: Protokol → Komut başvurusu'
	},
	CommandDoc{
		method: 'sim.step'
		params: '{"n": 1..1000000}'
		result: '{"tick": n}; Editör karşılığı: Araç çubuğu → Adım (F10)'
	},
	CommandDoc{
		method: 'sim.reset'
		params: 'none'
		result: '{}; dünyayı, kuyruğu, kaydı ve geçmişi sıfırlar; yüklü betikler aynı yükleme sırasıyla korunur (script_id değişmez), çalışma zamanı hata halkası boşalır; id değerleri yalnız mevcut dünya için geçerlidir, sıfırlamadan sonra eski id değerleri geçersizdir ve başka bir varlığa denk gelebilir; aktif kayıt varken 1008; betik bileşeni varken yeni dünya kurulamazsa (bileşen depoları script_component_bytes sınırını aşarsa) 1015; Editör karşılığı: Protokol → Dünyayı sıfırla (onay şeridiyle)'
	},
	CommandDoc{
		method: 'component.define'
		params: '{"name": string, "fields": [{"name": string, "type": "f32"|"i32"|"bool"|"entity"|"symbol", "min"?: number, "max"?: number, "unit"?: string, "desc"?: string, "readonly"?: bool}]}'
		result: '{"id": n}; 1..16 alan; min ve max yalnız f32 ve i32 alanda (verilmeyen uç tipin tam aralığıdır); bilinmeyen anahtar, bilinmeyen tip ve geçersiz ad -32602; aynı düzenle yeniden tanım hiçbir şey yapmaz ve mevcut id döner; bileşenler asla silinmez (sim.reset ve scene.load tanımları korur); aktif kayıt varken 1008; bileşen arenası ya da 64 bileşen sınırı dolduysa 1015 component_budget; farklı düzenle yeniden tanım ya da statik bileşen adı 1016 component_conflict. Değerler JSON\'da: f32 sayı (yazarken sonlu; entity.get ve .vscene "inf", "-inf", "nan" metni), i32 aralıktaki tamsayı, bool true/false, entity tamsayı id (0..2^48-1) ya da null, symbol 0..4294967295 tamsayı; Editör karşılığı: Betikler paneli → @component betiği yükle (ayrı form yok)'
	},
	CommandDoc{
		method: 'sim.state_hash'
		params: 'none'
		result: '{"tick": n, "hash": "0x<16 hex>"}; Editör karşılığı: Protokol → Durum hash\'i'
	},
	CommandDoc{
		method: 'sim.physics_stats'
		params: 'none'
		result: '{"contacts", "dropped_contacts", "dynamic", "static_circles", "walls", "dropped_statics", "dropped_events" (on_collision olay tamponuna sığmayan temaslar), "dropped_spawn_events", "dropped_runtime_errors", "cell_size"}; son sim.step tick için sayaçlar (dropped_spawn_events ve dropped_runtime_errors birikimlidir); Editör karşılığı: Protokol → Fizik istatistikleri'
	},
	CommandDoc{
		method: 'sim.pause'
		params: 'none'
		result: '{"paused": true}; ilerleme durur, sim.step çalışmaya devam eder; Editör karşılığı: Araç çubuğu → Duraklat (F5)'
	},
	CommandDoc{
		method: 'sim.resume'
		params: 'none'
		result: '{"paused": false}; Editör karşılığı: Araç çubuğu → Oynat (F5)'
	},
	CommandDoc{
		method: 'capture.screenshot'
		params: '{"path": string}'
		result: '{"path", "width", "height"}; pencereli çalışmada (vcore run ve vcore editor; editörde menüden istenirse önceki kare yazılır); headless modda 1013; ${root_rule}; Editör karşılığı: Protokol → Ekran görüntüsü…'
	},
	CommandDoc{
		method: 'history.undo'
		params: 'none'
		result: '{"applied": bool, "commands": n, "failed": n, "remap": [{"old": id, "new": id}]}; uygulanmadıysa applied false ve "reason": "empty" (boş yığın, hata değil) ya da "editor_group_open" (açık editör grubu içinde reddedilir); yalnız reddedilince neden alanı döner. Açık editör grubu iptali (D1) yalnız editör yazımlarını geri alır; ajan istekleri kendi geri alma adımlarıdır. Aynı alanı iki kaynak değiştirdiyse iptal editörün başlangıç değerini yazar, ajanın adımı yığında kalır; geri alma sırası grupların kapanma sırasını izler, bu yüzden aynı alanda ajan adımının geri alınması editörün ara değerini yazabilir; Editör karşılığı: Araç çubuğu → Geri al (Ctrl+Z)'
	},
	CommandDoc{
		method: 'history.redo'
		params: 'none'
		result: '{"applied": bool, "commands": n, "failed": n, "remap": [{"old": id, "new": id}]}; uygulanmadıysa applied false ve "reason": "empty" (boş yığın, hata değil) ya da "editor_group_open" (açık editör grubu içinde reddedilir); yalnız reddedilince neden alanı döner; Editör karşılığı: Araç çubuğu → Yinele (Ctrl+Y)'
	},
	CommandDoc{
		method: 'record.start'
		params: 'none'
		result: '{}; her dünyada çalışır: o anki dünyanın birebir görüntüsü ve tick kayda yazılır; aktif kayıt varken scene.load ve sim.reset reddedilir; Editör karşılığı: Protokol → Kaydı başlat'
	},
	CommandDoc{
		method: 'record.stop'
		params: '{"path": string}'
		result: '{"path", "commands", "end_tick", "hash"}; ${root_rule}; Editör karşılığı: Protokol → Kaydı durdur…'
	},
	CommandDoc{
		method: 'replay.run'
		params: '{"path": string}'
		result: '{"end_tick", "hash"}; bileşen düzenini değiştiren bir script.reload/script.load göçünden ÖNCE alınmış kayıt artık yeniden oynatılamayabilir (kayıttaki alan sayıları ve boyutları geçerli düzenle uyuşmazsa 1010); kayıt görüntüsü şema uyumunu alan sayısı ve boyutlarıyla denetler, alan adlarıyla değil; uyuşmazlık io_error (1010); kayıttaki bileşen sayısı bu sunucununkinden farklıysa da 1010 ("recording has N components, this server has M"): kayıt, o anki bileşen tanımlarının aynı sırayla var olmasını ister (önce tanımlayın ya da betiği/sahneyi yükleyin, ya da taze sunucu kullanın); ${root_rule}; Editör karşılığı: Protokol → Kaydı oynat…'
	},
	CommandDoc{
		method: 'scene.save'
		params: '{"path": string}'
		result: '{"path", "entities": n, "bytes": n}; .vscene metni <path>.tmp üzerinden atomik olarak yazılır; betik bileşeni varsa sürüm 2 ve "components" şeması yazılır; entity alanları dosyada varlık sırasıdır (entities dizisindeki 0 tabanlı konum), canlı olmayan ya da null başvuru null yazılır; hata io_error (1010) ve eski dosya yerinde kalır; başka betik bileşenleri olan bir sunucuya yeniden kaydetmek anlamca gidiş-dönüş güvenlidir ama bayt bayt aynı değildir; ${root_rule}; Editör karşılığı: Araç çubuğu → Kaydet (Ctrl+S)'
	},
	CommandDoc{
		method: 'scene.load'
		params: '{"path": string}'
		result: '{"entities": [id, ...]}; dosya tamamen doğrulanır, sonra dünya sıfırlanıp kurulur ve geçmiş temizlenir; yüklü betikler sim.reset gibi korunur, hata halkası boşalır; id değerleri yalnız mevcut dünya için geçerlidir, scene.load sonrası eski id değerleri geçersizdir ve başka bir varlığa denk gelebilir; dosyadaki entity alanları varlık sırasıdır (entities dizisindeki 0 tabanlı konum) ya da null; sürüm 2 dosyası betik bileşenlerini kendisi tanımlar (aynı ad aynı düzenle yeniden tanım no-op, farklı düzen ya da statik ad 1016, 64 bileşen sınırı ya da bileşen arenası 1015); hatalar: -32602 (biçim, tip aralığı, varlık sırası aralık dışı; bildirilen min/max yüklemede uygulanmaz, betiğin yazdığı değer olduğu gibi yüklenir; varlık ve alan hatalarında data: entity_index, component, field), -32603 (bellek), 1002 bilinmeyen bileşen, 1003 bilinmeyen alan, 1006 kapasite, 1007 kuyruk dolu, 1008 kayıt aktif, 1009 readonly alan, 1010 io_error, 1014 path_outside_root; yol kuralı: ${root_rule}; kök verilmişken 1024 bayt sınırı mutlak yola uygulanır; doğrulama hataları dünyayı değiştirmez; Editör karşılığı: Araç çubuğu → Aç'
	},
		CommandDoc{
			method: 'script.load'
			params: '{"name": string, "source": string | "path": string}'
			result: '{"ok": bool, "script_id": n | null, "errors": [{"file", "line", "col", "len", "code", "message", "hint"}], "migrated": ["<Comp>", ...]}; aynı ad yüklüyse script.reload ile aynı atomik yoldan yerinde değişir ve script_id korunur (yükleme sırası indeksi); derleme hatasında ok false, hiçbir şey değişmez ve önceki sürüm (varsa) yüklü kalır; path, scene.load ile aynı yol kuralını izler (en çok 1024 bayt, kök verilmişken mutlak yola uygulanır; okunamazsa io_error 1010); yol kuralı: ${root_rule}; yükleme tick dışında olur; betikteki yeni @component tanımları handler\'lardan önce tanımlanır, aynı düzenli blok no-op\'tur; aynı adla yüklü betiğin yeniden yüklenmesinde betik bileşeninin düzenini değiştiren blok göçtür (migrated: düzeni değişen bileşen adları; yeni ad ya da başka betik farklı düzen bildirirse E_COMPONENT_CONFLICT): önce kuyruk uygulanır, alanlar ad+tip eşleşmesiyle korunur, yeni alanlar varsayılanını (sıfır / null) alır, yeni bileşenler aynı bölgede kurulur ve sığmazsa 1015 ile hiçbir şey değişmez, geçmiş temizlenir, varlık kimlikleri ve tick korunur; diğer yüklü betikler kayıtlı kaynaklarından yeniden derlenir ve biri derlenemezse ok false ve hata, o betiğin file değeriyle döner (hiçbir şey değişmez); çekirdek bileşen adı ve aynı dosyada çelişen bildirim E_COMPONENT_CONFLICT, bir bileşenin alanı aynı dosyada bildirimden önce kullanılıyorsa E_REDEFINE_AFTER_USE; component.define ve sürüm 2 scene.load farklı düzeni yine 1016 ile reddeder; bileşenler asla silinmez; RPC hataları: 1008 (kayıt aktif ve betik bileşen tanımlıyor ya da düzenini değiştiriyor; yalnız kod değişen yükleme kayıtta serbesttir), 1017 busy (düzen göçü gerekiyor ve editör düzenlemesi sürüyor: editör düzenlemesi sürüyor), 1015 (bileşen bütçesi; göçte eski dünya korunur). Editör karşılığı: Betikler paneli → yükle'
		},
		CommandDoc{
			method: 'script.reload'
			params: '{"name": string}'
			result: 'script.load ile aynı sonuç ({"ok", "script_id", "errors", "migrated"}); betiğin yüklendiği yolu yeniden okur ve script.load {path} ile aynı atomik yoldan geçirir (kod değişikliği hash\'i değiştirmez; düzen değişikliği göçtür ve sim.state_hash değişebilir); source ile yüklenen betikte -32602 ("kaynakla yüklendi; script.load ile yeniden gönder"), yüklü olmayan ad -32602, okunamayan yol io_error 1010; kayıt aktifken düzen değişikliği ya da yeni bileşen tanımı 1008 (yalnız kod değişikliği serbest); düzen göçü sürerken açık editör düzenlemesi varsa 1017; ok false iken hiçbir şey değişmez. Editör karşılığı: Betikler paneli → yeniden yükle (ve dosya izleyicisi)'
		},
		CommandDoc{
			method: 'script.unload'
			params: '{"name": string}'
			result: '{}; yüklü olmayan ad -32602; Editör karşılığı: Betikler paneli → kaldır'
		},
		CommandDoc{
			method: 'script.list'
			params: 'none'
			result: '{"scripts": [{"script_id": n, "name", "handlers": ["on_tick", ...], "source_hash": "0x<16 hex>", "path": string | null, "compile_errors": [{"file", "line", "col", "len", "code", "message", "hint"}], "missing": bool}]}; yükleme sırasıyla; source_hash kaynağın 64 bit FNV-1a değeridir; path yalnız dosyadan yüklenen betikte vardır (source ile yüklenende null, script.reload yapılamaz); compile_errors son başarısız yeniden yüklemenin derleme hatalarıdır, başarılı yüklemeden sonra []; missing (bool): izlenen dosya yok; yüklü sürüm çalışmaya devam eder; Editör karşılığı: Betikler paneli → liste'
		},
		CommandDoc{
			method: 'script.errors'
			params: '{"since_tick"?: n}'
			result: '{"errors": [{"tick", "script", "kind": "error"|"info", "line", "col", "entity", "code"?, "message", "value"?}], "dropped": n}; kind error kayıtlarında code (E_FUEL gibi), log kayıtlarında (info) value (sayı, bool, null ya da varlık id) bulunur; sonlu olmayan f64 değerler "inf", "-inf" ve "nan" metni olarak döner (null yalnız nil değeridir); eskiden yeniye; Editör karşılığı: Betikler paneli → çalışma hataları'
		},
		CommandDoc{
			method: 'schema.script'
			params: 'none'
			result: '{"events", "statements", "expressions", "types", "builtins": [{"id", "name", "arity", "args", "ret", "desc"}], "error_codes": [{"code", "template", "desc"}], "opcodes": [{"name", "value", "format", "meaning"}]}; docs/vscript.md ile aynı tablolardan (vscript/reference.v); Editör karşılığı: Betikler paneli → hata açıklamaları'
		},
]

// Protokolün metot adları (command_docs sırasıyla); editör eşlik tablosu ve testler bunu kullanır.
pub fn command_names() []string {
	mut out := []string{cap: command_docs.len}
	for d in command_docs {
		out << d.method
	}
	return out
}

fn (mut s Server) entity_spawn(p Val) !Val {
	comps := object_param(p, 'components')!
	plans := s.component_plans(s.reg(), comps, false)!
	defer {
		free_plans(plans)
	}
	e := s.spawn_planned(plans)!
	return kv('entity', num(f64(u64(e))))
}

// entity.clone: şablonun bütün bileşen ve alan değerleri Plan olur, spawn_planned undo/redo'yu entity.spawn ile paylaşır.
fn (mut s Server) entity_clone(p Val) !Val {
	e := entity_param(p)!
	if !s.engine.world.is_alive(e) {
		return invalid_params('entity ${u64(e)} is not alive')
	}
	mut plans := []Plan{cap: int(s.reg().count())}
	defer {
		free_plans(plans)
	}
	for id in u16(0) .. s.reg().count() {
		if !s.engine.world.has(e, id) {
			continue
		}
		schema := s.reg().component(id) or { continue }
		mut writes := []FieldWrite{cap: schema.fields.len}
		for fi in 0 .. schema.fields.len {
			bits := s.engine.world.get_field(e, id, u16(fi)) or { continue }
			writes << FieldWrite{
				field: u16(fi)
				bits:  bits
			}
		}
		plans << Plan{
			comp:   id
			writes: writes
		}
	}
	s.check_queue_slots(plans)!
	n := s.spawn_planned(plans)!
	return kv('entity', num(f64(u64(n))))
}

// Bir varlığın bileşen nesnesinden planları üretir (entity.spawn ve scene.load ortak yolu); dünyaya dokunmaz.
// Yinelenen anahtarda yalnız son değer geçerlidir. scene: .vscene değerleri kabul edilir.
fn (s &Server) component_plans(reg &ecs.Registry, comps Val, scene bool) ![]Plan {
	mut plans := []Plan{cap: comps.child_count()}
	mut ok := false
	defer {
		if !ok {
			free_plans(plans)
		}
	}
	mut c := comps.first()
	for !c.is_nil() {
		name := c.key()
		if comps.is_last(c) {
			if !c.is_object() {
				d := hint_data('components.${name} must be an object of field values')
				d.set('component', str_val(name))
				return rpc_error(code_invalid_params, 'invalid params', d)
			}
			mut pl := s.plan_component(reg, name, c, scene)!
			seed_transform_prev(reg, mut pl)
			plans << pl
		}
		c = c.next()
	}
	s.check_queue_slots(plans)!
	ok = true
	return plans
}

// Spawn bir komut, her bileşen bir add, her alan bir set: hepsi kuyrukta sığmalı.
fn (s &Server) check_queue_slots(plans []Plan) ! {
	mut need := u64(1)
	for pl in plans {
		need += u64(1 + pl.writes.len)
	}
	if need > u64(s.cfg.queue_capacity) {
		return rpc_error(code_queue_full, 'command queue is full', hint_data('spawn needs ${need} queue slots but queue_capacity is ${s.cfg.queue_capacity}; spawn fewer components or start the server with a larger queue_capacity'))
	}
}

// Planları bir varlığa dönüştürür: önce spawn (id'yi alır), sonra her bileşen bir add, her alan bir set.
// Çağıran kuyruk sığmasını check_queue_slots ile önceden denetler.
fn (mut s Server) spawn_planned(plans []Plan) !ecs.EntityID {
	// Spawn ve bileşen yazımları tek geçmiş bloğu: tersi yalnız despawn olur, geri alma bloğu tek parça kalır.
	s.engine.history.begin_block()
	defer {
		s.engine.history.end_block()
	}
	// Tek komut: dizi literali (heap) ayrılmadan commit_one.
	e := s.commit_one(cmd.Command{
		kind:   .spawn
		source: s.source
	})!.entity
	// Kapasite önceden: büyüyen dizi yeniden ayırır (tahsis sayacı bunu sızıntı sayar).
	mut slots := 0
	for pl in plans {
		slots += 1 + pl.writes.len
	}
	mut cmds := []cmd.Command{cap: slots}
	defer {
		unsafe { cmds.free() }
	}
	for pl in plans {
		cmds << cmd.Command{
			kind:   .add_component
			source: s.source
			entity: e
			comp:   pl.comp
		}
		for w in pl.writes {
			cmds << cmd.Command{
				kind:   .set_field
				source: s.source
				entity: e
				comp:   pl.comp
				field:  w.field
				value:  w.bits
			}
		}
	}
	if cmds.len > 0 {
		s.commit(cmds)!
	}
	return e
}

fn (mut s Server) entity_despawn(p Val) !Val {
	e := entity_param(p)!
	s.commit_one(cmd.Command{
		kind:   .despawn
		source: s.source
		entity: e
	})!
	return empty_object()
}

fn (mut s Server) component_add(p Val) !Val {
	e := entity_param(p)!
	name := string_param(p, 'component')!
	values := object_param(p, 'values')!
	plan := s.plan_component(s.reg(), name, values, false)!
	defer {
		unsafe { plan.writes.free() }
	}
	// Mevcut bileşeni ya da olmayan varlığı, sets'in yanlis satıra dokunmasını olmadan reddet.
	if !s.engine.world.is_alive(e) {
		return s.cmd_error(.dead_entity, cmd.Command{
			kind:   .add_component
			entity: e
			comp:   plan.comp
		})
	}
	if s.engine.world.has(e, plan.comp) {
		return s.cmd_error(.already_has, cmd.Command{
			kind:   .add_component
			entity: e
			comp:   plan.comp
		})
	}
	// Ekleme ve değer yazımları tek geçmiş bloğu: tersi yalnız remove_component olur.
	s.engine.history.begin_block()
	defer {
		s.engine.history.end_block()
	}
	mut cmds := [
		cmd.Command{
			kind:   .add_component
			source: s.source
			entity: e
			comp:   plan.comp
		},
	]
	defer {
		unsafe { cmds.free() }
	}
	for w in plan.writes {
		cmds << cmd.Command{
			kind:   .set_field
			source: s.source
			entity: e
			comp:   plan.comp
			field:  w.field
			value:  w.bits
		}
	}
	s.commit(cmds)!
	return empty_object()
}

fn (mut s Server) component_remove(p Val) !Val {
	e := entity_param(p)!
	name := string_param(p, 'component')!
	comp := s.component_id(name)!
	s.commit_one(cmd.Command{
		kind:   .remove_component
		source: s.source
		entity: e
		comp:   comp
	})!
	return empty_object()
}

fn (mut s Server) component_set(p Val) !Val {
	e := entity_param(p)!
	name := string_param(p, 'component')!
	fname := string_param(p, 'field')!
	v := p.get('value') or { return invalid_params('value is required: a value of the field\'s type') }
	comp := s.component_id(name)!
	schema := s.reg().component(comp) or {
		return status_error(.unknown_component, kv('component', str_val(name)))
	}
	w := s.field_write(name, schema, fname, v, false)!
	s.commit_one(cmd.Command{
		kind:   .set_field
		source: s.source
		entity: e
		comp:   comp
		field:  w.field
		value:  w.bits
	})!
	return empty_object()
}

fn (s &Server) entity_get(p Val) !Val {
	e := entity_param(p)!
	w := &s.engine.world
	if !w.is_alive(e) {
		return status_error(.dead_entity, kv('entity', num(f64(u64(e)))))
	}
	comps := obj()
	for id in u16(0) .. s.reg().count() {
		if !w.has(e, id) {
			continue
		}
		schema := s.reg().component(id) or { continue }
		fields := obj()
		for fi, f in schema.fields {
			bits := w.get_field(e, id, u16(fi)) or { continue }
			fields.set(f.name, field_json(f, bits))
		}
		comps.set(schema.name, fields)
	}
	out := obj()
	out.set('entity', num(f64(u64(e))))
	out.set('index', num(f64(e.index())))
	out.set('generation', num(f64(e.generation())))
	out.set('components', comps)
	return out
}

fn (s &Server) query_entities(p Val) !Val {
	wv := p.get('with') or { return invalid_params('with is required: an array of component names') }
	if !wv.is_array() {
		return invalid_params('with must be an array of component names')
	}
	mut ids := []u16{}
	defer {
		unsafe { ids.free() }
	}
	mut nc := wv.first()
	for !nc.is_nil() {
		if !nc.is_string() {
			return invalid_params('with must be an array of component names')
		}
		ids << s.component_id(nc.str())!
		nc = nc.next()
	}
	mut limit := max_int
	if _ := p.get('limit') {
		limit = int_param(p, 'limit', 0, max_int)!
	}
	w := &s.engine.world
	alloc := w.entities()
	out := arr()
	mut out_n := 0
	mut total := 0
	for i in 0 .. alloc.high_water() {
		e := alloc.handle_at(i) or { continue }
		mut all := true
		for cid in ids {
			if !w.has(e, cid) {
				all = false
				break
			}
		}
		if !all {
			continue
		}
		total++
		if out_n < limit {
			out.push(num(f64(u64(e))))
			out_n++
		}
	}
	res := obj()
	res.set('entities', out)
	res.set('count', num(f64(total)))
	return res
}

fn (s &Server) schema_components() !Val {
	list := arr()
	for id in u16(0) .. s.reg().count() {
		c := s.reg().component(id) or { continue }
		fields := arr()
		for f in c.fields {
			fo := obj()
			fo.set('name', str_val(f.name))
			fo.set('type', str_val(f.typ.name()))
			fo.set('unit', str_val(f.unit))
			// bool, entity ve symbol alanlarının aralığı yoktur.
			numeric := f.typ == .f32_ || f.typ == .i32_
			fo.set('min', if numeric { num(f.min) } else { null_val() })
			fo.set('max', if numeric { num(f.max) } else { null_val() })
			fo.set('desc', str_val(f.desc))
			fo.set('readonly', bool_val(f.readonly))
			fields.push(fo)
		}
		co := obj()
		co.set('id', num(f64(int(c.id))))
		co.set('name', str_val(c.name))
		co.set('script', bool_val(c.script))
		co.set('fields', fields)
		list.push(co)
	}
	res := obj()
	res.set('components', list)
	return res
}

fn schema_commands() Val {
	list := arr()
	for d in command_docs {
		o := obj()
		o.set('method', str_val(d.method))
		o.set('params', str_val(d.params))
		o.set('result', str_val(d.result))
		list.push(o)
	}
	res := obj()
	res.set('commands', list)
	return res
}

fn (mut s Server) sim_step(p Val) !Val {
	n := int_param(p, 'n', 1, 1_000_000)!
	for _ in 0 .. n {
		s.engine.step()
	}
	// R6: simülasyon adımı dünyayı değiştirir (kaydedilmiş dosyadan ayrılır).
	s.changes += u64(n)
	return kv('tick', num(f64(u64(s.engine.tick()))))
}

// Yeni motoru eskisi bırakılmadan kurar; hata olursa eski motor yerinde kalır. Tepe bellek kısa süre iki Sim bölgesi (+betik bölgeleri).
fn (mut s Server) sim_reset() !Val {
	s.sim_reset_with(s.reg())!
	return empty_object()
}

// Ortak sıfırlama: yeni motor verilen kayıttan kurulur (Sim.new kaydı klonlar). reg eski motorun kaydı olabilir;
// eski motor yeni kurulduktan sonra bırakıldığı için işaretçi o ana dek geçerlidir.
fn (mut s Server) sim_reset_with(reg &ecs.Registry) ! {
	// Kayıt, dünya görüntüsüyle başladığı için ortasında dünya değişemez.
	if s.engine.recorder.is_active() {
		return record_error('a recording is active; call record.stop before sim.reset')
	}
	// Yüklü betikler yeni motorda korunur (aynı yükleme sırası); chunk'lar V heap'tedir. Ad ve chunk dizileri
	// birlikte kurulur (hizalı kalır). Yeni motor eskisi bırakılmadan kurulur: hata olursa eski motor yerinde kalır.
	// Sim.free chunk bırakmaz, bu yüzden iki Sim kısa süre aynı chunk dizilerine bakabilir.
	mut names := []string{}
	mut chunks := []vscript.Chunk{}
	for n in s.engine.scripts() {
		ch := s.engine.script_chunk(n) or { continue }
		names << n
		chunks << ch
	}
	need := s.cfg.bytes_needed(reg)
	region := memory.reserve(need) or {
		return internal_error('sim.reset could not reserve ${need} bytes; the previous world is kept')
	}
	mut a := memory.LinearArena.new(region, need)
	mut engine := sim.Sim.new(mut a, reg, s.cfg) or {
		_ = memory.release(region)
		// Betik bileşeni varken tek makul neden: depoları script_component_bytes'a sığmadı.
		if reg.static_count() < reg.count() {
			return rpc_error(code_component_budget, 'component budget', hint_data('script components do not fit script_component_bytes (${s.cfg.script_component_bytes}); the previous world is kept'))
		}
		return internal_error('sim.reset could not build the simulation; the previous world is kept')
	}
	for i, n in names {
		engine.load_script(n, chunks[i]) or {
			engine.free()
			_ = memory.release(region)
			return internal_error('sim.reset could not reload script ${n}: ${err.msg()}; the previous world is kept')
		}
	}
	s.engine.free()
	_ = memory.release(s.region)
	s.region = region
	s.engine = engine
	// Yeni motorun geçmişi boş ve derinliği 0: açık editör grubu da artık yok.
	s.editor_depth = 0
	s.changes++
	s.world_gen++
}

// component.define: {"name", "fields": [{"name", "type", "min"?, "max"?, "unit"?, "desc"?, "readonly"?}]}.
fn (mut s Server) component_define(p Val) !Val {
	only_keys(p, ['name', 'fields'], 'params')!
	name := string_param(p, 'name')!
	fv := p.get('fields') or { return invalid_params('fields is required: an array of field objects') }
	if !fv.is_array() {
		return invalid_params('fields must be an array of field objects')
	}
	mut fields := []ecs.FieldSchema{cap: fv.child_count()}
	defer {
		unsafe { fields.free() }
	}
	mut c := fv.first()
	for !c.is_nil() {
		fields << field_schema_param(c)!
		c = c.next()
	}
	id := s.define_component(name, fields)!
	return kv('id', num(f64(id)))
}

// Bilinmeyen anahtar -32602 (yazım hatası sessizce yutulmaz).
fn only_keys(v Val, allowed []string, what string) ! {
	mut c := v.first()
	for !c.is_nil() {
		if c.key() !in allowed {
			return invalid_params('unknown key "${c.key()}" in ${what}; allowed: ${allowed.join(', ')}')
		}
		c = c.next()
	}
}

// Sabit dizi: her çağrıda yığın dizisi ayrılmaz (yükleme döngüsü sızıntı testi).
const field_schema_keys = ['name', 'type', 'min', 'max', 'unit', 'desc', 'readonly']
const component_schema_keys = ['name', 'fields']

fn field_schema_param(v Val) !ecs.FieldSchema {
	if !v.is_object() {
		return invalid_params('each field must be an object')
	}
	only_keys(v, field_schema_keys, 'field')!
	fname := string_param(v, 'name')!
	tname := string_param(v, 'type')!
	typ := match tname {
		'f32' { ecs.FieldType.f32_ }
		'i32' { ecs.FieldType.i32_ }
		'bool' { ecs.FieldType.bool_ }
		'entity' { ecs.FieldType.entity }
		'symbol' { ecs.FieldType.symbol }
		else { return invalid_params('field type must be one of f32, i32, bool, entity, symbol; got "${tname}"') }
	}
	mut f := ecs.default_field(fname, typ)
	if mv := v.get('min') {
		if !mv.is_number() {
			return invalid_params('field ${fname}: min must be a number')
		}
		f.min = mv.f64()
		f.ranged = true
	}
	if mv := v.get('max') {
		if !mv.is_number() {
			return invalid_params('field ${fname}: max must be a number')
		}
		f.max = mv.f64()
		f.ranged = true
	}
	if uv := v.get('unit') {
		if !uv.is_string() {
			return invalid_params('field ${fname}: unit must be a string')
		}
		f.unit = uv.str()
	}
	if dv := v.get('desc') {
		if !dv.is_string() {
			return invalid_params('field ${fname}: desc must be a string')
		}
		f.desc = dv.str()
	}
	if rv := v.get('readonly') {
		if !rv.is_bool() {
			return invalid_params('field ${fname}: readonly must be true or false')
		}
		f.readonly = rv.as_bool()
	}
	return f
}

// Sim tanım hatasını RPC hatasına çevirir: kod 2 -> 1015, 3 -> 1016, diğerleri -32602.
fn define_error(err IError) RpcError {
	return match err.code() {
		sim.err_component_budget {
			rpc_error(code_component_budget, 'component budget', hint_data('${err.msg()}; script components are limited by the component arena and the 64-component cap'))
		}
		sim.err_component_conflict {
			rpc_error(code_component_conflict, 'component conflict', hint_data('${err.msg()}; components are never undefined: use a new name'))
		}
		else {
			invalid_params(err.msg())
		}
	}
}

// Bileşen tanımının tek yolu (component.define, betik kayıtları): sim hata kodlarını 1015/1016'ya eşler.
// Sim ve kayıt dizeleri saklar ama çağıranın dizeleri istek arenasındadır: tanım için V heap kopyaları verilir;
// yeni bileşen eklenmediyse (aynı tanım ya da hata) kopyalar bırakılır.
fn (mut s Server) define_component(name string, fields []ecs.FieldSchema) !u16 {
	if s.engine.recorder.is_active() {
		return record_error('a recording is active; call record.stop before defining components')
	}
	existed := s.reg().find(name) != none
	cname := name.clone()
	mut cf := fields.clone()
	for i in 0 .. cf.len {
		cf[i].name = cf[i].name.clone()
		cf[i].unit = cf[i].unit.clone()
		cf[i].desc = cf[i].desc.clone()
	}
	mut keep := false
	defer {
		if !keep {
			unsafe { cname.free() }
			for f in cf {
				unsafe {
					f.name.free()
					f.unit.free()
					f.desc.free()
				}
			}
		}
		unsafe { cf.free() }
	}
	id := s.engine.define_component(cname, cf) or { return define_error(err) }
	keep = !existed
	if keep {
		s.changes++
	}
	return id
}

// Kayıtlı Input bileşeni ecs.input_fields() düzeniyle birebir aynı mı (key() alan sırasına dayanır).
fn (s &Server) input_layout_ok(id u16) bool {
	old := s.reg().component(id) or { return false }
	return old.script && ecs.same_layout(old, ecs.ComponentSchema{
		name:   ecs.input_name
		fields: ecs.input_fields()
	})
}

// Sim.ensure_input'u sarar: kayıt açıkken tanımsız Input eklenemez (define_component'in kuralı).
pub fn (mut s Server) ensure_input() !u16 {
	// Zaten aynı düzenle tanımlıysa kayıt açıkken de no-op (idempotent).
	if id := s.reg().find(ecs.input_name) {
		if s.input_layout_ok(id) {
			return id
		}
	}
	return s.define_component(ecs.input_name, ecs.input_fields())
}

fn (mut s Server) sim_pause() Val {
	s.is_paused = true
	return kv('paused', bool_val(true))
}

fn (mut s Server) sim_resume() Val {
	s.is_paused = false
	return kv('paused', bool_val(false))
}

// Kanca pencereden gelir; headless modda yoktur ve 1013 döner.
fn (s &Server) capture_screenshot(p Val) !Val {
	path := s.path_param(p)!
	hook := s.capture or {
		return rpc_error(code_no_renderer, 'no renderer', hint_data('screenshots need a window: start vcore run'))
	}
	w, h := hook(path) or { return io_error(path, err.msg()) }
	res := obj()
	res.set('path', str_val(path))
	res.set('width', num(f64(w)))
	res.set('height', num(f64(h)))
	return res
}

fn (s &Server) sim_state_hash() Val {
	res := obj()
	res.set('tick', num(f64(u64(s.engine.tick()))))
	res.set('hash', hash_val(s.engine.state_hash()))
	return res
}

fn (s &Server) sim_physics_stats() Val {
	st := s.engine.physics_stats()
	res := obj()
	res.set('contacts', num(f64(st.contacts)))
	res.set('dropped_contacts', num(f64(st.dropped_contacts)))
	res.set('dynamic', num(f64(st.dynamic)))
	res.set('static_circles', num(f64(st.static_circles)))
	res.set('walls', num(f64(st.walls)))
	res.set('dropped_statics', num(f64(st.dropped_statics)))
	res.set('dropped_events', num(f64(st.dropped_events)))
	res.set('dropped_spawn_events', num(f64(s.engine.spawn_events_dropped())))
	res.set('dropped_runtime_errors', num(f64(s.engine.runtime_errors_dropped())))
	res.set('cell_size', num(f64(st.cell_size)))
	return res
}

fn (mut s Server) record_start() !Val {
	if s.engine.recorder.is_active() {
		return record_error('a recording is already active; call record.stop first')
	}
	s.engine.start_recording()
	return empty_object()
}

fn (mut s Server) record_stop(p Val) !Val {
	path := s.path_param(p)!
	if !s.engine.recorder.is_active() {
		return record_error('no recording is active; call record.start first')
	}
	tick := s.engine.tick()
	// Taşmış kayıt yazılmaz; kayıt yine de durdurulur ki bir sonraki record.start çalışabilsin.
	if s.engine.recorder.overflowed() {
		s.engine.recorder.stop()
		return io_error(path, 'recording buffer overflowed; restart with a larger record capacity')
	}
	// Kayıt, yazma başarılı olmadan durdurulmaz: I/O hatasında kayıt aktif kalır ve tekrar denenebilir.
	s.engine.recorder.save(path, s.cfg.capacity, tick) or {
		return io_error(path, 'could not write file; retry record.stop with another path')
	}
	s.engine.recorder.stop()
	res := obj()
	res.set('path', str_val(path))
	res.set('commands', num(f64(s.engine.recorder.len())))
	res.set('end_tick', num(f64(u64(tick))))
	res.set('hash', hash_val(s.engine.state_hash()))
	return res
}

fn (s &Server) replay_run(p Val) !Val {
	path := s.path_param(p)!
	rec := cmd.load_recording(path) or {
		return io_error(path, 'recording could not be read or is malformed; record it again with record.start and record.stop')
	}
	if rec.capacity > s.cfg.capacity {
		return io_error(path, 'recording needs capacity ${rec.capacity}; start vcore with --capacity >= ${rec.capacity}')
	}
	// Görüntünün store sayısı (başlık, ofset 12) bu sunucununkiyle aynı olmalı: bileşenler silinmez, yalnız eklenir.
	if rec.snapshot.len >= 16 {
		have := u32(rec.snapshot[12]) | u32(rec.snapshot[13]) << 8 | u32(rec.snapshot[14]) << 16 | u32(rec.snapshot[15]) << 24
		if have != u32(s.reg().count()) {
			return io_error(path, 'recording has ${have} components, this server has ${s.reg().count()}; replay needs the same component definitions in the same order (define them or load the script/scene first, or use a fresh server)')
		}
	}
	res := sim.replay(rec, s.reg()) or {
		msg := err.msg()
		// Yalnızca "replay diverged: " önekli hatalar kaydın ayrıştığını gösterir; diğerleri sunucu içi hatadır.
		// Görüntü geri yüklenemedi: başka derlemeden ya da bozuk kayıt; yeniden kaydedilmeli (1010).
		if msg.starts_with('replay snapshot rejected: ') {
			return io_error(path, 'recording from an incompatible build or corrupted; record it again with record.start and record.stop')
		}
		if msg.starts_with('replay diverged: ') {
			d := obj()
			d.set('path', str_val(path))
			d.set('hint', str_val(msg))
			return rpc_error(code_replay_diverged, 'replay diverged', d)
		}
		return internal_error(msg)
	}
	out := obj()
	out.set('end_tick', num(f64(u64(res.end_tick))))
	out.set('hash', hash_val(res.hash))
	return out
}

// Dünyayı .vscene metni olarak yazar; yazım atomiktir (scene.v). Sim durumuna dokunmaz, tick dışındadır.
fn (s &Server) scene_save(p Val) !Val {
	path := s.path_param(p)!
	text := scene_text(s.world(), s.registry())
	defer {
		unsafe { text.free() }
	}
	save_scene_atomic(path, text) or {
		return io_error(path, 'could not write file; check that the folder exists and is writable, then retry scene.save')
	}
	res := obj()
	res.set('path', str_val(path))
	res.set('entities', num(f64(s.world().alive_count())))
	res.set('bytes', num(f64(text.len)))
	return res
}

// .vscene dosyasını yükler: önce tamamen doğrular, sonra dünyayı sıfırlayıp komutlarla kurar.
// Ayrıştırma ve doğrulama dosya boyutuna göre ayrılan kendi arenasında yapılır; istek arenası sonuç dizisini tutar.
// Sonuç dizisi dünya sıfırlanmadan önce kurulur: sıfırlamadan sonra yetmezlik olmaz.
fn (mut s Server) scene_load(p Val) !Val {
	path := s.path_param(p)!
	if path.len > last_path_cap {
		return invalid_params('scene path is longer than ${last_path_cap} bytes')
	}
	text := load_scene_text(path) or {
		return io_error(path, 'could not read file; check that the path exists and is readable, then retry scene.load')
	}
	defer {
		unsafe { text.free() }
	}
	req_off := arena_used()
	need := scene_arena_bytes(text.len)
	region := memory.reserve(need) or {
		return internal_error('scene.load could not reserve ${need} bytes for parsing; free memory and retry')
	}
	defer {
		_ = memory.release(region)
	}
	_ = arena_switch(region, need, 0)
	ents, mut sr := s.scene_parse(text) or {
		_ = arena_switch(s.req_region, request_arena_bytes(s.cfg), req_off)
		return rehome(err)
	}
	// Sıfırlama başarılı olana dek şema dizeleri ve geçici kayıt bu işleve aittir.
	mut reset_done := false
	defer {
		sr.release(reset_done)
	}
	// Bundan sonra istek arenası etkin; ayrıştırma bölgesi yalnız okunur (release'e kadar yaşar).
	_ = arena_switch(s.req_region, request_arena_bytes(s.cfg), req_off)
	n := ents.len()
	out := arr()
	for _ in 0 .. n {
		out.push(num(0))
	}
	if exhausted() {
		return invalid_params('scene has ${n} entities and the response does not fit the request arena; start the server with a larger capacity')
	}
	if s.engine.recorder.is_active() {
		return record_error('a recording is active; call record.stop before scene.load')
	}
	// Dünya sıfırlanır: tick 0, boş geçmiş ve editor_depth 0 (sim.reset ile aynı iç yol); yeni motor geçici kayıttan kurulur.
	s.sim_reset_with(&sr.reg)!
	reset_done = true
	// Sıfırlama yeni motor (derinlik 0) kurar: kurulum bir grup içinde yazılır, geçmişi sonunda temizlenir.
	s.engine.history.begin_group()
	defer {
		s.engine.history.end_group()
	}
	mut node := out.first()
	for i in 0 .. n {
		ent := ents.at(i) or { break }
		plans := s.scene_entity_plans(s.reg(), ent, i)!
		resolve_entity_refs(s.reg(), plans, n) or {
			free_plans(plans)
			return err
		}
		e := s.spawn_planned(plans) or {
			free_plans(plans)
			return err
		}
		free_plans(plans)
		// Yer tutucu düğüm değerini yerinde değiştirir: bellek ayırmaz, yani yanıt arenası yetmezliği olmaz.
		node.set_num(f64(u64(e)))
		node = node.next()
	}
	// Kurulum komutları geçmişe yazılmış olabilir: yüklenen sahne tek geri alma adımı değildir.
	s.engine.history.clear()
	s.loads++
	// Ajan yüklemesi de editörde yol olarak benimsenir (last_load_path).
	s.last_path_len = path.len
	for i in 0 .. path.len {
		s.last_path[i] = path[i]
	}
	res := obj()
	res.set('entities', out)
	return res
}

// Ayrıştırma bölgesi boyutu: cJSON düğümleri ve anahtarları metinden birkaç kat büyüktür; 32 kat ve 1 MiB taban yeter.
fn scene_arena_bytes(text_len int) u64 {
	return u64(text_len) * 32 + u64(1) << 20
}

// Yükleme sırasında kurulan geçici kayıt: motorun kaydının kopyası + dosyanın şemasından gelen yeni bileşenler.
// Yeni bileşenlerin dizeleri V heap kopyalarıdır (Registry.define dizeleri saklar); owned bunların işaretçileridir.
// Sıfırlama başarılıysa yeni motor onlara bakar ve kalıcıdır; aksi halde release(false) bırakır.
struct SceneRegistry {
mut:
	reg   ecs.Registry
	owned []voidptr
}

fn (mut sr SceneRegistry) release(kept bool) {
	if !kept {
		for p in sr.owned {
			unsafe { free(p) }
		}
	}
	unsafe { sr.owned.free() }
	sr.reg.free()
}

// Dizenin V heap kopyası; boş dize sabit kalır (bırakılamaz).
fn (mut sr SceneRegistry) own(s string) string {
	c := s.clone()
	if c.len > 0 {
		// Büyüme eski tamponu bırakmaz (V, GC'siz sızdırır): elle büyütülür.
		if sr.owned.len == sr.owned.cap {
			mut bigger := []voidptr{cap: sr.owned.cap * 2 + 16}
			bigger << sr.owned
			unsafe { sr.owned.free() }
			sr.owned = bigger
		}
		sr.owned << voidptr(c.str)
	}
	return c
}

// Metni ayrıştırır ve tamamen doğrular; dünyaya dokunmaz. Döner: varlık dizisi (ayrıştırma bölgesinde) ve
// varlıkların planlandığı geçici kayıt (çağıran sahiplenir).
fn (s &Server) scene_parse(text string) !(Val, SceneRegistry) {
	doc := parse(text) or {
		if exhausted() {
			return invalid_params('scene file is too large to parse; split it or start the server with a larger capacity')
		}
		return invalid_params('file is not valid JSON; check the file or save it again with scene.save')
	}
	return s.scene_validate(doc)
}

// Hatayı istek arenasına taşır: ayrıştırma bölgesi serbest bırakılınca eski düğümler geçersiz olur.
// Çağıran istek arenasını etkinleştirmiş olmalıdır.
fn rehome(err IError) IError {
	if err is RpcError {
		return rpc_error(err.err_code, err.message, dup(err.data))
	}
	return err
}

// Belgeyi doğrular; dünyaya dokunmaz. Sürüm 2'de "components" şeması geçici kayda tanımlanır ve varlıklar o kayda
// göre planlanır (dosya, henüz tanımlı olmayan bileşenlerle de açılır). Hata durumunda geçici kayıt bırakılır.
fn (s &Server) scene_validate(doc Val) !(Val, SceneRegistry) {
	if !doc.is_object() {
		return invalid_params('scene must be a JSON object')
	}
	format := doc.get('format') or { null_val() }
	if !format.is_string() || format.str() != 'vscene' {
		return invalid_params('format must be "vscene"')
	}
	version := doc.get('version') or { null_val() }
	if !version.is_number() || (version.f64() != 1 && version.f64() != 2) {
		return invalid_params('version must be 1 or 2')
	}
	ents := doc.get('entities') or { null_val() }
	if !ents.is_array() {
		return invalid_params('entities must be an array of entity objects')
	}
	if u64(ents.len()) > u64(s.cfg.capacity) {
		return rpc_error(code_capacity_full, 'world capacity is full', hint_data('scene has ${ents.len()} entities but world capacity is ${s.cfg.capacity}; start the server with a larger capacity'))
	}
	mut sr := SceneRegistry{
		reg: s.reg().clone()
	}
	mut ok := false
	defer {
		if !ok {
			sr.release(false)
		}
	}
	if version.f64() == 2 {
		if cv := doc.get('components') {
			sr.define_schema(cv)!
		}
	}
	for i in 0 .. ents.len() {
		ent := ents.at(i) or { break }
		plans := s.scene_entity_plans(&sr.reg, ent, i)!
		resolve_entity_refs(&sr.reg, plans, ents.len()) or {
			free_plans(plans)
			return scene_error(i, err)
		}
		free_plans(plans)
	}
	ok = true
	return ents, sr
}

// Şema dizisini kayda işler: var olan ad aynı düzende olmalı (1016), yeni ad V heap kopyalarıyla tanımlanır.
fn (mut sr SceneRegistry) define_schema(cv Val) ! {
	if !cv.is_array() {
		return invalid_params('components must be an array of {"name", "fields"} objects')
	}
	mut seen := []string{}
	defer {
		unsafe { seen.free() }
	}
	for ci in 0 .. cv.len() {
		c := cv.at(ci) or { break }
		sr.define_one(c, mut seen)!
	}
}

fn (mut sr SceneRegistry) define_one(c Val, mut seen []string) ! {
	if !c.is_object() {
		return invalid_params('each entry of components must be an object')
	}
	only_keys(c, component_schema_keys, 'component schema')!
	name := string_param(c, 'name')!
	fv := c.get('fields') or { return invalid_params('component ${name}: fields is required') }
	if !fv.is_array() {
		return invalid_params('component ${name}: fields must be an array of field objects')
	}
	if name in seen {
		return invalid_params('component ${name} is defined twice in components')
	}
	seen << name
	mut fields := []ecs.FieldSchema{cap: fv.child_count()}
	defer {
		unsafe { fields.free() }
	}
	mut f := fv.first()
	for !f.is_nil() {
		fields << field_schema_param(f)!
		f = f.next()
	}
	if id := sr.reg.find(name) {
		old := sr.reg.component(id) or { return }
		cand := ecs.ComponentSchema{
			name:   name
			fields: fields
		}
		if !old.script || !ecs.same_layout(old, cand) {
			d := hint_data('scene defines component ${name} with a layout that differs from the registered one (or the name belongs to a built-in component); components are never redefined: load into a fresh server or rename it')
			d.set('component', str_val(name))
			return rpc_error(code_component_conflict, 'component conflict', d)
		}
		return
	}
	if sr.reg.count() >= ecs.max_components {
		return rpc_error(code_component_budget, 'component budget', hint_data('scene needs more than ${ecs.max_components} components in total; script components are limited by the 64-component cap'))
	}
	cname := sr.own(name)
	mut cf := fields.clone()
	defer {
		unsafe { cf.free() }
	}
	for i in 0 .. cf.len {
		cf[i].name = sr.own(cf[i].name)
		cf[i].unit = sr.own(cf[i].unit)
		cf[i].desc = sr.own(cf[i].desc)
	}
	sr.reg.define(cname, cf) or { return invalid_params(err.msg()) }
}

// .vscene'de entity alanı dosyadaki varlık sırasıdır (0 <= k < n) ya da null. Yükleme taze dünyada sırayla spawn eder
// (id = indeks, nesil 0): sıra, o varlığın id'sine çevrilir. Aralık dışı sıra -32602.
fn resolve_entity_refs(reg &ecs.Registry, plans []Plan, n int) ! {
	for pl in plans {
		schema := reg.component(pl.comp) or { continue }
		for i in 0 .. pl.writes.len {
			if schema.fields[pl.writes[i].field].typ != .entity || pl.writes[i].bits == u64(ecs.null_entity) {
				continue
			}
			k := pl.writes[i].bits
			if k >= u64(n) {
				d := component_field_ref(schema.name, schema.fields[pl.writes[i].field].name)
				d.set('hint', str_val('entity fields in a .vscene are the 0-based position of an entity in the file (0..${n - 1}) or null'))
				return rpc_error(code_invalid_params, 'invalid params', d)
			}
			unsafe {
				pl.writes[i].bits = u64(ecs.make_entity(u32(k), 0))
			}
		}
	}
}

// Tek varlığın planları; dünyaya dokunmaz. Hata, varlık indeksini taşır.
fn (s &Server) scene_entity_plans(reg &ecs.Registry, ent Val, index int) ![]Plan {
	comps := ent.get('components') or {
		return scene_error(index, invalid_params('components is required: an object of component values'))
	}
	if !comps.is_object() {
		return scene_error(index, invalid_params('components must be an object of component values'))
	}
	return s.component_plans(reg, comps, true) or { return scene_error(index, err) }
}

// Varlık indeksini hata verisine ekler.
fn scene_error(index int, err IError) IError {
	if err is RpcError {
		d := err.data
		d.set('entity_index', num(f64(index)))
		return rpc_error(err.err_code, err.message, d)
	}
	return err
}

// Bileşen adini kayit id'sine çevirir; yoksa 1002.
fn (s &Server) component_id(name string) !u16 {
	return s.reg().find(name) or { return status_error(.unknown_component, kv('component', str_val(name))) }
}

// Değerleri doğrular ve dünyaya dokunmadan bir Plan uretir. Sıra: ad, alan adı, readonly, tip, değer.
// Yinelenen anahtarda yalnız son değer alınır. scene_values: .vscene değerleri ("nan" gibi metinler) kabul edilir.
fn (s &Server) plan_component(reg &ecs.Registry, name string, values Val, scene_values bool) !Plan {
	id := reg.find(name) or { return status_error(.unknown_component, kv('component', str_val(name))) }
	schema := reg.component(id) or {
		return status_error(.unknown_component, kv('component', str_val(name)))
	}
	// +2: Transform'un prev_x/prev_y tohumu (seed_transform_prev) en fazla iki yazım ekler.
	mut writes := []FieldWrite{cap: values.child_count() + 2}
	mut ok := false
	defer {
		if !ok {
			unsafe { writes.free() }
		}
	}
	mut c := values.first()
	for !c.is_nil() {
		if values.is_last(c) {
			writes << s.field_write(name, schema, c.key(), c, scene_values)!
		}
		c = c.next()
	}
	ok = true
	return Plan{
		comp:   id
		writes: writes
	}
}

// Transform verilen spawn'da prev_x/prev_y'yi x/y ile tohumlar: ilk karede interpolasyon sıçramaz.
// İç yazım: prev alanları protokol girişinde readonly, ama bu yol field_write'dan geçmez.
fn seed_transform_prev(reg &ecs.Registry, mut pl Plan) {
	if pl.comp != ecs.transform_id {
		return
	}
	schema := reg.component(pl.comp) or { return }
	xi := schema.field_index('x') or { return }
	yi := schema.field_index('y') or { return }
	pxi := schema.field_index('prev_x') or { return }
	pyi := schema.field_index('prev_y') or { return }
	// Verilmeyen x/y 0 kalır: bileşen varsayılanı da 0 bitidir.
	mut xb := u64(0)
	mut yb := u64(0)
	for w in pl.writes {
		if w.field == xi {
			xb = w.bits
		} else if w.field == yi {
			yb = w.bits
		}
	}
	pl.writes << FieldWrite{ field: pxi, bits: xb }
	pl.writes << FieldWrite{ field: pyi, bits: yb }
}

// Tek bir alan yazımını doğrular: alan adı, readonly, tip, aralık.
// scene: .vscene değerleri. Bildirilen min/max yalnız protokol yazımlarında zorunludur; sahnede tipine uyan her değer
// (aralık dışı i32, sonlu olmayan f32 dahil) kabul edilir, çünkü betik aralık dışı yazabilir ve kayıt yüklenebilmelidir.
fn (s &Server) field_write(name string, schema ecs.ComponentSchema, fname string, v Val, scene bool) !FieldWrite {
	fi := schema.field_index(fname) or {
		return status_error(.unknown_field, component_field_ref(name, fname))
	}
	f := schema.fields[fi]
	if f.readonly {
		d := component_field_ref(name, fname)
		d.set('hint', str_val('${name}.${fname} is maintained by the system and cannot be set'))
		return rpc_error(code_readonly_field, 'readonly field', d)
	}
	match f.typ {
		.f32_ {
			if scene && v.is_string() {
				special := scene_nonfinite(v) or { return finite_error(name, fname) }
				return FieldWrite{
					field: u16(fi)
					bits:  u64(math.f32_bits(f32(special)))
				}
			}
			bits := f32_bits(v) or { return finite_error(name, fname) }
			x := v.f64()
			if !scene && ((f.ranged && x != x) || x < f.min || x > f.max) {
				return range_error(name, fname, f)
			}
			return FieldWrite{
				field: u16(fi)
				bits:  bits
			}
		}
		.i32_ {
			if !v.is_number() {
				return type_error(name, fname, 'an integer')
			}
			x := v.f64()
			// NaN ve sonsuz da burada elenir (x != floor(x) ya da aralık dışı).
			if x != math.floor(x) {
				return type_error(name, fname, 'an integer')
			}
			// Bildirilen sınırdan bağımsız: i32 dışı değer sessizce kesilmez.
			if (!scene && (x < f.min || x > f.max)) || x < -2147483648.0 || x > 2147483647.0 {
				return range_error(name, fname, f)
			}
			return FieldWrite{
				field: u16(fi)
				bits:  u64(u32(i32(x)))
			}
		}
		.bool_ {
			if !v.is_bool() {
				return type_error(name, fname, 'true or false')
			}
			return FieldWrite{
				field: u16(fi)
				bits:  if v.as_bool() { u64(1) } else { u64(0) }
			}
		}
		.entity {
			if v.is_null() {
				return FieldWrite{
					field: u16(fi)
					bits:  u64(ecs.null_entity)
				}
			}
			if !v.is_number() {
				return type_error(name, fname, 'an entity id (integer below 2^48) or null')
			}
			x := v.f64()
			if x < 0 || x >= entity_id_limit || x != math.floor(x) {
				return type_error(name, fname, 'an entity id (integer below 2^48) or null')
			}
			return FieldWrite{
				field: u16(fi)
				bits:  u64(x)
			}
		}
		.symbol {
			if !v.is_number() {
				return type_error(name, fname, 'an integer from 0 to 4294967295')
			}
			x := v.f64()
			if x < 0 || x >= symbol_limit || x != math.floor(x) {
				return type_error(name, fname, 'an integer from 0 to 4294967295')
			}
			return FieldWrite{
				field: u16(fi)
				bits:  u64(x)
			}
		}
	}
}

// Tip uyuşmazlığı ya da biçim hatası: -32602, bileşen ve alan adıyla.
fn type_error(name string, fname string, want string) RpcError {
	d := component_field_ref(name, fname)
	d.set('hint', str_val('${name}.${fname} must be ${want}'))
	return rpc_error(code_invalid_params, 'invalid params', d)
}

// Alan bitlerinin JSON karşılığı: f32 sayı ("inf"/"nan" metin), i32 tamsayı, bool true/false,
// entity tamsayı id ya da null (null_entity), symbol tamsayı. Okuyan her yer bunu kullanır.
fn field_json(f ecs.FieldSchema, bits u64) Val {
	return match f.typ {
		.f32_ { f32_json(bits) }
		.i32_ { num(f64(i32(u32(bits)))) }
		.bool_ { bool_val(u32(bits) != 0) }
		.entity { if bits == u64(ecs.null_entity) { null_val() } else { num(f64(bits)) } }
		.symbol { num(f64(u32(bits))) }
	}
}

// Sonlu olmayan ya da sayı olmayan değer: -32602, bileşen ve alan adıyla (scene yolunda varlık indeksi scene_error ile eklenir).
fn finite_error(name string, fname string) RpcError {
	d := component_field_ref(name, fname)
	d.set('hint', str_val('${name}.${fname} must be a finite number'))
	return rpc_error(code_invalid_params, 'invalid params', d)
}

fn range_error(name string, fname string, f ecs.FieldSchema) RpcError {
	d := component_field_ref(name, fname)
	d.set('hint', str_val('${name}.${fname} must be in [${range_text(f.min)}, ${range_text(f.max)}]'))
	return rpc_error(code_invalid_params, 'invalid params', d)
}

// .vscene'de sonsuz ve NaN değerler metin olarak yazılır; üç bilinen metin f64'e çevrilir.
fn scene_nonfinite(v Val) ?f64 {
	if !v.is_string() {
		return none
	}
	if v.str() == 'nan' {
		return math.nan()
	}
	if v.str() == 'inf' {
		return math.inf(1)
	}
	if v.str() == '-inf' {
		return math.inf(-1)
	}
	return none
}

// Komutları kuyruğa koyar ve tek flush ile uygular. Sonuçların ilk ok olmayanı hata olur.
// Kapasite komutlardan önce denetlenir: yarım kalmış bir kuyruk sonraki isteğe sızmaz.
// Başta bekleyen script komutları flush edilir; mark() tabanı yine de okunur (0 olur ama doğru kalır).
fn (mut s Server) commit(cmds []cmd.Command) ! {
	// Bekleyen script komutları önce uygulanır (zaten ilk uygulananlardır): kuyruk dolu kalıp yazmaları kilitlemesin.
	if s.engine.flush() > 0 {
		s.changes++
	}
	base := s.engine.queue.mark()
	if i64(cmds.len) > i64(s.cfg.queue_capacity) - i64(base) {
		return rpc_error(code_queue_full, 'command queue is full', hint_data('request needs ${cmds.len} queue slots but queue_capacity is ${s.cfg.queue_capacity} (${base} pending script commands)'))
	}
	for c in cmds {
		match s.engine.push(c) {
			.ok {}
			.full {
				return rpc_error(code_queue_full, 'command queue is full', hint_data('command queue rejected a command; retry the request'))
			}
			.bad_source {
				return rpc_error(code_invalid_command, 'invalid command', hint_data('command source is not valid'))
			}
		}
	}
	_ = s.engine.flush()
	// Kuyruk her komutu uygular: her başarılı sonuç sayılır, hata ilk hatalı komuttan döner.
	mut first := -1
	for i in 0 .. cmds.len {
		if s.engine.queue.result(base + u32(i)).status == .ok {
			s.changes++
		} else if first < 0 {
			first = i
		}
	}
	if first >= 0 {
		return s.cmd_error(s.engine.queue.result(base + u32(first)).status, cmds[first])
	}
}

// commit'in tek komutluk hali: dizi tahsisi yapmaz, denetimler commit ile aynıdır. Komutun sonucunu döner.
fn (mut s Server) commit_one(c cmd.Command) !cmd.ApplyResult {
	if 1 > int(s.cfg.queue_capacity) {
		return rpc_error(code_queue_full, 'command queue is full', hint_data('request needs 1 queue slots but queue_capacity is ${s.cfg.queue_capacity}'))
	}
	// bkz. commit
	if s.engine.flush() > 0 {
		s.changes++
	}
	base := s.engine.queue.mark()
	match s.engine.push(c) {
		.ok {}
		.full {
			return rpc_error(code_queue_full, 'command queue is full', hint_data('command queue rejected a command; retry the request'))
		}
		.bad_source {
			return rpc_error(code_invalid_command, 'invalid command', hint_data('command source is not valid'))
		}
	}
	_ = s.engine.flush()
	r := s.engine.queue.result(base)
	if r.status != .ok {
		return s.cmd_error(r.status, c)
	}
	s.changes++
	return r
}

// Komut hatasını entity, component ve field bağlamıyla kodlar.
fn (s &Server) cmd_error(st ecs.Status, c cmd.Command) RpcError {
	refs := obj()
	if c.kind != .spawn {
		refs.set('entity', num(f64(u64(c.entity))))
	}
	if c.kind in [.add_component, .remove_component, .set_field] {
		if schema := s.reg().component(c.comp) {
			refs.set('component', str_val(schema.name))
			if c.kind == .set_field && int(c.field) < schema.fields.len {
				refs.set('field', str_val(schema.fields[c.field].name))
			}
		}
	}
	return status_error(st, refs)
}

// Nesne tipindeki parametre; yoksa nil (boş nesne gibi okunur). Tip yanlışsa -32602.
fn object_param(p Val, key string) !Val {
	v := p.get(key) or { return Val{} }
	if !v.is_object() {
		return invalid_params('${key} must be an object')
	}
	return v
}

fn string_param(p Val, key string) !string {
	v := p.get(key) or { return invalid_params('${key} is required') }
	if !v.is_string() {
		return invalid_params('${key} must be a string')
	}
	return v.str()
}

// Entity id: JSON tamsayısı, 0 <= x < 2^48.
fn entity_param(p Val) !ecs.EntityID {
	v := p.get('entity') or { return invalid_params('entity is required: a non-negative integer id') }
	if !v.is_number() {
		return invalid_params('entity must be a non-negative integer id')
	}
	x := v.f64()
	if x < 0 || x >= entity_id_limit || x != math.floor(x) {
		return invalid_params('entity must be a non-negative integer id below 2^48')
	}
	return ecs.EntityID(u64(x))
}

// Tamsayı parametresi; [lo, hi] aralığında olmali.
fn int_param(p Val, key string, lo int, hi int) !int {
	v := p.get(key) or { return invalid_params('${key} is required') }
	if !v.is_number() {
		return invalid_params('${key} must be an integer')
	}
	x := v.f64()
	if x != math.floor(x) || x < f64(lo) || x > f64(hi) {
		return invalid_params('${key} must be an integer from ${lo} to ${hi}')
	}
	return int(x)
}

// JSON sayısı f32 aralığındaysa ve sonluysa bit desenini döner.
fn f32_bits(v Val) ?u64 {
	if !v.is_number() {
		return none
	}
	x := v.f64()
	if x > max_f32 || x < -max_f32 {
		return none
	}
	return u64(math.f32_bits(f32(x)))
}

// f32 bit deseni JSON degeri: sonlu sayi sayi olarak, sonsuz ve NaN metin olarak ("inf", "-inf", "nan").
// JSON'da inf/NaN yoktur; alan tasmasi (ornegin hareket sonrasi) bu yoldan cikar.
fn f32_json(bits u64) Val {
	x := f64(math.f32_from_bits(u32(bits)))
	if x != x {
		return str_val('nan')
	}
	if x > max_f32 {
		return str_val('inf')
	}
	if x < -max_f32 {
		return str_val('-inf')
	}
	return num(x)
}

// Tam sayı sınırları "0" biçiminde, ondalıklılar olduğu gibi yazılır.
fn range_text(x f64) string {
	if x == math.floor(x) {
		return '${i64(x)}'
	}
	return '${x}'
}

// "0x" + 16 hex: tampon yığında kurulur ve arenaya kopyalanır (string interpolation tahsis eder).
fn hash_val(h u64) Val {
	mut buf := [19]u8{}
	digits := '0123456789abcdef'
	buf[0] = `0`
	buf[1] = `x`
	for i in 0 .. 16 {
		buf[2 + i] = digits[int((h >> u64(60 - 4 * i)) & 0xf)]
	}
	// buf[18] NUL kalır: cJSON_CreateString uzunluğu strlen ile bulur.
	return str_val(unsafe { tos(&u8(&buf[0]), 18) })
}

fn empty_object() Val {
	return obj()
}

// Tek anahtarlı nesne; hata bağlamı (entity, component ...) için.
fn kv(key string, x Val) Val {
	o := obj()
	o.set(key, x)
	return o
}

fn component_field_ref(name string, fname string) Val {
	o := obj()
	o.set('component', str_val(name))
	o.set('field', str_val(fname))
	return o
}

fn record_error(hint string) RpcError {
	return rpc_error(code_record_state, 'record state', hint_data(hint))
}

// Yol kökünü ayarlar (boş: kısıt yok). Kök mutlak ve normal biçimde saklanır; bir kez çağrılır.
// Sürücüye göreli ya da var olmayan dizin reddedilir (yanlış yazılmış kök sessizce her yolu 1014 yapmasın).
pub fn (mut s Server) set_root(dir string) ! {
	if dir == '' {
		s.root = ''
		return
	}
	if is_drive_relative(dir) {
		return error('--root ${dir}: sürücüye göreli yol olamaz (C:x); mutlak ya da düz göreli yol verin')
	}
	abs := os.abs_path(dir)
	if !os.is_dir(abs) {
		return error('--root ${dir}: dizin yok')
	}
	s.root = abs
}

// Her yol alan metot için TEK yol okuyucu: "path" parametresini okur; kök yoksa olduğu gibi döner, varsa kökün içinde
// olmalı ve dosya çağrısına NORMAL MUTLAK yol döner (denetlenen yol = açılan yol), aksi 1014.
fn (s &Server) path_param(p Val) !string {
	path := string_param(p, 'path')!
	if s.root == '' {
		return path
	}
	return resolve_in_root(s.root, path) or {
		d := obj()
		d.set('path', str_val(path))
		d.set('root', str_val(s.root))
		d.set('hint', str_val('path must be inside the server root as an absolute or plain relative path (not drive-relative like C:x or drive-less like \\x, no reserved device names, no colon after the drive); give a path under the root directory'))
		return rpc_error(code_path_outside_root, 'path outside root', d)
	}
}

// Dosya hatası: path ve bir hint.
fn io_error(path string, hint string) RpcError {
	d := obj()
	d.set('path', str_val(path))
	d.set('hint', str_val(hint))
	return rpc_error(code_io_error, 'io error', d)
}

// Ayrılmış planların dizilerini serbest bırakır (istek sonunda çağrılır).
fn free_plans(plans []Plan) {
	for pl in plans {
		unsafe { pl.writes.free() }
	}
	unsafe { plans.free() }
}
