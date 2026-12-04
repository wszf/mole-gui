# MoleGUI 开发进度与技术文档（PROGRESS）

## 1. 已完成工作（Stage p1）

### 架构与工程配置
- 采用 **XcodeGen (`project.yml`) + Swift 6（严格并发模式 `SWIFT_STRICT_CONCURRENCY=complete`）+ SwiftUI**，最低支持 macOS 14.0（`arm64`）。
- 独立 Bundle ID：`com.wszf.MoleGUI`，产品名 `MoleGUI`，与官方闭源 `/Applications/Mole.app`（`com.tw93.MoleApp`）互不冲突。
- 分层清晰：
  - **`MoleCore`（Framework）**：领域模型、安全守卫（`PathSafety`）、进程执行器（`MoleRunning` / `LiveMoleRunner` / `MoleBinaryLocator`）、纯函数解析器（ANSI 清洗、十进制容量解析/格式化、4 个 JSON 解析器、5 个文本输出解析器）、Squarified Treemap 布局引擎。
  - **`MoleGUI`（App）**：严格遵循 `DESIGN.md` 的深/浅色设计系统（`Theme.swift` + `Components.swift`）、定制超椭圆 AppIcon 资源目录（由 `Scripts/generate_icon.swift` 生成）、响应式 Store 层（`@MainActor @Observable`）、全部 10 个界面与统一安全确认弹窗（`ConfirmationSheetView`）。
  - **`MoleCoreTests`（Unit Tests）**：13 项单元测试，覆盖 `docs/research/*` 全部真实样本与 MockRunner 安全守卫，绝不调用真实破坏性 `mo` 命令。
- 提供自动化脚本：
  - `Scripts/build.sh [Debug|Release]`：运行 `xcodegen` → `xcodebuild` → ad-hoc 签名（`-`）→ 输出 `build/<Config>/MoleGUI.app` 与 `build/MoleGUI.app`。
  - `Scripts/test.sh`：运行 `MoleCoreTests` 全部单元测试。

### 已实现页面与核心体验
1. **概览 Overview**：大号渐变磁盘占用环（`GradientDiskRing`，>90% 自动切换橙红警示、弹簧动效、扫描流动高光）、同源数据分解指标、预计可清理空间卡片 + “查看可清理项”按钮、系统健康分卡片、8 张快速清理/专项工具卡片网格。
2. **系统清理 Clean**：醒目“预览模式”横幅、流式 `mo clean --dry-run [--debug]` 解析、按 Mole 分节展示（名称、条目数、十进制大小、安全徽标、保护路径提示）、可折叠深色终端日志卡片、固定底部操作栏 → 确认弹窗 → 仅确认后执行 `mo clean` 并展示庆祝式释放结果与前后可用空间对比。
3. **磁盘分析 Analyze**：基于 `mo analyze --json [path]` 的 Squarified 矩形树图 + 列表切换、8 色和谐分类色板、悬停详情条、双击下钻与面包屑导航；`partial` / `unavailable` 目录使用灰色斜纹诚实标示“部分测量 / 无法测量”；外接卷 `/Volumes/*` 强制只读分析并隐藏清理入口。
4. **卸载应用 Uninstall**：`mo uninstall --list` 展示真实 `NSWorkspace` 应用图标、体积与来源，支持搜索/排序、多选后运行 `mo uninstall --dry-run <app...>` 预览残留路径，并提供“在终端中卸载”（复制命令并打开 Terminal，不自动执行）。
5. **项目清理 Purge**：`mo purge --dry-run` 扫描并列出旧构建目录及体积，支持确认后执行 `mo purge --yes`（永久删除全部符合条件的非活跃构建产物）或点击“在终端中选择”进行交互式挑选。
6. **安装包 Installer**：`mo installer --dry-run` 扫描遗留 `.dmg/.pkg/.iso/.xip/.zip`，支持访达定位与“在终端中清理安装包”移交。
7. **系统优化 Optimize**：`mo optimize --dry-run` 展示系统诊断与维护任务分类状态，支持确认后执行用户级 `mo optimize`（无 sudo）。
8. **系统状态 Status**：每 3 秒自动轮询 `mo status --json`（离开页面自动停止），呈现健康分环、CPU 16 核单核实时柱状图、内存、磁盘、网络接口/代理、电池与功耗、高负载进程。
9. **历史记录 History**：`mo history --json` 展示操作会话与文件删除明细，支持打开日志所在目录。
10. **偏好设置 Settings & 缺失引导 MoleMissingView**：深色（默认）/ 浅色 / 跟随系统切换、自定义 `mo` 路径、未安装 `mo` 时的友好中文安装引导与用户主动触发 Homebrew 安装流式输出。
11. **Debug 截图钩子（仅 DEBUG 构建）**：支持 `-MoleGUIPage`、`-MoleGUIAppearance`、`-MoleGUIShowConfirm`（仅弹出安全预览弹窗，拦截任何真实删除），以及 `-MoleGUIScreenshotPath` / `-MoleGUIScreenshotDelay` 用于无 Screen Recording 权限环境下的 2x Retina 视图快照。

