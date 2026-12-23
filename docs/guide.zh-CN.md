# QuickAttach 使用指南

[返回主页](../README.zh-CN.md) · [English](guide.md)

## 安装

打开 DMG，将 QuickAttach 拖入「应用程序」并启动。当前 macOS 版本未经 Apple 公证。若系统拦截，请先[核对 SHA-256 校验值](https://github.com/wengshihao/QuickAttach/releases/download/v0.9.0/QuickAttach-0.9.0-SHA256SUMS.txt)，再参阅 [Apple 指南](https://support.apple.com/zh-cn/102445)。

点菜单栏的回形针，添加「下载」、桌面或导出目录。QuickAttach 只查看文件夹的第一层。如果文件在「项目 → 客户 → 导出」，请直接添加「导出」。

## 在任意应用里发文件

按 **Option + Shift + A** 呼出[最近文件](images/recent-zh-Hans.png)，把文件拖进支持文件拖放的应用。

- **发之前想看一眼**　选中文件，按空格预览。
- **分不清两份同名文件**　先看来源、时间和大小。两份 PDF 同名时，按 **⌘D** 并排比较，从画面差异最大的页面开始看。每份 PDF 最多 25 MiB、30 页。
- **网页只收文件，不能粘贴截图**　在「最近文件」里按 **⌘V**，将剪贴板里的图片转成临时 PNG，直接拖到网页上。想长期保留，点「保存副本」。

## 开启浏览器推荐

右击菜单栏的回形针，进入「设置」，开启 Safari 或 Chrome 推荐。按提示前往「系统设置 → 隐私与安全 → 设备控制和数据访问」授权，部分系统称为「辅助功能」。

在普通浏览器窗口中打开上传框，切换到**列表视图**。点一条[推荐](images/suggestions-zh-Hans.png)，核对高亮的文件和所在目录，再点「上传」或「打开」。

面板最多推荐 5 份文件。如果没看到想要的文件，检查文件夹和文件类型，或直接用系统文件框查找。列表打开后，按 **⌘R** 刷新。

## 快捷键

| 操作 | 按键 |
| --- | --- |
| 在任意应用中呼出或收起最近文件 | ⌥⇧A，可更改 |
| 选中文件 | ↑ / ↓ 或数字 1–5 |
| 预览 / 在访达中显示 | 空格 / 回车 |
| 比较同名 PDF | ⌘D |
| 粘贴图片 / 复制路径 | ⌘V / ⌘C |
| 刷新 / 添加文件夹 | ⌘R / ⌘O |
| 设置 / 收起 | ⌘, / Esc |

## 隐私

QuickAttach 在本机运行。最近活动只保存在内存中，文件夹书签和偏好设置保存在 Mac 上。只有主动粘贴时才读取剪贴板。临时图片从最后一次使用起至少保留 24 小时。

浏览器推荐默认关闭。辅助功能权限允许读取和控制其他应用的界面。QuickAttach 用它识别系统文件框、定位并选中文件，不读取网页正文，也不会代点上传或发送文件。

「清空记录」会清除索引，「重置应用」还会移除偏好和文件夹书签。两者均保留原文件。

## 从源码构建

在装有 Xcode 命令行工具和 Python 3 的 Apple 芯片 Mac 上，进入项目根目录运行

```sh
./scripts/bootstrap
./scripts/build --release
open dist/QuickAttach.app
```

准备脚本会按需通过 rustup 安装指定的 Rust 工具链。Swift 和 AppKit 负责界面，Rust 负责候选排序和相似文件分组。

[安装、升级和语言设置](v09.md#简体中文) · [数据与权限](privacy.md) · [开发与复验](development.zh-CN.md) · [许可](../LICENSE) · [第三方许可](../THIRD-PARTY-NOTICES.txt)
