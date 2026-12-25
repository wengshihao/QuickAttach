//! The first-run view is separate from permission requests. A selection
//! changes explanatory text only. Only Get Started may open source folders.
use super::*;
use objc2_foundation::NSProcessInfo;

#[derive(Default)]
#[repr(C)]
pub struct Options {
    folders: u8,
    nested: bool,
    scope: u8,
}

pub struct Setup {
    toggles: Vec<Retained<NSButton>>,
    nested: Retained<NSButton>,
    menu: Retained<NSPopUpButton>,
    hint: Retained<NSTextField>,
    privacy: Retained<NSTextField>,
    next: Retained<NSButton>,
    manual: Retained<NSButton>,
    status: Retained<NSTextField>,
}

struct Page<'a> {
    controls: Controls<'a>,
    body: &'a NSView,
}

impl<'a> Page<'a> {
    fn new(body: &'a NSView, target: &'a AnyObject) -> Self {
        Self {
            body,
            controls: Controls {
                target,
                mtm: body.mtm(),
            },
        }
    }
    fn heading(&self, title: &NSString, symbol: &str, y: f64, color: &NSColor) {
        self.body.icon(symbol, 36., y, color);
        self.body.line(title, Title, 56., y, 366.);
    }
    fn line(&self, title: &NSString, y: f64) {
        self.body.line(title, Hint, 56., y, 366.);
    }
    fn intro(&self, hint: &str) {
        self.heading(
            &text("QuickAttach"),
            "paperclip",
            32.,
            &NSColor::systemTealColor(),
        );
        self.body.line(&local(hint), Hint, 24., 59., 398.);
        for y in [82., 301.] {
            let line = NSBox::new(self.controls.mtm);
            line.setBoxType(NSBoxType::Separator);
            place(self.body, &line, rect(26., y, 396., 1.));
        }
    }
    fn actions(
        &self,
        left: &str,
        cancel: Sel,
        right: &str,
        proceed: Sel,
    ) -> (Retained<NSButton>, Retained<NSButton>) {
        let secondary = self.controls.button(&local(left), cancel);
        let primary = self.controls.button(&local(right), proceed);
        for button in [&primary, &secondary] {
            button.setControlSize(NSControlSize::Large);
            button.sizeToFit();
        }
        primary.setKeyEquivalent(&text("\r"));
        primary.setBezelColor(Some(&NSColor::controlAccentColor()));
        let width = (primary.frame().size.width + 12.).max(128.);
        place(
            self.body,
            &secondary,
            rect(
                26.,
                317.,
                (secondary.frame().size.width + 10.).max(106.),
                40.,
            ),
        );
        place(self.body, &primary, rect(422. - width, 317., width, 40.));
        (secondary, primary)
    }
    fn toggle(&self, title: &str, x: f64, y: f64, on: bool) -> Retained<NSButton> {
        let check = self.controls.checkbox(&local(title), sel!(changed), on);
        check.sizeToFit();
        place(
            self.body,
            &check,
            rect(x, y - 12., check.frame().size.width + 4., 24.),
        );
        check
    }
    fn choices(&self, initial: Options) -> Setup {
        self.intro("Pick a file in one click or drag it into a chat.");
        let tint = NSColor::systemTealColor();
        self.heading(&local("Folders"), "folder", 109., &tint);
        let toggles = ["Downloads", "Desktop", "Documents"]
            .iter()
            .enumerate()
            .map(|(i, name)| {
                self.toggle(
                    name,
                    58. + i as f64 * 119.,
                    139.,
                    initial.folders & (1 << i) != 0,
                )
            })
            .collect();
        let nested = self.toggle("Subfolders", 58., 167., initial.nested);
        self.heading(
            &local("Automatic suggestions"),
            "rectangle.on.rectangle",
            217.,
            &tint,
        );
        let menu = self.controls.scope(&text("allApps"), sel!(changed), false);
        place(self.body, &menu, rect(260., 203., 162., 28.));
        let hint = self.body.line(&text(""), Hint, 56., 249., 370.);
        let privacy = self.body.line(&text(""), Hint, 56., 272., 370.);
        let (manual, next) =
            self.actions("Set Up Manually", sel!(manual), "Get Started", sel!(start));
        let status = self
            .body
            .line(&local("Checking folder access…"), Caption, 24., 337., 236.);
        status.setHidden(true);
        let setup = Setup {
            toggles,
            nested,
            menu,
            hint,
            privacy,
            next,
            manual,
            status,
        };
        setup.read();
        setup
    }
    fn result(
        &self,
        connected: &NSString,
        skipped: &NSString,
        automatic: bool,
        pending: bool,
        conflict: bool,
    ) {
        for child in self.body.subviews().to_vec() {
            child.removeFromSuperview();
        }
        self.intro(if conflict {
            "Click the paper clip in the menu bar."
        } else {
            "Press ⌥⇧A or click the paper clip in the menu bar."
        });
        let ready = NSColor::systemGreenColor();
        let tint = NSColor::systemTealColor();
        let format = |key: &str, value: &NSString| {
            text(&local(key).to_string().replace("%@", &value.to_string()))
        };
        if skipped.is_empty() {
            self.heading(
                &local("Folders connected"),
                "checkmark.circle.fill",
                111.,
                &ready,
            );
            self.line(connected, 141.);
        } else if !connected.is_empty() {
            self.heading(
                &format("%@ is ready", connected),
                "checkmark.circle.fill",
                111.,
                &ready,
            );
            self.line(&format("No access to %@.", skipped), 141.);
        } else {
            self.heading(
                &format("No access to %@.", skipped),
                "exclamationmark.triangle",
                111.,
                &NSColor::systemOrangeColor(),
            );
            self.line(&local("You can add these folders later in Settings."), 141.);
        }
        if pending {
            self.heading(
                &local("Allow automatic suggestions"),
                "rectangle.on.rectangle",
                191.,
                &tint,
            );
            self.line(
                &local("In System Settings → Privacy & Security, turn on"),
                223.,
            );
            let modern = NSProcessInfo::processInfo()
                .operatingSystemVersion()
                .majorVersion
                >= 27;
            self.line(
                &local(if modern {
                    "QuickAttach in Device Control and Data Access."
                } else {
                    "QuickAttach in Accessibility."
                }),
                245.,
            );
            self.line(
                &local("If it’s missing, drag QuickAttach into the list."),
                276.,
            );
            self.actions(
                "Suggested Files",
                sel!(files),
                "Open System Settings…",
                sel!(openPrivacy),
            );
        } else if automatic {
            self.heading(
                &local("Automatic suggestions are on."),
                "checkmark.circle.fill",
                191.,
                &ready,
            );
            self.line(
                &local("Pick a suggestion, then confirm in the file picker."),
                223.,
            );
            self.actions("Settings…", sel!(preferences), "Done", sel!(close));
        } else {
            self.heading(&local("Suggested Files"), "paperclip", 191., &tint);
            if connected.is_empty() {
                self.line(&local("Choose a folder for suggestions."), 223.);
                self.actions("Done", sel!(close), "Manage Folders…", sel!(preferences));
            } else {
                self.line(&local("Drag a file into a chat or website."), 223.);
                self.actions(
                    "Settings…",
                    sel!(preferences),
                    "Suggested Files",
                    sel!(files),
                );
            }
        }
        let close = self
            .controls
            .glyph(&local("Close Esc"), "xmark", sel!(close));
        place(self.body, &close, rect(393., 17., 32., 30.));
        if let Some(window) = self.body.window() {
            window.invalidateShadow();
        }
    }
}

