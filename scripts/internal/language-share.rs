//! Count source across the entire checkout, including tools, demos, tests,
//! inline scripts and both native headers. No generated build directories,
//! extensions reclassified by attributes, or runtime-only subtotal.
use std::{collections::BTreeMap, env, fs, io, path::Path, process::Command};

fn git(args: &[&str]) -> io::Result<String> {
    let out = Command::new("git").args(args).output()?;
    if !out.status.success() {
        return Err(io::Error::other(
            String::from_utf8_lossy(&out.stderr).into_owned(),
        ));
    }
    String::from_utf8(out.stdout).map_err(io::Error::other)
}

fn language(name: &str, bytes: &[u8]) -> Option<&'static str> {
    let extension = Path::new(name).extension().and_then(|x| x.to_str());
    let first_line = || bytes.split(|&x| x == b'\n').next().unwrap_or_default();
    match extension {
        Some("rs") => Some("Rust"),
        Some("swift") => Some("Swift"),
        Some("c" | "h") => Some("C"),
        Some("cpp" | "hpp" | "cc") => Some("C++"),
        Some("m") => Some("Objective-C"),
        Some("mm") => Some("Objective-C++"),
        Some("html") => Some("HTML"),
        Some("js" | "mjs") => Some("JavaScript"),
        Some("ts" | "tsx") => Some("TypeScript"),
        Some("css") => Some("CSS"),
        Some("py") => Some("Python"),
        Some("sh" | "bash" | "zsh") => Some("Shell"),
        None if bytes.starts_with(b"#!") => {
            let shebang = String::from_utf8_lossy(first_line());
            if shebang.contains("python") {
                Some("Python")
            } else if shebang.contains("swift") {
                Some("Swift")
            } else if shebang.ends_with("sh") {
                Some("Shell")
            } else {
                None
            }
        }
        _ => None,
    }
}
fn main() -> io::Result<()> {
    let arg = env::args().nth(1);
    let rev = arg
        .as_deref()
        .map(|value| {
            git(&[
                "rev-parse",
                "--verify",
                "--end-of-options",
                &format!("{value}^{{tree}}"),
            ])
        })
        .transpose()?;
    let files = match &rev {
        Some(tree) => git(&["ls-tree", "-r", "--name-only", "-z", tree.trim()])?,
        None => git(&[
            "ls-files",
            "--cached",
            "--others",
            "--exclude-standard",
            "-z",
            "--deduplicate",
        ])?,
    };
    let mut counts = BTreeMap::new();
    let mut total = (0usize, 0usize);
    for file in files.split_terminator('\0') {
        let path = Path::new(file);
        if path.extension().is_some() && language(file, &[]).is_none() {
            continue;
        }
        let bytes = if let Some(tree) = &rev {
            git(&["show", &format!("{}:{file}", tree.trim())])?.into_bytes()
        } else if path.is_file() && !path.is_symlink() {
            fs::read(path)?
        } else {
            continue;
        };
        let Some(lang) = language(file, &bytes) else {
            continue;
        };
        let count = counts.entry(lang).or_insert((0usize, 0usize));
        let lines = bytes.split_inclusive(|b| *b == b'\n').count();
        count.0 += bytes.len();
        count.1 += lines;
        total.0 += bytes.len();
        total.1 += lines;
    }
    println!(
        "{:<14} {:>9} {:>9} {:>9} {:>9}",
        "Language", "bytes", "share", "lines", "share"
    );
    counts.insert("Total", total);
    for (lang, (bytes, lines)) in counts {
        println!(
            "{lang:<14} {bytes:>9} {:>8.2}% {lines:>9} {:>8.2}%",
            100. * bytes as f64 / total.0 as f64,
            100. * lines as f64 / total.1 as f64
        );
    }
    Ok(())
}
