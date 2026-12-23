# 开发与复验

[English README](../README.md) · [中文 README](../README.zh-CN.md)

命令均在仓库根目录执行。以下是开发工具与按需复验入口。构建普通日用版无需逐项运行。实验工具和离线核验页保留中文。设置所在的语言由 macOS 决定。

## 日用版自动推荐

1. 启动 `dist/QuickAttach.app`，右击菜单栏回形针进入设置。用“下载…”“桌面…”或“＋ 自定义文件夹…”确认实际目录。每个来源只看第一层，导出文件夹可多选。
2. 按需勾选“Safari 上传”或“Chrome 打开文件”。全新安装默认关闭。首次使用时，在“系统设置 → 隐私与安全 → 设备控制和数据访问”（部分版本称“辅助功能”）给 QuickAttach.app 授权，回到应用核对“已授权”。关闭设置及手动面板。手动模式无需这项权限。
3. 在前台浏览器的普通窗口点网页的文件选择按钮。系统框用列表视图。Chrome 的“文件 → 打开文件”也可能展示推荐。点候选前核对第二行来源，点一次后等待系统高亮。目录不在最近位置时，应用会尝试从可见的上级目录或磁盘进入。仅在没有可达起点并出现提示时，才需要手动前往。遇到类型限制、目标消失或未能核验，可继续用系统框。
4. **核对原生框中的位置和文件名，再自行点“上传”“打开”或“取消”。** 关闭推荐只影响当前文件框，关闭整个功能请用设置开关。详情见[隐私边界](privacy.md)。

## 复现早期独立 Pilot

1. 运行 `./scripts/demo pilot`。生成的 `dist/QuickAttach Pilot.app` 与日用版使用不同身份。验收版启动后菜单栏显示“实测”，只索引项目里的 Picker 测试目录。请勿把个人文件放入样例目录。
2. 首次在“系统设置 → 隐私与安全 → 设备控制和数据访问”中仅给 QuickAttach Pilot 开启控制权限，部分系统称“辅助功能”。这项系统授权可以控制其他应用，详见[隐私边界](privacy.md)。不需要授权终端或录屏。
3. 在 Safari 的离线页点“任意文件”。保持 Safari 在前台，采用普通窗口和列表视图。首次可在系统框中按 ⇧⌘G，前往命令输出的 `fixtures/generated/Picker/` 完整目录。自动选中限当前列表中的目标，不会替你切目录。
4. 在文件框旁点“下载报价.pdf”或“导出报价.pdf”。检查系统框高亮的名称，再亲自按“上传”。页面显示 any 路径和 D01 或 E13。取消仍走原生流程。没有足够的显示空间、权限丢失或无法核对目标时直接使用系统框。侧板的关闭按钮仅影响本次文件框。
5. 右击“实测”退出。菜单栏快捷键是共享系统资源，测试时避免同时运行多个版本。已有 Pilot 默认不被覆盖，退出后才可显式运行 `./scripts/pilot --build` 重新编译。ad-hoc 签名改变可能需要重新授权和重跑验收。

## 启动

已有本地构建时运行 `open dist/QuickAttach.app`。新检出从项目根目录执行下列命令。

```sh
./scripts/doctor
./scripts/bootstrap
./scripts/build --release
./scripts/test
open dist/QuickAttach.app
```

