module main

import os
import protocol
import sim

const usage_text = 'kullanim: vcore headless [--capacity N] [--root DIR]
       vcore run [--capacity N] [--width W] [--height H] [--hidden] [--paused] [--root DIR]
       vcore gallery [--page editor|widgets] [--width W] [--height H] [--scale S] [--hidden] [--frames N]
                     [--screenshot PATH] [--open-menu] [--hover-tooltip]
       vcore editor [scene] [--width W] [--height H] [--scale S] [--hidden] [--frames N] [--screenshot PATH] [--screenshot-after-eof] [--root DIR]
                    (görsel kapı: --open-protocol ve --open-reference Protokol menüsünü ve komut başvurusunu açar)
       (--root DIR: verilirse scene.load, scene.save, script.load {path}, record.stop, replay.run ve capture.screenshot yalnız DIR içinde çalışır, aksi 1014 path_outside_root; verilmezse yol kısıtı yoktur;
        editörde dosya çubuğunun Aç/Kaydet işlemleri ve başlangıç sahnesi de bu kurala uyar; --screenshot bayrağı uymaz; sembolik bağlar ve birleşim noktaları çözülmez)
       (--scale S: pencere W*S x H*S fiziksel piksel, DPI-farkında değil; yakalama her makinede aynı)'

// Girdi: vcore headless | vcore run. headless stdin'den satır okur, her yanıtı tek satır yazar.
@[console]
fn main() {
	args := os.args[1..]
	if args.len == 0 {
		usage()
	}
	match args[0] {
		'headless' { run_headless(args[1..]) }
		'run' { run_window(args[1..]) }
		'gallery' { run_gallery(args[1..]) }
		'editor' { run_editor(args[1..]) }
		else { usage() }
	}
}

fn run_headless(args []string) {
	mut capacity := u32(100_000)
	mut root := ''
	mut i := 0
	for i < args.len {
		if args[i] == '--root' && i + 1 < args.len {
			root = args[i + 1]
			i += 2
			continue
		}
		if args[i] == '--capacity' && i + 1 < args.len {
			n := args[i + 1].parse_uint(10, 32) or { usage() }
			if n == 0 {
				usage()
			}
			capacity = u32(n)
			i += 2
			continue
		}
		usage()
	}

	mut srv := protocol.Server.new(sim.Config{ capacity: capacity }) or {
		eprintln('vcore: ${err}')
		exit(1)
	}
	defer {
		srv.close()
	}
	srv.set_root(root) or {
		eprintln('vcore: ${err}')
		exit(2)
	}
	for {
		// get_raw_line satırı '\n' ile döner; boş satır ('\n') EOF değildir.
		line := os.get_raw_line()
		if line.len == 0 {
			break
		}
		if resp := srv.handle(line) {
			println(resp)
			flush_stdout()
		}
		// Yanıt satıra referans tutmaz (ayrıştırma kopyalar); satır her istekte serbest bırakılır.
		unsafe { line.free() }
	}
}

@[noreturn]
fn usage() {
	eprintln(usage_text)
	exit(2)
}
