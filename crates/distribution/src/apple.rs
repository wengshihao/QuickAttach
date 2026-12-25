//! Security.framework retains the private key. The application uses only public
//! key verification and native static-code checks, never a shell command.
use crate::*;
use objc2::AnyThread;
use objc2_foundation::{NSData, NSString, NSURL};
use std::{
    ffi::c_void,
    path::Path,
    ptr::{self, NonNull},
};

type Raw = *const c_void;
#[link(name = "Security", kind = "framework")]
unsafe extern "C" {
    static kSecAttrKeyTypeECSECPrimeRandom: Raw;
    static kSecAttrKeyType: Raw;
    static kSecAttrKeyClass: Raw;
    static kSecAttrKeyClassPublic: Raw;
    static kSecKeyAlgorithmECDSASignatureMessageX962SHA256: Raw;
    static kSecCodeInfoCertificates: Raw;
    fn SecKeyCreateWithData(data: Raw, attributes: Raw, error: *mut Raw) -> Raw;
    fn SecKeyVerifySignature(
        key: Raw,
        algorithm: Raw,
        data: Raw,
        signature: Raw,
        error: *mut Raw,
    ) -> u8;
    fn SecStaticCodeCreateWithPath(path: Raw, flags: u32, result: *mut Raw) -> i32;
    fn SecStaticCodeCheckValidity(code: Raw, flags: u32, requirement: Raw) -> i32;
    fn SecCodeCopySigningInformation(code: Raw, flags: u32, out: *mut Raw) -> i32;
    fn SecCertificateCopyData(cert: Raw) -> Raw;
}
#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    fn CFGetTypeID(value: Raw) -> usize;
    fn CFDictionaryGetTypeID() -> usize;
    fn CFStringGetTypeID() -> usize;
    fn CFArrayGetTypeID() -> usize;
    fn CFArrayGetCount(value: Raw) -> isize;
    fn CFArrayGetValueAtIndex(value: Raw, index: isize) -> Raw;
    fn CFDictionaryGetValue(value: Raw, key: Raw) -> Raw;
    fn CFPropertyListCreateWithData(
        alloc: Raw,
        data: Raw,
        options: usize,
        format: *mut isize,
        error: *mut Raw,
    ) -> Raw;
    fn CFDictionaryCreate(
        alloc: Raw,
        keys: *const Raw,
        values: *const Raw,
        count: isize,
        key_callbacks: Raw,
        value_callbacks: Raw,
    ) -> Raw;
    fn CFRelease(value: Raw);
    static kCFTypeDictionaryKeyCallBacks: u8;
    static kCFTypeDictionaryValueCallBacks: u8;
}
unsafe extern "C" {
    fn CC_SHA256(data: *const u8, length: u32, out: *mut u8) -> *mut u8;
}
fn raw<T>(object: &T) -> Raw {
    (object as *const T).cast()
}

struct Owned(NonNull<c_void>);
impl Owned {
    unsafe fn take(ptr: Raw) -> Result<Self> {
        NonNull::new(ptr.cast_mut())
            .map(Self)
            .ok_or(Error::Unverified)
    }
    fn get(&self) -> Raw {
        self.0.as_ptr()
    }
    unsafe fn out(call: impl FnOnce(*mut Raw) -> i32) -> Result<Self> {
        let mut value = ptr::null();
        if call(&mut value) != 0 {
            return Err(Error::Unverified);
        }
        Self::take(value)
    }
    unsafe fn dictionary(entries: &[(Raw, Raw)]) -> Result<Self> {
        let (keys, values): (Vec<_>, Vec<_>) = entries.iter().copied().unzip();
        Self::take(CFDictionaryCreate(
            ptr::null(),
            keys.as_ptr(),
            values.as_ptr(),
            keys.len() as isize,
            raw(&kCFTypeDictionaryKeyCallBacks),
            raw(&kCFTypeDictionaryValueCallBacks),
        ))
    }
    unsafe fn data(&self) -> Vec<u8> {
        (&*self.get().cast::<NSData>()).to_vec()
    }
}
impl Drop for Owned {
    fn drop(&mut self) {
        unsafe { CFRelease(self.get()) }
    }
}

