#ifndef MOTOLII_COMMUNITY_CSS_SYS_LOAD_H_
#define MOTOLII_COMMUNITY_CSS_SYS_LOAD_H_

// Cross-platform process CPU, peak-core CPU, and system RAM usage (sys_load.rs,
// in Rust via the `sysinfo` crate).

extern "C" {

// Writes Motolii's process CPU %, busiest-core CPU %, and system RAM % (0..100)
// to any non-null output pointer.
void motolii_sys_load_raw(double* cpu_pct, double* peak_core_pct,
                          double* ram_pct);

}  // extern "C"

#endif  // MOTOLII_COMMUNITY_CSS_SYS_LOAD_H_
