module main

import os
import protocol
import sim

const usage_text = 'usage: vcore headless [--capacity N] [--root DIR]
       vcore run [--capacity N] [--width W] [--height H] [--hidden] [--paused] [--root DIR]
       vcore play <folder> [--record PATH] [--width W] [--height H] [--hidden] [--frames N] [--screenshot PATH]
       vcore gallery [--page editor|widgets] [--width W] [--height H] [--scale S] [--hidden] [--frames N]
                     [--screenshot PATH] [--open-menu] [--hover-tooltip]
       vcore editor [scene] [--width W] [--height H] [--scale S] [--hidden] [--frames N] [--screenshot PATH] [--screenshot-after-eof] [--root DIR]
       (--root DIR: if given, scene.load, scene.save, script.load {path}, record.stop, replay.run and capture.screenshot work only inside DIR, otherwise 1014 path_outside_root; if not given, there is no path restriction;
        the Open/Save actions of the editor file bar and the starting scene also follow this rule; the --screenshot flag does not; symbolic links and junction points are not resolved)
       (--scale S: window W*S x H*S physical pixels, not DPI-aware; the capture is the same on every machine)'

// Usage: vcore headless | vcore run | vcore play. headless reads lines from stdin and writes each response as a single line.
@[console]
fn main() {
	args := os.args[1..]
	if args.len == 0 {
		usage()
	}
	match args[0] {
		'headless' { run_headless(args[1..]) }
		'run' { run_window(args[1..]) }
		'play' { run_play(args[1..]) }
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
		// get_raw_line returns the line with '\n'; an empty line ('\n') is not EOF.
		line := os.get_raw_line()
		if line.len == 0 {
			break
		}
		if resp := srv.handle(line) {
			println(resp)
			flush_stdout()
		}
		// The response holds no reference to the line (parsing copies it); the line is freed on every request.
		unsafe { line.free() }
	}
}

@[noreturn]
fn usage() {
	eprintln(usage_text)
	exit(2)
}
