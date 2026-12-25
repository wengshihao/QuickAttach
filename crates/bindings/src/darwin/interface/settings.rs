//! Settings are rendered on demand. Only the selected page allocates
//! controls. Keep the old folder offset when changing a single preference.
use super::*;
use crate::darwin::{
    keys::{Bindings, GLOBAL},
    scrollbar::install_scrollbar,
};
use quick_core::activation::Access;

define_class!(
    #[unsafe(super=NSView)]
    #[thread_kind=MainThreadOnly]
    struct QuickAttachSettings;
    unsafe impl NSObjectProtocol for QuickAttachSettings {}
    impl QuickAttachSettings {
        #[unsafe(method(mouseDownCanMoveWindow))]
        fn movable(&self) -> bool {
            true
        }
        #[unsafe(method(mouseDown:))]
        fn drag(&self, event: &NSEvent) {
            if let Some(window) = self.window() {
                window.performWindowDragWithEvent(event);
            }
        }
        #[unsafe(method(drawRect:))]
        fn draw(&self, _dirty: NSRect) {
            NSColor::windowBackgroundColor().setFill();
            NSBezierPath::bezierPathWithRoundedRect_xRadius_yRadius(self.bounds(), 20., 20.).fill();
        }
    }
);

#[repr(C)]
pub struct Settings {
    hot: isize,
    recording: isize,
    shortcuts: bool,
    conflict: bool,
    compare: bool,
    updates: bool,
    automatic: bool,
    pilot: bool,
    access: u8,
}

#[derive(Clone, Copy)]
#[repr(C)]
pub struct Source {
    enabled: bool,
    nested: bool,
    failed: bool,
}

fn offset(view: &NSView) -> f64 {
    for card in view.subviews().to_vec() {
        for child in card.subviews().to_vec() {
            if let Some(scroll) = child.downcast_ref::<NSScrollView>() {
                let visible = scroll.documentVisibleRect();
                return scroll.documentView().map_or(0., |document| {
                    document.bounds().size.height - visible.origin.y - visible.size.height
                });
            }
        }
    }
    0.
}

