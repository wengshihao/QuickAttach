//! Palette actions and the single Carbon hot key. Keep the preference format
//! used by earlier builds, including unknown names written by newer releases.
use block2::RcBlock;
use objc2::{rc::Retained, Message};
use objc2_app_kit::NSEvent;
use objc2_foundation::{NSData, NSString, NSUserDefaults};
use quick_core::list::{shortcut, Chord, COMMAND, CONTROL, OPTION, SHIFT};
use serde::{Deserialize, Serialize};
use std::{collections::BTreeMap, ffi::c_void, ptr};

const CMD: usize = 1 << 20;
const OPT: usize = 1 << 19;
const CTRL: usize = 1 << 18;
const SH: usize = 1 << 17;
const MASK: usize = CMD | OPT | CTRL | SH;
pub(super) const GLOBAL: [(u8, u32); 12] = [
    (b'A', 0),
    (b'D', 2),
    (b'F', 3),
    (b'J', 38),
    (b'K', 40),
    (b'P', 35),
    (b'R', 15),
    (b'S', 1),
    (b'V', 9),
    (b'X', 7),
    (b'Z', 6),
    (b' ', 49),
];
const NAMES: [&str; 5] = ["preview", "finder", "compare", "copyPath", "paste"];
const DEFAULTS: [Binding; 5] = [
    Binding::new(b' ', 0, true),
    Binding::new(b'\r', 0, true),
    Binding::new(b'd', CMD, true),
    Binding::new(b'c', CMD | OPT, false),
    Binding::new(b'v', CMD | SH, false),
];
const PREFERENCE: &str = "fileShortcuts";

#[repr(C)]
#[derive(Debug, Copy, Clone, Default, Eq, PartialEq)]
pub struct Key {
    flags: usize,
    key: u8,
}
impl Key {
    fn classify(self, hot: isize) -> Chord {
        if !matches!(self.key, b' '|b'\r'|b'a'..=b'z'|b'0'..=b'9') || self.flags & !MASK != 0 {
            return Chord::Reserved;
        }
        let mut bits = 0;
        for (flag, bit) in [(CMD, COMMAND), (OPT, OPTION), (SH, SHIFT), (CTRL, CONTROL)] {
            if self.flags & flag != 0 {
                bits |= bit;
            }
        }
        let global = GLOBAL.get(hot as usize).map(|g| g.0);
        shortcut(self.key, bits, global)
    }
    fn from_event(code: u16, text: &str, flags: usize) -> Self {
        let key = match code {
            49 => b' ',
            36 | 76 => b'\r',
            _ => match text.as_bytes() {
                [ch] if ch.is_ascii_alphanumeric() => ch.to_ascii_lowercase(),
                _ => 0,
            },
        };
        Key {
            flags: flags & MASK,
            key,
        }
    }
}
#[repr(C)]
#[derive(Debug, Copy, Clone, Default, PartialEq, Eq)]
pub struct Binding {
    shortcut: Key,
    enabled: bool,
}
impl Binding {
    const fn new(key: u8, flags: usize, enabled: bool) -> Self {
        Self {
            shortcut: Key { key, flags },
            enabled,
        }
    }
}
#[derive(Serialize, Deserialize)]
struct StoredShortcut {
    key: String,
    flags: usize,
}
#[derive(Serialize, Deserialize)]
struct Stored {
    shortcut: StoredShortcut,
    enabled: bool,
}

