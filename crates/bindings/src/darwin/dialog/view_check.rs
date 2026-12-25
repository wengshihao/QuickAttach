//! Optional, separate executable. Always addresses its own foreground panel.
//! Accessibility verifies the selection and scroll geometry. AppKit independently
//! reads the actual selected URLs. The only button we ever invoke is Cancel.
use super::{
    pane::{Kind, Pane},
    transaction, Probe, Window,
};
use crate::darwin::{
    files,
    scan::DiskStamp,
    tree::{canonical, Folder},
};
use block2::RcBlock;
use objc2::{rc::autoreleasepool, MainThreadMarker, MainThreadOnly};
use objc2_app_kit::*;
use objc2_foundation::{NSPoint, NSRect, NSSize, NSString, NSTimer, NSURL};
use quick_core::{activation::Scope, navigation::Outcome};
use std::{
    cell::Cell,
    env,
    ffi::CString,
    fs,
    io::{self, Write},
    path::{Path, PathBuf},
    process,
    rc::Rc,
    sync::{
        mpsc::{channel, Sender},
        Arc,
    },
    thread,
    time::{Duration, Instant},
};

struct Sample {
    path: CString,
    folder: Arc<Folder>,
    stamp: DiskStamp,
}

fn path(p: &Path) -> CString {
    CString::new(p.to_str().unwrap()).unwrap()
}

fn child(base: &Path, parent: Option<Arc<Folder>>) -> io::Result<Arc<Folder>> {
    fs::create_dir(base)?;
    let path = path(base);
    let stamp = files::read(&path, true).ok_or_else(|| io::Error::other("missing directory"))?;
    Ok(Arc::new(Folder {
        source: 0,
        path,
        id: stamp.identity,
        parent,
    }))
}

fn sample(folder: &Arc<Folder>, name: &str, value: u8) -> io::Result<Sample> {
    let location = Path::new(folder.path()).join(name);
    fs::write(&location, [value])?;
    let path = path(&location);
    let stamp = files::read(&path, false).ok_or_else(|| io::Error::other("missing file"))?;
    Ok(Sample {
        path,
        folder: folder.clone(),
        stamp,
    })
}

struct Lab(PathBuf);
impl Drop for Lab {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}
impl Lab {
    fn create(scroll: bool) -> io::Result<(Self, Vec<Sample>)> {
        let executable = env::current_exe()?;
        let parent = executable
            .ancestors()
            .nth(4)
            .filter(|dir| dir.ends_with("viewlab"))
            .ok_or_else(|| io::Error::other("use scripts/test view"))?;
        let base = parent.join(format!("view-check-{}", process::id()));
        let root = child(&base, None)?;
        let lab = Self(base);
        let project = lab.0.join("Project");
        let folder = child(&project, Some(root))?;
        let mut files = Vec::new();
        if scroll {
            for i in 0..120 {
                files.push(sample(&folder, &format!("Report-{i:03}.txt"), i)?);
            }
        } else {
            for (i, name) in ["Report.txt", "Second.txt"].iter().enumerate() {
                files.push(sample(&folder, name, i as u8)?);
                fs::write(lab.0.join(name), [3])?;
            }
            for (i, name) in ["figures", "listings"].iter().enumerate() {
                let sub = child(&project.join(name), Some(folder.clone()))?;
                files.push(sample(&sub, "Example.tex", 5 + i as u8)?);
            }
        }
        Ok((lab, files))
    }
}

impl Kind {
    fn label(self) -> &'static str {
        match self {
            Self::List => "ListView",
            Self::Icons => "IconView",
            Self::Columns => "ColumnView",
        }
    }
}

fn viewport(pane: &Pane, index: usize) -> Option<(bool, f64)> {
    let row = pane.items(index, 1, false).pop()?;
    let area = pane.container.one("AXParent")?;
    if area.role() != "AXScrollArea" {
        return None;
    }
    let clip = area.rect()?;
    let frame = row.rect()?;
    if frame.width <= 0. || frame.height <= 0. {
        return None;
    }
    let offset = frame.y - clip.y;
    let visible = offset >= -1. && offset + frame.height <= clip.height + 1.;
    println!(
        "Viewport height {} item offset {offset} height {}",
        clip.height, frame.height
    );
    Some((visible, offset))
}

