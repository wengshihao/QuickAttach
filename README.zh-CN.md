<p align="center">
  <img src="docs/icon.png" width="88" alt="">
</p>
<h1 align="center">QuickAttach</h1>
<p align="center"><strong>不用离开当前应用，就能跨文件夹选文件。</strong></p>
<p align="center">
  <a href="https://github.com/wengshihao/QuickAttach/releases/latest"><img src="https://img.shields.io/github/v/release/wengshihao/QuickAttach?label=release&amp;logo=github&amp;logoColor=white&amp;color=087F75" alt="最新版本"></a>
  <a href="platforms/macos/App/main.swift"><img src="https://img.shields.io/badge/Swift-F05138?logo=swift&amp;logoColor=white" alt="Swift 界面"></a>
  <a href="crates/core/src/lib.rs"><img src="https://img.shields.io/badge/Rust-30363D?logo=rust&amp;logoColor=white" alt="Rust 核心"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MITNC--1.0-2964AE" alt="MITNC-1.0 许可"></a>
</p>
<p align="center">
  <a href="#开始使用"><strong>下载</strong></a> · <a href="docs/guide.zh-CN.md">使用指南</a> · <a href="README.md">English</a>
</p>

**文件框总是打开上次的文件夹？** 打开、导入或上传文件时，QuickAttach 会把多个目录里的推荐文件放在系统文件框旁。点一下，跨目录选中。在访达里也一样。

**聊天时，按 <kbd>⌥⇧A</kbd> 调出推荐文件。** 直接拖进对话，不用切出去找。

<!-- DEMO_VIDEO_START -->
<p align="center">
  <a href="docs/demo/QuickAttach-zh-Hans.mp4?raw=true">
    <picture>
      <source media="(prefers-reduced-motion: reduce)" srcset="docs/demo/QuickAttach-zh-Hans.jpg">
      <img src="docs/demo/QuickAttach-zh-Hans.webp" width="864" alt="把文件拖进聊天框，再在网页上传时跨目录选中附件。点击下载完整演示。">
    </picture>
  </a>
</p>
<!-- DEMO_VIDEO_END -->

## 多个文件夹，一份推荐列表

从「下载」、桌面到项目导出目录，推荐文件都在同一份列表里。滚动浏览最多 100 份，原文件留在原处。

- **保存后自动刷新。** 改完深层子文件夹里的 Excel，保存后列表就会刷新。今天下载的 PDF，即使修改日期是去年，也能排到前面。
- **保留你习惯的文件视图。** 推荐面板会随窗口移动，自动换边或横排。图标、列表和分栏视图都能直接选。
- **发之前先看一眼。** 在推荐面板右键预览或在访达中显示。用快捷键打开「推荐文件」时，按空格预览，按回车定位。
- **截图直接拖进聊天。** 从「…」菜单选择「将剪贴板图片转为 PNG」，拖走就能发。

## 两份「提案.pdf」，该发哪一份？

在「推荐文件」里按 <kbd>⌘D</kbd>，QuickAttach 会并排打开两份 PDF，直接翻到画面差异最大的一页。下面这两份提案，行程在第 3 页从三天改成了五天。

<p align="center">
  <img src="docs/images/compare-zh-Hans.png" width="680" alt="QuickAttach 并排展示两份提案的第 3 页。导出目录里是五日行程，下载目录里是三日行程。">
</p>

## 开始使用

[**下载 macOS 版**](https://github.com/wengshihao/QuickAttach/releases/download/v0.12.0/QuickAttach-0.12.0-arm64.dmg) · Apple 芯片 · macOS 14 及以上 · [安装指南](docs/guide.zh-CN.md#安装)

> [!IMPORTANT]
> **首次打开时提示「Apple 无法验证 QuickAttach」？** 点「完成」，然后前往「系统设置 → 隐私与安全 → 安全性」，找到 QuickAttach，点「仍要打开」。部分系统需先点「打开」。

1. 将 QuickAttach 拖入「应用程序」并打开。首次使用已选好「下载」、桌面和子文件夹，点「开始使用」，按系统提示授权。
2. 在任何应用里按 <kbd>⌥⇧A</kbd>，把文件拖进聊天窗口或网页。
3. 按[引导](docs/guide.zh-CN.md#自动推荐)开启自动推荐。新安装默认在访达和各个 App 的系统文件框旁显示推荐。

### [v0.12.0 新变化](https://github.com/wengshihao/QuickAttach/releases/tag/v0.12.0)

大文件夹里也能更快看到推荐。刚保存的文件更快出现在列表里，往下翻也更流畅。今后的更新提醒会用一两句话告诉你这一版改进了什么。

已安装 v0.10.0 或更新版本？右击菜单栏的回形针，检查更新，再点「更新并重启」。原有设置会保留。[升级与授权说明](docs/guide.zh-CN.md#更新)

Windows 版已列入计划。

[快捷键](docs/guide.zh-CN.md#快捷键) · [隐私](docs/guide.zh-CN.md#隐私) · [从源码构建](docs/guide.zh-CN.md#从源码构建)

## 参与项目

欢迎[提 Issue](https://github.com/wengshihao/QuickAttach/issues/new) 或提交 PR。发附件时还有哪一步最麻烦？告诉我你用的应用和文件类型就好，不用上传私人文件。

作者 [@wengshihao](https://github.com/wengshihao) · [MIT + NO CLAUDE](LICENSE) · [第三方许可](THIRD-PARTY-NOTICES.txt)
