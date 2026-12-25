# 开发与复验

[English README](../README.md) · [中文 README](../README.zh-CN.md)

命令均在仓库根目录执行。以下是开发工具与按需复验入口。构建普通日用版无需逐项运行。实验工具和离线核验页保留中文。设置所在的语言由 macOS 决定。

## 仓库导航

| 要做的事 | 从这里开始 |
| --- | --- |
| 启动应用、管理菜单和快捷键 | [crates/desktop](../crates/desktop/src/main.rs) |
| 修改推荐、排序和文件框行为 | [crates/core](../crates/core/src/) 负责规则，[crates/bindings](../crates/bindings/src/darwin/) 负责 macOS 文件访问、窗口定位和拖放 |
| 修改窗口、预览或本地化 | [原生窗口](../platforms/macos/Cocoa/)、[Rust 控件](../crates/bindings/src/darwin/interface/)、[语言资源](../platforms/macos/Resources/) |
| 修改更新或安装流程 | [更新与签名](../crates/distribution/)、[安装包制作](../scripts/packaging/) |
| 开发与测试 | [命令入口](../scripts/)、[集成测试与样例](../tests/README.md)、[性能基准](../benchmarks/README.md)、[历史记录](archive/) |

日常使用 `./scripts/build`、`./scripts/test` 和 `./scripts/package`。[内部工具](../scripts/internal/)由这些脚本或其他开发命令调用。构建缓存、`.local/` 中的本地记录及 `dist/` 中的应用和安装包均不纳入 Git。

## 日用版自动推荐

**产品验收以用户从打开访达或系统文件框到定位文件需要做什么为准。** 设置和系统授权完成后，用户只需挑文件、核对、确认。打开 QuickAttach、关掉另一个窗口、手动刷新、调整文件框大小、切换视图都不应成为前置步骤。

改动触发逻辑时，针对改动复验以下场景。

- 首次扫描未结束或刚清空记录时，真实文件框应先出现推荐面板，扫描结果原地填入。只切换到浏览器不应恢复已清空的索引。
- 留着首次设置完成页、推荐文件或只读预览，直接在前台浏览器选文件。推荐应接手，不抢焦点，不打断拖放或待确认的对话框。
- 切回已打开的文件框、睡眠唤醒、移动窗口后，推荐应自行恢复并跟随。优先右侧，空间不足时换边、横排或贴边。任何模式都要留出原生确认和取消按钮。
- 撤权、切走、关闭文件框时收起。嵌套路径输入框不显示推荐。用户点 × 后本次不再弹出，下一次上传正常显示。

- “所有 App”下，打开访达普通窗口，点击合成文件，确认高亮且未打开。回到纯桌面应收起。手动面板按回车跳访达时不应出现两份列表。
- 在非浏览器 App 用 ⌘O 打开独立窗口，再用导入表单核验。存储和只选目录的窗口也应显示推荐，点击只能切到上级目录，原文件名不变。整个测试都用取消结束。
- 改为“仅浏览器”后，访达和普通 App 不应再触发。关闭后快捷键仍能调出推荐文件。

1. 全新安装启动 `dist/QuickAttach.app`，首屏已选下载、桌面及子文件夹，自动推荐默认“所有 App”。点“开始使用”，依次响应 macOS 对已选目录的访问请求。只允许一个目录时也应看到它的文件。选“手动设置”跳过预设。可在设置里添加自定义来源。
2. 推荐需要在“系统设置 → 隐私与安全 → 设备控制和数据访问”（部分版本称“辅助功能”）给 QuickAttach.app 授权。可将引导条上的 QuickAttach 直接拖入权限列表并打开开关。系统确认授权后，引导条自行收起，手动面板无需这项权限。旧来源缺少子文件夹选项时默认勾选，保留明确关闭的选择、暂停状态、空列表和浏览器开关。重置后下次启动重新显示预选页，仍需点“开始使用”。
3. 在前台浏览器的普通窗口点网页的文件选择按钮。系统框可保持图标、列表或分栏视图。Chrome 的“文件 → 打开文件”也可能展示推荐。点候选前核对第二行来源，点一次后等待系统高亮。目录不在最近位置时，应用会尝试从可见的上级目录或磁盘进入。仅在没有可达起点并出现提示时，才需要手动前往。遇到类型限制、目标消失或未能核验，可继续用系统框。
4. **核对原生框中的位置和文件名，再自行点“上传”“打开”或“取消”。** 关闭推荐只影响当前文件框，关闭整个功能请用设置开关。详情见[隐私边界](privacy.md)。

