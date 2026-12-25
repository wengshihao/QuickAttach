//! Core Graphics renderer. Each pair owns two immutable local file snapshots.
//! Bitmap contexts and copied preview images follow Core Foundation's Create
//! rule. Nothing in the worker outlives the pair of document lifetimes.
use quick_core::{
    page,
    pdf::{self, BoxGeometry, Issue, RenderPlan},
    Page,
};
use std::{ffi::c_void, ptr::NonNull};

type Handle = *mut c_void;
const CROP_BOX: i32 = 1;
const PREMULTIPLIED_LAST: u32 = 1;
#[repr(C)]
#[derive(Clone, Copy)]
struct Rect {
    x: f64,
    y: f64,
    width: f64,
    height: f64,
}

impl Rect {
    fn origin(width: f64, height: f64) -> Self {
        Self {
            x: 0.,
            y: 0.,
            width,
            height,
        }
    }
}
#[repr(C)]
struct Transform {
    a: f64,
    b: f64,
    c: f64,
    d: f64,
    tx: f64,
    ty: f64,
}

#[link(name = "CoreGraphics", kind = "framework")]
unsafe extern "C" {
    fn CGDataProviderCreateWithData(
        info: Handle,
        data: *const u8,
        size: usize,
        release: unsafe extern "C" fn(Handle, *const u8, usize),
    ) -> Handle;
    fn CGDataProviderRelease(provider: Handle);
    fn CGPDFDocumentCreateWithProvider(provider: Handle) -> Handle;
    fn CGPDFDocumentRelease(document: Handle);
    fn CGPDFDocumentGetNumberOfPages(doc: Handle) -> usize;
    fn CGPDFDocumentIsEncrypted(doc: Handle) -> bool;
    fn CGPDFDocumentGetPage(doc: Handle, page: usize) -> Handle;
    fn CGPDFPageGetBoxRect(page: Handle, kind: i32) -> Rect;
    fn CGPDFPageGetRotationAngle(page: Handle) -> i32;
    fn CGPDFPageGetDrawingTransform(
        page: Handle,
        kind: i32,
        rect: Rect,
        rotation: i32,
        preserve: bool,
    ) -> Transform;
    fn CGColorSpaceCreateDeviceRGB() -> Handle;
    fn CGColorSpaceRelease(color: Handle);
    fn CGBitmapContextCreate(
        bytes: *mut u8,
        w: usize,
        h: usize,
        bits: usize,
        row: usize,
        space: Handle,
        info: u32,
    ) -> Handle;
    fn CGBitmapContextGetData(ctx: Handle) -> *const u8;
    fn CGBitmapContextGetBytesPerRow(ctx: Handle) -> usize;
    fn CGBitmapContextCreateImage(ctx: Handle) -> Handle;
    fn CGContextSetGrayFillColor(ctx: Handle, gray: f64, alpha: f64);
    fn CGContextFillRect(ctx: Handle, rect: Rect);
    fn CGContextSaveGState(ctx: Handle);
    fn CGContextRestoreGState(ctx: Handle);
    fn CGContextScaleCTM(ctx: Handle, x: f64, y: f64);
    fn CGContextConcatCTM(ctx: Handle, transform: Transform);
    fn CGContextDrawPDFPage(ctx: Handle, page: Handle);
    fn CGContextRelease(ctx: Handle);
    fn CGImageRelease(image: Handle);
}

