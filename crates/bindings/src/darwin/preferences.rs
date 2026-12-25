//! One reader for initial launch, monitoring and Settings. Unknown values
//! fail closed. Only installations without a scope key use the browser flags.
use objc2::rc::Retained;
use objc2_foundation::{NSString, NSUserDefaults};
use quick_core::activation::{Host, Scope};

const SCOPE: &str = "suggestionScope";
const SAFARI: &str = "safariAssist";
const CHROME: &str = "chromeAssist";

/// An empty grant list, a disabled preference and a paused installation all
/// count as existing configuration. Never widen scope on an upgrade.
#[no_mangle]
pub extern "C" fn needs_setup(prefs: &NSUserDefaults) -> bool {
    [
        "sources", "hot", "compare", "welcomed", SCOPE, SAFARI, CHROME,
    ]
    .iter()
    .all(|name| prefs.objectForKey(&NSString::from_str(name)).is_none())
}

pub fn suggestion_scope(defaults: &NSUserDefaults) -> Scope {
    let key = NSString::from_str(SCOPE);
    if let Some(value) = defaults.stringForKey(&key) {
        return Scope::restored(Some(&value.to_string()), false, false);
    }
    if defaults.objectForKey(&key).is_some() {
        return Scope::Off;
    }
    Scope::restored(
        None,
        defaults.boolForKey(&NSString::from_str(SAFARI)),
        defaults.boolForKey(&NSString::from_str(CHROME)),
    )
}
#[no_mangle]
pub extern "C" fn qa_scope(defaults: &NSUserDefaults) -> *mut NSString {
    Retained::into_raw(NSString::from_str(suggestion_scope(defaults).key()))
}
#[no_mangle]
pub extern "C" fn qa_save_scope(defaults: &NSUserDefaults, value: &NSString) {
    let scope = Scope::restored(Some(&value.to_string()), false, false);
    let key = NSString::from_str(scope.key());
    unsafe {
        defaults.setObject_forKey(Some(&key), &NSString::from_str(SCOPE));
    }
    // Preserve explicit opt-outs when an older build is reopened.
    for (host, name) in [(Host::Safari, SAFARI), (Host::Chrome, CHROME)] {
        defaults.setBool_forKey(scope.includes(host), &NSString::from_str(name));
    }
}
#[no_mangle]
pub extern "C" fn qa_scope_access(value: &NSString, trusted: bool, past: bool) -> u8 {
    Scope::restored(Some(&value.to_string()), false, false).permission(trusted, past) as u8
}
