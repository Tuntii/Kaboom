module vscript

import ecs
import memory

// Sonucun tüm V heap'ini bırakır (tüketicinin yapacağı gibi): chunk dizileri, bileşen tanımları ve hata dizeleri.
fn free_result(r CompileResult) {
	unsafe {
		if ch := r.chunk {
			for cs in ch.components {
				cs.name.free()
				for f in cs.fields {
					f.name.free()
					f.unit.free()
					f.desc.free()
				}
				cs.fields.free()
			}
			ch.components.free()
			for cs in ch.redefined {
				cs.name.free()
				for f in cs.fields {
					f.name.free()
					f.unit.free()
					f.desc.free()
				}
				cs.fields.free()
			}
			ch.redefined.free()
			for h in ch.handlers {
				h.with.free()
			}
			ch.handlers.free()
			ch.code.free()
			ch.consts.free()
			ch.fields.free()
			ch.lines.free()
			ch.cols.free()
		}
		for e in r.errors {
			e.message.free()
			e.hint.free()
		}
		r.errors.free()
	}
}

const leak_ok_src = "@component Mana { mp f32 @[min: 0, max: 50, unit: 'mp', desc: 'büyü'] n i32 }\n@event on_tick(e) with Mana {\n var k = 0\n for i in 0..3 {\n  if i > 1 { break }\n  k = k + i\n }\n e.Mana.mp = e.Mana.mp + k + 1\n}\n"
const leak_bad_src = '@event on_tick(e) with Nope {\n e.X.y = zz\n}\n'
const leak_err_srcs = [
	"@event on_tick(e) {\n var a = abs(1, 2)\n}\n",
	"@event on_tick(a, b) {\n}\n",
	"@event on_tick(e) {\n var a = ~\n}\n",
	"@component C { a f32 @[bogus: 1] }\n",
	"@event on_tick(e) {\n while 1 {\n break\n}\n",
]

// Aynı kaynağı N kez derleyip sonucu bırakmak canlı tahsisi büyütmemeli: derleyici ara belleği ve dizeleri sızmamalı.
fn test_compile_does_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('atlandi: -d track_heap yok; sızıntı testi koşmadı')
		return
	}
	mut reg := ecs.core_registry() or { panic(err) }
	defer {
		reg.free()
	}
	// Hata yolları: her kayıtta bir hata dizesi üreten kaynaklar (derleyici geçici dizeleri sızdırmamalı).?
	deep_expr := "@event on_tick(e) {\n var a = " + "(".repeat(300) + "1" + ")".repeat(300) + "\n}\n"
	deep_block := "@event on_tick(e) {\n" + "if 1 {\n".repeat(300) + "}\n".repeat(300) + "}\n"
	mut srcs := [leak_ok_src, leak_bad_src, deep_expr, deep_block]
	srcs << leak_err_srcs
	for src in srcs {
		for _ in 0 .. 5 {
			free_result(compile_with('t', src, &reg, CompileOpts{ redefine: true }))
		}
		before := memory.heap_live_count()
		for _ in 0 .. 100 {
			free_result(compile_with('t', src, &reg, CompileOpts{ redefine: true }))
		}
		growth := memory.heap_live_count() - before
		assert growth <= 16, 'derleme canli tahsis artisi: ${growth} (kaynak ${src.len} bayt)'
	}
}
