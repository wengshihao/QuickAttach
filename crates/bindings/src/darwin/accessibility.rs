//! Interpret macOS-specific process, role and localization evidence. No
//! window handles, paths, event taps or retained strings. This module cannot
//! perform AX actions. All supplied text is normalized by Foundation.
use quick_core::activation::Host;
#[cfg(target_os = "macos")]
use quick_core::activation::Scope;

fn known_app(bundle: &str, name: &str, executable: &str) -> Option<Host> {
    match bundle {
        "com.apple.Safari" if name == "Safari.app" || executable == "Safari" => Some(Host::Safari),
        "com.google.Chrome" if name == "Google Chrome.app" || executable == "Google Chrome" => {
            Some(Host::Chrome)
        }
        "com.apple.finder" if name == "Finder.app" || executable == "Finder" => Some(Host::Finder),
        _ => None,
    }
}

fn denied(bundle: &str) -> bool {
    matches!(
        bundle,
        "com.apple.systempreferences"
            | "com.apple.loginwindow"
            | "com.apple.SecurityAgent"
            | "com.apple.CoreServicesUIAgent"
            | "com.apple.LocalAuthentication.UIAgent"
    )
}

pub(super) fn surface(role: &str, id: &str, owner: Option<Host>) -> Option<Host> {
    match (role, id) {
        ("AXWindow" | "AXSheet" | "AXDialog", "open-panel") => Some(Host::Application),
        ("AXWindow" | "AXSheet" | "AXDialog", "save-panel") => Some(Host::Save),
        ("AXWindow", "FinderWindow") if owner == Some(Host::Finder) => Some(Host::Finder),
        _ => None,
    }
}

pub(super) fn pane(role: &str, id: &str) -> i32 {
    match (role, id) {
        ("AXOutline" | "AXTable", "ListView") => 0,
        ("AXList" | "AXGrid", "IconView") => 1,
        ("AXBrowser", "ColumnView") => 2,
        _ => -1,
    }
}

fn label(s: &str) -> String {
    s.split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .trim_matches(['\u{200e}', '\u{200f}', '…', ':', '：', ' '])
        .to_string()
}

pub(super) fn prompt(title: &str) -> bool {
    matches!(
        label(title).as_str(),
        "选取文件以上传"
            | "选择文件以上传"
            | "選擇檔案來上傳"
            | "選取檔案來上傳"
            | "選取檔案以上傳"
            | "Choose File to Upload"
            | "Choose Files to Upload"
    )
}

pub(super) fn purpose(owner: Option<Host>, title: &str, upload: bool) -> bool {
    let title = label(title);
    match owner {
        Some(Host::Safari) => upload && matches!(title.as_str(), "Upload" | "上传" | "上傳"),
        Some(Host::Chrome) => matches!(
            title.as_str(),
            "Open"
                | "打开"
                | "打開"
                | "開啟"
                | "開く"
                | "열기"
                | "Öffnen"
                | "Ouvrir"
                | "Abrir"
                | "Apri"
                | "Buka"
                | "Avaa"
                | "Aç"
                | "Megnyitás"
                | "Открыть"
                | "Άνοιγμα"
                | "Obre"
                | "Öppna"
                | "Åbn"
                | "Otwórz"
                | "Åpne"
                | "Otvoriť"
                | "Otevřít"
                | "Odpri"
                | "Mở"
                | "Deschideți"
                | "Відкрити"
                | "Otvori"
                | "פתיחה"
                | "فتح"
                | "खोलें"
                | "เปิด"
        ),
        _ => false,
    }
}

#[cfg(target_os = "macos")]
pub(super) struct Front {
    pub(super) pid: i32,
    pub(super) host: Host,
}