struct Bitmap {
    ctx: NonNull<c_void>,
    width: usize,
    height: usize,
}
impl Drop for Bitmap {
    fn drop(&mut self) {
        unsafe { CGContextRelease(self.ctx.as_ptr()) }
    }
}
impl Bitmap {
    fn new(plan: RenderPlan) -> Result<Self, Issue> {
        let (width, height) = (plan.width, plan.height);
        // Width and height are bounded to 1024 in the portable render plan.
        unsafe {
            let space = NonNull::new(CGColorSpaceCreateDeviceRGB()).ok_or(Issue::Invalid)?;
            let ctx = CGBitmapContextCreate(
                std::ptr::null_mut(),
                width,
                height,
                8,
                width * 4,
                space.as_ptr(),
                PREMULTIPLIED_LAST,
            );
            CGColorSpaceRelease(space.as_ptr());
            let ctx = NonNull::new(ctx).ok_or(Issue::Invalid)?;
            Ok(Self { ctx, width, height })
        }
    }

    // Exclusivity ensures no slice from pixels() is live while drawing.
    unsafe fn draw(&mut self, page: Handle, plan: RenderPlan) {
        let ctx = self.ctx.as_ptr();
        let natural = Rect::origin(plan.natural_width, plan.natural_height);
        let bounds = Rect::origin(self.width as f64, self.height as f64);
        CGContextSaveGState(ctx);
        CGContextSetGrayFillColor(ctx, 1., 1.);
        CGContextFillRect(ctx, bounds);
        CGContextScaleCTM(
            ctx,
            bounds.width / natural.width,
            bounds.height / natural.height,
        );
        CGContextConcatCTM(
            ctx,
            CGPDFPageGetDrawingTransform(page, CROP_BOX, natural, 0, true),
        );
        CGContextDrawPDFPage(ctx, page);
        CGContextRestoreGState(ctx);
    }

    fn pixels(&self) -> Result<&[u8], Issue> {
        unsafe {
            let ctx = self.ctx.as_ptr();
            let row = CGBitmapContextGetBytesPerRow(ctx);
            let data = CGBitmapContextGetData(ctx);
            if row != self.width * 4 || data.is_null() {
                return Err(Issue::Invalid);
            }
            // The backing store is owned by the live context. draw() filled
            // every pixel, and the row-stride check excludes any padding.
            Ok(std::slice::from_raw_parts(data, row * self.height))
        }
    }
}

#[repr(C)]
#[derive(Copy, Clone)]
struct Documents {
    left: Handle,
    right: Handle,
}

impl Documents {
    unsafe fn validate(self) -> Result<usize, Issue> {
        if self.left.is_null() || self.right.is_null() {
            return Err(Issue::Invalid);
        }
        if CGPDFDocumentIsEncrypted(self.left) || CGPDFDocumentIsEncrypted(self.right) {
            return Err(Issue::Encrypted);
        }
        pdf::document(
            CGPDFDocumentGetNumberOfPages(self.left),
            CGPDFDocumentGetNumberOfPages(self.right),
            false,
        )
    }

    unsafe fn render(self, index: usize, buffers: &mut Option<[Bitmap; 2]>) -> Result<(), Issue> {
        let a = CGPDFDocumentGetPage(self.left, index);
        let b = CGPDFDocumentGetPage(self.right, index);
        if a.is_null() || b.is_null() {
            return Err(Issue::Invalid);
        }
        let bounds = |p| {
            let r = CGPDFPageGetBoxRect(p, CROP_BOX);
            BoxGeometry {
                x: r.x,
                y: r.y,
                width: r.width,
                height: r.height,
                rotation: CGPDFPageGetRotationAngle(p),
            }
        };
        let plan = RenderPlan::pair(bounds(a), bounds(b))?;
        if buffers
            .as_ref()
            .is_none_or(|[left, _]| left.width != plan.width || left.height != plan.height)
        {
            // Drop the previous pair before allocating two different sizes.
            *buffers = None;
            *buffers = Some([Bitmap::new(plan)?, Bitmap::new(plan)?]);
        }
        let [left, right] = buffers.as_mut().ok_or(Issue::Invalid)?;
        left.draw(a, plan);
        right.draw(b, plan);
        Ok(())
    }
}

