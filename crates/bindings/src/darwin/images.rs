//! ImageIO works on the user's explicit paste only. Serialize lease changes,
//! not decoding. Every filesystem mutation is relative to a checked folder.
//! No data or path survives in the portable engine beyond the lease schema.
use super::files;
use objc2::rc::Retained;
use objc2_foundation::{NSArray, NSData, NSString, NSUUID};
use quick_core::images::{fits, Ledger, Mutation};
use std::{
    ffi::{c_char, c_void, CStr, CString},
    fs::{self, File},
    io::{Read, Write},
    os::{
        fd::{AsRawFd, FromRawFd, OwnedFd},
        unix::{ffi::OsStrExt, fs::DirBuilderExt},
    },
    path::Path,
    ptr::{self, NonNull},
    sync::Mutex,
};
type Raw = *const c_void;
const MANIFEST: &CStr = c"manifest.json";
#[link(name = "ImageIO", kind = "framework")]
unsafe extern "C" {
    fn CGImageSourceCreateWithData(data: Raw, options: Raw) -> Raw;
    fn CGImageSourceCopyPropertiesAtIndex(src: Raw, index: usize, options: Raw) -> Raw;
    fn CGImageSourceCreateImageAtIndex(src: Raw, index: usize, options: Raw) -> Raw;
    fn CGImageDestinationCreateWithData(
        out: *mut c_void,
        kind: Raw,
        count: usize,
        options: Raw,
    ) -> Raw;
    fn CGImageDestinationAddImage(destination: Raw, image: Raw, options: Raw);
    fn CGImageDestinationFinalize(destination: Raw) -> bool;
    static kCGImageSourceShouldCache: Raw;
    static kCGImagePropertyPixelWidth: Raw;
    static kCGImagePropertyPixelHeight: Raw;
}
#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    fn CFRelease(ptr: Raw);
    fn CFDataCreateMutable(allocator: Raw, capacity: isize) -> *mut c_void;
    fn CFDataGetBytePtr(data: Raw) -> *const u8;
    fn CFDataGetLength(data: Raw) -> isize;
    fn CFGetTypeID(ptr: Raw) -> usize;
    fn CFNumberGetTypeID() -> usize;
    fn CFNumberGetValue(n: Raw, kind: isize, result: *mut c_void) -> u8;
    fn CFDictionaryGetValue(dict: Raw, key: Raw) -> Raw;
    fn CFDictionaryCreate(
        allocator: Raw,
        keys: *const Raw,
        values: *const Raw,
        count: isize,
        keys_type: Raw,
        values_type: Raw,
    ) -> Raw;
    static kCFBooleanFalse: Raw;
}

#[derive(Debug, PartialEq, Eq)]
#[repr(u8)]
enum Failure {
    Decode = 1,
    Limit,
    Permission,
    Invalid,
    Unavailable,
}
type Result<T> = std::result::Result<T, Failure>;
struct Owned(NonNull<c_void>);
impl Owned {
    unsafe fn take(raw: Raw) -> Result<Self> {
        NonNull::new(raw.cast_mut())
            .map(Self)
            .ok_or(Failure::Decode)
    }
    fn raw(&self) -> Raw {
        self.0.as_ptr()
    }
}
impl Drop for Owned {
    fn drop(&mut self) {
        unsafe { CFRelease(self.raw()) }
    }
}
struct Png(Owned);
impl Png {
    fn encode(data: &NSData) -> Result<Self> {
        let size = data.length();
        if !fits(size, 1, 1) {
            return Err(Failure::Limit);
        }
        unsafe {
            let none = ptr::null();
            let source = Owned::take(CGImageSourceCreateWithData(
                ptr::from_ref(data).cast(),
                none,
            ))?;
            let options = Owned::take(CFDictionaryCreate(
                none,
                &kCGImageSourceShouldCache,
                &kCFBooleanFalse,
                1,
                none,
                none,
            ))?;
            let props = Owned::take(CGImageSourceCopyPropertiesAtIndex(
                source.raw(),
                0,
                options.raw(),
            ))?;
            let dimension = |key| {
                let value = CFDictionaryGetValue(props.raw(), key);
                if value.is_null() || CFGetTypeID(value) != CFNumberGetTypeID() {
                    return Err(Failure::Decode);
                }
                let mut number = 0i64;
                if CFNumberGetValue(value, 4, ptr::from_mut(&mut number).cast()) == 0 {
                    return Err(Failure::Decode);
                }
                usize::try_from(number).map_err(|_| Failure::Limit)
            };
            if !fits(
                size,
                dimension(kCGImagePropertyPixelWidth)?,
                dimension(kCGImagePropertyPixelHeight)?,
            ) {
                return Err(Failure::Limit);
            }
            let image = Owned::take(CGImageSourceCreateImageAtIndex(source.raw(), 0, none))?;
            let output = Owned::take(CFDataCreateMutable(none, 0))?;
            let kind = NSString::from_str("public.png");
            let destination = Owned::take(CGImageDestinationCreateWithData(
                output.0.as_ptr(),
                Retained::as_ptr(&kind).cast(),
                1,
                none,
            ))?;
            CGImageDestinationAddImage(destination.raw(), image.raw(), none);
            if !CGImageDestinationFinalize(destination.raw()) || CFDataGetLength(output.raw()) <= 0
            {
                return Err(Failure::Decode);
            }
            Ok(Self(output))
        }
    }
    fn bytes(&self) -> &[u8] {
        unsafe {
            std::slice::from_raw_parts(
                CFDataGetBytePtr(self.0.raw()),
                CFDataGetLength(self.0.raw()) as usize,
            )
        }
    }
}