enum Request {
    Readback(Sender<Option<String>>),
    Finish(bool),
}

struct Run {
    requested: Kind,
    scroll: bool,
    mixed: bool,
    events: Sender<Request>,
    deadline: Instant,
}

impl Run {
    fn start(&self, probe: &Probe) -> Option<Window> {
        let mut last = None;
        while Instant::now() < self.deadline {
            thread::sleep(Duration::from_millis(150));
            let Some(window) = autoreleasepool(|_| probe.read(Scope::All, false).ok()) else {
                continue;
            };
            let Some(pane) = window.pane.as_ref() else {
                continue;
            };
            if last != Some(pane.kind) {
                last = Some(pane.kind);
                println!(
                    "Native view {} requested {}",
                    pane.kind.label(),
                    self.requested.label()
                );
            }
            if pane.kind != self.requested {
                continue;
            }
            if !self.mixed
                || (window.ok.as_ref().is_some_and(|ok| ok.enabled())
                    && pane.selection().is_some_and(|sel| sel.is_empty()))
            {
                return Some(window);
            }
        }
        None
    }

    // Never infer the row from alphabetical order or Finder preferences.
    fn at<'a>(&self, pane: &Pane, files: &'a [Sample], index: usize) -> Option<&'a Sample> {
        if !self.scroll {
            return files.get(index);
        }
        let row = pane.items(index, 1, false).pop()?;
        let name = if self.requested == Kind::Icons {
            row.id()
        } else {
            Path::new(&row.row_url()?.path)
                .file_name()?
                .to_str()?
                .to_owned()
        };
        files.iter().find(|s| {
            Path::new(s.path.to_str().unwrap())
                .file_name()
                .is_some_and(|v| v == name.as_str())
        })
    }

    fn check(&self, files: &[Sample]) -> Option<()> {
        thread::sleep(Duration::from_millis(900));
        let probe = Probe::new(process::id() as i32)?;
        let initial = self.start(&probe)?;
        let pane = initial.pane.as_ref()?;
        let view = self.requested.label();
        let cases: &[(&str, usize)] = if self.scroll {
            &[("down", 115), ("up", 3), ("nearby", 4)]
        } else {
            &[("nested", 0), ("replace", 1), ("child", 2), ("sibling", 3)]
        };
        let read = || probe.read(Scope::All, false).ok();
        for &(name, index) in cases {
            let file = self.at(pane, files, index)?;
            let before = if self.scroll {
                Some(viewport(read()?.pane.as_ref()?, index)?)
            } else {
                None
            };
            let result = transaction::choose(
                &probe,
                &initial,
                false,
                &file.path,
                file.stamp,
                &file.folder,
                &|| Instant::now() < self.deadline,
            );
            if self.scroll {
                thread::sleep(Duration::from_millis(200));
            }
            let (tx, rx) = channel();
            self.events.send(Request::Readback(tx)).ok()?;
            let actual = rx.recv_timeout(Duration::from_secs(2)).ok()??;
            let exact = canonical(&actual) == canonical(file.path.to_str().ok()?)
                && files::read(&file.path, false) == Some(file.stamp);
            let current = read()?;
            let next = current.pane.as_ref()?;
            let unchanged = current.sheet == initial.sheet
                && current.host == initial.host
                && next.kind == self.requested;
            let status = format!("{result:?}").to_lowercase();
            println!("{view} {name} {status} NSOpenPanelURL {exact} view preserved {unchanged}");
            if let Some((visible, offset)) = before {
                let after = viewport(next, index)?;
                let stable = name == "nearby";
                let revealed = visible == stable && after.0 && (!stable || after.1 == offset);
                println!("{view} {name} revealed {revealed}");
                if !revealed {
                    return None;
                }
            }
            if result != Outcome::Verified || !exact || !unchanged {
                println!(
                    "Readback {:?} {:?} {} {}",
                    current.ok.map(|ok| ok.enabled()),
                    next.selection().map(|s| s.len()),
                    next.container.writable("AXSelectedChildren"),
                    file.folder.valid()
                );
                return None;
            }
        }
        Some(())
    }
}