/// A disk replacement during a comparison must never change the document
/// behind a visible preview. Open the leaf beneath its verified parent,
/// read exactly the advertised length and validate both identities again.
#[repr(C)]
pub struct Input {
    folder: *const super::tree::Folder,
    name: *const std::ffi::c_char,
    stamp: super::scan::DiskStamp,
}
struct Entry<'a> {
    folder: &'a super::tree::Folder,
    path: std::ffi::CString,
    name: &'a std::ffi::CStr,
    stamp: super::scan::DiskStamp,
}
impl Input {
    unsafe fn entry(&self) -> Result<Entry<'_>, Issue> {
        let folder = self.folder.as_ref().ok_or(Issue::Invalid)?;
        if self.name.is_null() {
            return Err(Issue::Invalid);
        }
        let name = std::ffi::CStr::from_ptr(self.name);
        let path = super::tree::child_path(&folder.path, name.to_bytes()).ok_or(Issue::Invalid)?;
        let entry = Entry {
            folder,
            path,
            name,
            stamp: self.stamp,
        };
        entry.verify()?;
        Ok(entry)
    }
}
impl Entry<'_> {
    fn verify(&self) -> Result<(), Issue> {
        if !self.folder.valid()
            || super::files::read(&self.path, false) != Some(self.stamp)
            || super::properties::Properties::new()
                .and_then(|p| p.check(&self.path, false))
                .is_none()
        {
            return Err(Issue::Changed);
        }
        Ok(())
    }
    fn read(&self) -> Result<Vec<u8>, Issue> {
        use std::io::Read;
        let mut file =
            super::files::open_checked(&self.folder.path, self.folder.id, self.name, self.stamp)
                .ok_or(Issue::Changed)?;
        let mut bytes = vec![0; self.stamp.size as usize];
        file.read_exact(&mut bytes).map_err(|_| Issue::Changed)?;
        Ok(bytes)
    }
}