需要 macOS、Command Line Tools、SwiftPM、Python 3。本次验证为 arm64，部署目标 14.0，未对其它系统作支持承诺。首次准备工具链和 Cargo 依赖需要网络。脚本将用户级 ~/.cargo/bin 放入本进程 PATH。缺 Rust 时按 [Rust 官方安装方式](https://rust-lang.org/tools/install/) 获取 rustup，安装 rust-toolchain.toml 指定的最小工具链。未修改 shell 启动文件。项目通过版本文件选择工具链。日常构建无需 rustfmt 和 clippy。脚本可重跑。运行应用无需网络。

默认使用 ad-hoc 签名和强化运行时，未公证。可用 QA_SIGN_ID 选择已有签名身份。省略 --release 会生成独立的 `dist/QuickAttach Debug.app`。运行 `./scripts/build --candidate` 可先在 .local 独立构建，不改动运行中的应用。替换日用版前需要退出它。ad-hoc 签名变化可能使系统旧授权失效。必要时，在系统设置中重新为当前副本授权。测试和工具构建使用 `--tools`，不重签日用包。只把 dist/QuickAttach.app 用作产品。FixtureHost、Observer、Lab、SharedTests 和基准程序均未打入该包。

## 第一次使用

- 左击菜单栏回形针或按 ⌥⇧A。拖动标题区可调整位置。右击菜单可进设置或退出。设置可更换按键或关闭快捷键，冲突时仍可用菜单。
- 在“设置”逐一添加下载、桌面或导出目录。只查看直接子文件。可暂停、恢复、重新授权和移除。无需授权即可使用粘贴图片。
- ↑↓ 移动，空格预览，Esc 返回，↩ 在访达显示，⌘C 主动复制路径。拖动任一行提供只复制的文件 URL。若其他应用不收，可继续使用系统文件选择器。不要把拖动完成当成发送成功。
- 已展开的文件行保持不动。看到更新提示后按 ⌘R。若原文件已被替换，旧行会拒绝操作。重启后使用修改时间，监听到的新增时间不落盘。
- ⌘V 或“粘贴图片”主动生成临时 PNG。面板内可移除该行或“保存副本”。清空记录、关窗或退出均不会提前删除仍在保留期的文件。
- 两个可能相关的 PDF 同时进入列表时，选中其中一个点“比较 PDF…”或按 ⌘D。首次要主动开启。可前后翻页、回到首页、查看差异面积最大页，在两种算法分歧时还可看忽略页边的结果。“选回列表”只改变选中行。超过预算或版式不符时用“预览原件”。

## 60 秒复验

1. 运行 `./scripts/demo`，启动应用、原生接收宿主和本地 HTML。只将 **仓库内** fixtures/generated 下的 Downloads 和 Exports 两个子目录添加为来源。两份“报价 单.pdf”分别为 D01 和 E13，时间保留在 2020 年。重复生成相同素材会保留文件身份，原子替换测试见 `./scripts/smoke`。该命令刷新合成目录，请勿把自己的文件放在里面。
2. 空格查看封面，Esc 返回。点击比较，应打开第 13 页。金额分别是 18,080 和 18,680。选回 Exports 一侧，拖入网页的虚线区。应看到 E13 和 12355 B。拖进 FixtureHost 的接收区应显示“拖放”与相同 ID。记录失败时所处状态。
3. 在预览程序打开 Exports 中的测试 PNG，选中并复制图像。在面板按 ⌘V，再拖入页面。新编码的 PNG 可能没有预设摘要，可核对大小及摘要。使用后可在设置中移除测试目录。
4. 点网页“任意文件”可测试真正的系统打开框。演示保留现有推荐开关。单独测试日用推荐请用 `./scripts/demo daily`。取消或按原生流程操作即可。页面没有联网请求或提交按钮。

## 复验入口

|命令|作用|
|---|---|
|`./scripts/package`|单独构建候选，生成包含两个语言包和许可的 DMG、ZIP 和 SHA-256，验证挂载和解压结果。不替换运行中的版本|
|`./scripts/language-check`|单独的 AppKit 测试程序，在临时目录生成中英文样例界面，结果放入 .local/screens|
|`./scripts/notices`|依赖变更并取回后，用锁定的 Rust 依赖更新第三方许可文件|
|`./scripts/release-check`|核对签名、强化运行时、元数据、体积与依赖。加 `--distribution` 要求 Developer ID、时间戳、公证票据及系统分发检查|
|`./scripts/display-check`|两个真实屏幕上显示五个合成来源的推荐和设置，收起 60 秒后记录进程内存。无需控制权限|
|`./scripts/demo daily`|日用版和 Safari 离线页，保留既有授权和来源|
|`./scripts/demo daily --chrome`|日用版和 Chrome 离线页|
|`./scripts/fixtures --unlisted`|生成三份深层同名样例，从 Unlisted 多选三个子目录添加为来源|
|`./scripts/fixtures --cross`|仅在项目内生成三份同名不同内容的样例，打印测试目录|
|`./scripts/demo pilot`|验收版与 Safari 离线页|
|`./scripts/drag-check`|并排启动原生来源与只接收 PDF 的目标，先拖 PNG 再拖 Exports 的 PDF|
|`./scripts/trial-kit`|可选，在 Picker 添加匹配的合成材料并生成离线试跑页。只在准备计时时运行|
|`./scripts/test`|Rust 回归、SwiftPM 断言程序、独立文件 URL 接收、PDF 与排序回放|
|`./scripts/smoke`|需要图形会话，真实监听、旧时间文件、原子替换、独立粘贴板和临时缓存|
|`./scripts/demo probe`|由测试宿主打开、取消和重开真实窗口，独立观察者不请求 AX|
|`./scripts/demo replay`|运行 v0.3 至 v0.5 合成回放，输出在 .local|
|`./scripts/demo layouts`|切换独立 AppKit 合成场景与布局，不连接真实窗口|
|`./scripts/bench`|生成三目录千文件，约五分钟，输出 .local/perf.csv 与环境|
|`python3 research/trials.py`|向标准输出写入空白计划。分析本地副本时传入 CSV 路径，记录只保存在本地|

SwiftPM 使用根 Package.swift。C 接口位于 platforms/macos/Bridge，Rust 决策与桥接分别位于 crates/core、crates/bindings。改动 ABI 时一起修改 Swift 数据结构、头文件和 fixtures/replay.json。研究代码见 [回放记录](../research/README.md)，数据访问和清理见[隐私](privacy.md)。

## 清理和卸载

“清空记录”释放索引，再次唤起会重扫保留的来源。“重置应用”还移除书签和设置。完全卸载前先保存需要的临时图片，等所有接收方读完并超过最近一次取用后 24 小时，再退出并删除应用。仅删除本应用专用的 ~/Library/Application Support/app.quickattach.local/Images。可按需运行 `defaults delete app.quickattach.local`，调试版域名另加 .debug。在“系统设置 → 隐私与安全性 → 文件与文件夹”中撤回曾给予的访问，在“设备控制和数据访问”或“辅助功能”中按需分别撤回 QuickAttach 和 QuickAttach Pilot 的授权。

删除项目中的 .build、target、dist、.local、fixtures/generated 和 fixtures/web/known.js 可清除构建与样例缓存。不要移除其它项目共享的 Rust 工具链。只有确认没有任何项目依赖本次安装时才考虑 rustup 的卸载命令。
