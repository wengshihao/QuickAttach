<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/quickattach-dark.png">
    <img src="docs/brand/quickattach-light.png" width="880" alt="QuickAttach">
  </picture>
</p>

<p align="center"><strong>Pick or drag files without digging through folders.</strong></p>

<p align="center">
  <a href="#get-started"><img src="docs/brand/download.svg" alt="Download for macOS"></a>
  <a href="docs/guide.md#build-from-source"><img src="docs/brand/rust.svg" alt="Built in Rust"></a>
  <a href="LICENSE"><img src="docs/brand/license.svg" alt="MITNC-1.0 license"></a>
</p>

<p align="center">
  <a href="docs/guide.md">User guide</a> &nbsp;·&nbsp;
  <a href="https://github.com/wengshihao/QuickAttach/releases/latest">What’s new</a> &nbsp;·&nbsp;
  <a href="README.zh-CN.md" lang="zh-CN">简体中文</a>
</p>

<!-- DEMO_VIDEO_START -->
<p align="center">
  <a href="docs/demo/QuickAttach-en.mp4?raw=true">
    <picture>
      <source media="(prefers-reduced-motion: reduce)" srcset="docs/demo/QuickAttach-en-still.webp">
      <img src="docs/demo/QuickAttach-en.webp" width="880" alt="Watch QuickAttach copy a file into Finder, select the right PDF for upload, and attach an image in chat.">
    </picture>
  </a>
</p>
<!-- DEMO_VIDEO_END -->

## Why did it open Downloads again?

You click Upload. The file picker opens in yesterday’s folder. The spreadsheet you just edited is three folders away.

QuickAttach brings files from **Downloads, Desktop, and your project folders** into one list beside the window. The list updates as you save, even in subfolders.

- **Open, import, or upload.** Click a suggestion to select the file across folders. You confirm in the dialog.
- **Organize in Finder.** Drag a suggestion into the current folder to copy it. The original stays put.
- **Share in chat.** Press <kbd>⌥</kbd> <kbd>⇧</kbd> <kbd>A</kbd> to bring up Suggested Files and drag a file into the conversation.

## Which Proposal.pdf should I send?

Press <kbd>Space</kbd> in Suggested Files for a preview. Two PDFs with the same name? Press <kbd>⌘</kbd> <kbd>D</kbd> to see them side by side, starting on the page with the biggest visual change.

<p align="center">
  <a href="docs/images/compare-en.png"><img src="docs/brand/compare-en.webp" width="880" alt="Page 3 of Proposal.pdf. The export shows a five-day trip and the download shows a three-day trip."></a>
</p>
<p align="center"><em>On page 3, the trip went from three days to five.</em></p>

## Get started

[**Download QuickAttach v0.13.0**](https://github.com/wengshihao/QuickAttach/releases/download/v0.13.0/QuickAttach-0.13.0-arm64.dmg) &nbsp;·&nbsp; macOS 14+ on Apple silicon &nbsp;·&nbsp; [Updating](docs/guide.md#updates)

1. Open the disk image, drag **QuickAttach** to **Applications**, and launch it.
2. Click **Get Started**. Downloads, Desktop, and their subfolders are preselected.
3. For suggestions in Finder and file dialogs, [drag QuickAttach into the permissions list](docs/guide.md#automatic-suggestions) and turn it on.

> **Apple can’t verify QuickAttach on first launch?** Click **Done**. In **System Settings → Privacy & Security → Security**, find QuickAttach and click **Open Anyway**. [First launch help](docs/guide.md#first-launch)

## Under the hood

QuickAttach is built in Rust with a native AppKit interface. Files are indexed and ranked locally, so suggestions work offline. Windows support is planned.

[Build from source](docs/guide.md#build-from-source) · [Benchmarks](benchmarks/README.md) · [Keyboard shortcuts](docs/guide.md#keyboard-shortcuts) · [Privacy](docs/guide.md#privacy)

Still digging through folders in a particular app? [Open an issue](https://github.com/wengshihao/QuickAttach/issues/new) with the app and the steps to reproduce it. Pull requests are welcome.

---

<p align="center">Built by <a href="https://github.com/wengshihao">@wengshihao</a> · <a href="LICENSE">MIT + NO CLAUDE</a> · <a href="THIRD-PARTY-NOTICES.txt">Third-party notices</a></p>
