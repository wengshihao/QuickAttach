//! Native filesystem boundary. No process-global directory changes, open
//! descriptors in snapshots, or reads of candidate contents. Both the single
//! and bulk paths use the same Darwin timestamps and exclusion flags.
use super::scan::{nanos, Attributes, DiskStamp, Scan};
use quick_core::index::Identity;
use std::{
    ffi::{c_char, CStr, CString},
    mem::MaybeUninit,
    os::fd::{AsRawFd, FromRawFd, OwnedFd},
};

const ATTR_CMN_ERROR: u32 = 0x2000_0000; // sys/attr.h
const SF_DATALESS: u32 = 0x4000_0000; // sys/stat.h
const EXCLUDE: u32 = libc::UF_HIDDEN | SF_DATALESS;
const ATTRS: Attributes = Attributes {
    common: libc::ATTR_CMN_RETURNED_ATTRS
        | ATTR_CMN_ERROR
        | libc::ATTR_CMN_NAME
        | libc::ATTR_CMN_DEVID
        | libc::ATTR_CMN_OBJTYPE
        | libc::ATTR_CMN_CRTIME
        | libc::ATTR_CMN_MODTIME
        | libc::ATTR_CMN_CHGTIME
        | libc::ATTR_CMN_FLAGS
        | libc::ATTR_CMN_USERACCESS
        | libc::ATTR_CMN_FILEID,
    length: libc::ATTR_FILE_DATALENGTH,
    excluded: EXCLUDE,
    read_mask: libc::R_OK as u32,
};

fn identity(s: &libc::stat) -> Option<Identity> {
    Some(Identity {
        device: s.st_dev,
        inode: s.st_ino,
        birth: s.st_birthtime,
        birth_ns: nanos(s.st_birthtime_nsec)?,
    })
}

fn inspect(read: impl FnOnce(*mut libc::stat) -> i32) -> Option<libc::stat> {
    let mut out = MaybeUninit::uninit();
    if read(out.as_mut_ptr()) != 0 {
        return None;
    }
    // All callers use stat-family system calls which initialize the result
    // on success. Never inspect an uninitialized or failed result.
    Some(unsafe { out.assume_init() })
}

pub(super) fn read(path: &CStr, directory: bool) -> Option<DiskStamp> {
    let info = inspect(|p| unsafe { libc::lstat(path.as_ptr(), p) })?;
    let value = stamp(info, directory)?;
    (unsafe { libc::access(path.as_ptr(), libc::R_OK) } == 0).then_some(value)
}
fn stamp(info: libc::stat, directory: bool) -> Option<DiskStamp> {
    let kind = if directory {
        libc::S_IFDIR
    } else {
        libc::S_IFREG
    };
    if info.st_mode & libc::S_IFMT != kind || info.st_flags & EXCLUDE != 0 {
        return None;
    }
    let modified_ns = nanos(info.st_mtime_nsec)?;
    Some(DiskStamp {
        identity: identity(&info)?,
        size: info.st_size,
        modified: info
            .st_mtime
            .checked_mul(1000)?
            .checked_add(i64::from(modified_ns / 1_000_000))?,
        changed: info.st_ctime,
        modified_ns,
        changed_ns: nanos(info.st_ctime_nsec)?,
    })
}

pub(super) fn directory(path: &CStr) -> Option<OwnedFd> {
    let flags = libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC;
    let fd = unsafe { libc::open(path.as_ptr(), flags) };
    (fd >= 0).then(|| unsafe { OwnedFd::from_raw_fd(fd) })
}

pub(super) fn readable_directory(path: &CStr) -> Option<Identity> {
    use std::os::fd::IntoRawFd;
    let file = directory(path)?;
    let fd = file.as_raw_fd();
    let opened = inspect(|p| unsafe { libc::fstat(fd, p) })?;
    let stream = std::ptr::NonNull::new(unsafe { libc::fdopendir(fd) })?;
    // A successful fdopendir transfers ownership of fd to closedir.
    let _ = file.into_raw_fd();
    let readable = unsafe {
        *libc::__error() = 0;
        let ok = !libc::readdir(stream.as_ptr()).is_null() || *libc::__error() == 0;
        libc::closedir(stream.as_ptr());
        ok
    };
    if !readable {
        return None;
    }
    identity(&opened)
}

