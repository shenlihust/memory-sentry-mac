mod model;
mod ports;
mod scanner;

pub use model::{AppUsage, TerminateResult, snapshot_json};
pub use ports::{PortUsage, port_snapshot_json, scan_listeners, terminate_listener};
pub use scanner::{scan_apps, terminate_group};

use std::ffi::{CStr, CString, c_char};

#[unsafe(no_mangle)]
pub extern "C" fn ms_snapshot_json() -> *mut c_char {
    let json = snapshot_json(&scan_apps());
    CString::new(json)
        .expect("snapshot JSON cannot contain a null byte")
        .into_raw()
}

#[unsafe(no_mangle)]
pub extern "C" fn ms_ports_snapshot_json() -> *mut c_char {
    let json = port_snapshot_json(scan_listeners());
    CString::new(json)
        .expect("port snapshot JSON cannot contain a null byte")
        .into_raw()
}

/// # Safety
///
/// `value` must be a pointer returned by [`ms_snapshot_json`] that has not
/// already been freed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ms_free_string(value: *mut c_char) {
    if !value.is_null() {
        let _ = unsafe { CString::from_raw(value) };
    }
}

/// # Safety
///
/// `group_id` must point to a valid, null-terminated UTF-8 string for the
/// duration of this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ms_terminate_group(group_id: *const c_char, force: bool) -> i32 {
    if group_id.is_null() {
        return -1;
    }
    let Ok(group_id) = unsafe { CStr::from_ptr(group_id) }.to_str() else {
        return -1;
    };
    let result = terminate_group(group_id, force);
    if result.matched == 0 {
        -1
    } else if result.failed > 0 {
        -2
    } else {
        i32::try_from(result.signaled).unwrap_or(i32::MAX)
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn ms_terminate_port_process(pid: i32, port: u16, force: bool) -> i32 {
    let result = terminate_listener(pid, port, force);
    if result.matched == 0 {
        -1
    } else if result.failed > 0 {
        -2
    } else {
        i32::try_from(result.signaled).unwrap_or(i32::MAX)
    }
}

#[cfg(test)]
mod ui_regression_tests {
    unsafe extern "C" {
        fn ms_action_binding_regression_test() -> bool;
        fn ms_automatic_refresh_visibility_regression_test() -> bool;
        fn ms_port_action_binding_regression_test() -> bool;
        fn ms_stale_refresh_result_regression_test() -> bool;
        fn ms_table_mode_switch_regression_test() -> bool;
    }

    #[test]
    fn action_binding_survives_list_reordering() {
        assert!(unsafe { ms_action_binding_regression_test() });
    }

    #[test]
    fn port_action_binding_survives_list_reordering() {
        assert!(unsafe { ms_port_action_binding_regression_test() });
    }

    #[test]
    fn automatic_refresh_pauses_when_window_is_not_presented() {
        assert!(unsafe { ms_automatic_refresh_visibility_regression_test() });
    }

    #[test]
    fn table_columns_survive_repeated_mode_switches() {
        assert!(unsafe { ms_table_mode_switch_regression_test() });
    }

    #[test]
    fn stale_refresh_results_cannot_replace_current_mode() {
        assert!(unsafe { ms_stale_refresh_result_regression_test() });
    }
}
