<p align="center">
  <img src="docs/icon.png" width="96" alt="">
</p>
<h1 align="center">QuickAttach</h1>
<p align="center"><strong>发个附件，怎么又要翻文件夹？</strong></p>
<p align="center">
  作者 <a href="https://github.com/wengshihao">@wengshihao</a> · <a href="README.md">English</a> · 简体中文 · <a href="#安装">安装</a> · <a href="#快捷键">快捷键</a> · <a href="LICENSE">MITNC-1.0</a>
</p>

QuickAttach 是一款 Mac 菜单栏工具。选好文件夹后，它会把分散在不同目录的近期文件列在一起。

**聊天发文件，不用切去访达。** 按 <kbd>⌥</kbd> <kbd>⇧</kbd> <kbd>A</kbd> 就能呼出「最近文件」，直接把文件拖进聊天框。这个快捷键在任意应用里都能用，无需辅助功能权限。

**网页上传，不用逐层翻目录。** 开启 Safari 或 Chrome 推荐后，近期文件就会出现在上传框旁。点一下即可跨目录选中文件，最后由你确认上传。

<!-- DEMO_VIDEO_START -->
<p align="center">
  <a href="docs/demo/QuickAttach-zh-Hans.mp4?raw=true">
    <picture>
      <source media="(prefers-reduced-motion: reduce)" srcset="docs/demo/QuickAttach-zh-Hans.jpg">
      <img src="docs/demo/QuickAttach-zh-Hans.webp" width="864" alt="按 Option、Shift 和 A 呼出最近文件，把设计图拖进聊天框。随后在 Safari 的上传框旁点选另一目录的提案，核对后确认上传。">
    </picture>
  </a>
  <br>
  <a href="docs/demo/QuickAttach-zh-Hans.mp4?raw=true"><strong>↓ 下载 24 秒完整演示</strong></a> · 1080p 60 帧 · MP4 · 8.9 MB
  <br>
  <sub>00:00 网页上传　·　00:12 聊天拖放</sub>
  <br>
  <sub>演示使用真实的 QuickAttach 面板和虚构文件。浏览器、文件框和聊天窗口为模拟场景。</sub>
</p>
<!-- DEMO_VIDEO_END -->

## 还能省下哪些步骤？

| 遇到的麻烦 | 用 QuickAttach 怎么做 |
| --- | --- |
| 两份都叫 `提案.pdf`。排在前面的是新稿，要发的却是原稿 | 看来源、时间和大小，选「下载」里的原稿。还拿不准？在「最近文件」里按 **⌘D** 并排比较两份 PDF。 |
| 截图在剪贴板里，网页只收文件，不接受粘贴 | 在「最近文件」里按 **⌘V** 生成临时 PNG，直接拖到网页的上传区，省去另存到桌面的步骤。 |

<details>
<summary>查看推荐面板和最近文件</summary>

<p align="center">
  <img src="docs/images/suggestions-zh-Hans.png" width="290" alt="Safari 推荐面板，分别显示导出和下载目录中的同名提案">
  &nbsp;&nbsp;
  <img src="docs/images/recent-zh-Hans.png" width="352" alt="最近文件面板，两份同名 PDF 可比较，也可预览或粘贴图片">
</p>
</details>

## 安装

**Apple 芯片 · macOS 14 及以上 · 简体中文与英文**

