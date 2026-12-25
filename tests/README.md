# 集成测试

在仓库根目录运行 `./scripts/test`，检查 Rust 工作区、文件 URL、PDF 与推荐排序、七组布局和合成试跑材料。首次运行会在 [fixtures](fixtures/) 下生成样例。默认回归不操作浏览器、申请辅助功能权限或启动真人计时。

| 范围 | 位置 |
| --- | --- |
| Rust 包内测试 | 各 crate 的 `src/` 与 `tests/`，例如 [core/tests](../crates/core/tests/) |
| 合成输入与浏览器离线页 | [fixtures](fixtures/)，仅使用 `./scripts/fixtures` 生成的材料 |
| 跨进程接收与原生文件框 | [host-macos](host-macos/) 中的独立 Rust 程序 |
| AppKit 视图、拖动与文件监听 | [macos](macos/) |
| 排序与 PDF 差异 | [replay.py](replay.py) 与[实验记录](../docs/archive/experiments.md) |
| G3 配对试跑 | [trials](trials/README.md) |

## 专项检查

以下命令按需执行。部分命令会打开原生窗口，操作范围见[开发与复验](../docs/development.zh-CN.md)。原有参数可跟在子命令后，例如 `./scripts/test view ListView --scroll`。

| 原脚本名 | 当前命令 | 检查内容 |
| --- | --- | --- |
| `language-check` | `./scripts/test language` | 中英文界面，截图写入 `.local/screens/` |
| `save-check` | `./scripts/test save` | 深层目录内工作簿保存后刷新 |
| `smoke` | `./scripts/test smoke` | 文件监听、替换和临时图片 |
| `view-check` | `./scripts/test view --build` | 构建独立的系统文件框测试程序 |
| `drag-check` | `./scripts/test drag` | 向只接收 PDF 的窗口依次拖动 PNG 和 PDF，核对拒绝与接收 |
| `update-check` | `./scripts/test update` | 临时身份、离线更新和回滚 |
| `display-check` | `./scripts/test display` | 双屏显示，收起 60 秒后检查空闲内存 |

## 演示与复现

运行 `./scripts/demo` 打开原生接收窗口和浏览器离线页。原 `host` 可通过 `./scripts/internal/host` 单独启动。

| 原脚本名 | 当前命令 |
| --- | --- |
| `layouts` | `./scripts/demo layouts` |
| `probe` | `./scripts/demo probe` |
| `pilot` | `./scripts/demo pilot --only` 或 `./scripts/demo pilot --build` |
| `trial-kit` | `./scripts/demo trials` |

真人计时另见[配对试跑说明](trials/README.md)。重放合成输入用 `./scripts/demo replay`。性能测量见[基准说明](../benchmarks/README.md)。
