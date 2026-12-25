# QuickAttach user guide

[QuickAttach](../README.md) · [简体中文](guide.zh-CN.md)

## Setup

Open the DMG, drag QuickAttach to Applications, then double-click it in Applications. QuickAttach follows your system language and supports English and Simplified Chinese.

### First launch

**If macOS says Apple can’t verify whether QuickAttach contains malware, click Done.** Apple hasn’t notarized v0.12.0, so macOS may block the first launch.

1. Open the Apple menu → **System Settings → Privacy & Security**. Scroll down to **Security**.
2. Find the message about **QuickAttach** and click **Open Anyway**. If you see **Open** first, click it, then choose **Open Anyway**. Authenticate and confirm when prompted.

**No Open Anyway button?** It’s usually available for about an hour after a launch attempt. Try opening QuickAttach from Applications again, click **Done**, then return to **Privacy & Security**.

**Stop if macOS says the app is damaged, will harm your computer, or contains malware.** These instructions don’t apply to those warnings. See [Apple’s safety guidance](https://support.apple.com/en-us/102445) and [first-launch instructions](https://support.apple.com/guide/mac-help/mh40616/mac).

<details>
<summary>Optional download verification (SHA-256)</summary>

If the DMG is in Downloads, run this in Terminal.

```sh
shasum -a 256 ~/Downloads/QuickAttach-0.12.0-arm64.dmg
```

Compare the entire hash with the entry for the same DMG in the [checksum file](https://github.com/wengshihao/QuickAttach/releases/download/v0.12.0/QuickAttach-0.12.0-SHA256SUMS.txt). A match only confirms that the file matches the published build.

</details>

### Choose your folders

Downloads, Desktop, and Subfolders are preselected. Documents is optional. Keep only the folders you use and click **Get Started**. macOS may ask for access to each folder separately. One folder is enough.

Right-click the menu bar paper clip and open **Settings** to add an export folder, include or exclude subfolders, pause a folder, or remove it. Upgrades keep your choices, including folders you've removed.

<img src="images/start-en.png" alt="First launch with Downloads, Desktop, Subfolders and All Apps selected" width="448">

## Send a file from any app

Press **Option-Shift-A** to open [Suggested Files](images/recent-en.png). Drag a file into any app that accepts file drops.

- **Check a file before sending.** Select it and press Space to preview. Press Space again or Esc to return. Press Return to reveal the file in Finder without losing your place in Suggested Files.
- **Tell two versions apart.** Check the folder, time, and size. For two PDFs with the same name, press **⌘D** to compare them side by side. QuickAttach starts at the page with the largest visual difference. Each PDF can be up to 25 MiB and 30 pages.
- **Turn a screenshot into an attachment.** In Suggested Files, choose **… → Create PNG from Clipboard** to make a temporary PNG. Drag it into the app or right-click the image and choose **Save Copy** to keep it.

## Automatic suggestions

Open Finder, press **⌘O** in an app, or click **Import** or **Upload**. [Suggested files](images/suggestions-en.png) appear beside the window.

- **Finder** — Click a suggestion to reveal and highlight the file. The file stays closed.
- **Open, Import and Upload** — Click a suggestion, check the highlighted file, then confirm in the dialog.
- **Drag from the side panel** — Drag a suggestion into an open Finder folder to copy it there. You can also drop it into a chat, a webpage or a dialog that accepts files. The destination decides how to handle the drop. Press Esc to cancel.
- **Save and folder selection** — Click a suggestion to go to its parent folder. The filename stays unchanged.

QuickAttach opens **System Settings → Privacy & Security → Device Control and Data Access** (called **Accessibility** on some versions). **Drag the QuickAttach icon from the floating guide into the list and turn it on.** If QuickAttach is already listed, just turn it on. The guide disappears when macOS grants access. Skip this step if you only want to drag files.

<img src="images/access-guide-en.png" alt="Drag QuickAttach from the guide into the permissions list" width="416">

Right-click the menu bar paper clip and open **Settings → General → Automatic suggestions**. New installations default to **All Apps**. Choose **Browsers Only**, Safari or Chrome individually, or **Off**. Upgrades keep your previous scope. Chrome uses the same panel for Open File and website uploads. Custom in-app file lists aren’t supported.

Keep the file picker in **Icons**, **List**, or **Columns** view. Right-click a suggestion to preview it or show it in Finder without changing the selection. Space and Return shortcuts apply to the manual panel. In a browser dialog, Return may confirm the upload.

Scroll past the first five files to browse up to 100. Suggestions appear on the right when space allows and follow the picker as you move or resize it. In a horizontal strip, use the mouse wheel or the arrow buttons. If the picker fills the screen, suggestions sit inside one edge. Click **⇄** to switch sides.

**No suggestions?** Make sure your current app is included in the selected scope. If suggestions are paused, [restore access](#restoring-access-after-an-update).

**When do saved files appear?** QuickAttach starts scanning as soon as you allow access to a folder. Both panels update automatically when a save finishes, even while they're open. If a workbook is missing, check that its folder is included and active in **Settings**. For nested files, enable **Subfolders** for that folder.

## Keyboard shortcuts

Right-click a file or open **…** in Suggested Files to see available actions. In [Settings → Shortcuts](images/shortcuts-en.png), click a key to change it. Press Esc to cancel. Unchecking a shortcut keeps its menu action available. **Copy File Path** copies the full path as text. **Create PNG from Clipboard** makes a draggable image file. Both are menu actions with optional shortcuts that start turned off.

| In Suggested Files | Keys |
| --- | --- |
| Open or close from any app | ⌥⇧A, configurable |
| Select a file | ↑ / ↓ or 1–5 on the current page |
| Page through files / jump to the ends | Page Up / Page Down, Home / End |
| Preview / Show in Finder | Space / Return |
| Compare matching PDFs | ⌘D |
| Add a folder | ⌘O |
| Settings / Dismiss | ⌘, / Esc |

## Updates

**Upgrading from v0.9.0?** Quit QuickAttach, [download v0.12.0](https://github.com/wengshihao/QuickAttach/releases/download/v0.12.0/QuickAttach-0.12.0-arm64.dmg) and replace the old copy in Applications. Folders with no saved Subfolders setting now include nested files by default. Any explicit opt-out is preserved.

QuickAttach checks for updates automatically and waits until you finish selecting or dragging files to show a prompt. Starting with v0.12.0, the prompt includes a short summary of what’s new. Choose **Update & Restart** to download the update. QuickAttach verifies the download, installs it, and reopens.

**Later** pauses reminders for that version for 24 hours. **Skip Version** silences that release only. Right-click the paper clip to check manually, including for skipped versions. You can turn off **Automatically check for updates** in Settings.

Keep QuickAttach.app in a writable Applications folder. Updates keep your folders and suggestion scope. To use suggestions in Finder and other apps, open [Settings → General → Automatic suggestions](images/settings-en.png) and choose **All Apps**.

### Restoring access after an update

QuickAttach uses a stable signing identity starting with v0.11.0. When upgrading from an earlier version, macOS may ask for permission once more. If suggestions are already active, you’re all set.

1. If suggestions are paused, click **System Settings…** in QuickAttach settings.
2. Find QuickAttach under **Privacy & Security → Device Control and Data Access** (called **Accessibility** on some versions). If the switch is on but suggestions stay paused, select the old entry and click **−**.
3. Drag QuickAttach from the floating guide into the list and turn it on. You can also click **+** and select the updated QuickAttach.app in Applications. The guide closes when access is granted.

## Privacy

File suggestions work offline. Update checks contact GitHub and compare versions locally. QuickAttach never sends file names, paths, or suggestions. Recent activity stays in memory. Folder bookmarks and settings stay on your Mac. The app reads the clipboard only when you choose to create a PNG from it. Temporary images stay available for at least 24 hours after their last use.

You can turn off automatic suggestions in Settings. Accessibility lets an app read and control other apps’ interfaces. QuickAttach uses it to identify the active Finder window or system dialog and select a file. It doesn’t read webpage content, press Upload, or send files.

**Clear History** clears the index. **Reset App** also removes preferences and folder bookmarks. Both leave original files intact.

## Build from source

On a Mac with Apple silicon, Xcode Command Line Tools, and Python 3, run these commands from the project root.

```sh
./scripts/bootstrap
./scripts/build --debug
open "dist/QuickAttach Debug.app"
```

The debug app runs separately and requires no release certificate.

The bootstrap script installs the pinned Rust toolchain via rustup if needed. The development build uses a Rust executable and native AppKit views. Rust handles indexing, ranking, file selection and drag sessions.

[Release notes](https://github.com/wengshihao/QuickAttach/releases/tag/v0.12.0) · [License](../LICENSE) · [Third-party notices](../THIRD-PARTY-NOTICES.txt)
