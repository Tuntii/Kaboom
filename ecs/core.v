module ecs

// Kayıt sırası id'yi belirler; bu sabitler core_registry'deki sıraya bağlıdır.
pub const transform_id = u16(0)
pub const body_id = u16(1)
pub const sprite_id = u16(2)
pub const dynamics_id = u16(3)
pub const collider_id = u16(4)
pub const wall_id = u16(5)

// prev_* alanları interpolasyon için her tick başında sistem tarafından yazılır; kullanıcı düzenlemez.
pub struct Transform {
pub mut:
	x      f32 @[unit: 'm']
	y      f32 @[unit: 'm']
	prev_x f32 @[desc: 'Önceki tick konumu (interpolasyon)'; readonly; unit: 'm']
	prev_y f32 @[desc: 'Önceki tick konumu (interpolasyon)'; readonly; unit: 'm']
}

pub struct Body {
pub mut:
	vx f32 @[unit: 'm/s']
	vy f32 @[unit: 'm/s']
}

// Görünür varlık: Transform ile birlikte çizilir. size 0 iken görünmez.
pub struct Sprite {
pub mut:
	size  f32 @[unit: 'm'; min: '0'; max: '1000']
	r     f32 @[min: '0'; max: '1']
	g     f32 @[min: '0'; max: '1']
	b     f32 @[min: '0'; max: '1']
	h     f32 @[unit: 'm'; min: '0'; max: '1000'; desc: '0 ise kare']
	shape f32 @[min: '0'; max: '1'; desc: '0 dikdörtgen, 1 daire']
}

// Hareket: ivme ve sönüm sistem tarafından uygulanır. mass 0 ise 1 kg sayılır.
pub struct Dynamics {
pub mut:
	ax      f32 @[unit: 'm/s²']
	ay      f32 @[unit: 'm/s²']
	mass    f32 @[unit: 'kg'; min: '0'; desc: '0 ise 1 kg']
	damping f32 @[unit: '1/s'; min: '0']
}

// Çarpışma: daire şekil yarıçapı ve sekme katsayısı.
pub struct Collider {
pub mut:
	radius      f32 @[unit: 'm'; min: '0'; max: '1000']
	restitution f32 @[min: '0'; max: '1']
}

// Yarı boyutları (hx, hy) verilen statik duvar.
pub struct Wall {
pub mut:
	hx f32 @[unit: 'm'; min: '0']
	hy f32 @[unit: 'm'; min: '0']
}

// Girdi bileşeni çekirdek değildir (kimlikler kaymasın): betik bileşenleri gibi Sim.define_component ile tanımlanır.
// Düzen derleyicinin `@component Input { left bool ... }` bildiriminden çıkan şemayla aynıdır (same_layout).
pub const input_name = 'Input'

pub fn input_fields() []FieldSchema {
	mut out := []FieldSchema{cap: 6}
	for n in ['left', 'right', 'up', 'down', 'action', 'restart'] {
		out << FieldSchema{
			name: n
			typ:  .bool_
		}
	}
	return out
}

pub fn core_registry() !Registry {
	mut r := Registry{}
	_ = r.register[Transform]()!
	_ = r.register[Body]()!
	_ = r.register[Sprite]()!
	_ = r.register[Dynamics]()!
	_ = r.register[Collider]()!
	_ = r.register[Wall]()!
	return r
}
