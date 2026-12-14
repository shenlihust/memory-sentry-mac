use std::env;

unsafe extern "C" {
    fn ms_run_app() -> i32;
}

fn main() {
    let arguments: Vec<String> = env::args().collect();
    if arguments.iter().any(|argument| argument == "--snapshot") {
        println!(
            "{}",
            memory_sentry::snapshot_json(&memory_sentry::scan_apps())
        );
        return;
    }
    if arguments.iter().any(|argument| argument == "--ports") {
        println!(
            "{}",
            memory_sentry::port_snapshot_json(memory_sentry::scan_listeners())
        );
        return;
    }

    let exit_code = unsafe { ms_run_app() };
    if exit_code != 0 {
        std::process::exit(exit_code);
    }
}