impl Controls<'_> {
    fn navigation(&self, root: &NSView, shortcuts: bool) {
        root.line(&text("QuickAttach"), Title, 22., 538., 135.);
        let titles = NSArray::from_retained_slice(&[local("General"), local("Shortcuts")]);
        let tabs = unsafe {
            NSSegmentedControl::segmentedControlWithLabels_trackingMode_target_action(
                &titles,
                NSSegmentSwitchTracking::SelectOne,
                Some(self.target),
                Some(sel!(changePage:)),
                self.mtm,
            )
        };
        tabs.setSelectedSegment(isize::from(shortcuts));
        tabs.setSegmentStyle(NSSegmentStyle::Rounded);
        tabs.setSegmentDistribution(NSSegmentDistribution::FillEqually);
        label(&tabs, &local("QuickAttach Settings"));
        place(root, &tabs, rect(176., 523., 212., 30.));
        let close = self.glyph(&local("Close Settings"), "xmark", sel!(closePreferences));
        close.setToolTip(Some(&local("Close Settings  Esc")));
        place(root, &close, rect(511., 523., 32., 30.));
    }
    fn folders(
        &self,
        root: &NSView,
        paths: &NSArray<NSString>,
        sources: &[Source],
        offset: f64,
        pilot: bool,
    ) {
        root.line(&local("Folders"), Heading, 23., 486., 230.);
        let add = self.button(&local("Add Folder…"), sel!(folderOptions:));
        add.setImage(symbol("plus").as_deref());
        add.setImagePosition(NSCellImagePosition::ImageLeading);
        add.sizeToFit();
        let w = add.frame().size.width;
        place(root, &add, rect(544. - w, 470., w, 32.));
        let card = root.card(309., 156.);
        let scroll = NSScrollView::initWithFrame(
            NSScrollView::alloc(self.mtm),
            rect(3., 3., card.bounds().size.width - 6., 150.),
        );
        scroll.setDrawsBackground(false);
        if sources.len() > 3 {
            install_scrollbar(&scroll);
        }
        let height = 150f64.max(sources.len() as f64 * 50.);
        let width = scroll.contentSize().width;
        let content = NSView::initWithFrame(NSView::alloc(self.mtm), rect(0., 0., width, height));
        if sources.is_empty() {
            content.icon(
                "folder.badge.plus",
                width / 2.,
                91.,
                &NSColor::secondaryLabelColor(),
            );
            let empty = content.line(
                &local("Add your first folder above."),
                Body,
                12.,
                58.,
                width - 24.,
            );
            empty.setTextColor(Some(&NSColor::secondaryLabelColor()));
            empty.setAlignment(NSTextAlignment::Center);
        }
        for (i, source) in sources.iter().enumerate() {
            let path = paths.objectAtIndex(i);
            let y = height - 50. * i as f64 - 25.;
            if i > 0 {
                content.separator(y + 25.);
            }
            self.folder(&content, &path, *source, i as isize, y, pilot);
        }
        scroll.setDocumentView(Some(&content));
        card.addSubview(&scroll);
        content.scrollPoint(NSPoint::new(
            0.,
            (height - scroll.contentSize().height - offset).max(0.),
        ));
    }

    fn folder(
        &self,
        view: &NSView,
        path: &NSString,
        source: Source,
        index: isize,
        y: f64,
        pilot: bool,
    ) {
        let location = (!path.is_empty()).then_some(path);
        let title = location.map_or_else(
            || local("Folder unavailable"),
            |path| path.lastPathComponent(),
        );
        let (icon, color, subtitle, option, action) = if !source.enabled {
            (
                "pause.circle",
                NSColor::secondaryLabelColor(),
                local("Paused"),
                local("Resume"),
                sel!(pause:),
            )
        } else if source.failed || location.is_none() {
            (
                "exclamationmark.triangle",
                NSColor::systemOrangeColor(),
                local("Could not watch this folder"),
                local("Reauthorize"),
                sel!(renew:),
            )
        } else {
            (
                "folder.fill",
                NSColor::systemBlueColor(),
                path.stringByAbbreviatingWithTildeInPath(),
                local("Pause"),
                sel!(pause:),
            )
        };
        view.icon(icon, 25., y, &color);
        view.line(&title, Medium, 46., y + 9., 178.)
            .setToolTip(location);
        view.line(&subtitle, Detail, 46., y - 9., 178.)
            .setToolTip(location);
        if !pilot {
            let nested =
                self.checkbox(&local("Subfolders"), sel!(toggleSubfolders:), source.nested);
            nested.setTag(index);
            let hint = text(&format!("{} · {title}", local("Include subfolders")));
            nested.setToolTip(Some(&hint));
            label(&nested, &hint);
            place(view, &nested, rect(232., y - 12., 119., 24.));
        }
        let toggle = self.link(&option, action);
        toggle.setTag(index);
        label(&toggle, &text(&format!("{option} {title}")));
        if source.enabled && !source.failed && location.is_some() {
            toggle.setContentTintColor(Some(&NSColor::secondaryLabelColor()));
        }
        place(view, &toggle, rect(354., y - 14., 103., 28.));
        let remove = self.glyph(
            &text(&format!("{} {title}", local("Remove"))),
            "minus.circle",
            sel!(remove:),
        );
        remove.setTag(index);
        place(view, &remove, rect(462., y - 14., 32., 28.));
    }

    fn automatic(&self, card: &NSView, scope: &NSString, access: Access) {
        card.icon(
            "rectangle.on.rectangle",
            28.,
            191.,
            &NSColor::secondaryLabelColor(),
        );
        card.line(&local("Automatic suggestions"), Medium, 49., 191., 178.);
        let menu = self.scope(scope, sel!(changeScope:), true);
        place(card, &menu, rect(344., 177., 165., 28.));
        let needs_access = matches!(access, Access::Pending | Access::Restore);
        if needs_access {
            let grant = self.link(&local("System Settings…"), sel!(openAccessSettings));
            grant.setToolTip(Some(&NSBundle::mainBundle().bundlePath()));
            place(card, &grant, rect(353., 152., 156., 28.));
        } else if access == Access::Active {
            card.icon(
                "checkmark.circle.fill",
                323.,
                191.,
                &NSColor::systemGreenColor(),
            );
        }
        let detail = match access {
            Access::Off => "Use Suggested Files from the menu bar or with a shortcut.",
            Access::Pending => "Allow QuickAttach in Privacy & Security.",
            Access::Restore => "Paused. If on, remove and re-add QuickAttach.",
            Access::Active => match scope.to_string().as_str() {
                "allApps" => "Suggestions are on in Finder and system file dialogs.",
                "browsers" => "Suggestions appear in Safari and Chrome.",
                _ => "Automatic suggestions are on.",
            },
        };
        let note = card.line(
            &local(detail),
            Caption,
            49.,
            166.,
            if needs_access { 305. } else { 462. },
        );
        if needs_access {
            note.setTextColor(Some(&NSColor::labelColor()));
        }
    }

    fn options(&self, root: &NSView, state: &Settings, scope: &NSString) {
        let card = root.card(72., 218.);
        card.separator(143.);
        card.separator(67.);
        if state.pilot {
            card.line(&local("Safari suggestions · Pilot"), Body, 17., 179., 410.);
        } else {
            let access = match state.access {
                1 => Access::Pending,
                2 => Access::Restore,
                3 => Access::Active,
                _ => Access::Off,
            };
            self.automatic(&card, scope, access);
        }
        let tint = NSColor::secondaryLabelColor();
        card.icon("rectangle.split.2x1", 28., 116., &tint);
        let compare = self.checkbox(
            &local("Compare PDFs locally"),
            sel!(toggleCompare:),
            state.compare,
        );
        place(&card, &compare, rect(49., 104., 445., 24.));
        card.line(
            &local("Only when you compare. Up to 25 MiB and 30 pages per PDF."),
            Caption,
            49.,
            91.,
            462.,
        );
        if state.updates {
            card.icon("arrow.triangle.2.circlepath", 28., 34., &tint);
            let updates = self.checkbox(
                &local("Automatically check for updates"),
                sel!(setAutomaticUpdates:),
                state.automatic,
            );
            updates.setToolTip(Some(&local(
                "Show a reminder for new versions. Download only when I choose to update.",
            )));
            place(&card, &updates, rect(49., 22., 268., 24.));
            let check = self.link(&local("Check for Updates…"), sel!(checkForUpdates));
            place(&card, &check, rect(331., 18., 178., 32.));
        } else {
            card.icon("lock", 28., 34., &tint);
            card.line(
                &local("QuickAttach keeps files and suggestions on this Mac."),
                Caption,
                49.,
                34.,
                452.,
            );
        }
        let more = self.glyph(
            &local("More Actions"),
            "ellipsis.circle",
            sel!(settingsOptions:),
        );
        place(root, &more, rect(19., 20., 32., 32.));
        let version = NSBundle::mainBundle()
            .objectForInfoDictionaryKey(&text("CFBundleShortVersionString"))
            .and_then(|s| s.downcast_ref::<NSString>().map(|v| v.to_string()))
            .unwrap_or_default();
        root.line(
            &text(&format!("QuickAttach {version}")),
            Caption,
            58.,
            36.,
            236.,
        );
        let recent = self.button(&local("Suggested Files"), sel!(showFiles));
        place(root, &recent, rect(404., 20., 140., 32.));
    }

    fn shortcuts(
        &self,
        root: &NSView,
        state: &Settings,
        bindings: &Bindings,
        notice: Option<&NSString>,
    ) {
        root.line(&local("System-wide"), Heading, 23., 486., 267.);
        let global = root.card(397., 68.);
        global.icon("keyboard", 28., 34., &NSColor::secondaryLabelColor());
        let caption = local("Show QuickAttach");
        global.line(&caption, Medium, 49., 34., 213.);
        let popup = self.popup(sel!(changeHotKey:), &caption);
        let space = local("Space").to_string();
        for (key, _) in GLOBAL {
            let name = if key == b' ' {
                space.clone()
            } else {
                (key as char).to_string()
            };
            popup.addItemWithTitle(&text(&format!("⌥⇧{name}")));
        }
        popup.addItemWithTitle(&local("Off"));
        popup.selectItemAtIndex(if state.hot as usize <= GLOBAL.len() {
            state.hot
        } else {
            0
        });
        place(&global, &popup, rect(377., 18., 130., 32.));
        if state.conflict {
            global.icon(
                "exclamationmark.triangle.fill",
                352.,
                34.,
                &NSColor::systemOrangeColor(),
            );
        }
        root.line(&local("Suggested Files"), Heading, 23., 360., 223.);
        let reset = self.link(&local("Restore Defaults"), sel!(resetShortcuts));
        reset.setAlignment(NSTextAlignment::Right);
        place(root, &reset, rect(388., 346., 152., 28.));
        let card = root.card(86., 250.);
        for (index, (enabled, key)) in bindings.rows().enumerate() {
            let y = 225. - 50. * index as f64;
            if index > 0 {
                card.separator(y + 25.);
            }
            let title = command(index);
            let check = self.checkbox(&title, sel!(toggleShortcut:), enabled);
            check.setTag(index as isize);
            let describe =
                |key: &str| text(&local(key).to_string().replace("%@", &title.to_string()));
            label(&check, &describe("Enable shortcut for %@"));
            place(&card, &check, rect(18., y - 12., 305., 24.));
            let recording = state.recording == index as isize;
            let caption = if recording {
                local("Press keys…")
            } else {
                text(&key.title(&space))
            };
            let change = self.button(&caption, sel!(recordShortcut:));
            change.setTag(index as isize);
            change.setEnabled(recording || enabled);
            label(&change, &describe("Change shortcut for %@"));
            change.setToolTip(Some(&local("Click and press a new shortcut.")));
            if recording {
                change.setBezelColor(Some(&NSColor::controlAccentColor()));
            }
            place(&card, &change, rect(377., y - 16., 130., 32.));
        }
        let hint = local(if state.conflict {
            "Shortcut in use. Choose another."
        } else if state.recording >= 0 {
            "Press a letter, Space or Return. Esc cancels."
        } else {
            "Click a key to change it. Uncheck an action to turn off its shortcut."
        });
        let message = root.line(notice.unwrap_or(&hint), Caption, 23., 49., 520.);
        if notice.is_some() || state.conflict {
            message.setTextColor(Some(&NSColor::systemRedColor()));
        }
    }

    pub(super) fn scope(
        &self,
        current: &NSString,
        action: Sel,
        all: bool,
    ) -> Retained<NSPopUpButton> {
        let menu = self.popup(action, &local("Automatic suggestions"));
        for (name, title) in [
            ("allApps", "All Apps"),
            ("browsers", "Browsers Only"),
            ("safariOnly", "Safari Only"),
            ("chromeOnly", "Chrome Only"),
            ("off", "Off"),
        ] {
            if !all && matches!(name, "safariOnly" | "chromeOnly") {
                continue;
            }
            if name == "off" {
                if let Some(items) = menu.menu() {
                    items.addItem(&NSMenuItem::separatorItem(self.mtm));
                }
            }
            let caption = local(title);
            menu.addItemWithTitle(&caption);
            if let Some(item) = menu.lastItem() {
                unsafe {
                    item.setRepresentedObject(Some(&text(name)));
                }
            }
            if *current == *text(name) {
                menu.selectItemWithTitle(&caption);
            }
        }
        menu
    }
}