type Preferences = BTreeMap<String, serde_json::Value>;
struct Table {
    custom: Preferences,
    rows: [Binding; 5],
}
impl Table {
    fn load(data: &[u8]) -> Self {
        let custom: Preferences = serde_json::from_slice(data).unwrap_or_default();
        let mut rows = DEFAULTS;
        for (index, name) in NAMES.iter().enumerate() {
            let Some(value) = custom.get(*name) else {
                continue;
            };
            let Ok(saved) = Stored::deserialize(value) else {
                continue;
            };
            let key = saved.shortcut.key.as_bytes();
            if key.len() != 1 {
                continue;
            }
            let binding = Binding::new(key[0], saved.shortcut.flags, saved.enabled);
            match binding.shortcut.classify(-1) {
                Chord::Available => rows[index] = binding,
                // A legacy binding must not swallow the system's copy/paste.
                Chord::StandardEdit => rows[index].enabled = false,
                Chord::Reserved => continue,
            }
        }
        Self { custom, rows }
    }
    fn action(&self, key: Key) -> Option<usize> {
        self.rows
            .iter()
            .position(|row| row.enabled && row.shortcut == key)
    }
    fn assign(&mut self, index: usize, binding: Binding, global: isize) -> Option<Vec<u8>> {
        let name = *NAMES.get(index)?;
        let key = binding.shortcut;
        if binding.enabled
            && (key.classify(global) != Chord::Available
                || self.action(key).is_some_and(|other| other != index))
        {
            return None;
        }
        self.rows[index] = binding;
        self.custom.insert(
            name.to_owned(),
            serde_json::to_value(Stored {
                shortcut: StoredShortcut {
                    key: char::from(key.key).to_string(),
                    flags: key.flags,
                },
                enabled: binding.enabled,
            })
            .ok()?,
        );
        serde_json::to_vec(&self.custom).ok()
    }
}

pub struct Bindings {
    table: Table,
    settings: Retained<NSUserDefaults>,
}
#[no_mangle]
pub extern "C" fn qa_bindings_create(settings: &NSUserDefaults) -> *mut Bindings {
    let data = settings.dataForKey(&NSString::from_str(PREFERENCE));
    let table = Table::load(&data.map(|d| d.to_vec()).unwrap_or_default());
    Box::into_raw(Box::new(Bindings {
        table,
        settings: settings.retain(),
    }))
}
#[no_mangle]
pub unsafe extern "C" fn qa_bindings_destroy(b: *mut Bindings) {
    drop(Box::from_raw(b))
}
#[no_mangle]
pub extern "C" fn qa_bindings_reset(b: &mut Bindings) {
    b.table = Table::load(&[]);
    b.settings
        .removeObjectForKey(&NSString::from_str(PREFERENCE));
}
#[no_mangle]
pub extern "C" fn qa_binding(b: Option<&Bindings>, index: usize) -> Binding {
    b.map(|b| &b.table.rows)
        .unwrap_or(&DEFAULTS)
        .get(index)
        .copied()
        .unwrap_or_default()
}
#[no_mangle]
pub extern "C" fn qa_key_action(b: &Bindings, key: Key) -> isize {
    b.table.action(key).map_or(-1, |i| i as isize)
}
#[no_mangle]
pub extern "C" fn qa_key_assign(b: &mut Bindings, index: usize, value: Binding) -> bool {
    let global = b.settings.integerForKey(&NSString::from_str("hot"));
    let Some(encoded) = b.table.assign(index, value, global) else {
        return false;
    };
    let data = NSData::with_bytes(&encoded);
    unsafe {
        b.settings
            .setObject_forKey(Some(&data), &NSString::from_str(PREFERENCE))
    }
    true
}
#[no_mangle]
pub extern "C" fn qa_key_event(event: &NSEvent) -> Key {
    let code = event.keyCode();
    let text = if matches!(code, 49 | 36 | 76) {
        String::new()
    } else {
        event
            .charactersIgnoringModifiers()
            .map(|s| s.to_string())
            .unwrap_or_default()
    };
    Key::from_event(code, &text, event.modifierFlags().0)
}
#[no_mangle]
pub extern "C" fn qa_hot_key(index: usize) -> u8 {
    GLOBAL.get(index).map_or(0, |g| g.0)
}

