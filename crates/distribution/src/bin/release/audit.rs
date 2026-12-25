//! Release gate for a built (never launched) bundle. Compare the source
//! resources, policy and permissions to the code which actually ships.
use quick_distribution::{
    decode, digest, expected_requirement, hex, Version, BUNDLE, CERTIFICATE, PUBLIC_KEY,
};
use serde_json::Value;
use std::{
    collections::{BTreeMap, BTreeSet},
    fs,
    path::{Path, PathBuf},
    process::Command,
};

type Result<T> = std::result::Result<T, String>;
type Translations = BTreeMap<String, String>;
const USAGE: [&str; 3] = [
    "NSDownloadsFolderUsageDescription",
    "NSDesktopFolderUsageDescription",
    "NSDocumentsFolderUsageDescription",
];
const FIXED: [&str; 4] = [
    "Contents/Info.plist",
    "Contents/Resources/QuickAttach.icns",
    "Contents/MacOS/QuickAttach",
    "Contents/_CodeSignature/CodeResources",
];

fn require(ok: bool, reason: &str) -> Result<()> {
    if ok {
        Ok(())
    } else {
        Err(reason.to_owned())
    }
}
fn read(path: &Path) -> Result<Vec<u8>> {
    fs::read(path).map_err(|e| format!("Reading {}: {e}", path.display()))
}
fn command(name: &str, args: &[&str], path: &Path) -> Result<String> {
    let result = Command::new(name)
        .args(args)
        .arg(path)
        .output()
        .map_err(|e| format!("{name}: {e}"))?;
    let mut text = String::from_utf8_lossy(&result.stdout).into_owned();
    if name == "/usr/bin/codesign" || !result.status.success() {
        text.push_str(&String::from_utf8_lossy(&result.stderr));
    }
    require(result.status.success(), &format!("{name} failed: {text}"))?;
    Ok(text)
}
fn plist<T: serde::de::DeserializeOwned>(path: &Path) -> Result<T> {
    let value = command("/usr/bin/plutil", &["-convert", "json", "-o", "-"], path)?;
    serde_json::from_str(&value).map_err(|e| format!("Invalid property list: {e}"))
}
fn formats(text: &str) -> Vec<&str> {
    text.match_indices('%')
        .filter_map(|(start, _)| {
            let rest = &text[start..];
            ["%ld", "%@"]
                .into_iter()
                .find(|token| rest.starts_with(*token))
        })
        .collect()
}
fn parity(en: &Translations, zh: &Translations) -> Result<()> {
    require(
        !en.is_empty() && en.keys().eq(zh.keys()),
        "Language keys differ",
    )?;
    for (key, text) in en {
        require(
            key == text && !zh[key].trim().is_empty(),
            &format!("Missing value for {key}"),
        )?;
        require(
            formats(key) == formats(&zh[key]),
            &format!("Format mismatch for {key}"),
        )?;
    }
    Ok(())
}
fn inventory(base: &Path, dir: &Path, expected: &mut BTreeSet<PathBuf>) -> Result<u64> {
    let mut total = 0u64;
    for entry in fs::read_dir(dir).map_err(|e| e.to_string())? {
        let entry = entry.map_err(|e| e.to_string())?;
        let path = entry.path();
        let kind = entry.file_type().map_err(|e| e.to_string())?;
        let relative = path.strip_prefix(base).map_err(|e| e.to_string())?;
        if kind.is_dir() {
            require(
                expected.iter().any(|f| f.starts_with(relative)),
                "Unexpected directory",
            )?;
            total += inventory(base, &path, expected)?;
        } else {
            require(
                kind.is_file() && expected.remove(relative),
                "Unexpected bundle file, link or resource type",
            )?;
            total += entry.metadata().map_err(|e| e.to_string())?.len();
        }
    }
    Ok(total)
}
fn resources(repo: &Path, app: &Path) -> Result<u64> {
    let mut expected: BTreeSet<_> = FIXED.into_iter().map(PathBuf::from).collect();
    let mut localized = Vec::new();
    for language in ["en", "zh-Hans"] {
        for file in ["Localizable.strings", "InfoPlist.strings"] {
            let path = PathBuf::from(format!("Resources/{language}.lproj/{file}"));
            let packaged = Path::new("Contents").join(&path);
            let contents = app.join(&packaged);
            expected.insert(packaged);
            require(
                read(&contents)? == read(&repo.join("platforms/macos").join(path))?,
                "Unexpected language resource",
            )?;
            let values: Translations = plist(&contents)?;
            if file == "Localizable.strings" {
                localized.push(values);
            } else {
                require(
                    values.len() == USAGE.len()
                        && USAGE
                            .iter()
                            .all(|key| values.get(*key).is_some_and(|x| !x.trim().is_empty())),
                    "Missing localized folder usage text",
                )?;
            }
        }
    }
    parity(&localized[0], &localized[1])?;
    println!(
        "Matching English and Simplified Chinese strings: {}",
        localized[0].len()
    );
    for name in ["LICENSE", "THIRD-PARTY-NOTICES.txt"] {
        let file = Path::new("Contents/Resources").join(name);
        require(
            read(&app.join(&file))? == read(&repo.join(name))?,
            "Missing or changed legal notice",
        )?;
        expected.insert(file);
    }
    let total = inventory(app, app, &mut expected)?;
    require(expected.is_empty(), "Missing bundle contents")?;
    if total >= 10 * 1024 * 1024 {
        println!("Note: bundle size reached the 10 MiB reference.")
    }
    Ok(total)
}
fn validate_info(repo: &Path, app: &Path) -> Result<Value> {
    let info: Value = plist(&app.join("Contents/Info.plist"))?;
    let source: Value = plist(&repo.join("platforms/macos/Info.plist"))?;
    require(info == source, "Info.plist differs from this release")?;
    let value = |name: &str| info[name].as_str().unwrap_or_default();
    let key = decode(value(PUBLIC_KEY)).map_err(|_| "Invalid update key")?;
    require(key.len() == 65 && key[0] == 4, "Missing P-256 public key")?;
    let build = value("CFBundleVersion");
    require(
        Version::release(value("CFBundleShortVersionString")).is_some()
            && !build.starts_with('0')
            && build.parse::<i64>().is_ok_and(|v| v > 0)
            && build.bytes().all(|b| b.is_ascii_digit()),
        "Bad stable version or build",
    )?;
    require(
        USAGE.iter().all(|k| !value(k).trim().is_empty()),
        "Missing folder permission text",
    )?;
    Ok(info)
}
fn binary_audit(repo: &Path, binary: &Path) -> Result<String> {
    let executable = read(binary)?;
    let home = std::env::var_os("HOME").ok_or("Missing home directory")?;
    for location in [repo, Path::new(&home)] {
        let needle = location.join("");
        let bytes = needle.as_os_str().as_encoded_bytes();
        require(
            !bytes.is_empty() && !executable.windows(bytes.len()).any(|w| w == bytes),
            "Local path in executable. Check path remapping and debug map.",
        )?;
    }
    let linkage = command("/usr/bin/otool", &["-L"], binary)?;
    for dependency in linkage.lines().skip(1).map(str::trim) {
        require(
            dependency.starts_with("/System/Library/") || dependency.starts_with("/usr/lib/"),
            "Unexpected dependency",
        )?;
    }
    Ok(hex(&digest(&executable).map_err(|_| "Hash failed")?))
}
pub fn run(args: &[String]) -> Result<()> {
    let mut official = false;
    let mut distribution = false;
    let mut path = None;
    for arg in args {
        match arg.as_str() {
            "--distribution" => distribution = true,
            "--official" => official = true,
            "-h" | "--help" => {
                println!("scripts/release-check [--official] [--distribution] [QuickAttach.app]");
                return Ok(());
            }
            name if !name.starts_with('-') && path.is_none() => path = Some(name),
            _ => return Err(format!("Unknown argument: {arg}")),
        }
    }
    let app =
        std::path::absolute(path.unwrap_or("dist/QuickAttach.app")).map_err(|e| e.to_string())?;
    require(
        app.file_name().is_some_and(|n| n == "QuickAttach.app")
            && app.is_dir()
            && !app.is_symlink(),
        "Invalid app",
    )?;
    let repo = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../..")
        .canonicalize()
        .map_err(|e| e.to_string())?;
    let total = resources(&repo, &app)?;
    let info = validate_info(&repo, &app)?;
    let binary = app.join("Contents/MacOS/QuickAttach");
    let hash = binary_audit(&repo, &binary)?;
    command("/usr/bin/codesign", &["--verify", "--strict"], &app)?;
    let signature = command("/usr/bin/codesign", &["-dvv"], &app)?;
    require(
        signature.contains("runtime)")
            && signature
                .lines()
                .any(|l| l == format!("Identifier={BUNDLE}")),
        "Check signing identifier and hardened runtime",
    )?;
    if official {
        let pin = info[CERTIFICATE]
            .as_str()
            .ok_or("Missing certificate pin")?;
        let designated =
            expected_requirement(&app, pin).map_err(|_| "Wrong QuickAttach signing certificate")?;
        let rules = command("/usr/bin/codesign", &["-d", "-r-"], &app)?;
        require(
            rules.lines().any(|line| line == designated),
            "Unexpected designated requirement. Check signing continuity.",
        )?;
        println!("QuickAttach signing certificate and designated requirement verified");
    }
    let archs = command("/usr/bin/lipo", &["-archs"], &binary)?;
    println!(
        "Local checks passed: {} ({}), {total} bytes, {}",
        info["CFBundleShortVersionString"],
        info["CFBundleVersion"],
        archs.trim()
    );
    println!("Executable SHA-256 {hash}");
    if distribution {
        require(
            signature.contains("Authority=Developer ID Application:")
                && signature.contains("Timestamp="),
            "A timestamped Developer ID Application signature is required.",
        )?;
        command("/usr/bin/xcrun", &["stapler", "validate"], &app)?;
        command("/usr/bin/syspolicy_check", &["distribution"], &app)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn translations_require_exact_types_and_order() {
        let en = Translations::from([("File %@ %ld".to_owned(), "File %@ %ld".to_owned())]);
        for (zh, valid) in [
            ("文件 %@ %ld", true),
            ("文件 %ld %@", false),
            ("文件 %@", false),
            ("", false),
        ] {
            assert_eq!(
                parity(
                    &en,
                    &Translations::from([("File %@ %ld".to_owned(), zh.to_owned())])
                )
                .is_ok(),
                valid
            );
        }
    }
}