fn unique() -> String {
    NSUUID::UUID().UUIDString().to_string()
}
fn filename(now: f64) -> Result<String> {
    if !now.is_finite() {
        return Err(Failure::Invalid);
    }
    let seconds = now.floor() as libc::time_t;
    let mut date = std::mem::MaybeUninit::uninit();
    let stamp = unsafe {
        if libc::localtime_r(&seconds, date.as_mut_ptr()).is_null() {
            return Err(Failure::Invalid);
        }
        date.assume_init()
    };
    Ok(format!(
        "QuickAttach-{:04}{:02}{:02}-{:02}{:02}{:02}-{}.png",
        stamp.tm_year + 1900,
        stamp.tm_mon + 1,
        stamp.tm_mday,
        stamp.tm_hour,
        stamp.tm_min,
        stamp.tm_sec,
        &unique()[..12]
    ))
}

struct Directory(OwnedFd);
impl Directory {
    fn open(path: &CStr, create: bool) -> Result<Self> {
        let path_str = Path::new(std::ffi::OsStr::from_bytes(path.to_bytes()));
        if !path_str.is_absolute() || path_str.parent().is_none() {
            return Err(Failure::Permission);
        }
        if create {
            fs::DirBuilder::new()
                .mode(0o700)
                .recursive(true)
                .create(path_str)
                .map_err(|_| Failure::Permission)?;
        }
        files::directory(path).map(Self).ok_or(Failure::Permission)
    }
    fn load(&self) -> Option<Ledger> {
        let id = unsafe {
            libc::openat(
                self.0.as_raw_fd(),
                MANIFEST.as_ptr(),
                libc::O_RDONLY | libc::O_CLOEXEC | libc::O_NOFOLLOW | libc::O_NONBLOCK,
            )
        };
        if id < 0 {
            return None;
        }
        let mut file = unsafe { File::from_raw_fd(id) };
        if !file.metadata().ok()?.is_file() {
            return None;
        }
        let mut data = Vec::new();
        file.read_to_end(&mut data).ok()?;
        Some(Ledger::load(&data))
    }
    /// Exclusive staging prevents a link or stale temporary name from
    /// redirecting the writer. PNG names are published without replacement.
    fn write(&self, name: &CStr, bytes: &[u8], replace: bool) -> Result<String> {
        let dir = self.0.as_raw_fd();
        let stage = CString::new(format!(".{}", unique())).unwrap();
        let flags =
            libc::O_WRONLY | libc::O_CREAT | libc::O_EXCL | libc::O_CLOEXEC | libc::O_NOFOLLOW;
        let raw = unsafe { libc::openat(dir, stage.as_ptr(), flags, 0o600 as libc::c_int) };
        if raw < 0 {
            return Err(Failure::Permission);
        }
        let mut file = unsafe { File::from_raw_fd(raw) };
        let mut commit = || {
            file.write_all(bytes).map_err(|_| Failure::Permission)?;
            let identity = files::descriptor_identity(raw).ok_or(Failure::Permission)?;
            let status = unsafe {
                if replace {
                    libc::renameat(dir, stage.as_ptr(), dir, name.as_ptr())
                } else {
                    libc::renameatx_np(dir, stage.as_ptr(), dir, name.as_ptr(), libc::RENAME_EXCL)
                }
            };
            if status != 0 {
                return Err(Failure::Permission);
            }
            Ok(identity)
        };
        let result = commit();
        if result.is_err() {
            unsafe {
                libc::unlinkat(dir, stage.as_ptr(), 0);
            }
        }
        result
    }
    fn save(&self, bytes: &[u8]) -> bool {
        self.write(MANIFEST, bytes, true).is_ok()
    }
}

