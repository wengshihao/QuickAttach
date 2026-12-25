//! The UI may inspect display fields but never supplies manifest values when
//! staging. The signed manifest and update public key remain paired.
use quick_distribution::{self as dist, Error, Identity, Installation, Verified, Version};
use std::{
    ffi::{c_char, CStr, CString},
    path::Path,
    ptr,
};

pub struct Offer {
    signed: Verified,
    public: Vec<u8>,
    version: CString,
    url: CString,
    notes: Option<(CString, CString)>,
}
impl Offer {
    fn load(feed: &[u8], public: &[u8]) -> Option<Self> {
        let signed = Verified::verify(feed, public).ok()?;
        let manifest = signed.manifest();
        let version = CString::new(manifest.version.as_str()).ok()?;
        let url = CString::new(signed.archive_url()).ok()?;
        let notes = manifest.highlights.as_ref().and_then(|notes| {
            Some((
                CString::new(notes.en.as_str()).ok()?,
                CString::new(notes.chinese.as_str()).ok()?,
            ))
        });
        Some(Self {
            signed,
            public: public.to_vec(),
            version,
            url,
            notes,
        })
    }
}

#[repr(C)]
pub struct Details {
    version: *const c_char,
    url: *const c_char,
    english: *const c_char,
    chinese: *const c_char,
    build: i64,
    size: usize,
}
#[no_mangle]
pub unsafe extern "C" fn qa_release_verify(
    bytes: *const u8,
    len: usize,
    key: *const u8,
    key_len: usize,
) -> *mut Offer {
    let (Some(feed), Some(public)) = (
        crate::portable::input(bytes, len),
        crate::portable::input(key, key_len),
    ) else {
        return ptr::null_mut();
    };
    Offer::load(feed, public).map_or(ptr::null_mut(), |offer| Box::into_raw(Box::new(offer)))
}
#[no_mangle]
pub unsafe extern "C" fn qa_release_drop(offer: *mut Offer) {
    if !offer.is_null() {
        drop(Box::from_raw(offer));
    }
}
#[no_mangle]
pub extern "C" fn qa_release_info(offer: &Offer) -> Details {
    let (english, chinese) = offer
        .notes
        .as_ref()
        .map(|(en, zh)| (en.as_ptr(), zh.as_ptr()))
        .unwrap_or((ptr::null(), ptr::null()));
    Details {
        version: offer.version.as_ptr(),
        url: offer.url.as_ptr(),
        english,
        chinese,
        build: offer.signed.manifest().build,
        size: offer.signed.manifest().size,
    }
}
#[no_mangle]
pub unsafe extern "C" fn qa_release_newer(
    offer: &Offer,
    installed: *const c_char,
    build: i64,
    major: u32,
    minor: u32,
    patch: u32,
) -> i8 {
    let Ok(version) = CStr::from_ptr(installed).to_str() else {
        return -1;
    };
    offer
        .signed
        .newer(version, build, Version([major, minor, patch]))
        .map(i8::from)
        .unwrap_or(-1)
}

unsafe fn path<'a>(p: *const c_char) -> dist::Result<&'a Path> {
    CStr::from_ptr(p)
        .to_str()
        .map(Path::new)
        .map_err(|_| Error::Location)
}
#[no_mangle]
pub unsafe extern "C" fn qa_installed(
    path_bytes: *const c_char,
    writable: bool,
    out: &mut Identity,
) -> bool {
    let Ok(path) = path(path_bytes) else {
        return false;
    };
    let id = if writable {
        dist::location(path)
    } else {
        dist::identity(path)
    };
    match id {
        Ok(id) => {
            *out = id;
            true
        }
        Err(_) => false,
    }
}
#[no_mangle]
pub unsafe extern "C" fn qa_install_prepare(
    offer: &Offer,
    app: *const c_char,
    expected: Identity,
    pin: *const c_char,
    archive: *const c_char,
    out: &mut *mut Installation,
) -> u8 {
    let attempt = || {
        let pin = if pin.is_null() {
            None
        } else {
            Some(
                CStr::from_ptr(pin)
                    .to_str()
                    .map_err(|_| Error::Unverified)?,
            )
        };
        Installation::prepare(
            path(app)?,
            expected,
            &offer.signed,
            &offer.public,
            pin,
            path(archive)?,
        )
    };
    match attempt() {
        Ok(transaction) => {
            *out = Box::into_raw(Box::new(transaction));
            0
        }
        Err(Error::Unverified) => 1,
        Err(Error::Location) => 2,
        Err(_) => 3,
    }
}
#[no_mangle]
pub extern "C" fn qa_install_swap(stage: &mut Installation) -> bool {
    stage.swap().is_ok()
}
#[no_mangle]
pub extern "C" fn qa_install_rollback(stage: &mut Installation) -> bool {
    stage.rollback()
}
#[no_mangle]
pub extern "C" fn qa_install_commit(stage: &mut Installation) {
    stage.commit()
}
#[no_mangle]
pub unsafe extern "C" fn qa_install_drop(stage: *mut Installation) {
    drop(Box::from_raw(stage))
}
