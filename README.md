<p align="center">
  <img src="docs/icon.png" width="88" alt="">
</p>
<h1 align="center">QuickAttach</h1>
<p align="center"><strong>Pick files from different folders without leaving your app.</strong></p>
<p align="center">
  <a href="https://github.com/wengshihao/QuickAttach/releases/latest"><img src="https://img.shields.io/github/v/release/wengshihao/QuickAttach?label=release&amp;logo=github&amp;logoColor=white&amp;color=087F75" alt="Latest release"></a>
  <a href="crates/desktop/src/main.rs"><img src="https://img.shields.io/badge/Rust-30363D?logo=rust&amp;logoColor=white" alt="Rust"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MITNC--1.0-2964AE" alt="MITNC-1.0 license"></a>
</p>
<p align="center">
  <a href="#get-started"><strong>Download</strong></a> · <a href="docs/guide.md">User guide</a> · <a href="README.zh-CN.md">简体中文</a>
</p>

**File picker opened the wrong folder again?** When you open, import, or upload a file, QuickAttach shows suggestions from across your folders alongside the picker. Click once to jump to a file and select it. It works in Finder, too.

**Stay in the chat.** Press <kbd>⌥⇧A</kbd> and drag a file straight into the conversation.

<!-- DEMO_VIDEO_START -->
<p align="center">
  <a href="docs/demo/QuickAttach-en.mp4?raw=true">
    <picture>
      <source media="(prefers-reduced-motion: reduce)" srcset="docs/demo/QuickAttach-en.jpg">
      <img src="docs/demo/QuickAttach-en.webp" width="864" alt="Drag a file into chat, then select an attachment from another folder on a website. Download the full demo.">
    </picture>
  </a>
</p>
<!-- DEMO_VIDEO_END -->

## One list across folders

Scroll through up to 100 suggested files from Downloads, Desktop, and your project folders. The originals stay where you saved them.

- **Find the file you just edited.** Save a spreadsheet several folders deep and the list refreshes automatically. A PDF you downloaded today can surface even if it was edited last year.
- **Organize files without switching folders.** Open the destination in Finder and drag a file in from the side panel. Finder makes a copy and leaves the original in place.
- **Keep your preferred view.** Suggestions move with the window, switching sides or fitting into a horizontal strip. Icons, List, and Columns all work.
- **Check before you send.** Right-click a suggestion to preview it or show it in Finder. In Suggested Files, press Space to preview or Return to reveal the file.
- **Drag a screenshot straight into chat.** Choose **Create PNG from Clipboard** in the **…** menu, then drag the file into the conversation.

## Two files named Proposal.pdf. Which one do you send?

Press <kbd>⌘D</kbd> in Suggested Files to compare the PDFs side by side. QuickAttach jumps to the page with the biggest visual change. Here, the trip went from three days to five on page 3.

<p align="center">
  <img src="docs/images/compare-en.png" width="680" alt="QuickAttach compares two copies of Proposal.pdf on page 3. The export shows five days and the download shows three.">
</p>

## Get started

[**Download for macOS**](https://github.com/wengshihao/QuickAttach/releases/download/v0.13.0/QuickAttach-0.13.0-arm64.dmg) · Apple silicon · macOS 14+ · [Installation guide](docs/guide.md#setup)

> [!IMPORTANT]
> **Apple can’t verify QuickAttach on first launch?** Click **Done**, then go to **System Settings → Privacy & Security → Security**. Find QuickAttach and click **Open Anyway**. Some versions show **Open** first.

1. Drag QuickAttach to Applications and open it. Downloads, Desktop, and subfolders are preselected. Click **Get Started** and follow the prompts.
2. Press <kbd>⌥⇧A</kbd> in any app and drag a file into a chat or website.
3. [Allow automatic suggestions](docs/guide.md#automatic-suggestions). New installations show suggestions in Finder and system file dialogs across apps by default.

### [What's new in v0.13.0](https://github.com/wengshihao/QuickAttach/releases/tag/v0.13.0)

Drag a suggestion straight from the side panel into Finder, a chat, or a website that accepts files. A single click still selects the file for you to confirm.

We rebuilt QuickAttach in Rust, including file indexing, selection, and drag and drop. The interface still uses native AppKit controls, and long lists scroll more smoothly.

Already on v0.10.0 or later? Right-click the paper clip in the menu bar, check for updates, and choose **Update & Restart**. Your settings stay in place. [Update guide](docs/guide.md#updates)

Windows support is planned.

[Keyboard shortcuts](docs/guide.md#keyboard-shortcuts) · [Privacy](docs/guide.md#privacy) · [Build from source](docs/guide.md#build-from-source)

## Contribute

What still gets in the way when you attach a file? [Open an issue](https://github.com/wengshihao/QuickAttach/issues/new) with the app, file type, and step that slowed you down. Keep private files out of reports. Pull requests are welcome.

Built by [@wengshihao](https://github.com/wengshihao) · [MIT + NO CLAUDE](LICENSE) · [Third-party notices](THIRD-PARTY-NOTICES.txt)