pub struct Store {
    folder: CString,
    ledger: Mutex<Ledger>,
}
impl Store {
    fn open(folder: &CStr) -> Self {
        let ledger = Directory::open(folder, false)
            .ok()
            .and_then(|dir| dir.load())
            .unwrap_or_default();
        Store {
            folder: folder.into(),
            ledger: Mutex::new(ledger),
        }
    }
    fn make(&self, pixels: &NSData, now: f64) -> Result<String> {
        let png = Png::encode(pixels)?;
        let name = filename(now)?;
        let mut ledger = self.ledger.lock().map_err(|_| Failure::Unavailable)?;
        let dir = Directory::open(&self.folder, true)?;
        let key = dir.write(&CString::new(name.as_bytes()).unwrap(), png.bytes(), false)?;
        if ledger.append(&name, &key, now, |bytes| dir.save(bytes)) != Mutation::Saved {
            files::retire(&dir.0, &name, &key);
            return Err(Failure::Permission);
        }
        Ok(name)
    }
    fn extend(&self, key: &str, now: f64) -> Result<()> {
        let mut ledger = self.ledger.lock().map_err(|_| Failure::Unavailable)?;
        let dir = Directory::open(&self.folder, false)?;
        match ledger.extend(key, now, |bytes| dir.save(bytes)) {
            Mutation::Saved => Ok(()),
            Mutation::Unavailable => Err(Failure::Unavailable),
            Mutation::WriteFailed => Err(Failure::Permission),
        }
    }
    fn clean(&self, busy: &[String], now: f64) {
        let Ok(mut ledger) = self.ledger.lock() else {
            return;
        };
        let Ok(dir) = Directory::open(&self.folder, false) else {
            return;
        };
        ledger.clean(
            now,
            |name, key| !busy.iter().any(|k| k == key) && files::retire(&dir.0, name, key),
            |bytes| dir.save(bytes),
        )
    }
}
#[no_mangle]
pub unsafe extern "C" fn qa_images_open(path: *const c_char) -> *mut Store {
    Box::into_raw(Box::new(Store::open(CStr::from_ptr(path))))
}
#[no_mangle]
pub unsafe extern "C" fn qa_images_destroy(value: *mut Store) {
    drop(Box::from_raw(value))
}
#[no_mangle]
pub extern "C" fn qa_images_make(
    store: &Store,
    data: &NSData,
    now: f64,
    error: &mut u8,
) -> *mut NSString {
    match store.make(data, now) {
        Ok(name) => Retained::into_raw(NSString::from_str(&name)),
        Err(issue) => {
            *error = issue as u8;
            ptr::null_mut()
        }
    }
}
#[no_mangle]
pub unsafe extern "C" fn qa_images_extend(store: &Store, key: *const c_char, now: f64) -> u8 {
    let Ok(key) = CStr::from_ptr(key).to_str() else {
        return Failure::Invalid as u8;
    };
    store.extend(key, now).map_or_else(|e| e as u8, |_| 0)
}
#[no_mangle]
pub extern "C" fn qa_images_clean(store: &Store, busy: &NSArray<NSString>, now: f64) {
    let keys = (0..busy.count())
        .map(|i| busy.objectAtIndex(i).to_string())
        .collect::<Vec<_>>();
    store.clean(&keys, now);
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::symlink;
    struct Sandbox(std::path::PathBuf);
    impl Drop for Sandbox {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }
    #[test]
    fn retained_png_survives_restart_and_cleanup_does_not_follow_links() {
        objc2::rc::autoreleasepool(|_| {
            assert!(!fits(1, 1, 40_000_001));
            assert!(!fits(1, usize::MAX, usize::MAX));
            assert!(!fits(67_108_865, 1, 1));
            let path = std::env::temp_dir().join(format!("quickattach-png-{}", unique()));
            fs::create_dir(&path).unwrap();
            let temp = Sandbox(path);
            let dir = &temp.0;
            let folder = CString::new(dir.as_os_str().as_bytes()).unwrap();
            let store = Store::open(&folder);
            assert!(matches!(
                store.make(&NSData::with_bytes(&[0]), 0.),
                Err(Failure::Decode)
            ));
            // One opaque pixel, intentionally independent of the fixture generator.
            let png=quick_distribution::decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=").unwrap();
            let pixels = NSData::with_bytes(&png);
            let make = || dir.join(store.make(&pixels, 0.).ok().unwrap());
            let first = make();
            let second = make();
            let key = |p: &std::path::Path| {
                files::descriptor_identity(File::open(p).unwrap().as_raw_fd()).unwrap()
            };
            let id = key(&first);
            assert_ne!(id, key(&second));
            assert!(store.extend(&id, 80_000.).is_ok());
            fs::remove_file(&second).unwrap();
            let outside = dir.join("outside.png");
            fs::write(&outside, &png).unwrap();
            symlink(&outside, &second).unwrap();
            drop(store);
            let loaded = Store::open(&folder);
            loaded.clean(&[], 86_401.);
            assert!(first.exists());
            loaded.clean(&[id], 180_000.);
            assert!(first.exists());
            loaded.clean(&[], 180_001.);
            assert!(!first.exists());
            assert!(second.is_symlink());
            assert_eq!(fs::read(outside).unwrap(), png);
        })
    }
}