1. [下载 QuickAttach 安装包](https://github.com/wengshihao/QuickAttach/releases/download/v0.9.0/QuickAttach-0.9.0-arm64.dmg)（DMG，Apple 芯片）。[v0.9.0 发布页](https://github.com/wengshihao/QuickAttach/releases/tag/v0.9.0) 另有 ZIP 和 [SHA-256 校验文件](https://github.com/wengshihao/QuickAttach/releases/download/v0.9.0/QuickAttach-0.9.0-SHA256SUMS.txt)。也可以[从源码构建](#从源码构建)。
2. 打开 DMG，把 **QuickAttach** 拖到「应用程序」。推出磁盘映像，再从「应用程序」启动。
3. 点菜单栏的回形针，或按 **⌥⇧A**。添加「下载」、桌面或常用的导出文件夹。QuickAttach 只查看第一层。如果文件在「项目 → 客户 → 导出」，请直接添加「导出」。

**首次打开** · 此版本采用本机临时签名，未经 Apple 公证。macOS 可能会拦截下载的应用。请先核实来源和 SHA-256 校验值，再参考 [Apple 的安全打开指南](https://support.apple.com/zh-cn/102445)。升级前请先退出旧版，更新后系统可能要求重新授权。

QuickAttach 默认跟随 Mac 的首选语言。想单独切换时，前往「系统设置 → 通用 → 语言与地区 → 应用程序」，选择 QuickAttach 并指定语言，然后重新打开。

## 开始使用

**在聊天中拖放文件**　按 **⌥⇧A**（Option + Shift + A）或点菜单栏的回形针。选中文件后按空格预览，或直接拖进聊天框。任何支持文件拖放的应用都可以这样用，无需开启浏览器推荐。想保留粘贴生成的临时图片，点「保存副本」。

**浏览器推荐**　右击回形针，进入「设置」，开启 Safari 或 Chrome 推荐。按提示前往「隐私与安全 → 设备控制和数据访问」授权，部分系统称为「辅助功能」。在普通浏览器窗口里打开文件框，使用**列表视图**。点选推荐后，核对系统框里高亮的文件和所在目录，再点「上传」或「打开」。

- **分辨同名 PDF**　并排比较两份文件，从画面差异面积最大的页面开始检查。关键文字请核对原件。每份 PDF 最多 25 MiB、30 页。
- **没找到要发的文件**　推荐面板最多显示 5 份近期文件。检查来源是否启用、浏览器是否在前台。文件没有出现在列表中、类型受限或定位失败时，仍可用系统文件框查找。Chrome 的「打开文件」命令也可能显示推荐。
- **选择时有新文件到达**　当前列表保持原位，按 ⌘R 才会更新。旧文件失效后，QuickAttach 不会悄悄换成同名文件。

## 快捷键

| 操作 | 按键 |
| --- | --- |
| 在任意应用中呼出或收起最近文件 | ⌥⇧A，可更改 |
| 在最近文件里选中一行 | ↑ / ↓ 或数字 1–5 |
| 预览 / 在访达中显示 | 空格 / 回车 |
| 比较同名 PDF | ⌘D |
| 粘贴图片 / 复制路径 | ⌘V / ⌘C |
| 刷新 / 添加文件夹 | ⌘R / ⌘O |
| 设置 / 收起 | ⌘, / Esc |

## 隐私

QuickAttach 在本机运行。最近活动只保存在内存中，文件夹书签和偏好设置保存在 Mac 上。只有主动粘贴时才读取剪贴板。为便于其他应用延迟读取，临时图片从最后一次使用起至少保留 24 小时。

浏览器推荐默认关闭。辅助功能权限允许读取和控制其他应用的界面。QuickAttach 用它识别系统文件框、定位并选中文件，不读取网页正文，也不会代点上传或发送文件。「清空记录」会清除索引，「重置应用」还会移除偏好和文件夹书签。两者均保留原文件。

## 从源码构建

在装有 Xcode 命令行工具和 Python 3 的 Apple 芯片 Mac 上，进入项目根目录运行

```sh
./scripts/bootstrap
./scripts/build --release
open dist/QuickAttach.app
```

准备脚本会按需通过 rustup 安装项目指定的 Rust 工具链。Swift 与 AppKit 负责界面，Rust 负责候选排序和相似文件分组。运行 `./scripts/package` 可独立构建候选版，在 `dist/` 生成 DMG、ZIP 和校验文件。打包所需的 Python 工具安装在项目内的虚拟环境。

[版本说明](docs/v09.md) · [开发与复验](docs/development.zh-CN.md) · [数据与权限](docs/privacy.md)

## 许可

QuickAttach 采用 [MIT + NO CLAUDE（MITNC-1.0）](LICENSE)，以**源码可用**的方式发布。我们选择这份许可，明确拒绝向 Anthropic 以及第 2 节列出的其他排除方授予许可。独立用户可按第 2(c) 节为自身目的选择工具。符合条件的使用者可以商用，须保留许可声明并遵守下游分发条款。[第三方许可](THIRD-PARTY-NOTICES.txt)单独适用。