struct Document(NonNull<c_void>);
impl Drop for Document {
    fn drop(&mut self) {
        unsafe { CGPDFDocumentRelease(self.0.as_ptr()) }
    }
}
impl Document {
    fn load(bytes: Vec<u8>) -> Result<Self, Issue> {
        // CoreGraphics may request these bytes lazily. Ownership passes to
        // the provider, and its final release drops the original allocation.
        unsafe extern "C" fn release(context: Handle, _: *const u8, _: usize) {
            drop(Box::from_raw(context.cast::<Vec<u8>>()));
        }
        let bytes = Box::new(bytes);
        let data = bytes.as_ptr();
        let size = bytes.len();
        let context = Box::into_raw(bytes).cast();
        unsafe {
            let provider = CGDataProviderCreateWithData(context, data, size, release);
            if provider.is_null() {
                release(context, data, size);
                return Err(Issue::Invalid);
            }
            let document = CGPDFDocumentCreateWithProvider(provider);
            CGDataProviderRelease(provider);
            NonNull::new(document).map(Self).ok_or(Issue::Invalid)
        }
    }
}
pub struct Pair {
    left: Document,
    right: Document,
    count: usize,
    identical: bool,
}
impl Pair {
    unsafe fn open(a: Input, b: Input) -> Result<Self, Issue> {
        let left = a.entry()?;
        let right = b.entry()?;
        for file in [&left, &right] {
            if !(0..=pdf::MAX_BYTES).contains(&file.stamp.size) {
                return Err(Issue::Budget);
            }
        }
        let x = left.read()?;
        let y = right.read()?;
        left.verify()?;
        right.verify()?;
        let identical = x == y;
        let left = Document::load(x)?;
        let right = Document::load(y)?;
        let docs = Documents {
            left: left.0.as_ptr(),
            right: right.0.as_ptr(),
        };
        let count = docs.validate()?;
        Ok(Self {
            left,
            right,
            count,
            identical,
        })
    }
    fn compare(&self, cancelled: impl FnMut() -> bool) -> Result<Vec<Page>, Issue> {
        let docs = self.documents();
        let start = std::time::Instant::now();
        let mut buffers = None;
        pdf::compare(
            self.count,
            cancelled,
            || start.elapsed().as_secs_f64(),
            |index| {
                unsafe {
                    docs.render(index, &mut buffers)?;
                }
                let [left, right] = buffers.as_ref().ok_or(Issue::Invalid)?;
                pdf::difference(left.pixels()?, right.pixels()?, left.width, left.height)
                    .ok_or(Issue::Invalid)
            },
        )
    }
    fn documents(&self) -> Documents {
        Documents {
            left: self.left.0.as_ptr(),
            right: self.right.0.as_ptr(),
        }
    }
}
/// # Safety
/// Directory chains and basenames remain alive through this call. On
/// success the caller owns the returned pair, including both data providers.
#[no_mangle]
pub unsafe extern "C" fn qa_pdf_open(
    a: Input,
    b: Input,
    count: &mut usize,
    identical: &mut bool,
    error: &mut i32,
) -> *mut Pair {
    match Pair::open(a, b) {
        Ok(pair) => {
            *identical = pair.identical;
            *count = pair.count;
            Box::into_raw(Box::new(pair))
        }
        Err(issue) => {
            *error = issue as i32;
            std::ptr::null_mut()
        }
    }
}
#[no_mangle]
pub unsafe extern "C" fn qa_pdf_destroy(pair: *mut Pair) {
    if !pair.is_null() {
        drop(Box::from_raw(pair))
    }
}
#[repr(C)]
pub struct Images {
    left: Handle,
    right: Handle,
}
/// # Safety
/// Pass live documents and an exclusive output. On success the caller
/// receives two retained CGImageRefs and must consume each exactly once.
#[no_mangle]
pub unsafe extern "C" fn qa_pdf_preview(pair: &Pair, index: usize, out: *mut Images) -> i32 {
    if index == 0 || index > pair.count {
        return Issue::Invalid as i32;
    }
    let docs = pair.documents();
    let Some(out) = out.as_mut() else {
        return Issue::Invalid as i32;
    };
    let mut buffers = None;
    if let Err(e) = docs.render(index, &mut buffers) {
        return e as i32;
    }
    let Some([a, b]) = buffers else {
        return Issue::Invalid as i32;
    };
    let left = CGBitmapContextCreateImage(a.ctx.as_ptr());
    if left.is_null() {
        return Issue::Invalid as i32;
    }
    let right = CGBitmapContextCreateImage(b.ctx.as_ptr());
    if right.is_null() {
        CGImageRelease(left);
        return Issue::Invalid as i32;
    }
    *out = Images { left, right };
    0
}

type Cancelled = unsafe extern "C" fn(*mut c_void) -> bool;

/// # Safety
/// The document pair, output buffer and cancellation callback
/// must be live throughout comparison. No reference to the caller is retained.
#[no_mangle]
pub unsafe extern "C" fn qa_pdf_compare(
    pair: &Pair,
    ctx: Handle,
    cancelled: Option<Cancelled>,

    out: *mut Page,
    count: usize,
    winner: *mut Page,
) -> i32 {
    let (Some(cancelled), Some(winner)) = (cancelled, winner.as_mut()) else {
        return Issue::Invalid as i32;
    };
    if out.is_null() || count != pair.count {
        return Issue::Invalid as i32;
    }
    let pages = pair.compare(|| cancelled(ctx));
    match pages {
        Ok(pages) => {
            std::ptr::copy_nonoverlapping(pages.as_ptr(), out, pages.len());
            *winner = Page {
                area: page(&pages, false).unwrap_or_default() as u64,
                interior: page(&pages, true).unwrap_or_default() as u64,
            };
            0
        }
        Err(e) => e as i32,
    }
}

#[cfg(feature = "fixtures")]
mod fixtures;
#[cfg(feature = "fixtures")]
pub use fixtures::fixture_report;
