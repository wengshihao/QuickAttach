//! Only the right mouse button opens a menu. Build the offer text at
//! presentation time so a pending release never leaves a stale command.
use super::*;
use objc2::runtime::AnyObject;
use quick_bridge::{local, status_icon};

impl QuickAttachDesktop {
    pub(super) fn install_status(&self) {
        let status =
            NSStatusBar::systemStatusBar().statusItemWithLength(NSVariableStatusItemLength);
        if let Some(button) = status.button(self.mtm()) {
            button.setImage(Some(&status_icon()));
            let label = key("QuickAttach");
            button.setToolTip(Some(&local("QuickAttach · Right-click for Settings")));
            unsafe {
                let _: () = msg_send![&*button,setAccessibilityLabel:&*label];
                button.setTarget(Some(self));
                button.setAction(Some(sel!(statusClick:)));
            }
            button.sendActionOn(NSEventMask::LeftMouseUp | NSEventMask::RightMouseUp);
            if LAB == Some("Pilot") {
                button.setTitle(&key("实测"));
                button.setToolTip(Some(&key("QuickAttach Pilot · 只用合成来源")));
                button.setImagePosition(NSCellImagePosition::ImageLeading);
            }
        }
        let _ = self.ivars().status.set(status);
    }

    pub(super) fn open_status(&self) {
        let windows = &self.ivars().windows;
        let app = NSApplication::sharedApplication(self.mtm());
        if !app
            .currentEvent()
            .is_some_and(|event| event.r#type() == NSEventType::RightMouseUp)
        {
            windows.toggle();
            return;
        }
        let Some(status) = self.ivars().status.get() else {
            return;
        };
        let menu = NSMenu::new(self.mtm());
        let item = |title: &NSString, action: Sel, target: &AnyObject| unsafe {
            let entry = menu.addItemWithTitle_action_keyEquivalent(title, Some(action), &key(""));
            entry.setTarget(Some(target));
        };
        item(&local("Suggested Files"), sel!(showFiles), windows);
        item(&local("Settings…"), sel!(preferences), windows);
        if windows.updates_available() {
            let title = windows
                .update_version()
                .map(|version| {
                    key(&local("Update to %@…")
                        .to_string()
                        .replace("%@", &version.to_string()))
                })
                .unwrap_or_else(|| local("Check for Updates…"));
            item(&title, sel!(checkForUpdates), windows);
        }
        item(&local("About QuickAttach"), sel!(showAbout:), self);
        item(&local("Quit QuickAttach"), sel!(quit), windows);
        status.setMenu(Some(&menu));
        if let Some(button) = status.button(self.mtm()) {
            unsafe {
                button.performClick(None);
            }
        }
        status.setMenu(None);
    }
    #[allow(deprecated)]
    pub(super) fn about(&self) {
        let app = NSApplication::sharedApplication(self.mtm());
        app.activateIgnoringOtherApps(true);
        app.orderFrontStandardAboutPanel(None);
    }
}