type EventRef = *mut c_void;
#[repr(C)]
#[derive(PartialEq, Eq, Default, Clone, Copy)]
struct Pair(u32, u32);
const ID: Pair = Pair(u32::from_be_bytes(*b"QATT"), 1);
const PRESSED: Pair = Pair(u32::from_be_bytes(*b"keyb"), 5);
#[link(name = "Carbon", kind = "framework")]
unsafe extern "C" {
    fn GetApplicationEventTarget() -> EventRef;
    fn GetEventParameter(
        event: EventRef,
        name: u32,
        kind: u32,
        actual: *mut u32,
        capacity: u32,
        written: *mut u32,
        out: EventRef,
    ) -> i32;
    fn InstallEventHandler(
        target: EventRef,
        handler: unsafe extern "C" fn(EventRef, EventRef, EventRef) -> i32,
        n: u32,
        types: *const Pair,
        data: EventRef,
        out: *mut EventRef,
    ) -> i32;
    fn RemoveEventHandler(handler: EventRef) -> i32;
    fn RegisterEventHotKey(
        code: u32,
        flags: u32,
        id: Pair,
        target: EventRef,
        options: u32,
        out: *mut EventRef,
    ) -> i32;
    fn UnregisterEventHotKey(key: EventRef) -> i32;
}
type Callback = RcBlock<dyn Fn()>;
unsafe extern "C" fn pressed(_: EventRef, event: EventRef, context: EventRef) -> i32 {
    let mut key = Pair::default();
    let status = GetEventParameter(
        event,
        u32::from_be_bytes(*b"----"),
        u32::from_be_bytes(*b"hkid"),
        ptr::null_mut(),
        size_of::<Pair>() as u32,
        ptr::null_mut(),
        ptr::from_mut(&mut key).cast(),
    );
    if status != 0 || key != ID {
        return -9874;
    }
    // User code can tear down the hot key during dispatch.
    let callback = (&*context.cast::<Callback>()).clone();
    callback.call(());
    0
}

pub struct Registration {
    callback: Callback,
    handler: EventRef,
    key: EventRef,
}
impl Registration {
    unsafe fn clear(&mut self) {
        if !self.key.is_null() {
            UnregisterEventHotKey(self.key);
            self.key = ptr::null_mut();
        }
    }
}
impl Drop for Registration {
    fn drop(&mut self) {
        unsafe {
            self.clear();
            if !self.handler.is_null() {
                RemoveEventHandler(self.handler);
            }
        }
    }
}
/// Carbon holds a pointer into the boxed registration. Moving the owner
/// does not move the callback. Dropping the owner removes both registrations.
pub struct HotKey(Option<Box<Registration>>);

impl HotKey {
    pub fn new(action: impl Fn() + 'static, _mtm: objc2::MainThreadMarker) -> Self {
        let mut registration = Box::new(Registration {
            callback: RcBlock::new(action),
            handler: ptr::null_mut(),
            key: ptr::null_mut(),
        });
        let context = ptr::from_mut(&mut registration.callback).cast();
        let status = unsafe {
            InstallEventHandler(
                GetApplicationEventTarget(),
                pressed,
                1,
                &PRESSED,
                context,
                &mut registration.handler,
            )
        };
        Self((status == 0).then_some(registration))
    }
    pub fn select(&mut self, index: isize) -> bool {
        let index = if (-1..=GLOBAL.len() as isize).contains(&index) {
            index
        } else {
            0
        };
        let selection = GLOBAL.get(index as usize);
        let Some(reg) = &mut self.0 else {
            return selection.is_none();
        };
        unsafe {
            reg.clear();
        }
        let Some(&(_, code)) = selection else {
            return true;
        };
        unsafe {
            RegisterEventHotKey(
                code,
                0x800 | 0x200,
                ID,
                GetApplicationEventTarget(),
                0,
                &mut reg.key,
            ) == 0
        }
    }
}

// Keep the palette's event order in one place. Settings and Quick Look use
// the same table, but cannot trigger window actions or move the selection.
#[derive(Copy, Clone, Debug, PartialEq, Eq, Default)]
#[repr(u8)]
pub enum Action {
    #[default]
    Pass,
    Consume,
    Command,
    Quit,
    Preferences,
    Audit,
    Close,
    AddFolder,
    Move,
}

