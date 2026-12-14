use crate::model::{AppUsage, TerminateResult};
use std::collections::HashMap;
use std::ffi::{CStr, c_char, c_int, c_void};
use std::mem::size_of;
use std::ptr::null_mut;

const RUSAGE_INFO_V0: c_int = 0;
const PROC_PIDPATHINFO_MAXSIZE: usize = 4096;
const SIGKILL: c_int = 9;
const SIGTERM: c_int = 15;

#[repr(C)]
#[derive(Default)]
struct RusageInfoV0 {
    uuid: [u8; 16],
    user_time: u64,
    system_time: u64,
    package_idle_wakeups: u64,
    interrupt_wakeups: u64,
    pageins: u64,
    wired_size: u64,
    resident_size: u64,
    physical_footprint: u64,
    process_start_abstime: u64,
    process_exit_abstime: u64,
}

unsafe extern "C" {
    fn proc_listallpids(buffer: *mut c_void, buffer_size: c_int) -> c_int;
    fn proc_pidpath(pid: c_int, buffer: *mut c_void, buffer_size: u32) -> c_int;
    fn proc_pid_rusage(pid: c_int, flavor: c_int, buffer: *mut c_void) -> c_int;
    fn kill(pid: c_int, signal: c_int) -> c_int;
}

pub fn outer_app_path(executable_path: &str) -> Option<String> {
    for (index, _) in executable_path.match_indices(".app") {
        let end = index + 4;
        if end == executable_path.len()
            || executable_path.as_bytes().get(end).copied() == Some(b'/')
        {
            return Some(executable_path[..end].to_owned());
        }
    }
    None
}

pub(crate) fn app_name(bundle_path: &str) -> String {
    bundle_path
        .rsplit('/')
        .next()
        .unwrap_or(bundle_path)
        .strip_suffix(".app")
        .unwrap_or(bundle_path)
        .to_owned()
}

fn is_user_facing_app(bundle_path: &str) -> bool {
    bundle_path.starts_with("/Applications/")
        || bundle_path.starts_with("/System/Applications/")
        || bundle_path.contains("/Applications/")
}

fn is_protected_group(bundle_path: &str) -> bool {
    bundle_path.starts_with("/System/Library/")
        || bundle_path.starts_with("/usr/")
        || bundle_path.starts_with("/bin/")
        || bundle_path.starts_with("/sbin/")
}

fn list_pids() -> Vec<i32> {
    let estimated = unsafe { proc_listallpids(null_mut(), 0) };
    if estimated <= 0 {
        return Vec::new();
    }

    let mut pids = vec![0_i32; estimated as usize + 64];
    let buffer_size = pids
        .len()
        .checked_mul(size_of::<i32>())
        .and_then(|bytes| c_int::try_from(bytes).ok())
        .unwrap_or(c_int::MAX);
    let count = unsafe { proc_listallpids(pids.as_mut_ptr().cast(), buffer_size) };
    if count <= 0 {
        return Vec::new();
    }
    pids.truncate(count as usize);
    pids
}

pub(crate) fn process_path(pid: i32) -> Option<String> {
    let mut path = [0_u8; PROC_PIDPATHINFO_MAXSIZE];
    let length = unsafe {
        proc_pidpath(
            pid,
            path.as_mut_ptr().cast(),
            PROC_PIDPATHINFO_MAXSIZE as u32,
        )
    };
    if length <= 0 {
        return None;
    }

    let path = unsafe { CStr::from_ptr(path.as_ptr().cast::<c_char>()) };
    path.to_str().ok().map(str::to_owned)
}

fn process_memory_bytes(pid: i32) -> Option<(u64, u64)> {
    let mut info = RusageInfoV0::default();
    let result =
        unsafe { proc_pid_rusage(pid, RUSAGE_INFO_V0, (&mut info as *mut RusageInfoV0).cast()) };
    (result == 0).then_some((info.resident_size, info.physical_footprint))
}

pub fn scan_apps() -> Vec<AppUsage> {
    let current_pid = std::process::id() as i32;
    let mut groups: HashMap<String, AppUsage> = HashMap::new();

    for pid in list_pids() {
        if pid <= 0 {
            continue;
        }
        let current_application = pid == current_pid;
        let Some(path) = process_path(pid) else {
            continue;
        };
        let Some(bundle_path) = outer_app_path(&path) else {
            continue;
        };
        if !is_user_facing_app(&bundle_path) {
            continue;
        }
        let Some((resident_bytes, footprint_bytes)) = process_memory_bytes(pid) else {
            continue;
        };

        let entry = groups.entry(bundle_path.clone()).or_insert_with(|| {
            let protected = is_protected_group(&bundle_path);
            AppUsage {
                group_id: bundle_path.clone(),
                name: app_name(&bundle_path),
                bundle_path,
                memory_bytes: 0,
                footprint_bytes: 0,
                process_count: 0,
                pids: Vec::new(),
                protected,
                current_application: false,
            }
        });
        if current_application {
            entry.protected = true;
            entry.current_application = true;
        }
        entry.memory_bytes = entry.memory_bytes.saturating_add(resident_bytes);
        entry.footprint_bytes = entry.footprint_bytes.saturating_add(footprint_bytes);
        entry.process_count += 1;
        entry.pids.push(pid);
    }

    let mut apps: Vec<_> = groups.into_values().collect();
    apps.sort_by(|left, right| {
        right
            .memory_bytes
            .cmp(&left.memory_bytes)
            .then_with(|| left.name.cmp(&right.name))
    });
    apps
}

