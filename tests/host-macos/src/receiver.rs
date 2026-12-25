//! Receive actual NSPasteboardTypeFileURL data as a destination would.
//! Resolve sample identities by content, never by display name.
use objc2::{msg_send, rc::Retained, runtime::ProtocolObject};
use objc2_app_kit::{NSPasteboard, NSPasteboardTypeFileURL};
use objc2_foundation::{NSArray, NSPoint, NSRect, NSSize, NSString, NSURL};
use quick_distribution::{digest, hex};
use std::{
    collections::HashMap,
    ffi::{c_void, OsStr},
    fs,
    path::{Path, PathBuf},
    ptr,
};

pub struct Receiver {
    pub corpus: PathBuf,
    known: HashMap<String, String>,
}
fn one_url(board: &NSPasteboard) -> Option<Retained<NSURL>> {
    let items = board.pasteboardItems()?;
    if items.count() != 1 {
        return None;
    }
    let encoded = items
        .firstObject()?
        .stringForType(unsafe { NSPasteboardTypeFileURL })?;
    let url = NSURL::URLWithString(&encoded)?;
    if !url.isFileURL()
        || url.hasDirectoryPath()
        || url
            .host()
            .is_some_and(|h| !matches!(h.to_string().as_str(), "" | "localhost"))
    {
        return None;
    }
    Some(url)
}
pub fn url(path: &Path, folder: bool) -> Retained<NSURL> {
    NSURL::fileURLWithPath_isDirectory(
        &NSString::from_str(path.to_str().expect("UTF-8 fixture name")),
        folder,
    )
}
impl Receiver {
    pub fn new(corpus: PathBuf) -> Self {
        let known = fs::read(corpus.join("known.json"))
            .ok()
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default();
        Self { corpus, known }
    }
    fn describe(&self, url: &NSURL) -> Option<(String, bool)> {
        if url.hasDirectoryPath() {
            return Some(("目录".into(), false));
        }
        let path = url.path()?.to_string();
        let stat = fs::metadata(&path).ok()?;
        if !stat.is_file() || stat.len() >= 64 * 1024 * 1024 {
            return None;
        }
        let data = fs::read(path).ok()?;
        let hash = hex(&digest(&data).ok()?);
        let tag = self.known.get(&hash);
        Some((
            format!(
                "{} · {} B · {}",
                tag.map_or("未知", String::as_str),
                data.len(),
                &hash[..12]
            ),
            tag.is_some(),
        ))
    }
    pub fn inspect(&self, urls: &NSArray<NSURL>, route: &str) -> (String, bool) {
        let mut success = urls.count() == 1;
        let mut items = vec![];
        for i in 0..urls.count() {
            let (text, known) = self
                .describe(&urls.objectAtIndex(i))
                .unwrap_or_else(|| ("拒绝".to_string(), false));
            success &= known;
            items.push(text);
        }
        (format!("{route}　{}", items.join("\n")), success)
    }
    pub fn accept(&self, board: &NSPasteboard, pdf: bool, route: &str) -> (String, bool) {
        let Some(file) = one_url(board) else {
            return ("拒绝 · 仅接收单个本地文件".into(), false);
        };
        if pdf
            && !file
                .pathExtension()
                .is_some_and(|ext| ext.to_string().eq_ignore_ascii_case("pdf"))
        {
            return ("拒绝 · 此区域仅接收 PDF".into(), false);
        }
        self.inspect(&NSArray::from_slice(&[&*file]), route)
    }
    pub fn check_urls(&self) {
        let board = NSPasteboard::pasteboardWithUniqueName();
        let a = url(&self.corpus.join("Downloads/报价 单.pdf"), false);
        let b = url(&self.corpus.join("Exports/报价 单.pdf"), false);
        let image = url(&self.corpus.join("Exports/蓝色 图片.png"), false);
        let test = |files: &[&NSURL], pdf| {
            board.clearContents();
            let writers: Vec<_> = files.iter().map(|f| ProtocolObject::from_ref(*f)).collect();
            assert!(board.writeObjects(&NSArray::from_slice(&writers)));
            let (message, ok) = self.accept(&board, pdf, "URL 核验");
            println!("{message}");
            (message, ok)
        };
        for (item, tag) in [(&*a, "D01"), (&*b, "E13")] {
            let (info, accepted) = test(&[item], false);
            assert!(accepted && info.contains(tag))
        }
        assert!(!test(&[&a, &b], false).1);
        println!("PASS multi-file rejection");
        assert!(!test(&[&image], true).1);
        println!("PASS PNG rejection in PDF-only mode");
        unsafe {
            let _: () = msg_send![&*board, releaseGlobally];
        }
    }
    pub fn delayed(&self, name: &OsStr, folder: &Path) {
        let board = NSPasteboard::pasteboardWithName(&NSString::from_str(name.to_str().unwrap()));
        std::thread::sleep(std::time::Duration::from_secs(1));
        let file = one_url(&board).expect("one delayed file URL");
        assert!(file
            .lastPathComponent()
            .is_some_and(|s| s.to_string().starts_with("QuickAttach-")));
        let resolved = PathBuf::from(file.path().unwrap().to_string())
            .canonicalize()
            .unwrap();
        assert_eq!(
            resolved.parent(),
            Some(folder.canonicalize().unwrap().as_path())
        );
        let original = url(&self.corpus.join("Exports/蓝色 图片.png"), false);
        let reference = pixels(&original).expect("original PNG");
        assert!(pixels(&file).is_some_and(|v| v == reference));
        println!("PASS cross-process delayed read, all 480x300 pixels identical");
    }
}

