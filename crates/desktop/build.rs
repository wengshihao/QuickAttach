//! Compile the Cocoa views for the same platform as the Rust executable.
//! Objects are linked directly so category methods survive archive stripping.
use std::{
    env, fs,
    path::{Path, PathBuf},
    process::Command,
};
fn main() {
    if env::var("CARGO_CFG_TARGET_OS").unwrap() != "macos" {
        return;
    }
    let root = Path::new("../..");
    let mac = root.join("platforms/macos");
    let cocoa = mac.join("Cocoa");
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    for path in [cocoa.clone(), root.join("crates/bindings/include")] {
        println!("cargo:rerun-if-changed={}", path.display());
    }
    let arch = match env::var("CARGO_CFG_TARGET_ARCH").unwrap().as_str() {
        "aarch64" => "arm64",
        "x86_64" => "x86_64",
        _ => panic!("unsupported Apple target"),
    };
    let mut flags = vec![
        "-fobjc-arc",
        "-fblocks",
        "-Wall",
        "-Werror",
        "-mmacosx-version-min=14.0",
        "-arch",
        arch,
    ];
    if env::var("PROFILE").unwrap() == "release" {
        flags.push("-O2");
    }
    let mut files = fs::read_dir(&cocoa)
        .unwrap()
        .map(|e| e.unwrap().path())
        .filter(|p| p.extension().is_some_and(|e| e == "m"))
        .collect::<Vec<_>>();
    files.sort();
    let tests = root.join("tests/macos");
    if env::var_os("CARGO_FEATURE_LAB").is_some() {
        println!("cargo:rerun-if-env-changed=QA_LAB");
        let name = env::var("QA_LAB").unwrap_or_else(|_| "LanguageCheck".into());
        let benchmarks = root.join("benchmarks/macos");
        let (directory, option) = match name.as_str() {
            "LanguageCheck" => (&tests, "-DQA_LANGUAGE"),
            "SaveCheck" => (&tests, "-DQA_SAVE"),
            "Pilot" => (&tests, "-DQA_PILOT"),
            "Drag" => (&tests, "-DQA_DRAG"),
            "Smoke" => (&tests, "-DQA_SMOKE"),
            "DisplayBench" => (&benchmarks, "-DQA_DISPLAY"),
            "Performance" => (&benchmarks, "-DQA_PERFORMANCE"),
            "Bench" => (&benchmarks, "-DQA_BENCH"),
            _ => panic!("unknown harness"),
        };
        flags.extend(["-DQA_LAB", option]);
        if matches!(name.as_str(), "LanguageCheck" | "SaveCheck") {
            flags.push("-DQA_PREVIEW");
        }
        println!("cargo:rustc-env=QA_LAB_NAME={name}");
        let source = directory.join(format!("{name}.m"));
        println!("cargo:rerun-if-changed={}", tests.join("Lab.h").display());
        println!("cargo:rerun-if-changed={}", source.display());
        flags.extend(["-I", tests.to_str().unwrap()]);
        files.push(source);
    }
    let tasks = files
        .iter()
        .map(|file| {
            let object = out.join(file.with_extension("o").file_name().unwrap());
            let child = Command::new("clang")
                .args(&flags)
                .arg("-I")
                .arg(&cocoa)
                .arg("-c")
                .arg(file)
                .arg("-o")
                .arg(&object)
                .spawn()
                .expect("Apple clang");
            println!("cargo:rustc-link-arg={}", object.display());
            child
        })
        .collect::<Vec<_>>();
    let mut ok = true;
    for mut task in tasks {
        ok &= task.wait().unwrap().success();
    }
    assert!(ok, "Cocoa compilation failed");
    for framework in [
        "AppKit",
        "Quartz",
        "QuartzCore",
        "UniformTypeIdentifiers",
        "ApplicationServices",
    ] {
        println!("cargo:rustc-link-lib=framework={framework}");
    }
}
