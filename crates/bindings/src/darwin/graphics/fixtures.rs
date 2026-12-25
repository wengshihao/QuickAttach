//! Read the same synthetic PDFs as the original research tool. The fixture
//! runner is not linked into QuickAttach.
use super::*;
use crate::darwin::{files, tree::Folder};
use serde_json::{json, Value};
use std::{ffi::CString, os::unix::ffi::OsStrExt, path::Path, ptr, time::Instant};

struct Sample {
    parent: Folder,
    name: CString,
    stamp: crate::darwin::scan::DiskStamp,
}
impl Sample {
    fn read(path: &Path) -> Result<Self, Issue> {
        let cpath =
            |path: &Path| CString::new(path.as_os_str().as_bytes()).map_err(|_| Issue::Invalid);
        let dir = cpath(path.parent().ok_or(Issue::Invalid)?)?;
        let name = CString::new(path.file_name().ok_or(Issue::Invalid)?.as_bytes())
            .map_err(|_| Issue::Invalid)?;
        let stamp = files::read(&cpath(path)?, false).ok_or(Issue::Changed)?;
        let id = files::read(&dir, true).ok_or(Issue::Changed)?.identity;
        Ok(Self {
            parent: Folder {
                source: 0,
                path: dir,
                id,
                parent: None,
            },
            name,
            stamp,
        })
    }
    fn input(&self) -> Input {
        Input {
            folder: &self.parent,
            name: self.name.as_ptr(),
            stamp: self.stamp,
        }
    }
}

fn check_preview(pair: &Pair, n: usize) {
    extern "C" {
        fn CGImageGetWidth(image: Handle) -> usize;
        fn CGImageGetHeight(image: Handle) -> usize;
    }
    let mut images = Images {
        left: ptr::null_mut(),
        right: ptr::null_mut(),
    };
    unsafe {
        for index in [0, pair.count + 1] {
            assert_eq!(
                qa_pdf_preview(pair, index, &mut images),
                Issue::Invalid as i32
            );
        }
        assert_eq!(qa_pdf_preview(pair, n, &mut images), 0);
        let size = |image| (CGImageGetWidth(image), CGImageGetHeight(image));
        let (w, h) = size(images.left);
        assert_eq!(size(images.right), (w, h));
        assert_eq!(w.max(h), 1024);
        CGImageRelease(images.left);
        CGImageRelease(images.right);
    }
}

fn compare(left: &Path, right: &Path, check: bool) -> Result<Value, Issue> {
    let a = Sample::read(left)?;
    let b = Sample::read(right)?;
    let pair = unsafe { Pair::open(a.input(), b.input())? };
    if pair.identical {
        return Ok(json!({"identical":true,"pages":[]}));
    }
    if check {
        assert_eq!(pair.compare(|| true), Err(Issue::Cancelled));
    }
    let pages = pair.compare(|| false)?;
    let winner = Page {
        area: page(&pages, false).unwrap_or_default() as u64,
        interior: page(&pages, true).unwrap_or_default() as u64,
    };
    if check {
        assert_eq!(winner.area, 13);
        check_preview(&pair, 13);
    }
    let pages: Vec<_> = pages
        .iter()
        .map(|p| json!({"area":p.area,"interior":p.interior}))
        .collect();
    let mut result = json!({"pages":pages,"identical":false});
    for (key, n) in [("area", winner.area), ("interior", winner.interior)] {
        if n > 0 {
            result[key] = n.into();
        }
    }
    Ok(result)
}

pub fn fixture_report(root: &Path) -> Value {
    let base = "Downloads/报价 单.pdf";
    let cases = [
        ("price", base, "Exports/报价 单.pdf"),
        ("scan", "Cases/扫描.pdf", "Cases/扫描 (2).pdf"),
        ("footer", base, "Cases/页脚.pdf"),
        ("mixed", base, "Cases/标志.pdf"),
        ("copy", base, "Cases/副本.pdf"),
        ("insert", base, "Cases/插页.pdf"),
        ("layout", base, "Cases/版面.pdf"),
        ("limit", base, "Cases/超页.pdf"),
        ("corrupt", base, "Cases/损坏.pdf"),
    ];
    Value::Array(
        cases
            .into_iter()
            .map(|(name, left, right)| {
                let start = Instant::now();
                let mut row = compare(&root.join(left), &root.join(right), name == "price")
                    .unwrap_or_else(|error| {
                        let reason = match error {
                            Issue::Budget => "budget",
                            Issue::Encrypted => "encrypted",
                            Issue::Invalid => "invalid",
                            Issue::Layout => "layout",
                            Issue::DifferentCounts => "count",
                            Issue::Changed => "changed",
                            Issue::Cancelled => "timeout",
                        };
                        json!({"fallback":reason})
                    });
                row["case"] = name.into();
                row["ms"] = (start.elapsed().as_secs_f64() * 1000.).into();
                row
            })
            .collect(),
    )
}