---

## 2. 构建与运行方法

```bash
# 运行单元测试（使用 MockMoleRunner）
./Scripts/test.sh

# 构建 Debug / Release 应用包（自动 ad-hoc 签名）
./Scripts/build.sh Debug
./Scripts/build.sh Release

# 运行应用
open build/Release/MoleGUI.app
```

---

## 3. Mole 1.75.0 命令能力矩阵与解析方式

通过阅读本机 `/opt/homebrew/opt/mole/libexec/bin/*.sh` 与 `lib/**/*.sh` 实测验证：

| 命令 | 预览/只读命令 | 非交互执行能力 | 删除方式 | GUI 处理策略 | 解析方式 |
|---|---|---|---|---|---|
| `status` | `mo status --json` | 只读 JSON | 无 | 概览页单次读取 + 状态页 3s 轮询 | `StatusJSONParser`（`Codable`） |
| `analyze` | `mo analyze --json [path]` | 只读 JSON | 无 | 矩形树图 + 列表，`/Volumes` 严格只读 | `AnalyzeJSONParser`（`Codable`，保留 `scan_status`） |
| `history` | `mo history --json --limit 50` | 只读 JSON | 无 | 会话与删除明细双标签展示 | `HistoryJSONParser`（`Codable`） |
| `clean` | `mo clean --dry-run [--debug]` | **支持** `mo clean`（无 TTY 时自动跳过 sudo，仅执行用户级清理）；1.75 已移除 `--select/--categories` | **永久删除**（不进废纸篓） | 流式 dry-run 预览 → 二次确认弹窗 → 执行 `mo clean` | `CleanDryRunTextParser`（去 ANSI、按 `➤` 分节、`○` 条目、`[DEBUG]` 风险等级与保留路径、`Removed:/Free space:` 汇总） |
| `uninstall` | `mo uninstall --list`（JSON）+ `mo uninstall --dry-run <app...>` | **需交互 TTY**（`batch.sh` 检测 `[[ ! -t 0 ]]` 拒绝非交互确认） | 默认移至废纸篓 | 列表 + dry-run 残留预览 + “在终端中卸载”（复制命令并打开终端，不自动执行） | `UninstallListJSONParser` + `UninstallDryRunTextParser` |
| `purge` | `mo purge --dry-run` | **支持** `mo purge --yes`（自动跳过近期活跃项目与云同步目录，清理其余全部符合条件构建产物） | **永久删除**（不进废纸篓） | dry-run 预览 → 二次确认弹窗执行 `mo purge --yes`；同时提供“在终端中选择”逐项挑选 | `PurgeDryRunTextParser`（解析 `✓ [DRY RUN] <path>, <size>`、`Skipped` 与 `Would free approximately:`） |
| `installer` | `mo installer --dry-run` | **需交互 TTY**（`select_installers` TUI 无 `--yes` 或文件名参数） | 交互式删除 | 只读预览 + 访达定位 + “在终端中清理安装包” | `InstallerDryRunTextParser`（正则提取文件名、体积、来源目录并反推路径） |
| `optimize` | `mo optimize --dry-run` | **支持** `mo optimize`（无 TTY 时 `ensure_sudo_session` 失败并自动跳过需 sudo 的项目，执行用户级维护） | 系统缓存/服务刷新（不删个人文件） | dry-run 诊断预览 → 二次确认弹窗 → 执行 `mo optimize` | `OptimizeDryRunTextParser`（按 `➤` 分节及 `○/✓/◎/-` 分类任务状态） |

---

## 4. 已知问题、说明与设计微调

1. **`screencapture` 权限限制说明**：本机终端环境未授予 macOS “屏幕录制（Screen Recording）”权限，直接运行 `screencapture -l <windowID>` 返回 `could not create image from window`。为确保能够真实检视界面质量并保留 `docs/screenshots/` 截图证据，我们在 `#if DEBUG` 下内置了基于 `SwiftUI.ImageRenderer`（2x Retina）的实时应用自渲染快照钩子（`-MoleGUIScreenshotPath`），在真实 `MoleGUI.app` 进程中等待实际 `mo` 只读/dry-run 命令返回真实数据后直接输出截图。
2. **耗时扫描体验**：在本机 ~1TB 磁盘上，`mo clean --dry-run` 全程约需 60–90 秒（其中 `Geod temp files` 含近 5000 个小文件耗时较长），`mo analyze --json` 全盘概览约需 20–30 秒。我们在 `CleanStore` 中实现了流式增量解析（扫描过程中即实时展示已发现的分节与大小），所有长耗时扫描均支持一键取消并自动终止子进程（应用退出时也会调用 `cancelAllTasks()` 清理子进程）。
3. **非破坏性验证**：所有自动化测试均通过 `MockMoleRunner` 运行；本阶段验证过程中未执行任何真实 `mo clean` / `mo purge --yes` / `mo optimize` / `mo uninstall` 破坏性命令。
