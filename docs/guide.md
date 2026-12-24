# QuickAttach user guide

[QuickAttach](../README.md) · [简体中文](guide.zh-CN.md)

## Setup

Open the DMG, drag QuickAttach to Applications, then double-click it in Applications.

### First launch

**If macOS says Apple can’t verify whether QuickAttach contains malware, click Done.** Apple hasn’t notarized v0.9.0, so macOS may block the first launch.

1. Check that the installer came from the [QuickAttach release page](https://github.com/wengshihao/QuickAttach/releases/tag/v0.9.0) and verify its SHA-256 checksum below. Continue only if you trust the source and the checksum matches.
2. Open the Apple menu → **System Settings → Privacy & Security**. Scroll down to **Security**.
3. Find the message about **QuickAttach** and click **Open Anyway**. If you see **Open** first, click it, then choose **Open Anyway**. Authenticate and confirm when prompted.

<details>
<summary>How do I check the SHA-256 checksum?</summary>

If the DMG is in Downloads, run this in Terminal.

```sh
shasum -a 256 ~/Downloads/QuickAttach-0.9.0-arm64.dmg
```

Compare the entire hash with the entry for the same DMG in the [checksum file](https://github.com/wengshihao/QuickAttach/releases/download/v0.9.0/QuickAttach-0.9.0-SHA256SUMS.txt). A match only confirms that the file matches the published build.

</details>

**No Open Anyway button?** It’s usually available for about an hour after a launch attempt. Try opening QuickAttach from Applications again, click **Done**, then return to **Privacy & Security**.

**Stop if macOS says the app is damaged, will harm your computer, or contains malware.** These instructions don’t apply to those warnings. See [Apple’s safety guidance](https://support.apple.com/en-us/102445) and [first-launch instructions](https://support.apple.com/guide/mac-help/mh40616/mac).

### Choose your folders

Click the menu bar paper clip to add Downloads, Desktop, or a folder you export to. QuickAttach looks one level deep. If you export to `Projects/Client/Exports`, add `Exports` itself.

## Send a file from any app

Press **Option-Shift-A** to open [Recent Files](images/recent-en.png). Drag a file into any app that accepts file drops.

- **Check a file before sending.** Select it and press Space to preview it.
- **Tell two versions apart.** Check the folder, time, and size. For two PDFs with the same name, press **⌘D** to compare them side by side. QuickAttach starts at the page with the largest visual difference. Each PDF can be up to 25 MiB and 30 pages.
- **Turn a screenshot into an attachment.** Press **⌘V** in Recent Files to create a temporary PNG from the clipboard. Drag it into the app or choose **Save Copy** to keep it.

## Turn on browser suggestions

Right-click the paper clip, open **Settings**, and enable Safari or Chrome. When prompted, allow QuickAttach in **System Settings → Privacy & Security → Accessibility**. The label varies by macOS version.

Open the upload dialog in a standard browser window and switch to **List View**. Click a [suggestion](images/suggestions-en.png), check the highlighted file and folder, then click **Upload** or **Open**.

The panel shows up to five suggestions. If a file is missing, check the folder and file type or use the system file picker. Press **⌘R** to refresh a list you already have open.

## Keyboard shortcuts

| In Recent Files | Keys |
| --- | --- |
| Open or close from any app | ⌥⇧A, configurable |
| Select a file | ↑ / ↓ or 1–5 |
| Preview / Show in Finder | Space / Return |
| Compare matching PDFs | ⌘D |
| Paste an image / Copy a path | ⌘V / ⌘C |
| Refresh / Add a folder | ⌘R / ⌘O |
| Settings / Dismiss | ⌘, / Esc |

## Privacy

QuickAttach runs locally. Recent activity stays in memory. Folder bookmarks and settings stay on your Mac. The app reads the clipboard only when you paste. Temporary images stay available for at least 24 hours after their last use.

Browser suggestions are off by default. Accessibility lets an app read and control other apps’ interfaces. QuickAttach uses it to find the native dialog and select a file. It doesn’t read webpage content, press Upload, or send files.

**Clear History** clears the index. **Reset App** also removes preferences and folder bookmarks. Both leave original files intact.

## Build from source

On a Mac with Apple silicon, Xcode Command Line Tools, and Python 3, run these commands from the project root.

```sh
./scripts/bootstrap
./scripts/build --release
open dist/QuickAttach.app
```

The bootstrap script installs the pinned Rust toolchain via rustup if needed. Swift and AppKit provide the interface. Rust ranks candidates and groups similar files.

[Install, update, and language settings](v09.md#english) · [License](../LICENSE) · [Third-party notices](../THIRD-PARTY-NOTICES.txt)