pub fn decode(value: &str) -> Result<Vec<u8>> {
    NSData::initWithBase64EncodedString_options(
        NSData::alloc(),
        &NSString::from_str(value),
        objc2_foundation::NSDataBase64DecodingOptions::empty(),
    )
    .map(|data| data.to_vec())
    .ok_or(Error::Unverified)
}
pub fn encode(data: &[u8]) -> String {
    NSData::with_bytes(data)
        .base64EncodedStringWithOptions(objc2_foundation::NSDataBase64EncodingOptions::empty())
        .to_string()
}
pub fn digest(data: &[u8]) -> Result<[u8; 32]> {
    let len = u32::try_from(data.len()).map_err(|_| Error::Unverified)?;
    let mut out = [0u8; 32];
    unsafe {
        CC_SHA256(data.as_ptr(), len, out.as_mut_ptr());
    }
    Ok(out)
}
pub fn hex(bytes: &[u8]) -> String {
    use std::fmt::Write;
    let mut text = String::with_capacity(2 * bytes.len());
    for b in bytes {
        let _ = write!(text, "{b:02x}");
    }
    text
}

pub struct Info(Owned);
impl Info {
    pub fn read(path: &Path) -> Result<Self> {
        let bytes = std::fs::read(path).map_err(|_| Error::Unverified)?;
        let data = NSData::with_bytes(&bytes);
        unsafe {
            let plist = Owned::take(CFPropertyListCreateWithData(
                ptr::null(),
                raw(&*data),
                0,
                ptr::null_mut(),
                ptr::null_mut(),
            ))?;
            if CFGetTypeID(plist.get()) != CFDictionaryGetTypeID() {
                return Err(Error::Unverified);
            }
            Ok(Self(plist))
        }
    }
    pub fn text(&self, key: &str) -> Result<String> {
        unsafe {
            let value = CFDictionaryGetValue(self.0.get(), raw(&*NSString::from_str(key)));
            if value.is_null() || CFGetTypeID(value) != CFStringGetTypeID() {
                return Err(Error::Unverified);
            }
            Ok((&*value.cast::<NSString>()).to_string())
        }
    }
}

fn verify_signature(key: &[u8], payload: &[u8], signature: &[u8]) -> Result<()> {
    if key.len() != 65 || key.first() != Some(&4) {
        return Err(Error::Unverified);
    }
    let key_data = NSData::with_bytes(key);
    let bytes = NSData::with_bytes(payload);
    let der = NSData::with_bytes(signature);
    unsafe {
        let attributes = Owned::dictionary(&[
            (kSecAttrKeyType, kSecAttrKeyTypeECSECPrimeRandom),
            (kSecAttrKeyClass, kSecAttrKeyClassPublic),
        ])?;
        let public = Owned::take(SecKeyCreateWithData(
            raw(&*key_data),
            attributes.get(),
            ptr::null_mut(),
        ))?;
        if SecKeyVerifySignature(
            public.get(),
            kSecKeyAlgorithmECDSASignatureMessageX962SHA256,
            raw(&*bytes),
            raw(&*der),
            ptr::null_mut(),
        ) == 0
        {
            return Err(Error::Unverified);
        }
    }
    Ok(())
}

impl Highlights {
    pub fn valid(&self) -> bool {
        use objc2_foundation::NSCharacterSet;
        fn fits(value: &str, max: usize) -> bool {
            if value.is_empty() || value.trim() != value || value.contains(['\u{2028}', '\u{2029}'])
            {
                return false;
            }
            let controls = NSCharacterSet::controlCharacterSet();
            if value
                .chars()
                .any(|c| controls.longCharacterIsMember(c as u32))
            {
                return false;
            }
            let text = NSString::from_str(value);
            let mut start = 0;
            for _ in 0..max {
                start = text.rangeOfComposedCharacterSequenceAtIndex(start).end();
                if start >= text.length() {
                    return true;
                }
            }
            false
        }
        fits(&self.en, 110) && fits(&self.chinese, 45)
    }
}

