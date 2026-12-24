<p align="center">
  <img src="docs/icon.png" width="88" alt="">
</p>
<h1 align="center">QuickAttach</h1>
<p align="center"><strong>Pick attachments from different folders without leaving your app.</strong></p>
<p align="center">
  <a href="https://github.com/wengshihao/QuickAttach/releases/latest"><img src="https://img.shields.io/github/v/release/wengshihao/QuickAttach?label=release&amp;logo=github&amp;logoColor=white&amp;color=087F75" alt="Latest release"></a>
  <a href="platforms/macos/App/main.swift"><img src="https://img.shields.io/badge/Swift-F05138?logo=swift&amp;logoColor=white" alt="Swift interface"></a>
  <a href="crates/core/src/lib.rs"><img src="https://img.shields.io/badge/Rust-30363D?logo=rust&amp;logoColor=white" alt="Rust core"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MITNC--1.0-2964AE" alt="MITNC-1.0 license"></a>
</p>
<p align="center">
  <a href="#get-started"><strong>Download</strong></a> · <a href="docs/guide.md">User guide</a> · <a href="README.zh-CN.md">简体中文</a>
</p>

**Stay in the chat.** One shortcut brings up recent files from the folders you choose. Drag a file straight into the conversation.

**Skip the folder hunt.** Click **Upload** on a website and suggestions appear beside the file picker. One click switches folders and selects the file. You confirm the upload.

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

Add Downloads, Desktop, and the folders you export to. QuickAttach brings recent files together in one list and leaves the originals where they are.

- **Find what just arrived.** QuickAttach notices when a file lands in a folder. A PDF you download today can appear near the top even if it was edited last year.
- **Check before you send.** See the folder, time, and size at a glance. Press Space to preview the file.
- **Attach a screenshot without saving it first.** Paste it into QuickAttach and drag the resulting PNG into a chat or upload form.

## Two files named Proposal.pdf. Which one do you send?

Press <kbd>⌘D</kbd> in Recent Files to compare the PDFs side by side. QuickAttach jumps to the page with the biggest visual change. Here, the trip went from three days to five on page 3.

<p align="center">
  <img src="docs/images/compare-en.png" width="680" alt="QuickAttach compares two copies of Proposal.pdf on page 3. The export shows five days and the download shows three.">
</p>

## Get started

[**Download for macOS**](https://github.com/wengshihao/QuickAttach/releases/download/v0.9.0/QuickAttach-0.9.0-arm64.dmg) · Apple silicon · macOS 14+ · [Installation guide](docs/guide.md#setup)

> [!IMPORTANT]
> **Apple can’t verify QuickAttach on first launch?** Click **Done**. Only if you trust the source and [verify the download](docs/guide.md#first-launch), go to **System Settings → Privacy & Security → Security**. Find QuickAttach and click **Open Anyway**. Some versions show **Open** first.

1. Open QuickAttach and click the paper clip in the menu bar to choose your folders.
2. Press <kbd>⌥⇧A</kbd> in any app to open Recent Files. Drag a file into a window that accepts attachments.
3. For upload suggestions, right-click the paper clip and enable Safari or Chrome in **Settings**.

Windows support is planned.

[Keyboard shortcuts](docs/guide.md#keyboard-shortcuts) · [Privacy](docs/guide.md#privacy) · [Build from source](docs/guide.md#build-from-source)

## Contribute

What still gets in the way when you attach a file? [Open an issue](https://github.com/wengshihao/QuickAttach/issues/new) with the app, file type, and step that slowed you down. Keep private files out of reports. Pull requests are welcome.

Built by [@wengshihao](https://github.com/wengshihao) · [MIT + NO CLAUDE](LICENSE) · [Third-party notices](THIRD-PARTY-NOTICES.txt)
