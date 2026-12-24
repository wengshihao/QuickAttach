<p align="center">
  <img src="docs/icon.png" width="88" alt="">
</p>
<h1 align="center">QuickAttach</h1>
<p align="center"><strong>文件分开存，发附件时在一处选。</strong></p>
<p align="center">
  <a href="https://github.com/wengshihao/QuickAttach/releases/latest"><img src="https://img.shields.io/github/v/release/wengshihao/QuickAttach?label=release&amp;logo=github&amp;logoColor=white&amp;color=087F75" alt="最新版本"></a>
  <a href="platforms/macos/App/main.swift"><img src="https://img.shields.io/badge/Swift-F05138?logo=swift&amp;logoColor=white" alt="Swift 界面"></a>
  <a href="crates/core/src/lib.rs"><img src="https://img.shields.io/badge/Rust-30363D?logo=rust&amp;logoColor=white" alt="Rust 核心"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MITNC--1.0-2964AE" alt="MITNC-1.0 许可"></a>
</p>
<p align="center">
  <a href="#开始使用"><strong>下载</strong></a> · <a href="docs/guide.zh-CN.md">使用指南</a> · <a href="README.md">English</a>
</p>

**聊天时，不用来回切窗口。** 用快捷键调出多个文件夹里的近期文件，直接拖进对话。

**网页上传时，不用逐层翻目录。** 文件选择框旁会自动列出推荐文件。点一下就能跨目录选中，最后由你确认上传。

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

## 多个文件夹，一份附件列表

从「下载」、桌面到项目导出目录，近期文件都在同一份列表里。滚动浏览最近 100 份，原文件留在原处。

- **跟上每一次保存。** 改完深层子文件夹里的 Excel，保存后列表就会刷新。今天下载的 PDF，即使修改日期是去年，也能排到前面。
- **保留你习惯的文件视图。** 在 Safari 和 Chrome 里，推荐面板会随文件框移动，自动换边或横排。图标、列表和分栏视图都能直接选。
- **发之前先看一眼。** 在推荐面板右键预览或在访达中显示。用快捷键打开「最近文件」时，按空格预览，按回车定位。
- **截图直接拖进聊天。** 在 QuickAttach 里按 <kbd>⌘V</kbd> 粘贴图片，就可以当作 PNG 附件拖走。

## 两份「提案.pdf」，该发哪一份？

在「最近文件」里按 <kbd>⌘D</kbd>，QuickAttach 会并排打开两份 PDF，直接翻到画面差异最大的一页。下面这两份提案，行程在第 3 页从三天改成了五天。

<p align="center">
  <img src="docs/images/compare-zh-Hans.png" width="680" alt="QuickAttach 并排展示两份提案的第 3 页。导出目录里是五日行程，下载目录里是三日行程。">
</p>

## 开始使用

[**下载 macOS 版**](https://github.com/wengshihao/QuickAttach/releases/download/v0.10.0/QuickAttach-0.10.0-arm64.dmg) · Apple 芯片 · macOS 14 及以上 · [安装指南](docs/guide.zh-CN.md#安装)

> [!IMPORTANT]
> **首次打开时提示「Apple 无法验证 QuickAttach」？** 点「完成」，然后前往「系统设置 → 隐私与安全 → 安全性」，找到 QuickAttach，点「仍要打开」。部分系统需先点「打开」。

1. 将 QuickAttach 拖入「应用程序」并打开。首次使用已选好「下载」、桌面和子文件夹，点「开始使用」，按系统提示授权。
2. 在任何应用里按 <kbd>⌥⇧A</kbd>，把文件拖进聊天窗口或网页。
3. Safari 和 Chrome 已默认勾选。按[系统提示](docs/guide.zh-CN.md#开启浏览器推荐)开启 QuickAttach，点「上传」就能看到推荐。

**从 v0.9.0 升级？** 退出旧版，手动安装这一次即可。以后发现新版本，点「更新并重启」就能完成升级。已有文件夹会保留原来的范围，想看到子目录里的文件，请在「设置」中勾选「包含子文件夹」。

Windows 版已列入计划。

[快捷键](docs/guide.zh-CN.md#快捷键) · [隐私](docs/guide.zh-CN.md#隐私) · [从源码构建](docs/guide.zh-CN.md#从源码构建)

## 参与项目

欢迎[提 Issue](https://github.com/wengshihao/QuickAttach/issues/new) 或提交 PR。发附件时还有哪一步最麻烦？告诉我你用的应用和文件类型就好，不用上传私人文件。

作者 [@wengshihao](https://github.com/wengshihao) · [MIT + NO CLAUDE](LICENSE) · [第三方许可](THIRD-PARTY-NOTICES.txt)
