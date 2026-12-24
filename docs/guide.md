# QuickAttach user guide

[QuickAttach](../README.md) · [简体中文](guide.zh-CN.md)

## Setup

Open the DMG, drag QuickAttach to Applications, then double-click it in Applications. QuickAttach follows your system language and supports English and Simplified Chinese.

### First launch

**If macOS says Apple can’t verify whether QuickAttach contains malware, click Done.** Apple hasn’t notarized v0.10.0, so macOS may block the first launch.

1. Open the Apple menu → **System Settings → Privacy & Security**. Scroll down to **Security**.
2. Find the message about **QuickAttach** and click **Open Anyway**. If you see **Open** first, click it, then choose **Open Anyway**. Authenticate and confirm when prompted.

**No Open Anyway button?** It’s usually available for about an hour after a launch attempt. Try opening QuickAttach from Applications again, click **Done**, then return to **Privacy & Security**.

**Stop if macOS says the app is damaged, will harm your computer, or contains malware.** These instructions don’t apply to those warnings. See [Apple’s safety guidance](https://support.apple.com/en-us/102445) and [first-launch instructions](https://support.apple.com/guide/mac-help/mh40616/mac).

<details>
<summary>Optional download verification (SHA-256)</summary>

If the DMG is in Downloads, run this in Terminal.

```sh
shasum -a 256 ~/Downloads/QuickAttach-0.10.0-arm64.dmg
```

Compare the entire hash with the entry for the same DMG in the [checksum file](https://github.com/wengshihao/QuickAttach/releases/download/v0.10.0/QuickAttach-0.10.0-SHA256SUMS.txt). A match only confirms that the file matches the published build.

</details>

### Choose your folders

Downloads, Desktop, and Subfolders are preselected on a fresh install. Click **Get Started** and allow access when macOS asks. You can uncheck any option or choose **Set Up Manually**. One accessible folder is enough.

Right-click the menu bar paper clip and open **Settings** to add an export folder, include or exclude subfolders, pause a folder, or remove it. Upgrades keep your choices, including folders you've removed.

<img src="images/start-en.png" alt="First launch with both folders, subfolders and both browsers selected" width="448">

## Send a file from any app

Press **Option-Shift-A** to open [Recent Files](images/recent-en.png). Drag a file into any app that accepts file drops.

- **Check a file before sending.** Select it and press Space to preview it.
- **Tell two versions apart.** Check the folder, time, and size. For two PDFs with the same name, press **⌘D** to compare them side by side. QuickAttach starts at the page with the largest visual difference. Each PDF can be up to 25 MiB and 30 pages.
- **Turn a screenshot into an attachment.** Press **⌘V** in Recent Files to create a temporary PNG from the clipboard. Drag it into the app or choose **Save Copy** to keep it.

## Turn on browser suggestions

On a fresh install, Safari and Chrome are preselected. After you click **Get Started** and allow access to a folder, follow the prompt to enable QuickAttach under **System Settings → Privacy & Security → Device Control and Data Access** (called **Accessibility** on some versions). Suggestions start automatically once access is granted. You can still drag files into chats while you decide.

For manual setup, right-click the paper clip, open **Settings**, and enable the browsers you want. Follow the same permission prompt.

Open the upload dialog in a standard browser window. Click a [suggestion](images/suggestions-en.png), check the highlighted file and folder, then click **Upload** or **Open**.

Keep the file picker in **Icons**, **List**, or **Columns** view. Right-click a suggestion to preview it or show it in Finder without changing the selection. Space and Return shortcuts apply to the manual panel. In a browser dialog, Return may confirm the upload.

Scroll past the first five files to browse up to 100. Suggestions follow the picker as you move or resize it. In a horizontal strip, use the mouse wheel or the arrow buttons. If the picker fills the screen, suggestions sit inside one edge. Click **⇄** to switch sides.

**Missing a recent save?** The list refreshes once the file finishes saving. If your pointer is over the panel, move it away. Press **⌥⇧A** and then **⌘R** to rescan. For nested files, check **Subfolders** next to the source in [Settings](images/settings-en.png).

**No suggestions at all?** Check that Recent Files has something to show, then dismiss it. Confirm that the browser is enabled in Settings and QuickAttach has Accessibility permission. Chrome’s Open File command can also trigger suggestions.

## Keyboard shortcuts

| In Recent Files | Keys |
| --- | --- |
| Open or close from any app | ⌥⇧A, configurable |
| Select a file | ↑ / ↓ or 1–5 on the current page |
| Page through files / jump to the ends | Page Up / Page Down, Home / End |
| Preview / Show in Finder | Space / Return |
| Compare matching PDFs | ⌘D |
| Paste an image / Copy a path | ⌘V / ⌘C |
| Refresh / Add a folder | ⌘R / ⌘O |
| Settings / Dismiss | ⌘, / Esc |

## Updates

**Upgrading from v0.9.0?** Quit QuickAttach, [download v0.10.0](https://github.com/wengshihao/QuickAttach/releases/download/v0.10.0/QuickAttach-0.10.0-arm64.dmg) and replace the old copy in Applications. To include nested files from existing sources, check **Subfolders** in Settings.

The new updater checks daily by default. Choose **Update & Restart** to download the update, follow the progress bar, and let QuickAttach verify, install, and reopen. You can also choose **Later** or **Skip Version**. Right-click the paper clip and choose **Check for Updates** to check manually, including versions you skipped. Turn off automatic checks in Settings.

Keep QuickAttach.app in a writable Applications folder. Your settings carry over. macOS may ask for folder access or Accessibility permission again.

## Privacy

File suggestions work offline. Update checks contact GitHub and compare versions locally. QuickAttach never sends file names, paths, or suggestions. Recent activity stays in memory. Folder bookmarks and settings stay on your Mac. The app reads the clipboard only when you paste. Temporary images stay available for at least 24 hours after their last use.

You can turn off suggestions for each browser separately. Accessibility lets an app read and control other apps’ interfaces. QuickAttach uses it to find the native dialog and select a file. It doesn’t read webpage content, press Upload, or send files.

**Clear History** clears the index. **Reset App** also removes preferences and folder bookmarks. Both leave original files intact.

## Build from source

On a Mac with Apple silicon, Xcode Command Line Tools, and Python 3, run these commands from the project root.

```sh
./scripts/bootstrap
./scripts/build --release
open dist/QuickAttach.app
```

The bootstrap script installs the pinned Rust toolchain via rustup if needed. Swift and AppKit provide the interface. Rust ranks candidates and groups similar files.

[Release notes](https://github.com/wengshihao/QuickAttach/releases/tag/v0.10.0) · [License](../LICENSE) · [Third-party notices](../THIRD-PARTY-NOTICES.txt)
