//! The same manifest and archive policy is used by the app and release tooling.
//! Trust anchors always come from the installed bundle or maintainer checkout.
use serde::{Deserialize, Serialize};

#[cfg(target_os = "macos")]
mod apple;
#[cfg(target_os = "macos")]
mod install;
#[cfg(target_os = "macos")]
pub use apple::{decode, digest, encode, hex, Info};
#[cfg(target_os = "macos")]
pub use install::{identity, location, Identity, Installation};
#[cfg(all(feature = "test-agent", not(debug_assertions)))]
compile_error!("The isolated test agent cannot be linked in release mode");
#[cfg(feature = "test-agent")]
pub const BUNDLE: &str = "app.quickattach.updatecheck";
#[cfg(not(feature = "test-agent"))]
pub const BUNDLE: &str = "app.quickattach.local";
pub const CERTIFICATE: &str = "QACodeSigningCertificateSHA256";
pub const PUBLIC_KEY: &str = "QAUpdatePublicKey";
pub const MAX_FEED: usize = 16_384;
pub const MAX_ARCHIVE: usize = 32 * 1024 * 1024;
pub const RELEASES: &str = "https://github.com/wengshihao/QuickAttach/releases";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Error {
    Unverified,
    Incompatible,
    Location,
    Installation,
}
pub type Result<T> = std::result::Result<T, Error>;

#[derive(Clone, Debug, Eq, PartialEq, Deserialize, Serialize)]
pub struct Highlights {
    pub en: String,
    #[serde(rename = "zh-Hans")]
    pub chinese: String,
}

#[derive(Serialize, Deserialize)]
struct Envelope {
    payload: String,
    signature: String,
}
#[derive(Debug, Serialize, Deserialize)]
pub struct Manifest {
    pub bundle: String,
    pub version: String,
    pub build: i64,
    #[serde(rename = "minimumOS")]
    pub minimum_os: String,
    pub size: usize,
    sha256: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub highlights: Option<Highlights>,
}

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Debug)]
pub struct Version(pub [u32; 3]);
impl Version {
    pub fn release(text: &str) -> Option<Self> {
        Self::parse(text, false)
    }
    pub fn system(text: &str) -> Option<Self> {
        Self::parse(text, true)
    }
    fn parse(text: &str, allow_short: bool) -> Option<Self> {
        let mut parts = text.split('.');
        let mut result = [0; 3];
        for (i, component) in result.iter_mut().enumerate() {
            let Some(part) = parts.next() else {
                return (i == 2 && allow_short).then_some(Self(result));
            };
            if part.is_empty()
                || part.len() > 6
                || (part.len() > 1 && part.starts_with('0'))
                || !part.bytes().all(|c| c.is_ascii_digit())
            {
                return None;
            }
            *component = part.parse().ok()?;
        }
        parts.next().is_none().then_some(Self(result))
    }
}

/// This type is obtainable only after verifying the original payload bytes.
#[derive(Debug)]
pub struct Verified(Manifest);
impl Verified {
    pub fn manifest(&self) -> &Manifest {
        &self.0
    }
    pub fn filename(&self) -> String {
        format!("QuickAttach-{}-arm64.zip", self.0.version)
    }
    pub fn archive_url(&self) -> String {
        format!(
            "{RELEASES}/download/v{}/{}",
            self.0.version,
            self.filename()
        )
    }
    pub fn newer(&self, installed: &str, build: i64, system: Version) -> Result<bool> {
        let local = Version::release(installed).ok_or(Error::Incompatible)?;
        let remote = Version::release(&self.0.version).ok_or(Error::Incompatible)?;
        if self.0.build <= build || remote <= local {
            return Ok(false);
        }
        if Version::system(&self.0.minimum_os).ok_or(Error::Incompatible)? > system {
            return Err(Error::Incompatible);
        }
        Ok(true)
    }
}
impl Manifest {
    fn parse(bytes: &[u8], expected: &str) -> Result<Self> {
        let manifest: Self = serde_json::from_slice(bytes).map_err(|_| Error::Unverified)?;
        if manifest.bundle != expected
            || manifest.build <= 0
            || !(1..=MAX_ARCHIVE).contains(&manifest.size)
            || Version::release(&manifest.version).is_none()
            || Version::system(&manifest.minimum_os).is_none()
        {
            return Err(Error::Unverified);
        }
        Ok(manifest)
    }
}
#[cfg(all(target_os = "macos", feature = "maintainer"))]
pub use apple::{expected_requirement, signing::Signer};

#[cfg(test)]
mod tests {
    use super::*;
    fn payload() -> serde_json::Value {
        serde_json::json!({"bundle":BUNDLE,"version":"0.10.0","minimumOS":"14.0","build":10,"size":101,"sha256":"test"})
    }
    #[test]
    fn stable_numeric_versions_and_no_downgrades() {
        for invalid in [
            "0.10.0-beta",
            "1.02.3",
            "1.2.",
            "1.2",
            "1.2.3.4",
            "1.2.+1",
            "1.9999999.0",
            "１.2.3",
        ] {
            assert!(Version::release(invalid).is_none());
        }
        let release = Verified(Manifest::parse(payload().to_string().as_bytes(), BUNDLE).unwrap());
        let system = Version::system("14.0").unwrap();
        assert_eq!(system, Version::system("14.0.0").unwrap());
        assert_eq!(release.newer("0.9.9", 9, system), Ok(true));
        for (version, build) in [("0.10.0", 10), ("1.0.0", 8), ("0.9.0", 11)] {
            assert_eq!(release.newer(version, build, system), Ok(false));
        }
        assert_eq!(
            release.newer("0.9.9", 9, Version([13, 9, 9])),
            Err(Error::Incompatible)
        );
        assert_eq!(
            release.archive_url(),
            format!("{RELEASES}/download/v0.10.0/QuickAttach-0.10.0-arm64.zip")
        );
    }
    #[test]
    fn signed_fields_cannot_replace_the_target_or_escape_the_archive_url() {
        for (field, bad) in [
            ("version", "1.2.3/../latest"),
            ("minimumOS", "14"),
            ("bundle", "other"),
        ] {
            let mut value = payload();
            value[field] = bad.into();
            assert!(Manifest::parse(value.to_string().as_bytes(), BUNDLE).is_err());
        }
        for (field, bad) in [("build", 0), ("size", 0), ("size", MAX_ARCHIVE + 1)] {
            let mut value = payload();
            value[field] = bad.into();
            assert!(Manifest::parse(value.to_string().as_bytes(), BUNDLE).is_err());
        }
    }
}
