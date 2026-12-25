#[cfg(target_os = "macos")]
#[path = "release/audit.rs"]
mod audit;
#[cfg(not(target_os = "macos"))]
fn main() {
    eprintln!("Release tools require macOS");
    std::process::exit(1)
}
#[cfg(target_os = "macos")]
fn main() {
    if let Err(error) = objc2::rc::autoreleasepool(|_| run()) {
        eprintln!("QuickAttach release failed: {error}");
        std::process::exit(1)
    }
}

#[cfg(target_os = "macos")]
fn run() -> Result<(), String> {
    use quick_distribution::{decode, Info, Signer, Verified, CERTIFICATE, PUBLIC_KEY};
    use std::{fs, path::Path};
    let args: Vec<_> = std::env::args().skip(1).collect();
    if args.first().is_some_and(|arg| arg == "--check") {
        return audit::run(&args[1..]);
    }
    let info = Info::read(Path::new("platforms/macos/Info.plist"))
        .map_err(|_| "Missing project Info.plist")?;
    let read =
        |path: &Path| fs::read(path).map_err(|e| format!("Could not read {}: {e}", path.display()));
    if let [flag, folder] = args.as_slice() {
        if flag == "--verify" {
            let folder = Path::new(folder);
            let key = info
                .text(PUBLIC_KEY)
                .and_then(|s| decode(&s))
                .map_err(|_| "Missing public key")?;
            let pin = info
                .text(CERTIFICATE)
                .map_err(|_| "Missing app certificate fingerprint")?;
            let feed = read(&folder.join("QuickAttach-update.json"))?;
            let release = Verified::verify(&feed, &key).map_err(|_| "Unverified update feed")?;
            release
                .validate(&read(&folder.join(release.filename()))?)
                .map_err(|_| "Archive verification failed")?;
            release
                .validate_bundle(&folder.join("unzipped/QuickAttach.app"), &key, Some(&pin))
                .map_err(|_| "Bundle verification failed")?;
            println!("Update accepted by the production manifest, archive and signing checks");
            return Ok(());
        }
    }
    let open = |create| {
        Signer::open(&info, create)
            .map_err(|_| "QuickAttach signing identity unavailable or mismatched")
    };
    match args.as_slice(){
        [opt] if opt=="--public"||opt=="--create"=>println!("{}",open(opt=="--create")?.public_key()),
        [opt] if opt=="--self-test"=>{
            open(false)?.self_test(&info).map_err(|_|"Signing check failed")?;
            println!("PASS Keychain signature matches the application's public key")
        }
        [source,dest] if !source.starts_with('-')=>{
            let version=info.text("CFBundleShortVersionString").map_err(|_|"Missing version")?;
            if quick_distribution::Version::release(&version).is_none(){return Err("Invalid version".into())}
            let notes=read(&Path::new("docs/releases").join(format!("{version}.json")))?;
            let notes:quick_distribution::Highlights=serde_json::from_slice(&notes).map_err(|_|"Missing bilingual update highlights")?;
            if !notes.valid(){return Err("Use single-line highlights in en (1–110) and zh-Hans (1–45)".into())}
            let signed=open(false)?.manifest(&info,Path::new(source),notes).map_err(|_|"Manifest signing or verification failed")?;
            use std::io::Write;
            let path=Path::new(dest);
            let tmp=path.with_extension(format!("{}.tmp",std::process::id()));
            let mut output=fs::File::create_new(&tmp).map_err(|e|e.to_string())?;
            if let Err(error)=output.write_all(&signed).and_then(|_|output.sync_all()).and_then(|_|fs::rename(&tmp,path)){
                let _=fs::remove_file(&tmp);
                return Err(error.to_string())
            }
            println!("Signed and verified QuickAttach {version}")
        }
        _=>return Err("Expected --public, --create, --self-test, --verify <folder> or an archive and output path".into())
    }
    Ok(())
}
