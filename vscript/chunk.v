module vscript

import ecs

pub enum Event as u8 {
	on_tick
	on_spawn
	on_collision
}

// Alan tablosu girdisi: yüklemede (bileşen id, alan id) çözülür.
pub struct FieldRef {
pub:
	comp  u16
	field u16
	typ   ecs.FieldType
}

pub struct Handler {
pub:
	event Event
	with  []u16 // yalnız bu bileşenlerin hepsini taşıyan varlıklar için çalışır
	entry u32   // code içindeki ilk buyruk
	nregs u16   // 256 kayıtçının hepsi kullanılabilir; u8 taşardı
	line  u32
}

// Diziler derleme zamanında ayrılır (derleyici tick dışında çalışır).
pub struct Chunk {
pub mut:
	code     []u32
	consts   []Value
	fields   []FieldRef
	handlers []Handler
	// Kayıtta olmayan @component tanımları, dosya sırasıyla; id'ler geçici (reg.count() + k).
	// Adlar ve alan dizeleri kaynaktan ayrı V heap kopyalarıdır (Lexer.text dilim kopyalar); yeni bileşenlerde Server.define_component kendi kopyasını alır; göç yolunda (reload_script) proposed kaydı bu dizeleri devralır.
	components []ecs.ComponentSchema
	// Yeniden tanım kipinde (CompileOpts.redefine) düzeni değişen mevcut betik bileşenlerinin yeni şemaları; id'ler kayıttaki gerçek id'dir.
	redefined []ecs.ComponentSchema
	// code ile paralel: buyruğun kaynak konumu (çalışma zamanı hataları için)
	lines []u32
	cols  []u32
}
