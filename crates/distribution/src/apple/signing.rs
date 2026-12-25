//! Compiled only for maintainer tools. Use the existing Keychain tag. A
//! missing private key is never silently replaced during a release.
use super::*;
use objc2_foundation::{NSNumber, NSUUID};

const TAG: &[u8] = b"app.quickattach.local.updates.p256.v1";
const NOT_FOUND: i32 = -25300;
#[link(name = "Security", kind = "framework")]
unsafe extern "C" {
    static kSecClass: Raw;
    static kSecClassKey: Raw;
    static kSecAttrKeyClassPrivate: Raw;
    static kSecAttrApplicationTag: Raw;
    static kSecReturnRef: Raw;
    static kSecAttrKeySizeInBits: Raw;
    static kSecAttrLabel: Raw;
    static kSecPrivateKeyAttrs: Raw;
    static kSecAttrIsPermanent: Raw;
    static kCFBooleanTrue: Raw;
    fn SecItemCopyMatching(query: Raw, out: *mut Raw) -> i32;
    fn SecKeyCreateRandomKey(attributes: Raw, error: *mut Raw) -> Raw;
    fn SecKeyCopyPublicKey(private: Raw) -> Raw;
    fn SecKeyCopyExternalRepresentation(public: Raw, error: *mut Raw) -> Raw;
    fn SecKeyCreateSignature(key: Raw, algorithm: Raw, bytes: Raw, error: *mut Raw) -> Raw;
}

pub struct Signer {
    private: Owned,
    public: Vec<u8>,
}
impl Signer {
    pub fn open(info: &Info, create: bool) -> Result<Self> {
        let tag = NSData::with_bytes(TAG);
        let pinned = info.text(PUBLIC_KEY).ok();
        let private = unsafe {
            let query = Owned::dictionary(&[
                (kSecClass, kSecClassKey),
                (kSecAttrKeyClass, kSecAttrKeyClassPrivate),
                (kSecAttrApplicationTag, raw(&*tag)),
                (kSecAttrKeyType, kSecAttrKeyTypeECSECPrimeRandom),
                (kSecReturnRef, kCFBooleanTrue),
            ])?;
            let mut item = ptr::null();
            match SecItemCopyMatching(query.get(), &mut item) {
                0 => Owned::take(item)?,
                NOT_FOUND if create && pinned.is_none() => {
                    let label = NSString::from_str("QuickAttach Update Signing");
                    let bits = NSNumber::numberWithInt(256);
                    let private = Owned::dictionary(&[
                        (kSecAttrIsPermanent, kCFBooleanTrue),
                        (kSecAttrApplicationTag, raw(&*tag)),
                    ])?;
                    let options = Owned::dictionary(&[
                        (kSecAttrKeyType, kSecAttrKeyTypeECSECPrimeRandom),
                        (kSecAttrKeySizeInBits, raw(&*bits)),
                        (kSecAttrLabel, raw(&*label)),
                        (kSecPrivateKeyAttrs, private.get()),
                    ])?;
                    Owned::take(SecKeyCreateRandomKey(options.get(), ptr::null_mut()))?
                }
                _ => return Err(Error::Unverified),
            }
        };
        // Export the public half only. The private reference never leaves Security.framework.
        let public = unsafe {
            let key = Owned::take(SecKeyCopyPublicKey(private.get()))?;
            Owned::take(SecKeyCopyExternalRepresentation(key.get(), ptr::null_mut()))?.data()
        };
        if public.len() != 65 || public[0] != 4 || pinned.is_some_and(|pin| pin != encode(&public))
        {
            return Err(Error::Unverified);
        }
        Ok(Self { private, public })
    }
    pub fn public_key(&self) -> String {
        encode(&self.public)
    }
    fn sign(&self, data: &[u8]) -> Result<Vec<u8>> {
        let message = NSData::with_bytes(data);
        let signature = unsafe {
            Owned::take(SecKeyCreateSignature(
                self.private.get(),
                kSecKeyAlgorithmECDSASignatureMessageX962SHA256,
                raw(&*message),
                ptr::null_mut(),
            ))?
            .data()
        };
        verify_signature(&self.public, data, &signature)?;
        Ok(signature)
    }
    pub fn self_test(&self, info: &Info) -> Result<()> {
        if self.public_key() != info.text(PUBLIC_KEY)? {
            return Err(Error::Unverified);
        }
        let challenge = format!("QuickAttach signing check {}", NSUUID::UUID().UUIDString());
        self.sign(challenge.as_bytes()).map(|_| ())
    }
    pub fn manifest(&self, info: &Info, archive: &Path, notes: Highlights) -> Result<Vec<u8>> {
        let version = info.text("CFBundleShortVersionString")?;
        if info.text(PUBLIC_KEY)? != self.public_key()
            || info.text("CFBundleIdentifier")? != BUNDLE
            || Version::release(&version).is_none()
            || !notes.valid()
            || archive.file_name().and_then(|s| s.to_str())
                != Some(format!("QuickAttach-{version}-arm64.zip").as_str())
        {
            return Err(Error::Unverified);
        }
        let data = std::fs::read(archive).map_err(|_| Error::Location)?;
        let manifest = Manifest {
            version,
            bundle: BUNDLE.into(),
            minimum_os: info.text("LSMinimumSystemVersion")?,
            build: info
                .text("CFBundleVersion")?
                .parse()
                .map_err(|_| Error::Unverified)?,
            size: data.len(),
            sha256: encode(&digest(&data)?),
            highlights: Some(notes),
        };
        let payload = serde_json::to_vec(&manifest).map_err(|_| Error::Unverified)?;
        Manifest::parse(&payload, BUNDLE)?;
        let signature = self.sign(&payload)?;
        let bytes = serde_json::to_vec(&Envelope {
            payload: encode(&payload),
            signature: encode(&signature),
        })
        .map_err(|_| Error::Unverified)?;
        let checked = Verified::verify(&bytes, &self.public)?;
        if checked.manifest().highlights != manifest.highlights {
            return Err(Error::Unverified);
        }
        checked.validate(&data)?;
        Ok(bytes)
    }
}