#[cfg(target_os = "macos")]
pub(super) fn foreground(scope: Scope) -> Option<Front> {
    use objc2_app_kit::{NSApplicationActivationPolicy, NSRunningApplication, NSWorkspace};
    if scope == Scope::Off {
        return None;
    }
    let app = NSWorkspace::sharedWorkspace().frontmostApplication()?;
    let pid = app.processIdentifier();
    if pid <= 0
        || pid == std::process::id() as i32
        || app.isTerminated()
        || app.activationPolicy() == NSApplicationActivationPolicy::Prohibited
    {
        return None;
    }
    let bundle = app.bundleIdentifier();
    if bundle == NSRunningApplication::currentApplication().bundleIdentifier() {
        return None;
    }
    let id = bundle.map(|s| s.to_string()).unwrap_or_default();
    if denied(&id) || id.contains('\0') {
        return None;
    }
    let known = if scope != Scope::All || id == "com.apple.finder" {
        let basename = |url: Option<objc2::rc::Retained<objc2_foundation::NSURL>>| {
            url.and_then(|u| u.lastPathComponent())
                .map(|s| s.to_string())
                .unwrap_or_default()
        };
        known_app(
            &id,
            &basename(app.bundleURL()),
            &basename(app.executableURL()),
        )
    } else {
        None
    };
    Some(Front {
        pid,
        host: scope.resolve(known)?,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn excluded_apps_and_browser_helpers_never_pass_as_browser() {
        assert!(denied("com.apple.SecurityAgent"));
        assert!(denied("com.apple.systempreferences"));
        assert_eq!(
            known_app("com.google.Chrome", "Renamed.app", "Google Chrome"),
            Some(Host::Chrome)
        );
        assert_eq!(
            known_app("com.google.Chrome", "Helper.app", "Google Chrome Helper"),
            None
        );
        assert_eq!(known_app("example", "Safari.app", "Safari"), None);
        assert_eq!(
            surface("AXWindow", "FinderWindow", Some(Host::Application)),
            None
        );
        assert_eq!(
            surface("AXWindow", "FinderWindow", Some(Host::Finder)),
            Some(Host::Finder)
        );
        assert_eq!(surface("AXDialog", "save-panel", None), Some(Host::Save));
        assert_eq!(pane("AXTable", "ListView"), 0);
        assert_eq!(pane("AXTable", "IconView"), -1);
    }
    #[test]
    fn labels_must_match_the_full_localized_prompt() {
        assert!(prompt("  Choose   Files to Upload：…"));
        assert!(purpose(Some(Host::Safari), "上传", true));
        assert!(!purpose(Some(Host::Safari), "Upload", false));
        assert!(purpose(Some(Host::Chrome), "開く", false));
        assert!(!purpose(Some(Host::Chrome), "Open Folder", false));
        assert!(!purpose(Some(Host::Save), "Open", true));
    }

    #[test]
    fn native_controls_and_browser_windows_have_distinct_roles() {
        for role in ["AXSheet", "AXWindow", "AXDialog"] {
            assert_eq!(
                surface(role, "open-panel", Some(Host::Application)),
                Some(Host::Application)
            );
            assert_eq!(
                surface(role, "save-panel", Some(Host::Application)),
                Some(Host::Save)
            );
        }
        assert_eq!(
            surface("AXWebArea", "open-panel", Some(Host::Application)),
            None
        );
        assert_eq!(surface("AXWindow", "Desktop", Some(Host::Finder)), None);
        for (role, id, expected) in [
            ("AXList", "IconView", 1),
            ("AXOutline", "ListView", 0),
            ("AXBrowser", "ColumnView", 2),
            ("AXOutline", "Sidebar", -1),
            ("AXList", "ColumnView", -1),
            ("AXWebArea", "IconView", -1),
        ] {
            assert_eq!(pane(role, id), expected)
        }
        assert_eq!(
            known_app("com.google.Chrome", "Google Chrome.app", ""),
            Some(Host::Chrome)
        );
        assert_eq!(
            known_app("com.apple.Safari", "Safari.app", ""),
            Some(Host::Safari)
        );
        assert_eq!(
            known_app(
                "com.google.Chrome.helper",
                "Google Chrome.app",
                "Google Chrome"
            ),
            None
        );
        assert_eq!(known_app("com.google.Chrome", "Safari.app", ""), None);
    }
    #[test]
    fn browser_language_and_upload_prompt_evidence_are_independent() {
        for text in ["打开", "Open", "  Open…\n", "開く", "Öffnen"] {
            assert!(purpose(Some(Host::Chrome), text, false));
        }
        for text in ["Open Folder", "Choose", "保存", "上传"] {
            assert!(!purpose(Some(Host::Chrome), text, text == "上传"));
        }
        for text in ["上传", "Upload"] {
            assert!(purpose(Some(Host::Safari), text, true));
            assert!(!purpose(Some(Host::Safari), text, false));
        }
        assert!(!purpose(Some(Host::Safari), "打开", true));
        assert!(prompt(" Choose Files\nto Upload: "));
        assert!(prompt("選取檔案來上傳"));
        assert!(!prompt("Choose a Folder to Upload"));
        assert!(!prompt("Save File"));
    }
}