impl Verified {
    pub fn verify(feed: &[u8], key: &[u8]) -> Result<Self> {
        if feed.len() > MAX_FEED {
            return Err(Error::Unverified);
        }
        let envelope: Envelope = serde_json::from_slice(feed).map_err(|_| Error::Unverified)?;
        let data = decode(&envelope.payload)?;
        let signature = decode(&envelope.signature)?;
        verify_signature(key, &data, &signature)?;
        let mut manifest = Manifest::parse(&data, BUNDLE)?;
        if decode(&manifest.sha256)?.len() != 32 {
            return Err(Error::Unverified);
        }
        manifest.highlights = manifest.highlights.filter(Highlights::valid);
        Ok(Self(manifest))
    }
    pub fn validate(&self, bytes: &[u8]) -> Result<()> {
        if bytes.len() != self.0.size || digest(bytes)?.as_slice() != decode(&self.0.sha256)? {
            return Err(Error::Unverified);
        }
        Ok(())
    }
    pub fn validate_bundle(&self, path: &Path, key: &[u8], pin: Option<&str>) -> Result<()> {
        let info = Info::read(&path.join("Contents/Info.plist"))?;
        let release = &self.0;
        let build = release.build.to_string();
        let public = encode(key);
        for (name, expected) in [
            ("CFBundleIdentifier", &*release.bundle),
            ("CFBundleExecutable", "QuickAttach"),
            ("CFBundleShortVersionString", &*release.version),
            ("CFBundleVersion", &build),
            ("LSMinimumSystemVersion", &*release.minimum_os),
            (PUBLIC_KEY, &public),
        ] {
            if info.text(name)? != expected {
                return Err(Error::Unverified);
            }
        }
        let code = checked_code(path)?;
        #[cfg(feature = "test-agent")]
        if release.bundle == "app.quickattach.updatecheck" && pin.is_none() {
            return Ok(());
        }
        let pin = pin.ok_or(Error::Unverified)?;
        if info.text(CERTIFICATE)? != pin {
            return Err(Error::Unverified);
        }
        signing_leaf(&code, pin).map(|_| ())
    }
}

fn checked_code(path: &Path) -> Result<Owned> {
    let url = NSURL::fileURLWithPath_isDirectory(
        &NSString::from_str(path.to_str().ok_or(Error::Location)?),
        true,
    );
    unsafe {
        let code = Owned::out(|out| SecStaticCodeCreateWithPath(raw(&*url), 0, out))?;
        // SecStaticCode.h: kSecCSCheckAllArchitectures | kSecCSStrictValidate.
        if SecStaticCodeCheckValidity(code.get(), 1 | 16, ptr::null()) != 0 {
            return Err(Error::Unverified);
        }
        Ok(code)
    }
}

fn signing_leaf(code: &Owned, pin: &str) -> Result<Vec<u8>> {
    let leaf = unsafe {
        let signing = Owned::out(|out| SecCodeCopySigningInformation(code.get(), 2, out))?;
        let chain = CFDictionaryGetValue(signing.get(), kSecCodeInfoCertificates);
        if chain.is_null()
            || CFGetTypeID(chain) != CFArrayGetTypeID()
            || CFArrayGetCount(chain) == 0
        {
            return Err(Error::Unverified);
        }
        let der = Owned::take(SecCertificateCopyData(CFArrayGetValueAtIndex(chain, 0)))?;
        der.data()
    };
    if hex(&digest(&leaf)?) != pin {
        return Err(Error::Unverified);
    }
    Ok(leaf)
}

/// Apple prints the SHA-1 fingerprint of the certificate in the designated
/// requirement. The actual trust check above always uses the pinned SHA-256.
#[cfg(feature = "maintainer")]
pub fn expected_requirement(path: &Path, pin: &str) -> Result<String> {
    unsafe extern "C" {
        fn CC_SHA1(data: *const u8, length: u32, out: *mut u8) -> *mut u8;
    }
    let leaf = signing_leaf(&checked_code(path)?, pin)?;
    let mut fingerprint = [0u8; 20];
    unsafe {
        CC_SHA1(
            leaf.as_ptr(),
            leaf.len().try_into().map_err(|_| Error::Unverified)?,
            fingerprint.as_mut_ptr(),
        );
    }
    Ok(format!(
        r#"designated => identifier "{BUNDLE}" and certificate leaf = H"{}""#,
        hex(&fingerprint)
    ))
}

#[cfg(feature = "maintainer")]
pub(crate) mod signing;

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn highlights_use_grapheme_limits_and_exclude_control_characters() {
        objc2::rc::autoreleasepool(|_| {
            let ok = |en: &str, zh: &str| {
                Highlights {
                    en: en.into(),
                    chinese: zh.into(),
                }
                .valid()
            };
            assert!(ok("Faster browsing", "打开更快"));
            assert!(ok(&"a\u{301}".repeat(110), &"文".repeat(45)));
            assert!(!ok("", "推荐"));
            assert!(!ok("Two\nlines", "推荐"));
            assert!(!ok("One line", &"字".repeat(46)));
            assert!(!ok(" Hidden", "推荐"));
            assert!(!ok("Hidden", "推荐\u{200b}"));
        })
    }
}