// ImageIO can change metadata and compression. Compare all sRGB pixels.
type Raw = *const c_void;
#[link(name = "CoreGraphics", kind = "framework")]
unsafe extern "C" {
    fn CGImageGetWidth(image: Raw) -> usize;
    fn CGImageGetHeight(image: Raw) -> usize;
    fn CGColorSpaceCreateWithName(name: Raw) -> Raw;
    static kCGColorSpaceSRGB: Raw;
    fn CGBitmapContextCreate(
        buffer: *mut u8,
        w: usize,
        h: usize,
        bpc: usize,
        row: usize,
        color: Raw,
        flags: u32,
    ) -> Raw;
    fn CGContextDrawImage(ctx: Raw, rect: NSRect, image: Raw);
}
#[link(name = "ImageIO", kind = "framework")]
unsafe extern "C" {
    fn CGImageSourceCreateWithURL(url: Raw, options: Raw) -> Raw;
    fn CGImageSourceGetType(src: Raw) -> Raw;
    fn CGImageSourceCreateImageAtIndex(src: Raw, index: usize, opts: Raw) -> Raw;
}
#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    fn CFRelease(object: Raw);
    fn CFEqual(lhs: Raw, rhs: Raw) -> u8;
}
struct Object(Raw);
impl Object {
    unsafe fn take(p: Raw) -> Option<Self> {
        (!p.is_null()).then_some(Self(p))
    }
}
impl Drop for Object {
    fn drop(&mut self) {
        if !self.0.is_null() {
            unsafe { CFRelease(self.0) }
        }
    }
}
fn pixels(url: &NSURL) -> Option<Vec<u8>> {
    unsafe {
        let source = Object::take(CGImageSourceCreateWithURL(
            ptr::from_ref(url).cast(),
            ptr::null(),
        ))?;
        let kind = CGImageSourceGetType(source.0);
        let png = NSString::from_str("public.png");
        if kind.is_null() || CFEqual(kind, Retained::as_ptr(&png).cast()) == 0 {
            return None;
        }
        let image = Object::take(CGImageSourceCreateImageAtIndex(source.0, 0, ptr::null()))?;
        if CGImageGetWidth(image.0) != 480 || CGImageGetHeight(image.0) != 300 {
            return None;
        }
        let space = Object::take(CGColorSpaceCreateWithName(kCGColorSpaceSRGB))?;
        let mut data = vec![0; 1920 * 300];
        let ctx = Object::take(CGBitmapContextCreate(
            data.as_mut_ptr(),
            480,
            300,
            8,
            1920,
            space.0,
            1,
        ))?;
        CGContextDrawImage(
            ctx.0,
            NSRect::new(NSPoint::ZERO, NSSize::new(480., 300.)),
            image.0,
        );
        drop(ctx);
        Some(data)
    }
}