impl Setup {
    fn read(&self) -> Options {
        let folders = self
            .toggles
            .iter()
            .enumerate()
            .fold(0, |mask, (i, button)| {
                mask | ((button.state() == 1) as u8) << i
            });
        self.next.setEnabled(folders != 0);
        self.nested.setEnabled(folders != 0);
        let choice = self
            .menu
            .selectedItem()
            .and_then(|item| item.representedObject())
            .and_then(|value| value.downcast_ref::<NSString>().map(|s| s.to_string()));
        let (scope, hint) = match choice.as_deref() {
            Some("allApps") => (4, "Show suggestions in Finder and system file dialogs."),
            Some("browsers") => (3, "Safari and Chrome file pickers only."),
            _ => (
                0,
                "Use Suggested Files from the menu bar or with a shortcut.",
            ),
        };
        self.hint.setStringValue(&local(hint));
        let note = if scope == 0 {
            text("")
        } else {
            local("Accessibility lets QuickAttach read and control other apps.")
        };
        self.privacy.setStringValue(&note);
        Options {
            folders,
            nested: self.nested.state() == 1,
            scope,
        }
    }
}

#[no_mangle]
pub extern "C" fn qa_setup_new(body: &NSView, target: &AnyObject, initial: Options) -> *mut Setup {
    Box::into_raw(Box::new(Page::new(body, target).choices(initial)))
}
#[no_mangle]
pub extern "C" fn qa_setup_read(setup: &Setup) -> Options {
    setup.read()
}
#[no_mangle]
pub extern "C" fn qa_setup_wait(setup: &Setup) {
    setup.menu.setEnabled(false);
    for button in &setup.toggles {
        button.setEnabled(false);
    }
    setup.nested.setEnabled(false);
    setup.next.setEnabled(false);
    setup.manual.setHidden(true);
    setup.status.setHidden(false);
}
#[no_mangle]
pub extern "C" fn qa_setup_result(
    body: &NSView,
    target: &AnyObject,
    connected: &NSString,
    skipped: &NSString,
    automatic: bool,
    trusted: bool,
    conflict: bool,
) {
    let enabled = automatic && !connected.is_empty();
    Page::new(body, target).result(connected, skipped, enabled, enabled && !trusted, conflict);
}
/// # Safety
/// Release the initial controls on the main thread after use.
#[no_mangle]
pub unsafe extern "C" fn qa_setup_release(ptr: *mut Setup) {
    if !ptr.is_null() {
        drop(Box::from_raw(ptr))
    }
}
