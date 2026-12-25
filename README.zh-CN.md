<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/quickattach-dark.png">
    <img src="docs/brand/quickattach-light.png" width="880" alt="QuickAttach">
  </picture>
</p>

<p align="center"><strong>选文件、发附件，不用再翻文件夹。</strong></p>

<p align="center">
  <a href="#开始使用"><img src="docs/brand/download-zh.svg" alt="下载 macOS 版"></a>
  <a href="docs/guide.zh-CN.md#从源码构建"><img src="docs/brand/rust.svg" alt="使用 Rust 构建"></a>
  <a href="LICENSE"><img src="docs/brand/license.svg" alt="MITNC-1.0 许可"></a>
</p>

<p align="center">
  <a href="docs/guide.zh-CN.md">使用指南</a> &nbsp;·&nbsp;
  <a href="https://github.com/wengshihao/QuickAttach/releases/latest">更新日志</a> &nbsp;·&nbsp;
  <a href="README.md" lang="en">English</a>
</p>

<!-- DEMO_VIDEO_START -->
<p align="center">
  <a href="docs/demo/QuickAttach-zh-Hans.mp4?raw=true">
    <picture>
      <source media="(prefers-reduced-motion: reduce)" srcset="docs/demo/QuickAttach-zh-Hans-still.webp">
      <img src="docs/demo/QuickAttach-zh-Hans.webp" width="880" alt="观看完整演示，了解如何从侧边拖入访达、跨目录选中同名 PDF，以及在聊天时拖入图片。">
    </picture>
  </a>
</p>
<!-- DEMO_VIDEO_END -->

## 怎么又打开了「下载」？

点开「上传」，文件框还停在昨天的目录。刚改好的表格，却藏在另一个项目的好几层子文件夹里。

QuickAttach 把**下载、桌面和你指定的文件夹**里的文件汇集到窗口旁。表格一保存，推荐列表就会自动更新。

- **打开、导入或上传**　点一下推荐文件，系统文件框就会跳到对应目录并选中它，最后由你确认。
- **在访达里整理资料**　打开目标文件夹，从旁边把文件拖进来就能复制一份。原件留在原处。
- **聊天时发附件**　按 <kbd>⌥</kbd> <kbd>⇧</kbd> <kbd>A</kbd> 调出推荐文件，直接拖进对话框，不用切出去找。

## 同名的 PDF，发哪份？

在「推荐文件」里按 <kbd>空格</kbd> 预览。遇到同名 PDF，按 <kbd>⌘</kbd> <kbd>D</kbd> 就能并排对比，直接翻到画面变化最大的一页。

<p align="center">
  <a href="docs/images/compare-zh-Hans.png"><img src="docs/brand/compare-zh-Hans.webp" width="880" alt="并排对比两份提案的第 3 页，左边导出的是五日行程，右边下载的是三日行程。"></a>
</p>
<p align="center"><em>第 3 页，行程从三天改成了五天。</em></p>

## 开始使用

[**下载 QuickAttach v0.13.0**](https://github.com/wengshihao/QuickAttach/releases/download/v0.13.0/QuickAttach-0.13.0-arm64.dmg) &nbsp;·&nbsp; Apple 芯片，macOS 14 及以上 &nbsp;·&nbsp; [升级说明](docs/guide.zh-CN.md#更新)

1. 打开安装包，把 **QuickAttach** 拖到「应用程序」并启动。
2. 确认文件来源，点「开始使用」。默认包含「下载」、桌面及其子文件夹。
3. 按[引导](docs/guide.zh-CN.md#自动推荐)将 QuickAttach 拖入系统权限列表，打开开关。推荐列表会自动出现在访达和系统文件框旁。

> **首次打开提示「Apple 无法验证 QuickAttach」？** 点「完成」，前往「系统设置 → 隐私与安全 → 安全性」，找到 QuickAttach，点「仍要打开」。[首次打开说明](docs/guide.zh-CN.md#首次打开)

## 项目与开发

QuickAttach 用 Rust 实现文件索引、排序、选中和拖放，界面采用原生 AppKit。文件推荐在本地完成，离线可用。Windows 版已列入计划。

[从源码构建](docs/guide.zh-CN.md#从源码构建) · [性能基准](benchmarks/README.md) · [快捷键](docs/guide.zh-CN.md#快捷键) · [隐私](docs/guide.zh-CN.md#隐私)

在哪个应用里选文件还不够顺手？欢迎[提 Issue](https://github.com/wengshihao/QuickAttach/issues/new)，告诉我应用名和操作步骤。也欢迎提交 PR。

---

<p align="center">作者 <a href="https://github.com/wengshihao">@wengshihao</a> · <a href="LICENSE">MIT + NO CLAUDE</a> · <a href="THIRD-PARTY-NOTICES.txt">第三方许可</a></p>
