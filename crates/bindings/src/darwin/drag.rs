//! Both panels publish exactly one NSURL on AppKit's drag pasteboard. Finder
//! and file dialogs decide how to consume it. No synthetic input, clipboard
//! writes, file moves or automatic confirmation are involved.
use super::{
    files,
    scan::DiskStamp,
    tree::{canonical, Folder},
};
use block2::RcBlock;
use objc2::{
    define_class, msg_send, rc::Retained, runtime::ProtocolObject, DefinedClass, MainThreadOnly,
};
use objc2::{AnyThread, Message};
use objc2_app_kit::{
    NSDragOperation, NSDraggingContext, NSDraggingItem, NSDraggingSession, NSDraggingSource,
    NSEvent, NSImage, NSView,
};
use objc2_foundation::{NSArray, NSObject, NSObjectProtocol, NSPoint, NSRect, NSSize, NSURL};
use std::cell::RefCell;

struct DragState {
    finish: RcBlock<dyn Fn(usize)>,
    // The source panel may be dismissed while the pointer is over another app.
    _view: Retained<NSView>,
}

thread_local! {
    static ACTIVE: RefCell<Option<Retained<QuickAttachFileDrag>>> = const{RefCell::new(None)};
}

define_class!(
    #[unsafe(super = NSObject)]
    #[thread_kind = MainThreadOnly]
    #[ivars = DragState]
    struct QuickAttachFileDrag;

    unsafe impl NSObjectProtocol for QuickAttachFileDrag {}
    unsafe impl NSDraggingSource for QuickAttachFileDrag {
        #[unsafe(method(draggingSession:sourceOperationMaskForDraggingContext:))]
        fn operations(
            &self,
            _session: &NSDraggingSession,
            _context: NSDraggingContext,
        ) -> NSDragOperation {
            NSDragOperation::Copy
        }
        #[unsafe(method(ignoreModifierKeysForDraggingSession:))]
        fn ignore_modifiers(&self, _session: &NSDraggingSession) -> bool {
            true
        }

        #[unsafe(method(draggingSession:endedAtPoint:operation:))]
        fn ended(&self, _session: &NSDraggingSession, _point: NSPoint, operation: NSDragOperation) {
            let source = ACTIVE.with(|active| {
                let mut current = active.borrow_mut();
                if current.as_deref().is_some_and(|s| std::ptr::eq(s, self)) {
                    current.take()
                } else {
                    None
                }
            });
            if let Some(source) = source {
                source.ivars().finish.call((operation.0,));
            }
        }
    }
);

/// Main thread only. The event is the original left button press for this view.
/// The callback is owned by the source until AppKit ends the session.
pub(super) fn begin(
    view: &NSView,
    event: &NSEvent,
    url: &NSURL,
    stamp: DiskStamp,
    folder: &Folder,
    icon: &NSImage,
    finish: RcBlock<dyn Fn(usize)>,
) -> bool {
    if ACTIVE.with(|active| active.borrow().is_some()) || view.window().is_none() {
        return false;
    }
    let Some(item) = drag_item(url, stamp, folder) else {
        return false;
    };
    let start = view.convertPoint_fromView(event.locationInWindow(), None);
    let frame = NSRect::new(
        NSPoint::new(start.x - 18., start.y - 18.),
        NSSize::new(36., 36.),
    );
    unsafe {
        item.setDraggingFrame_contents(frame, Some(icon.as_ref()));
    }
    let state = DragState {
        finish,
        _view: view.retain(),
    };
    let source = QuickAttachFileDrag::alloc(view.mtm()).set_ivars(state);
    let source: Retained<QuickAttachFileDrag> = unsafe { msg_send![super(source), init] };
    ACTIVE.with(|active| *active.borrow_mut() = Some(source.clone()));
    let session = view.beginDraggingSessionWithItems_event_source(
        &NSArray::from_slice(&[&*item]),
        event,
        ProtocolObject::from_ref(&*source),
    );
    session.setAnimatesToStartingPositionsOnCancelOrFail(true);
    true
}

