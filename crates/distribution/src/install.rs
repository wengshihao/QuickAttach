//! Transactional replacement on the volume containing the current app.
//! Swap only identified directories. On an uncertain rollback the previous
//! bundle must survive, even when the transaction is dropped.
use crate::{Error, Result, Verified};
use std::{
    ffi::CString,
    fs::{self, OpenOptions},
    io::{Read, Write},
    os::unix::{
        ffi::OsStrExt,
        fs::{MetadataExt, OpenOptionsExt},
    },
    path::{Path, PathBuf},
    process::Command,
};

fn native(path: &Path) -> Result<CString> {
    CString::new(path.as_os_str().as_bytes()).map_err(|_| Error::Location)
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(C)]
pub struct Identity {
    pub device: u64,
    pub inode: u64,
}

pub fn identity(path: &Path) -> Result<Identity> {
    let data = fs::symlink_metadata(path).map_err(|_| Error::Location)?;
    if !data.is_dir() {
        return Err(Error::Location);
    }
    Ok(Identity {
        device: data.dev(),
        inode: data.ino(),
    })
}
pub fn location(path: &Path) -> Result<Identity> {
    let parent = path.parent().ok_or(Error::Location)?;
    if path.file_name().is_none_or(|s| s != "QuickAttach.app")
        || path
            .components()
            .any(|c| c.as_os_str() == "AppTranslocation")
    {
        return Err(Error::Location);
    }
    for target in [parent, path] {
        let name = native(target)?;
        if unsafe { libc::access(name.as_ptr(), libc::W_OK) } != 0 {
            return Err(Error::Location);
        }
    }
    identity(path)
}

struct Stage {
    path: PathBuf,
    id: Identity,
    cleanup: bool,
}
impl Stage {
    fn create(parent: &Path) -> Result<Self> {
        let mut name = native(&parent.join(".QuickAttach-XXXXXXXX"))?.into_bytes_with_nul();
        if unsafe { libc::mkdtemp(name.as_mut_ptr().cast()) }.is_null() {
            return Err(Error::Installation);
        }
        name.pop();
        let path = PathBuf::from(std::ffi::OsStr::from_bytes(&name));
        Ok(Self {
            id: identity(&path)?,
            path,
            cleanup: true,
        })
    }
    fn current(&self) -> bool {
        identity(&self.path) == Ok(self.id)
    }
}
impl Drop for Stage {
    fn drop(&mut self) {
        if self.cleanup && self.current() {
            let _ = fs::remove_dir_all(&self.path);
        }
    }
}

pub struct Installation {
    app: PathBuf,
    stage: Stage,
    candidate: PathBuf,
    current: Identity,
    incoming: Identity,
    swapped: bool,
}
impl Installation {
    pub fn prepare(
        app: &Path,
        expected: Identity,
        release: &Verified,
        key: &[u8],
        pin: Option<&str>,
        archive: &Path,
    ) -> Result<Self> {
        if location(app)? != expected {
            return Err(Error::Location);
        }
        // Read at most the authenticated length plus one. The exact buffer
        // validated here is written to private staging, not a reopened download.
        let size = release.manifest().size;
        let input = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
            .open(archive)
            .map_err(|_| Error::Unverified)?;
        let metadata = input.metadata().map_err(|_| Error::Unverified)?;
        if !metadata.is_file() || metadata.len() != size as u64 {
            return Err(Error::Unverified);
        }
        let mut bytes = Vec::with_capacity(size);
        input
            .take(size as u64 + 1)
            .read_to_end(&mut bytes)
            .map_err(|_| Error::Unverified)?;
        release.validate(&bytes)?;
        let stage = Stage::create(app.parent().ok_or(Error::Location)?)?;
        let candidate = stage.path.join("QuickAttach.app");
        let zip = stage.path.join("verified.zip");
        OpenOptions::new()
            .create_new(true)
            .write(true)
            .mode(0o600)
            .open(&zip)
            .and_then(|mut f| f.write_all(&bytes))
            .map_err(|_| Error::Installation)?;
        drop(bytes);
        let status = Command::new("/usr/bin/ditto")
            .args(["-x", "-k"])
            .arg(&zip)
            .arg(&stage.path)
            .status()
            .map_err(|_| Error::Installation)?;
        if !status.success() || !stage.current() {
            return Err(Error::Installation);
        }
        let incoming = identity(&candidate)?;
        release.validate_bundle(&candidate, key, pin)?;
        fs::remove_file(zip).map_err(|_| Error::Installation)?;
        Ok(Self {
            app: app.into(),
            stage,
            candidate,
            current: expected,
            incoming,
            swapped: false,
        })
    }
    fn matches(&self) -> bool {
        let (app, candidate) = if self.swapped {
            (self.incoming, self.current)
        } else {
            (self.current, self.incoming)
        };
        self.stage.current()
            && identity(&self.app) == Ok(app)
            && identity(&self.candidate) == Ok(candidate)
    }
    fn exchange(&mut self) -> Result<()> {
        let (current, new) = (native(&self.app)?, native(&self.candidate)?);
        if !self.matches()
            || unsafe { libc::renamex_np(current.as_ptr(), new.as_ptr(), libc::RENAME_SWAP) } != 0
        {
            return Err(Error::Location);
        }
        self.swapped = !self.swapped;
        self.stage.cleanup = !self.swapped;
        Ok(())
    }
    pub fn swap(&mut self) -> Result<()> {
        if self.swapped {
            return Err(Error::Location);
        }
        self.exchange()
    }
    pub fn rollback(&mut self) -> bool {
        self.swapped && self.exchange().is_ok()
    }
    pub fn commit(&mut self) {
        if self.swapped && self.matches() {
            self.stage.cleanup = true;
            // Commit only after the replacement has demonstrated readiness.
            let _ = fs::remove_dir_all(&self.stage.path);
        }
    }
}
impl Drop for Installation {
    fn drop(&mut self) {
        self.stage.cleanup &= self.matches();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn changed_directory_cannot_be_swapped_or_deleted() {
        let root = Stage::create(&std::env::temp_dir()).unwrap();
        let app = root.path.join("QuickAttach.app");
        let stage = Stage::create(&root.path).unwrap();
        let candidate = stage.path.join("QuickAttach.app");
        fs::create_dir(&app).unwrap();
        fs::create_dir(&candidate).unwrap();
        let mut install = Installation {
            current: location(&app).unwrap(),
            incoming: identity(&candidate).unwrap(),
            stage,
            candidate: candidate.clone(),
            app: app.clone(),
            swapped: false,
        };
        install.swap().unwrap();
        assert!(install.swap().is_err());
        fs::rename(&app, root.path.join("moved")).unwrap();
        fs::create_dir(&app).unwrap();
        assert!(!install.rollback());
        install.commit();
        drop(install);
        assert!(candidate.is_dir());
        assert!(app.is_dir());
    }
}