/// # Safety
/// The original path is NUL-terminated. Out points at one writable stamp.
#[no_mangle]
pub unsafe extern "C" fn qa_disk_stamp(
    path: *const c_char,
    folder: bool,
    out: *mut DiskStamp,
) -> bool {
    if path.is_null() || out.is_null() {
        return false;
    }
    let Some(stamp) = read(CStr::from_ptr(path), folder) else {
        return false;
    };
    out.write(stamp);
    true
}

#[no_mangle]
pub extern "C" fn qa_stamp_equal(a: DiskStamp, b: DiskStamp, content: bool) -> bool {
    if !content {
        return a == b;
    }
    a.identity == b.identity
        && a.size == b.size
        && a.modified == b.modified
        && a.modified_ns == b.modified_ns
}

pub(super) fn enumerate(
    scan: &mut Scan,
    parent: usize,
    path: &CStr,
    expected: Identity,
    mut cancelled: impl FnMut() -> bool,
) -> bool {
    let Some(fd) = directory(path) else {
        return false;
    };
    let observed = inspect(|p| unsafe { libc::fstat(fd.as_raw_fd(), p) });
    if observed.as_ref().and_then(identity) != Some(expected) {
        return false;
    }
    let mut attrs = libc::attrlist {
        bitmapcount: libc::ATTR_BIT_MAP_COUNT,
        reserved: 0,
        commonattr: ATTRS.common,
        volattr: 0,
        dirattr: 0,
        fileattr: ATTRS.length,
        forkattr: 0,
    };
    scan.folder(parent, ATTRS, |buf| {
        if cancelled() {
            return -1;
        }
        unsafe {
            libc::getattrlistbulk(
                fd.as_raw_fd(),
                (&raw mut attrs).cast(),
                buf.as_mut_ptr().cast(),
                buf.len(),
                libc::FSOPT_PACK_INVAL_ATTRS.into(),
            ) as isize
        }
    })
}

pub(super) fn retire(folder: &OwnedFd, name: &str, key: &str) -> bool {
    if name.is_empty() || name.contains('/') || name == "." || name == ".." {
        return false;
    }
    let Ok(name) = CString::new(name) else {
        return false;
    };
    let descriptor = folder.as_raw_fd();
    let Some(info) = inspect(|p| unsafe {
        libc::fstatat(descriptor, name.as_ptr(), p, libc::AT_SYMLINK_NOFOLLOW)
    }) else {
        return std::io::Error::last_os_error().raw_os_error() == Some(libc::ENOENT);
    };
    if info.st_mode & libc::S_IFMT != libc::S_IFREG || info.st_nlink != 1 {
        return false;
    }
    let Some(id) = identity(&info) else {
        return false;
    };
    let expected = format!("{}.{}.{}.{}", id.device, id.inode, id.birth, id.birth_ns);
    expected == key && unsafe { libc::unlinkat(descriptor, name.as_ptr(), 0) == 0 }
}

pub(super) fn descriptor_identity(fd: i32) -> Option<String> {
    let info = inspect(|p| unsafe { libc::fstat(fd, p) })?;
    let id = identity(&info)?;
    Some(format!(
        "{}.{}.{}.{}",
        id.device, id.inode, id.birth, id.birth_ns
    ))
}

pub(super) fn open_checked(
    path: &CStr,
    parent: Identity,
    name: &CStr,
    expected: DiskStamp,
) -> Option<std::fs::File> {
    let dir = directory(path)?;
    let root = inspect(|p| unsafe { libc::fstat(dir.as_raw_fd(), p) })?;
    if identity(&root)? != parent {
        return None;
    }
    let flags = libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK;
    let fd = unsafe { libc::openat(dir.as_raw_fd(), name.as_ptr(), flags) };
    if fd < 0 {
        return None;
    }
    let file = unsafe { std::fs::File::from_raw_fd(fd) };
    let actual = inspect(|p| unsafe { libc::fstat(fd, p) })?;
    (stamp(actual, false)? == expected).then_some(file)
}
