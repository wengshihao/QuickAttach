<p align="center">
  <img src="docs/icon.png" width="96" alt="">
</p>
<h1 align="center">QuickAttach</h1>
<p align="center"><strong>Why dig through folders just to attach a file?</strong></p>
<p align="center">
  By <a href="https://github.com/wengshihao">@wengshihao</a> · English · <a href="README.zh-CN.md">简体中文</a> · <a href="#install">Install</a> · <a href="#keyboard-shortcuts">Shortcuts</a> · <a href="LICENSE">MITNC-1.0</a>
</p>

QuickAttach lives in your Mac’s menu bar. Pick the folders you use and see recent files from all of them in one list.

**Stay in the chat.** Press <kbd>⌥</kbd> <kbd>⇧</kbd> <kbd>A</kbd> to open Recent Files over the conversation. Drag a file straight into the chat without switching to Finder. No Accessibility permission needed.

**Upload without digging through folders.** Enable suggestions for Safari or Chrome to see recent files beside the file picker. Click a suggestion to switch folders and select the file. You confirm the upload.

<!-- DEMO_VIDEO_START -->
<p align="center">
  <a href="docs/demo/QuickAttach-en.mp4?raw=true">
    <picture>
      <source media="(prefers-reduced-motion: reduce)" srcset="docs/demo/QuickAttach-en.jpg">
      <img src="docs/demo/QuickAttach-en.webp" width="864" alt="Press Option-Shift-A and drag a design into chat. Then select a proposal from a different folder in QuickAttach and confirm the upload in Safari.">
    </picture>
  </a>
  <br>
  <a href="docs/demo/QuickAttach-en.mp4?raw=true"><strong>↓ Download the full 24-second demo</strong></a> · 1080p 60 fps · MP4 · 9.1 MB
  <br>
  <sub>00:00 Browser upload · 00:12 Drag into chat</sub>
  <br>
  <sub>The demo uses real QuickAttach panels with sample files. The browser, file picker and chat windows are simulated.</sub>
</p>
<!-- DEMO_VIDEO_END -->

## What else can you skip?

| When this happens | With QuickAttach |
| --- | --- |
| Two files are named `Proposal.pdf`. The revision comes first, but you need the original. | Check the folder, time and size to spot the copy in Downloads. Still unsure? Press **⌘D** in Recent Files to compare the PDFs side by side. |
| Your screenshot is on the clipboard, but the site only accepts files. | Press **⌘V** in Recent Files to create a temporary PNG. Drag it into the site’s drop zone without saving a copy to your Desktop first. |

<details>
<summary>See both QuickAttach panels</summary>

<p align="center">
  <img src="docs/images/suggestions-en.png" width="290" alt="Safari suggestions showing Proposal.pdf in Exports and Downloads">
  &nbsp;&nbsp;
  <img src="docs/images/recent-en.png" width="352" alt="Recent Files with two matching PDFs, preview, compare and paste controls">
</p>
</details>

## Install

**Apple silicon · macOS 14 or later · English and Simplified Chinese**

1. [Download QuickAttach for Mac](https://github.com/wengshihao/QuickAttach/releases/download/v0.9.0/QuickAttach-0.9.0-arm64.dmg) (DMG, Apple silicon). The [v0.9.0 release](https://github.com/wengshihao/QuickAttach/releases/tag/v0.9.0) also includes a ZIP and [SHA-256 checksums](https://github.com/wengshihao/QuickAttach/releases/download/v0.9.0/QuickAttach-0.9.0-SHA256SUMS.txt). You can also [build from source](#build-from-source).
2. Drag **QuickAttach** to **Applications**. Eject the disk image, then open QuickAttach from Applications.
3. Click the paper clip in the menu bar or press **⌥⇧A**. Add Downloads, Desktop or a folder you export to. QuickAttach looks only one level deep. For files in `Projects/Client/Exports`, add `Exports` directly.

**First launch** · This build has an ad hoc signature and has not been notarized by Apple. macOS may block a downloaded copy. Check the source and the SHA-256 digest before proceeding. See [Apple’s guide to opening Mac apps safely](https://support.apple.com/en-us/102445). If you update an existing copy, quit it first. macOS may ask you to renew access.

QuickAttach follows your Mac’s preferred languages. To override it, go to **System Settings → General → Language & Region → Applications**, choose QuickAttach, then reopen it.

## Get started

**Drag files into chat** · Press **⌥⇧A** (Option-Shift-A) or click the paper clip in the menu bar. Select a file and press Space to preview it, or drag it straight into your conversation. This works in any app that accepts file drops, even with browser suggestions off. To keep an image you pasted, choose **Save Copy**.

**Browser suggestions** · Right-click the paper clip, open **Settings**, and enable Safari or Chrome. Allow QuickAttach under **Privacy & Security → Accessibility** when prompted. The label varies by macOS version. In a standard browser window, open the file picker in **List View**. Click a suggestion, then check the highlighted file and folder before you click **Upload** or **Open**.

- **Similar PDFs** · When names match, compare the documents side by side. Start on the page with the largest changed area, then check the text. Each PDF can be up to 25 MiB and 30 pages.
- **Missing file** · The panel suggests up to five recent files. Check that the folder is enabled and the browser is in front. If your file isn’t listed, its type is filtered out or navigation fails, you can still use the standard file picker. Chrome’s **Open File** command can also show suggestions.
- **Changing files** · The visible list stays in place while you choose. Refresh it to see new arrivals. A stale file is never silently replaced by a namesake.

## Keyboard shortcuts

| Action | Keys |
| --- | --- |
| Toggle Recent Files from any app | ⌥⇧A, configurable |
| Select a row in Recent Files | ↑ / ↓ or 1–5 |
| Preview / show in Finder | Space / Return |
| Compare two matching PDFs | ⌘D |
| Paste an image / copy a path | ⌘V / ⌘C |
| Refresh / add a folder | ⌘R / ⌘O |
| Settings / dismiss | ⌘, / Esc |

## Privacy

QuickAttach runs locally. It keeps recent activity in memory and saves folder bookmarks and preferences on your Mac. It reads the clipboard only when you paste. Temporary images are kept for at least 24 hours after their last use so other apps can finish reading them.

Browser integration is off by default. Accessibility grants broad control over other apps. QuickAttach uses it to recognize native file dialogs and navigate to your selection. It does not inspect page content, press Upload, or send files. **Clear History** clears the index. **Reset App** also removes preferences and folder bookmarks. Neither deletes your originals.

## Build from source

From the project root on an Apple silicon Mac with Xcode Command Line Tools and Python 3, run

```sh
./scripts/bootstrap
./scripts/build --release
open dist/QuickAttach.app
```

The bootstrap script installs the pinned Rust toolchain via rustup if needed. Swift and AppKit provide the interface. Rust ranks candidates and groups similar files. Run `./scripts/package` to build a separate candidate, DMG, ZIP and checksums in `dist/`. Packaging installs its Python tools in a project-local virtual environment.

[Release notes](docs/v09.md) · [Development guide (中文)](docs/development.zh-CN.md) · [Privacy details (中文)](docs/privacy.md)

## License

QuickAttach is **source-available** under [MIT + NO CLAUDE (MITNC-1.0)](LICENSE). We chose this license to withhold permission from Anthropic and the other excluded parties defined in Section 2. Independent users can choose their own tools for their own purposes under Section 2(c). Commercial use is permitted for eligible users subject to the license, including its notice and downstream terms. [Third-party notices](THIRD-PARTY-NOTICES.txt) apply separately.
