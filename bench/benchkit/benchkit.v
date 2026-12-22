module benchkit

import os
import time
import json
import strings

// Summary of one measurement. All durations are in nanoseconds per sample.
pub struct Stats {
pub:
	min_ns    u64
	median_ns u64
	p99_ns    u64
	samples   int
}

// Sorts the samples. The median is the lower median; p99 uses nearest-rank. Returns none if empty.
pub fn summarize(samples []u64) ?Stats {
	if samples.len == 0 {
		return none
	}
	mut s := samples.clone()
	s.sort()
	n := u64(s.len)
	// ceil(0.99 * n) as an integer: (99n + 99) / 100
	p99_rank := (99 * n + 99) / 100
	return Stats{
		min_ns:    s[0]
		median_ns: s[(n - 1) / 2]
		p99_ns:    s[p99_rank - 1]
		samples:   s.len
	}
}

// Measures each sample as a single f call after warmup. Nothing but f allocates while measuring: the
// samples buffer is reserved in advance.
pub fn measure(warmup int, iterations int, f fn ()) Stats {
	for _ in 0 .. warmup {
		f()
	}
	mut samples := []u64{cap: iterations}
	for _ in 0 .. iterations {
		t0 := time.sys_mono_now()
		f()
		samples << time.sys_mono_now() - t0
	}
	return summarize(samples) or { panic('measure: iterations cannot be 0') }
}

// Results folder. Each program writes its own run to this folder.
pub fn results_dir() string {
	return os.join_path(@VMODROOT, 'bench', 'results')
}

// A single benchmark result. state_hash is "" before M2. seed: the seed for data generation (0 if none).
// draw_cmds, nodes, allocs_per_frame: UI frame measurements only (m4_ui); the others are 0 and -1 (not measured).
pub struct Result {
pub:
	name             string
	entities         u32
	ops_per_sample   u32
	stats            Stats
	mem_bytes        u64
	state_hash       string
	seed             u64
	draw_cmds        u32
	nodes            u32
	allocs_per_frame i64 = -1
}

// All results of one run. date format is YYYY-MM-DD-HHMMSS. suite: the benchmark program (m1_memory, m2_tick).
pub struct Report {
pub:
	suite     string
	label     string
	date      string
	v_version string
	results   []Result
}

// Creates dir if it is missing, writes <dir>/<date>-<suite>-<label>.json, and returns the path.
pub fn write_report(r Report, dir string) !string {
	os.mkdir_all(dir)!
	path := os.join_path(dir, '${r.date}-${r.suite}-${r.label}.json')
	os.write_file(path, json.encode(r))!
	return path
}

// Returns the newest report for the same suite. The file given as exclude_path is skipped.
// Broken JSON and reports from other suites are skipped; returns none if the folder does not exist.
pub fn latest_report(dir string, suite string, exclude_path string) ?Report {
	files := os.ls(dir) or { return none }
	mut names := files.filter(it.ends_with('.json'))
	names.sort()
	for i := names.len - 1; i >= 0; i-- {
		path := os.join_path(dir, names[i])
		if path == exclude_path {
			continue
		}
		text := os.read_file(path) or { continue }
		r := json.decode(Report, text) or { continue }
		if r.suite == suite {
			return r
		}
	}
	return none
}

// Percent change. Returns 0 if the previous value is 0 (no division).
fn pct_change(prev u64, cur u64) f64 {
	if prev == 0 {
		return 0.0
	}
	return (f64(cur) - f64(prev)) / f64(prev) * 100.0
}

// Compares results with the same name. A median that grows by more than 10% is SLOWER; a result not in the previous report is NEW,
// and one in the previous report but missing now is MISSING.
pub fn compare(prev Report, cur Report) string {
	mut sb := strings.new_builder(256)
	for r in cur.results {
		mut found := false
		for p in prev.results {
			if p.name != r.name {
				continue
			}
			found = true
			med := pct_change(p.stats.median_ns, r.stats.median_ns)
			p99 := pct_change(p.stats.p99_ns, r.stats.p99_ns)
			sb.write_string('${r.name}: median ${p.stats.median_ns} -> ${r.stats.median_ns} ns (${med:+.1f}%), p99 ${p.stats.p99_ns} -> ${r.stats.p99_ns} ns (${p99:+.1f}%)')
			if med > 10.0 {
				sb.write_string(' SLOWER')
			}
			sb.write_string('\n')
			// If both sides have a hash and they differ, that is a determinism divergence: a separate line.
			if p.state_hash != '' && r.state_hash != '' && p.state_hash != r.state_hash {
				sb.write_string('${r.name}: HASH CHANGED (${p.state_hash} -> ${r.state_hash})\n')
			}
			break
		}
		if !found {
			sb.write_string('${r.name}: NEW\n')
		}
	}
	for p in prev.results {
		if !cur.results.any(it.name == p.name) {
			sb.write_string('${p.name}: MISSING\n')
		}
	}
	return sb.str()
}