pub fn terminate_group(group_id: &str, force: bool) -> TerminateResult {
    let signal = if force { SIGKILL } else { SIGTERM };
    let current_pid = std::process::id() as i32;
    let matching_app = scan_apps()
        .into_iter()
        .find(|app| app.group_id == group_id)
        .unwrap_or_else(|| AppUsage {
            group_id: group_id.to_owned(),
            name: String::new(),
            bundle_path: group_id.to_owned(),
            memory_bytes: 0,
            footprint_bytes: 0,
            process_count: 0,
            pids: Vec::new(),
            protected: is_protected_group(group_id),
            current_application: false,
        });
    let protected = matching_app.protected;
    let matching_pids = matching_app.pids;

    let mut result = TerminateResult {
        matched: matching_pids.len(),
        ..TerminateResult::default()
    };
    if protected {
        result.failed = result.matched;
        return result;
    }
    for pid in matching_pids {
        if pid == current_pid {
            result.failed += 1;
            continue;
        }
        if unsafe { kill(pid, signal) } == 0 {
            result.signaled += 1;
        } else {
            result.failed += 1;
        }
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn groups_nested_helpers_into_outer_app() {
        let path = "/Applications/Google Chrome.app/Contents/Frameworks/X.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Helper";
        assert_eq!(
            outer_app_path(path).as_deref(),
            Some("/Applications/Google Chrome.app")
        );
    }

    #[test]
    fn ignores_non_app_executables() {
        assert_eq!(outer_app_path("/usr/bin/ssh"), None);
    }

    #[test]
    fn only_lists_apps_from_application_directories() {
        assert!(is_user_facing_app("/Applications/Notes.app"));
        assert!(is_user_facing_app("/Users/test/Applications/Utility.app"));
        assert!(is_user_facing_app(
            "/System/Applications/Utilities/Terminal.app"
        ));
        assert!(!is_user_facing_app(
            "/System/Library/CoreServices/loginwindow.app"
        ));
    }

    #[test]
    fn protects_system_library_groups_from_termination() {
        assert!(is_protected_group("/System/Library/CoreServices/Dock.app"));
        assert!(!is_protected_group("/Applications/Google Chrome.app"));
    }

    #[test]
    fn reads_resident_and_footprint_memory_for_current_process() {
        let (resident_bytes, footprint_bytes) = process_memory_bytes(std::process::id() as i32)
            .expect("should read the current process memory");
        assert!(resident_bytes > 0);
        assert!(footprint_bytes > 0);
    }

    #[test]
    fn terminates_only_the_requested_temporary_app() {
        use std::fs;
        use std::process::Command;
        use std::thread;
        use std::time::Duration;

        let test_root =
            std::env::temp_dir().join(format!("memory-sentry-{}-Applications", std::process::id()));
        let bundle_path = test_root.join("Applications/MemorySentryQuitTest.app");
        let executable_dir = bundle_path.join("Contents/MacOS");
        let executable_path = executable_dir.join("MemorySentryQuitTest");
        let source_path = test_root.join("sleep_fixture.c");
        fs::create_dir_all(&executable_dir).unwrap();
        fs::write(
            &source_path,
            "#include <unistd.h>\nint main(void) { sleep(30); return 0; }\n",
        )
        .unwrap();
        let compile_status = Command::new("/usr/bin/clang")
            .arg(&source_path)
            .arg("-o")
            .arg(&executable_path)
            .status()
            .unwrap();
        assert!(compile_status.success());

        let mut child = Command::new(&executable_path).arg("30").spawn().unwrap();
        let bundle_id = fs::canonicalize(&bundle_path)
            .unwrap()
            .to_string_lossy()
            .into_owned();
        let mut found = false;
        for _ in 0..20 {
            if scan_apps().iter().any(|app| app.group_id == bundle_id) {
                found = true;
                break;
            }
            thread::sleep(Duration::from_millis(25));
        }
        assert!(found, "temporary app was not visible to the scanner");

        let result = terminate_group(&bundle_id, false);
        assert_eq!(result.matched, 1);
        assert_eq!(result.signaled, 1);
        assert_eq!(result.failed, 0);
        let status = child.wait().unwrap();
        assert!(!status.success());
        fs::remove_dir_all(&test_root).unwrap();
    }
}
