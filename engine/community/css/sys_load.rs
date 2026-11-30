//! Cross-platform process CPU, peak core CPU, and RAM usage via the `sysinfo` crate.

use std::sync::Mutex;

use sysinfo::{ProcessesToUpdate, System};

static SYS: Mutex<Option<System>> = Mutex::new(None);

/// Writes Motolii's process CPU % (normalized across logical cores), busiest-core CPU %, and system RAM % (0..100).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_sys_load_raw(
    cpu_pct: *mut f64,
    peak_core_pct: *mut f64,
    ram_pct: *mut f64,
) {
    let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let Ok(mut guard) = SYS.lock() else { return };
        let sys = guard.get_or_insert_with(System::new);
        sys.refresh_cpu_usage();
        sys.refresh_memory();
        let cores = sys.cpus().len().max(1) as f64;
        let peak = sys
            .cpus()
            .iter()
            .map(|c| c.cpu_usage() as f64)
            .fold(0.0_f64, f64::max);
        let app_cpu = match sysinfo::get_current_pid() {
            Ok(pid) => {
                sys.refresh_processes(ProcessesToUpdate::Some(&[pid]), true);
                sys.process(pid)
                    .map(|p| (p.cpu_usage() as f64) / cores)
                    .unwrap_or_else(|| sys.global_cpu_usage() as f64)
            }
            Err(_) => sys.global_cpu_usage() as f64,
        };
        let total_mem = sys.total_memory();
        let ram = if total_mem > 0 {
            (sys.used_memory() as f64 / total_mem as f64) * 100.0
        } else {
            0.0
        };
        unsafe {
            if !cpu_pct.is_null() {
                *cpu_pct = app_cpu.clamp(0.0, 100.0);
            }
            if !peak_core_pct.is_null() {
                *peak_core_pct = peak.clamp(0.0, 100.0);
            }
            if !ram_pct.is_null() {
                *ram_pct = ram.clamp(0.0, 100.0);
            }
        }
    }));
}
