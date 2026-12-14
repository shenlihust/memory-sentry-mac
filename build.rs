use std::env;
use std::path::PathBuf;
use std::process::Command;

fn main() {
    println!("cargo:rerun-if-changed=src/ui.h");
    println!("cargo:rerun-if-changed=src/ui.m");

    if env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("macos") {
        panic!("资源哨兵目前只支持 macOS");
    }

    let output_dir = PathBuf::from(env::var_os("OUT_DIR").expect("OUT_DIR is required"));
    let object_path = output_dir.join("memory_sentry_ui.o");
    let status = Command::new("/usr/bin/xcrun")
        .args([
            "clang",
            "-fobjc-arc",
            "-fmodules",
            "-fblocks",
            "-mmacosx-version-min=13.0",
            "-Isrc",
            "-c",
            "src/ui.m",
            "-o",
        ])
        .arg(&object_path)
        .status()
        .expect("failed to invoke clang for the AppKit UI");
    assert!(status.success(), "failed to compile src/ui.m");

    println!("cargo:rustc-link-arg={}", object_path.display());
    println!("cargo:rustc-link-lib=framework=AppKit");
    println!("cargo:rustc-link-lib=framework=Foundation");
}