fn command(index: usize) -> Text {
    let titles = [
        "Preview",
        "Show in Finder",
        "Compare PDFs…",
        "Copy File Path",
        "Create PNG from Clipboard",
    ];
    local(titles.get(index).unwrap_or(&""))
}

#[no_mangle]
pub extern "C" fn qa_command_title(index: usize) -> *mut NSString {
    Retained::into_raw(command(index))
}

/// # Safety
/// Run on AppKit's main thread. The path and flag arrays have the same length.
/// Target is the application delegate, which owns the preferences window.
#[no_mangle]
pub unsafe extern "C" fn qa_settings_show(
    window: &NSWindow,
    target: &AnyObject,
    state: Settings,
    scope: &NSString,
    bindings: &Bindings,
    notice: Option<&NSString>,
    paths: &NSArray<NSString>,
    sources: *const Source,
) {
    let mtm = window.mtm();
    let Some(old) = window.contentView() else {
        return;
    };
    let controller = Controls { target, mtm };
    let root: Retained<QuickAttachSettings> =
        msg_send![QuickAttachSettings::alloc(mtm),initWithFrame:old.bounds()];
    controller.navigation(&root, state.shortcuts);
    if state.shortcuts {
        controller.shortcuts(&root, &state, bindings, notice);
    } else {
        let flags = if paths.count() == 0 {
            &[]
        } else {
            std::slice::from_raw_parts(sources, paths.count())
        };
        controller.folders(&root, paths, flags, offset(&old), state.pilot);
        controller.options(&root, &state, scope);
    }
    window.setContentView(Some(&root));
}