## 启动

已有本地构建时运行 `open dist/QuickAttach.app`。新检出从项目根目录执行下列命令。

```sh
./scripts/doctor
./scripts/bootstrap
./scripts/build --debug
./scripts/test
open "dist/QuickAttach Debug.app"
```

需要 macOS、Command Line Tools 和 Python 3。只有对照 v0.12.0 的历史基准会调用 Swift 工具链。本次验证为 arm64，部署目标 14.0，未对其它系统作支持承诺。首次准备工具链和 Cargo 依赖需要网络。脚本将用户级 ~/.cargo/bin 放入本进程 PATH。缺 Rust 时按 [Rust 官方安装方式](https://rust-lang.org/tools/install/) 获取 rustup，安装 rust-toolchain.toml 指定的最小工具链。未修改 shell 启动文件。项目通过版本文件选择工具链。日常构建无需 rustfmt 和 clippy。脚本可重跑。本地推荐无需网络，日用版运行时默认每小时联网检查更新，可在设置关闭。

默认构建生成独立的 `dist/QuickAttach Debug.app`，贡献者无需发布证书。测试和工具构建使用 `--tools`，不重签日用包。

## 日用版与发布版签名

维护者用 `./scripts/build --candidate` 在 `.local` 构建候选版。退出日用版后可用 `./scripts/build --release` 更新 `dist/QuickAttach.app`。两条命令都要求钥匙串中有同一份 QuickAttach 代码签名证书和私钥。缺失时请从加密备份恢复原身份。同名新证书无法延续授权。不要更改系统信任，也不要把私钥、备份或密码提交到 Git。

签名时用证书指纹选择身份。构建后由 `./scripts/release-check --official` 校验实际叶证书的 SHA-256、应用标识、强化运行时和指定要求。指纹固定在 `platforms/macos/Info.plist` 的 `QACodeSigningCertificateSHA256` 中。首次从临时签名切换时可能需要重新授权，后续升级沿用证书和应用标识。自签名没有 Apple 公证，首次打开仍可能触发系统拦截。

## 发布应用内更新

1. 同步更新 `crates/desktop/Cargo.toml`、`Cargo.lock` 和 `platforms/macos/Info.plist` 的应用版本号，并递增 `CFBundleVersion`。版本号和构建号都要大于上个稳定版。不要替换已发布版本的同名文件。
2. 新建 [`docs/releases/<版本号>.json`](releases/0.13.0.json)，版本号不加 v。用一两句正向、具体的话说明用户更新后能获得什么。`en` 最多 110 个字符，`zh-Hans` 最多 45 个字符，均为单行纯文本。运行 `./scripts/test language` 预览两种语言的提醒。签名工具会拒绝缺失、空白或过长的摘要。
3. 在维护者的 Mac 上运行 `./scripts/update-sign --self-test`。签名工具通过钥匙串的 QuickAttach Update Signing 私钥签名，应用只带 `QAUpdatePublicKey` 公钥。保管好钥匙串备份。丢失密钥后，用户需手动安装可信的新版本。此签名独立于 Developer ID 和 Apple 公证。
4. 运行 `./scripts/package --signed-update`。只在挂载 DMG、解压 ZIP 并核对内容后，才会对含中英文更新摘要、ZIP 的 SHA-256、大小、最低系统版本、应用标识及版本号的清单签名。普通 `./scripts/package` 仍需应用签名，但不签更新清单。`./scripts/package --rehearse` 完整演练签名与校验，随后清理临时发布文件，不覆盖正式版本。
5. 在 GitHub 创建草稿，标签使用 `v<版本号>`。将 `dist/v<版本号>/` 下 DMG、ZIP、校验文件和 `QuickAttach-update.json` 原名上传到同一条 Release，确认无误后再设为最新稳定版。客户端使用 `releases/latest/download/QuickAttach-update.json`，根据验签后的版本号构造固定地址下载 ZIP。维护自己的分支时请改用自己的仓库、包标识和公钥。

`./scripts/test update` 使用临时密钥和独立应用身份，在本机验证清单、防降级、安装包完整性、原子交换、回退和重新启动。不读取发布密钥，不连接浏览器。新版更新器还会在替换前用本机版本固定的证书指纹核对下载应用的实际签名，并要求新版本保留同一指纹与更新公钥。更新器只在可写的同一卷内交换应用，不申请提权。重启失败时尝试恢复旧包。测试构建、Pilot 和 Debug 不启动后台更新。

## 第一次使用

- 左击菜单栏回形针或按 ⌥⇧A。拖动标题区可调整位置。右击菜单可进设置或退出。在“设置 → 快捷键”更改全局唤起键，单独开关和录入五个面板快捷键。右击文件或点标题栏“…”查看命令。
- 在“设置”添加下载、桌面或导出目录。新增来源和未设置过此选项的旧来源默认包含子文件夹，已明确关闭的保持关闭。单独添加的子目录按自己的设置生效，暂停后上层目录也会跳过它。可暂停、恢复、重新授权和移除。将剪贴板图片转为 PNG 无需浏览器权限。
- 两个面板首屏最多显示 5 份文件，可滚动查看最近 100 份。“推荐文件”支持 ↑↓ 移动、数字 1–5 选当前页、Page Up / Page Down 翻页和 Home / End 跳到首尾。空格预览，Esc 返回，↩ 在访达显示并保留窗口位置、选择和滚动进度。⌘C 和 ⌘V 不分配给面板命令。按住空格不应反复开关预览。保存同一文件后在原窗口刷新，替换文件后由用户点“预览新版本”。拖动任一行提供只复制的文件 URL。若其他应用不收，可继续使用系统文件选择器。不要把拖动完成当成发送成功。
- 授权后先建立监听，优先显示顶层文件，再补齐启用的子文件夹。重启后使用修改时间，监听到的新增时间不落盘。面板会自动更新，悬停只固定目标行，按住、拖动或打开菜单期间保留原有绑定。原文件被替换后，旧点击不会转交给同名新文件。
- 在“…”中选择“将剪贴板图片转为 PNG”生成临时文件。面板内可移除该行或“保存副本”。清空记录、关窗或退出均不会提前删除仍在保留期的文件。
- 两个可能相关的 PDF 同时进入列表时，选中其中一个点“比较 PDF…”或按 ⌘D。首次要主动开启。可前后翻页、回到首页、查看差异面积最大页，在两种算法分歧时还可看忽略页边的结果。“选回列表”只改变选中行。超过预算或版式不符时用“预览原件”。

## 60 秒复验

1. 运行 `./scripts/demo`，启动应用、原生接收宿主和本地 HTML。只将 **仓库内** tests/fixtures/generated 下的 Downloads 和 Exports 两个子目录添加为来源。两份“报价 单.pdf”分别为 D01 和 E13，时间保留在 2020 年。重复生成相同素材会保留文件身份，原子替换测试见 `./scripts/test smoke`。该命令刷新合成目录，请勿把自己的文件放在里面。
2. 空格查看封面，Esc 返回。按 ⌘D 比较，应打开第 13 页。金额分别是 18,080 和 18,680。选回 Exports 一侧，拖入网页的虚线区。应看到 E13 和 12355 B。拖进 FixtureHost 的接收区应显示“拖放”与相同 ID。记录失败时所处状态。
3. 在预览程序打开 Exports 中的测试 PNG，选中并复制图像。在面板点“…” → “将剪贴板图片转为 PNG”，再拖入页面。新编码的 PNG 可能没有预设摘要，可核对大小及摘要。使用后可在设置中移除测试目录。
4. 点网页“任意文件”可测试真正的系统打开框。演示保留现有推荐开关。单独测试日用推荐请用 `./scripts/demo daily`。取消或按原生流程操作即可。页面没有联网请求或提交按钮。

## 保存后的即时更新

`./scripts/test save` 在临时文件夹准备一份位于五层子目录内的工作簿、五份普通文件和 1,000 份历史文件。工作簿初始在候选池以外。脚本覆盖保存后立即开框、同一文件等长改写、连续四次替换、五份其他文件更新后再保存工作簿。还会切换扫描范围，移入和移出包含同名旧工作簿的目录，检查推荐顺序与实际路径。可用 `QA_BACKLOG` 调整历史文件数。

时间从最后一次写入完成开始。`index` 记录新版本排到第一并交给主线程的耗时，`offscreen` 记录原生推荐视图完成离屏绘制的耗时。脚本使用真实文件事件、合成工作簿和模拟的 Chrome 文件框，未计入浏览器打开和识别文件框的时间。它还会检查悬停、按住鼠标、保留选择与自动移除已删除的文件。最后屏蔽一次文件通知，保持面板打开，不触发手动刷新，等待后台补扫找回新增的工作簿。

平时按 FSEvents 报告的路径核对文件和近期候选。目录移入时扫描该分支，事件丢失、唤醒或挂载时从授权来源补扫。无通知时，打开面板期间的补扫间隔至少为 3 秒，正常待机时至少为 180 秒，耗时较长的扫描会自动降低频率。尚未稳定的文件单独复查。⌘R 保留为手动诊断入口。

日用版使用 `recent-v2`。同批变更的观察时间相同时，优先显示修改时间较新的文件，最后用文件标识稳定排序。只有实际发生变化的文件获得新的观察时间。历史回放仍可指定 `recent-v1`。

## 原生文件框视图复验

运行 `./scripts/test view --build` 构建独立的 `.local/viewlab/QuickAttach View Check.app`。只在需要实测时临时给它辅助功能权限。测试构建只识别自己的文件框。日用版按设置范围识别访达和系统文件框，Pilot 仍限 Safari。

按需运行 `./scripts/test view IconView`、`./scripts/test view ListView` 或 `./scripts/test view ColumnView`。若初始视图与目标不符，在测试框里选目标视图，保持测试程序在前台。测试程序先进入子目录、选中并换选，再从已有选择进入 figures，切换到同级 listings，核对两份不同内容的同名 Example.tex。每次都核对 `NSOpenPanel.urls`、窗口和视图，完成后取消。脚本只记录状态，不记录文件路径。结束后恢复原来的视图，移除测试应用的权限。

在视图名后加 `--scroll` 可复验长目录。例子为 `./scripts/test view ListView --scroll`。测试在同一目录创建 120 个临时文件，按系统排序依次选第 116、4、5 项。前两次需从屏外滚到完整可见，第三次换选已可见项时滚动位置应保持不变。每步还会核对原生文件框返回的唯一文件路径和文件身份，最后取消文件框。

`./scripts/test view ListView --mixed` 覆盖可同时选择文件和文件夹的系统窗口。起始条件为尚未选中文件、确认按钮已可用。跨目录和同目录换选都必须让 `NSOpenPanel.urls` 指向目标文件，仅进入所在目录视为失败。

## 复验入口

运行 `./scripts/test` 做离线回归。专项检查、演示与原命令对照见[测试说明](../tests/README.md)。性能测试和测量方法见[基准说明](../benchmarks/README.md)。

| 命令 | 作用 |
| --- | --- |
| `./scripts/demo daily` | 启动日用版与 Safari 离线页。加 `--chrome` 改用 Chrome，保留当前来源和授权 |
| `./scripts/fixtures --cross` | 仅在项目内生成三份同名不同内容的样例，打印测试目录 |
| `./scripts/fixtures --unlisted` | 生成三份深层同名样例，可从 Unlisted 多选三个子目录添加为来源 |
| `./scripts/demo pilot` | [早期验收版](archive/pilot.md)与 Safari 离线页 |
| `./scripts/language-share [版本或提交]` | 统计全仓源码字节数和行数。省略参数时包含工作区新增文件 |
| `./scripts/notices` | 在依赖变更并取回后，从 Cargo 锁定的依赖更新第三方许可文件 |
| `./scripts/release-check` | 核对签名、强化运行时、元数据、体积与依赖。加 `--distribution` 要求 Developer ID、时间戳、公证票据及系统分发检查 |

## 原生适配与 Rust 核心

[进程入口](../crates/desktop/src/main.rs)由 Cargo 构建。Rust [应用代理](../crates/desktop/src/macos/mod.rs)通过 objc2 运行 AppKit 事件循环，监听激活和权限变化，管理菜单、快捷键和窗口会话。[列表和行视图](../crates/bindings/src/darwin/interface/)直接继承原生控件，按可见范围创建行，按文件身份保留滚动位置。

Rust 核心通过事件接收外部变化，返回下一步操作。主线程持有一个文件框会话，串行索引队列持有一个文件库。两者各自跟踪当前任务的编号。更换来源或切换窗口会使在途任务失效。时钟由平台传入，同一套逻辑可以在没有窗口、系统授权或真实文件的情况下测试。

| Rust 模块 | 负责的决策 |
| --- | --- |
| [runtime](../crates/core/src/runtime.rs) | 首屏与递归扫描、合并通知、双采样配对、重试、补位、复查与发布时机 |
| [index](../crates/core/src/index.rs) | 内容变动和属性变动的区分、观测历史、分来源排序和补扫条件 |
| [snapshot](../crates/core/src/snapshot.rs) 和 [live](../crates/core/src/live.rs) | 合并变动区间，处理重排与重复身份，分类移动和编辑，按会话置顶临时图片、统计冲突并排序 |
| [picker](../crates/core/src/picker.rs) | 合并窗口信号、等待稳定、显示、刷新、撤销和处理选择结果 |
| [navigation](../crates/core/src/navigation.rs) | 选择目录入口、搜索与重试、选中前复核、读回与滚动、保存框只切目录 |
| [placement](../crates/core/src/placement.rs) | 显示器选择、面板方向、空间不足时的备用位置和按钮避让 |
| [pdf](../crates/core/src/pdf.rs) | 每页的差异像素数和正文区域差异统计。选页规则与合成回放共享 |
| [updates](../crates/core/src/updates.rs) | 检查间隔、失败重试、推迟、跳过和手动检查的优先级 |

### 文件如何进入推荐

[Rust 文件服务](../crates/bindings/src/darwin/workspace/service.rs)管理来源书签、FSEvents、稳定性采样和复查定时器。每个来源最多排队一条唤醒消息。若积压超过 512 个路径，服务重新核对整个目录。大型扫描最多同时处理三个来源，按授权顺序合并。[目录遍历](../crates/bindings/src/darwin/tree.rs)使用已核对身份的目录句柄批量读取元数据，整批解析失败后回退到逐项检查。

[候选库](../crates/bindings/src/darwin/workspace/catalog.rs)复用未变的文件记录。可移植的排序内核只接收标识、时间和匿名分组等数据。[界面订阅](../crates/bindings/src/darwin/workspace/record.rs)只读取前 100 项，文件记录持有不可变的父目录链。来源被移除后，旧订阅不能覆盖新结果。

### 如何选中或拖出文件

[文件框服务](../crates/bindings/src/darwin/dialog/)在 Rust 中识别前台窗口、定位列表、图标或分栏控件，并检查文件身份、目录和实际选中行。只有读回确认目标在视野内才显示选中成功。访达使用系统定位功能。最终的上传、打开或保存仍由用户确认。

[原生拖放](../crates/bindings/src/darwin/drag.rs)供侧边推荐和独立窗口共用。越过拖动阈值后，按下事件不再触发单击。来源、路径和版本匹配后才创建拖放会话。会话只提供一个本地文件 URL 和复制操作。接收方决定如何处理，拖动本身不会触发文件框选择。

[更新组件](../crates/distribution/src/)负责版本比较、签名、校验、暂存和安装回滚。维护者签名工具单独编译。[Objective-C 代码](../platforms/macos/Cocoa/)负责窗口组合、系统预览、偏好设置交互、下载进度和重启等原生交互。

[公共 C 头文件](../crates/bindings/include/quick.h)与 [Rust 接口](../crates/bindings/src/)一起维护。索引服务按订阅代次把不可变结果发往主队列。取消订阅后，已排队的旧结果会被忽略。只有声明为保留的返回值可转交 ARC 管理。新增平台时可直接复用 `quick-core`，需要另行实现文件访问、窗口识别与交互、界面和安装等平台能力。

PDF 对比在用户主动操作后逐页执行。像素缓冲区在调用期间只读借用，不跨页保存。研究回放继续使用 v1 JSON 接口，协议更改时同步更新 `tests/fixtures/replay.json`。测试详见[回放记录](archive/experiments.md)，数据访问和清理见[隐私](privacy.md)。

## 清理和卸载

“清空记录”释放索引，再次唤起会重扫保留的来源。“重置应用”还移除书签和设置。完全卸载前先保存需要的临时图片，等所有接收方读完并超过最近一次取用后 24 小时，再退出并删除应用。仅删除本应用专用的 ~/Library/Application Support/app.quickattach.local/Images。可按需运行 `defaults delete app.quickattach.local`，调试版域名另加 .debug。在“系统设置 → 隐私与安全性 → 文件与文件夹”中撤回曾给予的访问，在“设备控制和数据访问”或“辅助功能”中按需分别撤回 QuickAttach 和 QuickAttach Pilot 的授权。

构建缓存在 `.build/` 和 `target/`，合成材料在 `tests/fixtures/generated/` 和 `tests/fixtures/web/known.js`。清理前注意 `dist/` 可能包含正在使用的应用与历史安装包，`.local/` 可能包含备份与未公开的试跑记录。不要移除其它项目共享的 Rust 工具链。只有确认没有任何项目依赖本次安装时才考虑 rustup 的卸载命令。