fn drag_item(url: &NSURL, stamp: DiskStamp, folder: &Folder) -> Option<Retained<NSDraggingItem>> {
    if !url.isFileURL()
        || url.hasDirectoryPath()
        || url.query().is_some()
        || url.fragment().is_some()
        || url
            .host()
            .is_some_and(|host| !matches!(host.to_string().as_str(), "" | "localhost"))
    {
        return None;
    }
    // Reject a path replacement even if the row was valid at mouse-down.
    let path = unsafe { std::ffi::CStr::from_ptr(url.fileSystemRepresentation().as_ptr()) };
    let (parent, leaf) = path.to_str().ok()?.rsplit_once('/')?;
    if !super::scan::allowed(leaf.as_bytes())
        || canonical(parent) != canonical(folder.path())
        || !folder.valid()
        || files::read(path, false) != Some(stamp)
    {
        return None;
    }
    Some(NSDraggingItem::initWithPasteboardWriter(
        NSDraggingItem::alloc(),
        ProtocolObject::from_ref(url),
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    use objc2_foundation::NSString;
    use std::{ffi::CString, fs};
    #[test]
    fn native_drag_exports_the_exact_file_url_and_rejects_a_replacement() {
        objc2::rc::autoreleasepool(|_| {
            let root = std::env::temp_dir().join(format!("qa-drag-{}", std::process::id()));
            fs::create_dir(&root).unwrap();
            let location = CString::new(root.to_str().unwrap()).unwrap();
            let folder = Folder {
                source: 0,
                id: files::read(&location, true).unwrap().identity,
                path: location,
                parent: None,
            };
            let file = root.join("报价 单 #2.pdf");
            fs::write(&file, b"first").unwrap();
            let path = file.to_str().unwrap();
            let url = NSURL::fileURLWithPath_isDirectory(&NSString::from_str(path), false);
            let stamp = files::read(&CString::new(path).unwrap(), false).unwrap();
            let item = drag_item(&url, stamp, &folder).unwrap();
            let value = item.item();
            let writer = value.downcast_ref::<NSURL>().unwrap();
            assert_eq!(writer, &*url);
            // Exercise AppKit's actual URL serialization. This isolated board
            // has no connection to the user's general pasteboard.
            use objc2_app_kit::{NSPasteboard, NSPasteboardTypeFileURL};
            let board = NSPasteboard::pasteboardWithUniqueName();
            let writers = NSArray::from_slice(&[ProtocolObject::from_ref(writer)]);
            assert!(board.writeObjects(&writers));
            let encoded = board.stringForType(unsafe { NSPasteboardTypeFileURL });
            unsafe {
                let _: () = msg_send![&*board, releaseGlobally];
            }
            let decoded = NSURL::URLWithString(&encoded.unwrap()).unwrap();
            assert!(decoded.isFileURL());
            assert_eq!(decoded.path().unwrap().to_string(), path);

            // A different folder may have a hard link to the same file.
            let other = root.join("other");
            fs::create_dir(&other).unwrap();
            let linked = other.join("report.pdf");
            fs::hard_link(&file, &linked).unwrap();
            let alias = NSURL::fileURLWithPath_isDirectory(
                &NSString::from_str(linked.to_str().unwrap()),
                false,
            );
            let actual = files::read(&CString::new(path).unwrap(), false).unwrap();
            assert!(drag_item(&alias, actual, &folder).is_none());
            assert!(drag_item(&url, actual, &folder).is_some());
            let moved = root.join("original.pdf");
            fs::rename(&file, &moved).unwrap();
            assert!(drag_item(&url, actual, &folder).is_none());
            fs::write(&file, b"other").unwrap();
            assert!(drag_item(&url, actual, &folder).is_none());
            assert_eq!(fs::read(&moved).unwrap(), b"first");
            fs::remove_dir_all(root).unwrap();
        });
    }
}