#[derive(Debug, Copy, Clone, Default)]
#[repr(C)]
pub struct Response {
    selected: isize,
    scroll: isize,
    command: u8,
    action: Action,
}
impl From<Action> for Response {
    fn from(action: Action) -> Self {
        Self {
            action,
            selected: -1,
            scroll: -1,
            command: 0,
        }
    }
}

struct Cursor {
    count: usize,
    position: f64,
    selected: Option<usize>,
}

impl Table {
    fn dispatch(
        &self,
        code: u16,
        text: &str,
        flags: usize,
        repeated: bool,
        cursor: Cursor,
    ) -> Response {
        use quick_core::list::{navigate, Key as Motion};
        let key = Key::from_event(code, text, flags);
        if key.classify(-1) == Chord::StandardEdit {
            return Action::Pass.into();
        }
        if repeated && (code == 53 || key.flags & CMD != 0) {
            return Action::Consume.into();
        }
        if let Some(index) = self.action(key) {
            if repeated {
                return Action::Consume.into();
            }
            return Response {
                command: index as u8,
                ..Action::Command.into()
            };
        }
        if key.flags == CMD {
            return match key.key {
                b'q' => Action::Quit,
                b'r' => Action::Audit,
                b'w' => Action::Close,
                b'o' => Action::AddFolder,
                _ if text == "," => Action::Preferences,
                _ => Action::Pass,
            }
            .into();
        }
        if key.flags != 0 {
            return Action::Pass.into();
        }
        let motion = match code {
            53 => return Action::Close.into(),
            115 => Motion::Home,
            119 => Motion::End,
            116 => Motion::PageUp,
            121 => Motion::PageDown,
            125 => Motion::Down,
            126 => Motion::Up,
            _ => match text.parse() {
                Ok(number) => Motion::Number(number),
                Err(_) => return Action::Pass.into(),
            },
        };
        let step = navigate(cursor.count, cursor.position, cursor.selected, motion);
        if matches!(motion, Motion::Number(_)) && step.select.is_none() {
            return Action::Pass.into();
        }
        Response {
            selected: step.select.map_or(-1, |n| n as isize),
            scroll: step.scroll.map_or(-1, |n| n as isize),
            ..Action::Move.into()
        }
    }
}

#[no_mangle]
pub extern "C" fn qa_palette_key(
    bindings: &Bindings,
    event: &NSEvent,
    count: usize,
    position: f64,
    selected: isize,
) -> Response {
    let cursor = Cursor {
        count,
        position,
        selected: selected.try_into().ok(),
    };
    let text = event
        .charactersIgnoringModifiers()
        .map(|s| s.to_string())
        .unwrap_or_default();
    bindings.table.dispatch(
        event.keyCode(),
        &text,
        event.modifierFlags().0,
        event.isARepeat(),
        cursor,
    )
}

impl Bindings {
    pub(super) fn rows(&self) -> impl Iterator<Item = (bool, Key)> + '_ {
        self.table
            .rows
            .iter()
            .map(|binding| (binding.enabled, binding.shortcut))
    }
}
impl Key {
    pub(super) fn title(self, space: &str) -> String {
        let mut title = String::new();
        for (flag, symbol) in [(CTRL, '⌃'), (OPT, '⌥'), (SH, '⇧'), (CMD, '⌘')] {
            if self.flags & flag != 0 {
                title.push(symbol);
            }
        }
        match self.key {
            b' ' => title.push_str(space),
            b'\r' => title.push('↩'),
            other => title.push(other.to_ascii_uppercase() as char),
        }
        title
    }
}
#[no_mangle]
pub extern "C" fn qa_key_title(key: Key, space: &NSString) -> *mut NSString {
    Retained::into_raw(NSString::from_str(&key.title(&space.to_string())))
}