fn selected(panel: &NSOpenPanel) -> Option<String> {
    let urls = panel.URLs();
    if !panel.isVisible() || urls.count() != 1 {
        return None;
    }
    let url = urls.firstObject()?;
    if !url.isFileURL()
        || url.hasDirectoryPath()
        || url.fragment().is_some()
        || url.query().is_some()
        || url
            .host()
            .is_some_and(|h| !matches!(h.to_string().as_str(), "" | "localhost"))
    {
        return None;
    }
    Some(url.path()?.to_string())
}

#[allow(deprecated)]
pub fn run_view_check() {
    let args: Vec<_> = env::args().skip(1).collect();
    let Some(requested) = [Kind::List, Kind::Icons, Kind::Columns]
        .into_iter()
        .find(|k| args.first().is_some_and(|v| v == k.label()))
    else {
        eprintln!("Provide a native view identifier");
        process::exit(2)
    };
    let mode = args.get(1).map_or("", String::as_str);
    if args.len() > 2 || !matches!(mode, "" | "--scroll" | "--mixed") || !Probe::trusted() {
        eprintln!("Expected --scroll or --mixed and Accessibility permission for the test app.");
        process::exit(2)
    }
    let mtm = MainThreadMarker::new().unwrap();
    let app = NSApplication::sharedApplication(mtm);
    app.setActivationPolicy(NSApplicationActivationPolicy::Regular);
    let scroll = mode == "--scroll";
    let mixed = mode == "--mixed";
    let (lab, files) = Lab::create(scroll).unwrap();
    let dir = if scroll {
        lab.0.join("Project")
    } else {
        lab.0.clone()
    };
    let panel = NSOpenPanel::openPanel(mtm);
    let title = NSString::from_str("QuickAttach View Check");
    panel.setTitle(Some(&title));
    panel.setMessage(Some(&NSString::from_str(requested.label())));
    panel.setPrompt(Some(&NSString::from_str("Open")));
    panel.setAllowsMultipleSelection(true);
    panel.setCanChooseFiles(true);
    panel.setCanChooseDirectories(mixed);
    panel.setDirectoryURL(Some(&NSURL::fileURLWithPath_isDirectory(
        &NSString::from_str(dir.to_str().unwrap()),
        true,
    )));
    let window = unsafe {
        NSWindow::initWithContentRect_styleMask_backing_defer(
            NSWindow::alloc(mtm),
            NSRect::new(NSPoint::new(0., 0.), NSSize::new(860., 560.)),
            NSWindowStyleMask::Titled | NSWindowStyleMask::Closable,
            NSBackingStoreType::Buffered,
            false,
        )
    };
    unsafe {
        window.setReleasedWhenClosed(false);
    }
    window.setTitle(&title);
    window.center();
    window.makeKeyAndOrderFront(None);
    let passed = Rc::new(Cell::new(false));
    let success = passed.clone();
    let done = RcBlock::new(move |answer: NSModalResponse| {
        let clean = fs::remove_dir_all(&lab.0).is_ok();
        let _ = io::stdout().flush();
        process::exit(i32::from(
            !clean || answer != NSModalResponseCancel || !success.get(),
        ));
    });
    panel.beginSheetModalForWindow_completionHandler(&window, &done);
    app.activateIgnoringOtherApps(true);
    let deadline = Instant::now() + Duration::from_secs(100);
    let (events, inbox) = channel();
    let run = Run {
        requested,
        scroll,
        mixed,
        events,
        deadline,
    };
    thread::spawn(move || {
        autoreleasepool(|_| {
            let ok = run.check(&files).is_some();
            let _ = run.events.send(Request::Finish(ok));
        })
    });
    let tick = RcBlock::new(move |_: std::ptr::NonNull<NSTimer>| {
        match inbox.try_recv() {
            Ok(Request::Readback(tx)) => {
                let _ = tx.send(selected(&panel));
                return;
            }
            Ok(Request::Finish(value)) => passed.set(value),
            Err(std::sync::mpsc::TryRecvError::Empty) if Instant::now() < deadline => return,
            _ => {}
        }
        unsafe {
            panel.cancel(None);
        }
    });
    let _timer =
        unsafe { NSTimer::scheduledTimerWithTimeInterval_repeats_block(0.01, true, &tick) };
    app.run();
}