#[cfg(test)]
mod tests {
    use super::*;
    fn send(table: &Table, code: u16, text: &str, flags: usize, repeat: bool) -> Response {
        table.dispatch(
            code,
            text,
            flags,
            repeat,
            Cursor {
                count: 29,
                position: 10.,
                selected: Some(11),
            },
        )
    }
    #[test]
    fn palette_keeps_standard_edit_keys_and_honors_shortcut_changes() {
        let mut table = Table::load(&[]);
        for repeat in [false, true] {
            for text in ["c", "V"] {
                assert_eq!(send(&table, 8, text, CMD, repeat).action, Action::Pass);
            }
        }
        assert_eq!(send(&table, 49, " ", 0, false).action, Action::Command);
        assert_eq!(send(&table, 49, " ", 0, true).action, Action::Consume);
        assert_eq!(send(&table, 76, "", 0, false).command, 1);
        table.assign(0, Binding::new(b'p', OPT, true), -1).unwrap();
        assert_eq!(send(&table, 49, " ", 0, false).action, Action::Pass);
        assert_eq!(send(&table, 35, "P", OPT, false).action, Action::Command);
        assert_eq!(send(&table, 35, "p", OPT, true).action, Action::Consume);
    }
    #[test]
    fn window_commands_fire_once_but_arrows_repeat_in_the_visible_page() {
        let table = Table::load(&[]);
        for (text, action) in [
            ("q", Action::Quit),
            ("w", Action::Close),
            (",", Action::Preferences),
            ("o", Action::AddFolder),
            ("R", Action::Audit),
        ] {
            assert_eq!(send(&table, 0, text, CMD, false).action, action);
            assert_eq!(send(&table, 0, text, CMD, true).action, Action::Consume);
            assert_eq!(send(&table, 0, text, CTRL, false).action, Action::Pass);
        }
        assert_eq!(send(&table, 53, "", 0, false).action, Action::Close);
        assert_eq!(send(&table, 53, "", 0, true).action, Action::Consume);
        assert_eq!(send(&table, 125, "", 0, true).selected, 12);
        assert_eq!(send(&table, 126, "", 0, true).selected, 10);
        assert_eq!(send(&table, 121, "", 0, true).scroll, 15);
        assert_eq!(send(&table, 0, "5", 0, false).selected, 14);
        assert_eq!(send(&table, 0, "6", 0, false).action, Action::Pass);
        assert_eq!(send(&table, 125, "", SH, false).action, Action::Pass);
    }

    #[test]
    fn migrate_only_the_legacy_chord_and_preserve_unknown_actions() {
        let mut table = Table::load(
            br#"{"copyPath":{"shortcut":{"key":"c","flags":1048576},"enabled":true},"future":123}"#,
        );
        assert_eq!(table.rows[3], DEFAULTS[3]);
        let custom = Binding::new(b'p', CMD, true);
        let data = table.assign(0, custom, 1).unwrap();
        assert!(String::from_utf8_lossy(&data).contains("\"future\":123"));
        let restored = Table::load(&data);
        assert_eq!(restored.action(custom.shortcut), Some(0));
        assert_eq!(restored.action(DEFAULTS[0].shortcut), None);
    }
    #[test]
    fn failed_assignments_leave_live_bindings_intact() {
        let mut t = Table::load(&[]);
        for b in [
            DEFAULTS[1],
            Binding::new(b'v', CMD, true),
            Binding::new(b'a', OPT | SH, true),
        ] {
            assert!(t.assign(0, b, 0).is_none());
            assert_eq!(t.rows, DEFAULTS);
        }
        assert!(t.assign(0, Binding::new(b'a', OPT | SH, true), 1).is_some());
    }
    #[test]
    fn native_keyboard_input_ignores_caps_lock_and_maps_keypad_enter() {
        assert_eq!(Key::from_event(76, "", 0), DEFAULTS[1].shortcut);
        assert_eq!(Key::from_event(2, "D", CMD | 1 << 16), DEFAULTS[2].shortcut);
        assert_eq!(Key::from_event(8, "、多", 0).key, 0);
    }
}
