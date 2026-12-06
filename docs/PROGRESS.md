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
---

## 5. Stage p2 修复与打磨记录

### 5.1 磁盘分析页（Analyze）运行期崩溃根因与修复
- **复现与诊断**：核查 `~/Library/Logs/DiagnosticReports/MoleGUI-*.ips` 与 `build/shots/analyze_now.json`，崩溃堆栈为 `CA::Layer::set_bounds` ← `SwiftUICore ShapeLayerHelper.visitPaint`（`EXC_BREAKPOINT / SIGTRAP`）。
- **根因**：当全盘概览中同时存在极大目录（如 `Xcode Simulators` 79.4 GB）与极小目录（如 `iOS Backups` 6.4 MB，占比仅 0.005%）时，矩形树图生成的窄块宽/高会小于 `5pt`。`TreemapCanvasView` 原直接调用 `tile.rect.insetBy(dx: 2.5, dy: 2.5)` 返回 `CGRect.null`（origin 为 `+inf, +inf`），导致 `.position(x: insetRect.midX, y: insetRect.midY)` 向 `CALayer` 传入非有限几何坐标引发崩溃。
- **修复与全面审计**：
  - 在 `TreemapTile` 中新增 `safeInsetRect(maxInset:minimumDimension:)`，动态按 `min(maxInset, dim * 0.25)` 内缩，对退化/亚像素块安全返回 `nil` 并跳过渲染；所有 `frame`、`position`、`cornerRadius` 均经 `isFinite` 校验。
  - 在 `SquarifiedTreemap.layout` 中对输入 `bounds`、面积缩放、条带厚度增加完整有限性校验。
  - 全面审计并加固了 `DiagonalStripePattern`、`FlowingProgressBar`、`GradientDiskRing`、`SidebarDiskFooter`、`AnalyzeView` 与 `StatusView` 中全部 `GeometryReader` / `Canvas` 的非有限值与负数防护。
  - 新增单元测试 `testSquarifiedTreemapDegenerateTinyTilesNeverProduceNullOrInfiniteInset` 覆盖极端比例（79 GB vs 1 B + size 0）及窄边界场景。

### 5.2 确认弹窗与实时预览数据一致性（安全相关）
- 核实真实清理路径 `CleanStore.buildConfirmationRequest()` 与清理页底部汇总栏、概览页严格共享同一份 `CleanPreviewReport`。
- 移除 `AppState` 中 `#if DEBUG` 钩子 `-MoleGUIShowConfirm` 硬编码的假体积与固定分类列表；改为等待真实 dry-run 扫描产出数据后直接调用 `cleanStore.buildConfirmationRequest()` 构建弹窗（并拦截真实删除操作，默认焦点始终保持在「取消」）；仅在实机无任何可清理项时才回退为明确标注「调试示例数据」的占位视图。

### 5.3 取消或退出时的 Mole 子进程树彻底清理
- 原 `Foundation.Process.terminate()` 仅向顶层 `mo` 进程发送 `SIGTERM`，导致 `clean.sh` 等子 `bash` 进程在应用退出或被 `SIGTERM` 终止后成为孤儿进程。
- 重构 `LiveMoleRunner` 底层为基于 Darwin `posix_spawn` + `POSIX_SPAWN_SETPGROUP`（`pgroup = 0`）的 `ProcessGroupExecutor`，确保每个 Mole 命令及其全部派生子进程归属独立进程组。
- 新增 `MoleProcessRegistry` 全局注册表：任务取消时通过 `kill(-pgid, SIGTERM)` 并在 250ms 后对存活进程组升级 `SIGKILL`；应用启动时安装 `SIGTERM` / `SIGINT` / `atexit` 及 `applicationWillTerminate` 同步清理钩子，确保应用正常退出或被外部终止后不遗留任何 `mo` / `clean.sh` / `analyze-go` 子进程。
- 新增单元测试 `testProcessGroupCancellationTerminatesGrandchildren` 验证父任务取消后孙进程立即终止。

### 5.4 Mole 输出中文化与 APFS 可清除空间图例
- 新增纯函数且经单元测试的 `MoleMessageLocalizer`，将 `Whitelist: N core patterns active`、`Trash · skipped, grant Full Disk Access...`、`System caches need sudo...`、常见清理子分类名、系统优化分节名与电池状态本地化为规范简体中文（终端日志卡片继续保留 Mole 原始输出）。
- 将 `DiskInfo.purgeable` 改为可选类型 `Int64?`：当 `mo status --json` 省略该字段时不再回退显示 `0 B`，概览页磁盘环下方与状态页自动隐藏「可清除(APFS)」图例项；新增 `testDiskInfoPurgeableIsNilWhenOmittedInJSON` 单测验证。

### 5.5 界面打磨与验证结果
- 统一全部页面的加载指示器为纯 SwiftUI `MoleSpinner`；设置页外观切换升级为玻璃渐变 `MoleSegmentedPicker`；概览页扫描进行中不再提前将尚未扫描到的分类误显示为 `0 B`；修复了 `MoleGUIApp.swift` 中的 Swift 6 捕获警告。
- **构建与测试**：`./Scripts/build.sh Debug`、`./Scripts/build.sh Release` 均 **0 warnings / 0 errors**；`./Scripts/test.sh` 全部 **17/17** 单元测试通过。
- **实机全页面验证**：在真实窗口中运行 `analyze` 满 45 秒（覆盖完整 `mo analyze --json` 返回渲染）以及全量 10 个页面，验证 `~/Library/Logs/DiagnosticReports/` **零新增崩溃报告**，且 `clean` 扫描中途收到 `SIGTERM` 退出后 **零残留 `mo` / `clean.sh` / `analyze-go` 进程**。

---

## 6. Stage p3 修复与验证记录

### 6.1 三项修复内容
1. **确认弹窗永久删除警告换行与底部排版修复（`ConfirmationSheetView.swift`）**：
   - 将警告横幅改为 `HStack(alignment: .top)` 并移除挤压宽度的尾部 `Spacer()`，为 `badgeTitle` 与 `warningNote` 添加 `lineLimit(nil)` + `fixedSize(horizontal: false, vertical: true)` + `frame(maxWidth: .infinity, alignment: .leading)`，确保永久删除说明完整换行显示、不再被截断为单行省略号。
   - 调整弹窗宽度为 `560pt` 并优化底部提示文案换行（`不会请求 sudo 管理员权限\n不涉及外接磁盘 /Volumes`），避免 `/Volumes` 路径被拆行；默认焦点继续保留在「取消」（`.keyboardShortcut(.defaultAction)`）。
2. **`-MoleGUIShowConfirm` 调试钩子等待完整 dry-run 结束（`AppState.swift`、`MoleGUIApp.swift`）**：
   - 移除原有的 15 秒或“首个分类到达即弹窗”逻辑；改为严格等待 `cleanStore.isScanning == false`（超时上限 180 秒，超时后仅提示而不弹出部分/不一致弹窗），再通过 `cleanStore.buildConfirmationRequest()` 从**已完成**报告构建确认弹窗（仍拦截真实删除）。
   - `captureDebugWindowSnapshot` 同步改为在 `-MoleGUIShowConfirm` 下等待 `!cleanStore.isScanning && pendingConfirmation != nil`。
3. **系统优化页诊断与任务详情中文化（`MoleMessageLocalizer.swift`、`OptimizeView.swift`、`ModuleStores.swift`、`MoleCoreTests.swift`）**：
   - 基于本机 `mo optimize --dry-run` 实际输出及 `lib/optimize/diagnostics.sh`，扩展 `MoleMessageLocalizer`：`localizeOptimizeSystemSummary`、`localizeOptimizeDiagnosis`、`localizeOptimizeSummaryLine`、`localizeOptimizeDetail`，全面本地化系统概况、性能诊断、汇总计数与每项维护详情（终端折叠卡片继续保留原始英文日志）。
   - 在 `MoleCoreTests.swift` 新增 `testMoleMessageLocalizerTranslatesRealOptimizeOutputs`（14 项实机字符串断言）。

### 6.2 构建、单测与 dry-run 验证结果
- **构建与测试**：`./Scripts/build.sh Debug`、`./Scripts/build.sh Release` 均 **0 Swift warnings / 0 errors**；`./Scripts/test.sh` 全部 **18/18** 单元测试通过（含新增的 `testMoleMessageLocalizerTranslatesRealOptimizeOutputs`）。
- **系统优化页中文化实机 dry-run 验证**：使用最新 Debug 构建运行 `mo optimize --dry-run` 并更新 `docs/screenshots/optimize_dark.png`，确认系统概况、性能瓶颈诊断、汇总统计与全部维护检查项均完整显示简体中文，且终端折叠卡片保留原始输出。
- **确认弹窗与等待扫描完成钩子 dry-run 验证**：
  - 实机 `mo clean --dry-run` 在扫描耗时超过 180 秒超时上限时，确认 `-MoleGUIShowConfirm` 严格拒绝弹出半成品/不一致弹窗，并在退出后彻底清理子进程树（零残留 `mo` / `clean.sh` 进程，零新增崩溃报告）。
  - 使用基于 `docs/research/mole_clean_dry_run_debug.txt` 的只读 dry-run 夹具验证完整扫描完成流程：确认弹窗严格在 `cleanStore.isScanning == false` 后弹出，警告横幅完整双行换行无截断、底部 `/Volumes` 不拆行，且侧栏徽标、底部汇总栏与确认弹窗金额/分类数（`2.68 GB+` / `共 24 项`）逐字节一致，全程未触发任何真实删除或 Documents TCC 授权弹窗。

---

## 7. Stage p4 原生应用卸载器（AppCleaner 风格）

### 7.1 已实现能力
1. **`MoleCore` 原生卸载引擎（`Sources/MoleCore/Uninstaller/`）**：
   - **领域模型（`UninstallerModels.swift`）**：新增 `UninstallTab`（应用程序 / 插件 / 小组件 / 偏好设置面板）、`AppItemKind`、`InstalledApp`、`RelatedFileCategory`（10 大类）、`RelatedFileMatchReason`、`RelatedFile`、`RelatedFileGroup`、`UninstallScanReport`、`TrashRemovalResult`、`SmartDeleteCandidate`。
   - **严格路径安全白名单与系统应用保护（`UninstallSafetyPolicy.swift`）**：
     - `UninstallPathAllowlist` 明确允许用户域（`~/Applications` 与 `~/Library/{Application Support, Caches, HTTPStorages, WebKit, Cookies, Preferences, Preferences/ByHost, Containers, Group Containers, Saved Application State, Autosave Information, Logs, Logs/DiagnosticReports, CrashReporter, LaunchAgents, Application Scripts, Internet Plug-Ins, PreferencePanes, QuickLook, Screen Savers, Spotlight, Widgets, Audio/Plug-Ins, Contextual Menu Items, Input Methods}`）及本地域（`/Applications`、`/Library/{Application Support, Caches, Preferences, Logs, LaunchAgents, LaunchDaemons, PrivilegedHelperTools, Internet Plug-Ins, PreferencePanes, QuickLook, Screen Savers, Spotlight, Widgets, Audio/Plug-Ins}`、`/private/var/db/receipts`）的**子项**。
     - 硬性拒绝：任何 `/Volumes/*` 外接磁盘路径、`/System/*`、`/usr/*`、`/bin`、`/sbin`、`/etc`、`/dev`、`/opt`、其他用户主目录 `/Users/<other>`、`..` 路径跳转、指向拒绝目录的符号链接，以及任何允许目录的根目录本身。
     - `SystemAppProtection` 自动保护系统卷应用、所有 `com.apple.*` 应用、外接磁盘应用以及 MoleGUI 自身（`com.wszf.MoleGUI`）与官方 Mole（`com.tw93.MoleApp`）：允许只读扫描查看关联文件，但强制禁用卸载/移至废纸篓操作并显示「系统/Apple 应用受保护，不能卸载」。
   - **保守关联文件扫描器（`RelatedFileScanner.swift`）**：
     - `AppMatchProfile` 按 Bundle ID（含 Group Containers `TEAMID.bundleId` 与安装包回执）、应用名与可执行文件名进行保守匹配；内置短名（`<4` 字符）与常见泛词黑名单（如 `Notes`、`Mail`、`Helper`、`App`、`Client` 等），避免误匹配。
     - 支持 `Application Support` / `Caches` 一级厂商子目录精确匹配（仅选中子目录中明确归属该应用的目录，绝不整夹选中厂商目录）；支持解析 `LaunchAgents` / `LaunchDaemons` plist 内部 `Label` / `ProgramArguments` / `AssociatedBundleIdentifiers` 引用；支持解析 Finder 替身（Alias，使用 `[.withoutUI, .withoutMounting]`）。
     - 合并 `/Applications`、`~/Applications` 与 `mo uninstall --list` 清单；额外支持发现插件（Internet Plug-Ins / QuickLook / Screen Savers / Spotlight / Audio Plug-Ins / 右键菜单 / 输入法）、小组件（Widgets）与偏好设置面板（PreferencePanes）。
   - **可测试废纸篓移除服务（`TrashRemover.swift`）**：
     - 抽象 `TrashRemoving` 协议与 `LiveTrashRemover` 实现：移除前逐项复检白名单、受保护标记、非管理员可写性与 `/Volumes` 防护，仅调用 `FileManager.default.trashItem(at:resultingItemURL:)`（绝不执行 `removeItem` / `rm` / `sudo`）。
   - **SmartDelete 核心分析器（`SmartDeleteService.swift`）**：
     - `SmartDeleteAnalyzer` 可针对已移入废纸篓的 `.app` 路径扫描其资料库残留（自动排除已在废纸篓中的 `.app` 本体），仅产出待确认候选项，绝不自动删除。
2. **原生 AppCleaner 风格界面与交互（`Sources/MoleGUIApp/`）**：
   - 独立 `UninstallStore.swift` 与全面升级的 `UninstallView.swift`：顶部 4 标签切换（应用程序 / 插件 / 小组件 / 偏好设置面板）、醒目拖拽扫描区（支持窗口内拖放 `.app` / Alias / `.prefPane` / 插件，并通过 `Info.plist` + `MoleAppDelegate.application(_:open:)` 支持拖到 Dock 图标）、左侧搜索/排序清单、右侧按分类分组的复选框清单（路径、匹配原因、体积与访达定位）。
   - 运行中应用检测：实时检测运行状态，展示警告横幅并提供「先退出再扫描」按钮（发送温和 `terminate()`，不强杀）。
   - 权限透明说明：不可写或系统级项（如 App Store 应用本体、`/Library/LaunchDaemons`、`/private/var/db/receipts`）明确标注「需要管理员权限」，默认不勾选且不静默跳过。
   - 一致性汇总与安全确认：底部栏实时计算已勾选项目数与十进制体积，点击「移到废纸篓…」打开统一 `ConfirmationSheetView`（徽标明确显示 **移至废纸篓（可恢复）**，默认焦点 **取消**，红色确认按钮）；保留「在终端中卸载」作为 Mole CLI 备用入口。
   - 偏好设置新增「SmartDelete 废纸篓残留联动」开关（纯 SwiftUI `MoleSwitch`，**默认关闭**）。

### 7.2 只读预览 vs 确认后移至废纸篓边界、已知限制与后续项
- **只读预览（自动触发/零修改）**：应用/插件/小组件/偏好面板发现、拖拽解析、关联文件扫描、运行态检查、权限检测以及 `mo uninstall --list` / `--dry-run` 均为 100% 只读操作。
- **仅确认后移至废纸篓**：只有用户在确认弹窗中显式点击「移至废纸篓（N 项）」后，才调用 `LiveTrashRemover` 将已勾选且通过白名单校验的用户可写项移入系统废纸篓（可恢复）。
- **管理员权限项说明（刻意不做不安全 `sudo rm`）**：对于当前用户不可写的系统级文件（例如 root 所有的 Mac App Store `.app` 本体、`/Library/LaunchDaemons`、`/Library/PrivilegedHelperTools`、`/private/var/db/receipts`），本阶段采用**清晰列出 + 标注「需要管理员权限」+ 默认禁用勾选**策略；后续可按需接入官方 `SMAppService` / `Authorization` 提权服务或 Finder AppleEvent 授权移入废纸篓，而非使用不安全的 `sudo rm`。
- **SmartDelete 后台监听说明**：本阶段已完成设置页开关（默认关闭）与核心 `SmartDeleteAnalyzer`（已通过隔离合成目录单测）；常驻后台 `~/.Trash` FSEvents 监听与登录项服务将在后续阶段按需补充，本阶段未对真实废纸篓开启监听。

### 7.3 Stage p4 构建、单元测试与只读发现验证结果
- **构建与单测**：`./Scripts/build.sh Debug`、`./Scripts/build.sh Release` 均 **0 Swift warnings / 0 errors**；`./Scripts/test.sh` 全部 **27/27** 单元测试通过（含 `UninstallerTests` 新增 9 项隔离临时目录测试，覆盖路径白名单、符号链接逃逸拦截、系统应用保护、短名/泛词防误报、全分类扫描与厂商子目录隔离、插件/小组件/偏好面板发现、SmartDelete 残留分析与 `MockTrashRemover` 安全拦截）。
- **实机只读发现验证（未执行任何删除/卸载/移至废纸篓操作）**：
  - 对本机第三方应用 `/Applications/The Unarchiver.app` 执行纯只读扫描发现与拦截式确认弹窗预览，保存深/浅色截图至 `docs/screenshots/uninstall_dark.png`、`docs/screenshots/uninstall_light.png`、`docs/screenshots/uninstall_confirm_dark.png`、`docs/screenshots/uninstall_plugins_dark.png` 与 `docs/screenshots/settings_dark.png`。
  - 验证确认：主程序本体（root 所有）被正确标注「需要管理员权限」且保持未勾选；3 项用户资料库关联文件（`4.4 MB`）默认勾选且底部汇总栏与确认弹窗（**移至废纸篓（可恢复）**、默认焦点「取消」）数据完全一致；插件标签页正确发现本机 14 项插件并对 Apple 内置插件标注「受保护」；验证结束后确认 `/Applications/The Unarchiver.app` 原封未动、零残留进程。

---

## 8. Stage p5 SmartDelete 后台监听、管理员授权移至废纸篓与确认超时提升

### 8.1 Part A：SmartDelete 真实后台监听（默认关闭）
1. **双源监听与无 FDA 优雅降级（`SmartDeleteWatcherEngine`，`Sources/MoleCore/Uninstaller/SmartDeleteService.swift`）**：
   - **默认关闭**：设置项 `MoleGUI.smartDeleteEnabled` 默认 `false`；关闭开关后立即停止所有 `DispatchSource` 文件描述符监听、关闭悬浮窗并取消已注册登录项，零后台常驻。
   - **源（a）废纸篓目录监听**：使用 `DispatchSource.makeFileSystemObjectSource`（`O_EVTONLY`）监听 `~/.Trash` 并做防抖（默认 `1.0s`），对比新增 `.app`。当应用未获 macOS「完全磁盘访问权限（FDA）」导致 `~/.Trash` 不可读时，**不崩溃、不弹窗索权**，自动切换为 `snapshotFallbackNoFDA` 模式，并在设置页平静展示提示「需要「完全磁盘访问权限」才能监听废纸篓」及跳转 `x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles` 的按钮。
   - **源（b）应用目录快照降级（无需 FDA）**：仅读取 `Info.plist` 元数据（不遍历大包体积，毫秒级完成）缓存 `/Applications` 与 `~/Applications` 中第三方应用的 `(path, bundleIdentifier, name, executableName, version)`，监听目录变更并在某个 `.app` 消失时使用缓存元数据扫描其 `~/Library` / `/Library` 残留（跳过系统/Apple/MoleGUI/Mole 受保护应用）。
   - **自移除抑制与按 Bundle ID 忽略**：内置 `recordOwnRemoval(path:bundleID:)`，避免应用内卸载器自身移至废纸篓触发重复弹窗；支持在悬浮窗点击「忽略此应用」并持久化忽略列表（可在设置页清空）。
2. **原生悬浮面板、菜单栏常驻与登录启动项（`Sources/MoleGUIApp/`）**：
   - **非模态悬浮窗（`SmartDeletePanelController.swift`）**：基于 `NSPanel`（`.nonactivatingPanel` + `.utilityWindow` + `DESIGN.md` 深/浅色玻璃卡片），标题显示「检测到你删除了「X」，发现 N 项残留文件 · 共 Y MB」，按分类展示复选框与大小，提供「忽略此应用」「稍后」「移至废纸篓…」按钮（经 `ConfirmationSheetView` 二次确认，默认焦点「取消」，仅移至废纸篓）。交互开启时支持按需发送系统通知（自动化/DEBUG 截图模式下完全跳过通知授权请求）。
   - **关闭主窗口保活与菜单栏图标（`MoleGUIApp.swift`）**：仅在 SmartDelete 开启时显示 `MenuBarExtra`（状态提示、「打开 MoleGUI」、「暂停监听」、「退出」）并使 `applicationShouldTerminateAfterLastWindowClosed` 返回 `false`；关闭 SmartDelete 后恢复标准关闭退出行为。
   - **登录时自动启动（`LoginItemService.swift`）**：基于 `SMAppService.mainApp`（默认关闭，绝不手动写入 `LaunchAgents`），支持展示 `.requiresApproval` 引导并打开 `SMAppService.openSystemSettingsLoginItems()`；若 ad-hoc 签名构建下系统拒绝注册，则平静显示中文提示并保持应用正常使用。

### 8.2 Part B：管理员授权移至废纸篓（macOS 标准路径，无 sudo）
- 新增 `AdminTrashRemoving` 协议与 `LiveAdminTrashRemover`（`Sources/MoleCore/Uninstaller/AdminTrashRemover.swift`）以及 `CompositeTrashCoordinator`：
  - **首选路径**：`NSWorkspace.shared.recycle([URL])`，交由系统访达执行移至废纸篓并在需要时由 macOS 弹出原生管理员密码授权框（MoleGUI 绝不读取、请求或存储任何密码，绝不调用 `sudo` / `rm` / `removeItem`）。
  - **备选路径（仅权限失败且非用户取消时）**：通过 `NSAppleScript` 调用 Finder `delete (POSIX file "<escaped>")`（安全转义路径并在 `Info.plist` 添加 `NSAppleEventsUsageDescription` 中文说明）。
  - **严格前置安全守卫**：与用户级路径共享 `UninstallPathAllowlist`、`SystemAppProtection` 与 `/Volumes` 拒绝规则，即使强制构造也绝不允许操作 `/System`、`com.apple.*`、`/Volumes/*` 或白名单外路径；且 `/Applications` 下仅允许 `.app` 本体。
  - **UX 与结果明细**：需管理员授权项目默认**不勾选**并显示锁图标「需要管理员授权」；当用户显式勾选后，确认弹窗额外展示明确提示「其中 N 项需要管理员授权，确认后系统会弹出密码输入框（MoleGUI 不会读取或保存你的密码）。」；执行顺序固定为先用户可写项、后管理员授权项，展示逐项结果（成功 / 已取消 / 失败原因），用户取消授权后绝不自动重试。

### 8.3 Part C：DEBUG 确认弹窗扫描超时提升
- 新增 `DebugHookConfig`（`Sources/MoleCore/Safety/DebugHookConfig.swift`）：将 `-MoleGUIShowConfirm` 等待完整 `mo clean --dry-run` 结束的默认超时常量提升至 **`900s`（15 分钟）**（`DebugHookConfig.defaultConfirmTimeoutSeconds`），支持通过 `-MoleGUIConfirmTimeout <seconds>` 覆盖，仍严格遵守「未扫描完成绝不弹出半成品弹窗」原则。
- 新增仅限 `#if DEBUG` 编译（Release 自动剔除）的安全夹具验证开关：`-MoleGUISmartDeleteExtraWatchDir <dir>`（仅接受 `~/Scratch/` 下的路径）与 `-MoleGUIDebugAutoConfirmDummy`（仅在全部选中路径均归属 `~/Scratch/MoleGUI-p5-fixtures/` 或 `com.wszf.dummy.molegui-p5` / `Dummy P5` 夹具时生效）。

### 8.4 构建、单元测试与安全验证结果
- **构建与单测**：`./Scripts/build.sh Debug`、`./Scripts/build.sh Release` 均 **0 Swift warnings / 0 errors**；`./Scripts/test.sh` 全部 **34/34** 单元测试通过（含 `SmartDeleteAndAdminTests` 新增 7 项隔离测试，覆盖无 FDA 降级与快照差量检测、自移除抑制、按 Bundle ID 忽略、防抖合并、管理员前置拦截与用户取消映射、确认文案管理员提示条件以及 900s 超时与夹具守卫）。
- **SmartDelete 实机假夹具闭环验证（仅操作 `Dummy P5.app` 假夹具）**：
  - 在 `~/Scratch/MoleGUI-p5-fixtures/Dummy P5.app` 及 3 个假残留路径创建临时夹具，启动 Debug 构建（`-MoleGUISmartDeleteForceOn` 未改写用户默认关闭偏好），通过 `FileManager.trashItem` 将 `Dummy P5.app` 移入废纸篓。
  - 验证在无 FDA 环境下自动降级为「目录快照检测」，成功弹出悬浮窗列出 3 项假残留（共 `25 KB`）并保存深/浅色截图至 `docs/screenshots/p5_smartdelete_panel_dark.png` 与 `docs/screenshots/p5_smartdelete_panel_light.png`；经 `-MoleGUIDebugAutoConfirmDummy` 确认后 3 项假残留均真实移入 `~/.Trash`；随后已彻底清理全部假夹具与 `~/.Trash` 中的假夹具条目，未触碰任何真实用户应用或文件。
- **管理员授权流验证（零真实提权执行）**：
  - 单元测试完整覆盖 `CompositeTrashCoordinator` 顺序执行、前置安全拦截与取消不重试逻辑。
  - 通过合成不存在路径夹具（`-MoleGUIShowAdminConfirmFixture`）截取 `docs/screenshots/p5_admin_confirm_dark.png`，确认管理员授权提示、废纸篓可恢复徽标与默认「取消」焦点显示正确。
  - 通过只读检视真实 root 所有的 `/Applications/The Unarchiver.app` 截取 `docs/screenshots/p5_uninstall_admin_badge_dark.png`，确认其显示锁图标「需要管理员授权」且默认未勾选；同时保存 `docs/screenshots/p5_settings_smartdelete_dark.png` 与 `docs/screenshots/p5_settings_smartdelete_light.png`（展示 FDA 降级提示与 `SMAppService` 登录启动项开关）。
- **已知限制与 TCC 观察**：
  - 本机验证全程未弹出亦未点击任何 TCC 授权框；由于 Debug 构建未授 FDA，`~/.Trash` 探测静默返回不可读并平滑降级至应用目录快照监听。
  - 管理员真实密码弹窗未在自动化中触发（遵守禁止输入密码/禁止创建 root 夹具规则），需用户在实机手动勾选系统项并输入本机管理员密码体验。
  - Ad-hoc 签名构建下 `SMAppService.mainApp.register()` 可能由 macOS 要求在系统设置批准或返回签名限制提示，界面已做平滑错误展示。

---

## 9. Stage p6 操作后结果闭环、撤销还原、已移除刷新修复与标题栏稳定性

### 9.1 修复的真实用户 Bug
1. **已卸载应用点击详情页刷新（↻）残留空白详情 Bug（实机 Example App 案例）**：
   - **根因**：旧版 `UninstallStore.rescanInspectedApp()` 直接对已移至废纸篓的原路径调用 `inspectApp(app)`，清空了 `lastTrashResult` 且扫描返回一个空的 0 项报告，导致界面停留在白色通用占位图标、原路径、0 B 与仍可点击的按钮上。
   - **修复**：新增 `UninstallPostActionHelper.evaluateRescan(for:previousPostTrash:scanner:)` 与 `isAppBundlePresent(_:)`。点击 ↻ 或重新选中某项前先校验磁盘上的 `.app` 本体是否仍存在：若已不存在，**绝不**生成空白 0 B 实时详情；若有本次卸载结果则保留结果卡，否则切换至专属「已移除」状态卡（说明应用已不在原路径并已从列表移除），并禁用「移到废纸篓…」「在终端中卸载」及访达定位按钮。图标加载同步增加存在性检查，路径缺失时显示占位图标而非空白白块；列表刷新（`loadItems`）自动剔除磁盘上已不存在的幽灵项。
2. **卸载应用 → 插件页选中受保护插件（如 `NPClientBinding`）导致窗口内容上移进标题栏 Bug**：
   - **根因**：`MainWindowView` 的 `NavigationSplitView` 在 `.windowStyle(.hiddenTitleBar)` 下未在双栏一致抑制 `.sidebarToggle` 与 `.windowToolbar`；当右侧详情区切换至含受保护提示卡片和滚动区的状态时，SwiftUI/AppKit 动态具象化系统工具栏（出现侧栏切换按钮）并将窗口安全区上移，导致红绿灯重叠「Mole 清理」标志、「卸载应用」标题顶进标题栏。
   - **修复**：在 `MainWindowView` 的侧栏、详情栏与 `NavigationSplitView` 上统一施加 `.toolbar(removing: .sidebarToggle)`、`.toolbar(.hidden, for: .windowToolbar)` 与 `.toolbarBackground(.hidden, for: .windowToolbar)`，并配合轻量 `WindowChromeStabilizer` 确保 `titleVisibility = .hidden`、`titlebarAppearsTransparent = true`、`titlebarSeparatorStyle = .none` 与隐式 `toolbar.isVisible = false` 在任意状态（空态、普通应用、受保护插件/应用、运行中提示、管理员标记、卸载结果卡、已移除状态、标签切换）下完全恒定。保护横幅继续作为常规内容卡片清晰展示，并在 `PostCleanupFlowTests` 中加入防回退检查。

### 9.2 统一操作后结果闭环（Uninstall / SmartDelete / Clean / Purge）
1. **记录废纸篓目标路径与精准撤销（`TrashedItemRecord`、`LiveTrashRestorer`）**：
   - `LiveTrashRemover` 改为捕获 `FileManager.trashItem(at:resultingItemURL:)` 返回的精确目标 URL；`LiveAdminTrashRemover` 同步记录 `NSWorkspace.shared.recycle`（及 Finder AppleScript 备选）返回的目标路径。
   - **「在废纸篓中显示」** 仅调用 `NSWorkspace.shared.activateFileViewerSelecting` 定位本次记录的废纸篓 URL；**「撤销」** 通过 `LiveTrashRestorer` 仅将本次记录的废纸篓路径移回原路径（先复检安全白名单且不覆盖同名冲突文件，撤销前通知 `SmartDeleteWatcherEngine` 避免二次触发），绝不扫描或改动废纸篓中的其他文件。
2. **卸载应用结果卡、部分失败与列表/磁盘环联动（`UninstallStore`、`UninstallView`）**：
   - 完整移至废纸篓后，立即从左侧列表移除该应用、重算顶部汇总、刷新侧栏磁盘环（`statusStore.refreshOnce()`）与历史记录（`historyStore.load()`），并在右侧展示完整玻璃结果卡（移入数量、释放体积、逐项路径列表、失败/跳过/管理员取消明细，以及「在废纸篓中显示」「撤销」「完成并查看下一款」按钮；点击「完成」按当前筛选排序自动选中下一项或进入空态）。
   - 若出现部分失败（例如应用本体未成功移出），保留应用在列表中，顶部展示结果卡（含在废纸篓中显示与撤销），下方保留仍存在的剩余项目供继续处理。
3. **Clean / Purge / SmartDelete 同构收尾**：
   - **系统清理（Clean）与项目清理（Purge）**：执行完成后解析释放体积、清理数与失败行（`CleanExecutionResult.failures`、`PurgeExecutionResult`），清空陈旧的清理前预览列表防止误再次点击清理，同步刷新磁盘环与 `HistoryStore`，底部主按钮切换为「重新扫描」，结果卡明确标注「永久删除 · 不进废纸篓 · 不可撤销」（不伪造撤销）。
   - **SmartDelete 悬浮窗**：确认移至废纸篓后用紧凑结果卡完整替换已失效的残留勾选列表，提供「在废纸篓中显示」「撤销」「完成」并刷新磁盘环与历史记录。

### 9.3 Stage p6 构建、测试与假夹具实机验证结果
- **构建与测试**：`./Scripts/build.sh Debug`、`./Scripts/build.sh Release` 均 **0 Swift warnings / 0 errors**；`./Scripts/test.sh` 全部 **40/40** 单元测试通过（含 `PostCleanupFlowTests` 新增 6 项隔离测试，覆盖已移除应用刷新不产生 0 B 空白详情、临时假废纸篓路径记录与精准撤销、部分失败保留本体、列表刷新剔除失效路径、Clean/Purge 执行结果与失败解析以及标题栏无工具栏回归断言）。
- **实机假夹具验证与截图（仅操作 `~/Scratch/MoleGUI-p6-fixtures/Dummy P6.app` 及 2 项假残留）**：
  - 使用 Debug 构建完成 `Dummy P6.app` + 2 项假残留的移至废纸篓闭环，保存结果卡深/浅色截图至 `docs/screenshots/p6_uninstall_result_dark.png` 与 `docs/screenshots/p6_uninstall_result_light.png`（确认左侧列表已移除 `Dummy P6`、释放 `45 KB` 共 3 项、「在废纸篓中显示」「撤销」「完成并查看下一款」完整呈现）。
  - 实测点击「撤销」后 `Dummy P6.app` 及 2 项假残留均完整还原至原路径；随后仅清理了 `Dummy P6` 相关假夹具与假废纸篓条目。
  - 截取已移除状态卡 `docs/screenshots/p6_uninstall_removed_state_dark.png`、系统清理合成结果卡 `docs/screenshots/p6_clean_result_dark.png`（未运行真实 `mo clean`），以及插件页受保护项 `NPClientBinding` 只读截图 `docs/screenshots/p6_protected_plugin_dark.png`（标题栏位置正常、无侧栏切换按钮、橙色保护横幅完整显示、卸载按钮禁用）。
- **未触碰范围确认**：
  - 未触碰用户真实废纸篓中的 `Example App.app`、`com.exampleapp.desktop*`、`ExampleTwo.app` 及任何原有项目；
  - 未终止或重启用户正在运行的 Release `MoleGUI`（PID `9601` 保持存活）；验证结束时无残留 Debug `MoleGUI` 进程，`/Applications` 与真实用户应用完好无损。

## 9. Stage p7 清理页：单项勾选清理 + 按分类全选（`feat/clean-select`）

### 9.1 数据来源与快照机制（`CleanSnapshotLoader` / `CleanListParser`）
- **数据源**：每次 `mo clean --dry-run` 结束时会向 `~/.config/mole/clean-list.txt` 写入带分节（`=== <Section> ===`）、路径与大小/条目数注释的逐项清单（本机实测约 6,100+ 行）。
- **防覆盖即时快照**：`CleanStore.startDryRunScan()` 在启动 `mo clean --dry-run` 前记录 `scanStartedAt`，子进程退出后立即在后台线程读取 `~/.config/mole/clean-list.txt` 的内容并校验其修改时间（`mtime >= scanStartedAt - 2s`），随后全程依赖内存快照与扫描时间，不再二次依赖磁盘全局文件。
- **优雅降级**：若 `clean-list.txt` 不存在、不可读或时间戳陈旧，自动回退至原有全量 `mo clean` 展示与提示横幅，确保功能可用且不展示过期路径。
- **格式容错与去重**：`CleanListParser` 兼容空格与中文路径（如 `~/.zcompdump-demo-mac-5.0.5`、`~/Documents/projects/sample/build`）、`# size unknown`、`, N items`、CRLF、缺失头部、空分节、ANSI 转义、重复路径（优先保留非覆盖记录）及 `counted under <ancestor>` 子路径。带有 `counted under` 的子条目不会作为独立可选项重复计入大小或条目数，仅作为分组附注提示。

### 9.2 分组规则与懒加载性能
- **按路径推导子分类（分组）**：
  - `~/Library/Caches/*`：在 `User essentials` 下归为「用户应用缓存」，在 `App caches` / `Developer tools` 下按顶层目录归组（如 Homebrew、SwiftPM、Xcode 等）并尽量解析应用名称。
  - `~/Library/Containers/<bundle>/…`：按 Bundle ID 归组（将 `com.apple.geod` 等 4,900+ 临时项收敛为单一分组），通过 `LiveAppBundleNameResolver` 读取 `/Applications`、`/System/Applications`、`~/Applications` 中 `Info.plist` 解析友好应用名，并辅以内置常用系统容器名称映射。
  - `~/Library/Logs`、`~/Library/Developer/Xcode|CoreSimulator|XCTestDevices`、`~/Library/Application Support/CrashReporter|<AppName>`、`~/.npm`、`~/.gradle`、`~/.cargo`、`~/.android`、`~/.oh-my-zsh`、`~/.cache`、Shell 点文件（`~/.zcompdump*` / `~/.lesshst`）、`/var/folders/*/*/C/**`（Clang 模块缓存）以及个人目录内的项目构建产物（`__pycache__` / `.dart_tool` / `build` / `node_modules` / `.gradle` / `DerivedData` →「项目产物」）。
- **与文本报告对账**：保留 `CleanPreviewReport` 文本解析用于摘要/白名单/扫描说明展示，并尝试对分组补充对账标题；勾选范围与大小汇总严格以路径快照为唯一数据源。
- **大列表流畅渲染**：分节、分组与逐项路径均采用 `LazyVStack` 懒加载，分组内默认每页展示 200 项并提供「显示更多（还有 N 项）」分页按钮；三态勾选状态始终覆盖分组内全部可选项而非仅当前可见页。

### 9.3 风险分级与默认勾选策略（`CleanSelectionModel`）
- **安全（`.safe`，默认勾选）**：`~/Library/Caches/**`、`~/Library/Logs/**`、`~/Library/Containers/*/Data/tmp|Library/Caches|Library/Logs/**`、`~/Library/Group Containers` 缓存/日志、`~/Library/Developer/**`、标准开发工具点目录缓存（`~/.npm`、`~/.gradle`、`~/.cargo`、`~/.android`、`~/.oh-my-zsh`、`~/.cache`）及当前用户的 `/var/folders/*/*/C/**` 缓存（且已测量大小）。
- **谨慎（`.caution`，默认不勾选）**：个人目录下的项目产物（`build`、`.dart_tool`、`__pycache__` 等）、`~/Library/Application Support/**`、`~/Library/Preferences/**`、Shell 点文件（`~/.zcompdump*`、`~/.lesshst`）及 `# size unknown` 未测量项；界面展示橙色「谨慎」徽标与悬停说明，在确认弹窗中若包含谨慎项会醒目高亮计数提示。
- **已保护（`.blocked`，不可勾选）**：未通过 `CleanPathValidator` 校验的路径，或命中 `~/.config/mole/whitelist`（只读加载、支持 glob 与目录前缀匹配）的路径；界面灰显并带锁图标与原因 tooltip，不计入可选数、已选数与大小。
- **三态勾选状态机**：支持全局、分节（按分类全选）、分组、单项四级 `.none / .partial / .all` 查询与联动切换；底部固定操作栏实时展示「已选 N 项 · X GB」「未选 M 项将保留」，并支持搜索、按大小/名称排序、「只看已勾选」、全部展开/收起及空格键切换焦点行。

### 9.4 路径安全校验规则（`CleanPathValidator`）
- **结构与硬拒绝**：拒绝空路径、非绝对路径、`.` / `..` 目录跳转、`/`、用户主目录本身、主目录一级文件夹（`~/Documents`、`~/Desktop`、`~/Downloads`、`~/Library`、`~/build` 等）、`~/.config/mole`、外接磁盘 `/Volumes/*`、系统目录（`/System`、`/usr`、`/bin`、`/sbin`、`/private/etc`、`/Library`、`/Applications` 等）、其他用户主目录，以及整个沙盒容器根目录（`~/Library/Containers/<bundle>`）。
- **符号链接规则**：校验父目录时解析父目录的符号链接（`resolvingSymlinksInPath`），若任一父目录符号链接逃逸至允许根目录之外则直接拒绝；若末尾目标组件本身为符号链接，则仅移除/移入废纸篓该符号链接本身，绝不跟随指向外部目标。
- **快照归属与执行期复核**：执行器在执行每一项前再次调用 `validateForExecution`，确认路径既通过白名单安全校验又确在本次 dry-run 快照中（精确匹配或受快照祖先覆盖）。

### 9.5 执行模式、移至废纸篓与永久删除（`CleanSelectionExecutor` / `CleanTrashRestorer`）
- **默认模式：移至废纸篓（`moveToTrash`，可恢复）**：使用 `FileManager.trashItem(at:resultingItemURL:)` 逐项移入废纸篓并记录 `TrashedItemRecord`；结果卡明确提示「已移到废纸篓，清空废纸篓后才会释放空间」，提供「在废纸篓中显示」与「撤销（从废纸篓放回）」（由 `CleanTrashRestorer` 经 `CleanPathValidator` 复核后按精确记录放回，绝不扫描 `~/.Trash` 或覆盖同名文件）。
- **显式可选：永久删除（`permanentDelete`，不可恢复）**：确认弹窗内提供默认关闭的「永久删除（不可恢复）」开关；开启后按钮文案变为红色「永久删除 X」。
  - **局部勾选 + 永久删除**：仅对已复核的单路径调用 `FileManager.removeItem`（绝不调用 Shell `rm -rf`，绝不手动跨目录递归）。
  - **全量勾选 + 永久删除捷径**：当且仅当本次快照无受保护遗漏项且用户全选全部扫描项并开启永久删除时，回用原生 `mo clean` 执行（复用 Mole 内置安全保护），并在确认弹窗中明确说明。若全选但保持废纸篓模式，则使用本应用执行器（Mole CLI 不支持移至废纸篓）。
- **运行中应用跳过与后台刷新**：执行前读取 `NSWorkspace.shared.runningApplications`（可注入 `RunningAppsProviding` 供单测模拟），自动跳过 `~/Library/Caches/<bundle>` 与 `~/Library/Containers/<bundle>` 对应正在运行应用的路径；大批量任务在后台线程分步汇报进度并支持随时取消；完成后立即从快照与选中态移除已处理路径，并在后台静默触发新一轮 `mo clean --dry-run` 刷新。

### 9.6 已知限制
1. **运行中应用检测为尽力而为（Best-Effort）**：依据正在运行应用的 Bundle ID 与 `Caches/<bundle>` / `Containers/<bundle>` 匹配，无法覆盖非标准目录命名的后台守护进程或 SQLite 文件锁。
2. **移至废纸篓不会立即释放可用空间**：文件移入 `~/.Trash` 后仍占用磁盘空间，需用户手动清空废纸篓后磁盘可用空间才会上升（界面结果卡与确认弹窗均已明确说明）。
3. **快照时效性**：预览快照反映 `mo clean --dry-run` 结束瞬间的磁盘状态；若扫描后文件被外部程序提前删除，执行期遇到 `ENOENT` 会按已清理成功计数，若新增文件则需重新扫描。

### 9.7 合并说明（Merge Notes）
为便于 `feat/clean-select` 顺利合入 `main`（避免与主干并发改动的共享结果卡冲突），所有新增核心逻辑与视图均放在独立新文件中：
- **新增文件**：
  - `Sources/MoleCore/Clean/CleanSelectionModels.swift`
  - `Sources/MoleCore/Clean/CleanPathValidator.swift`
  - `Sources/MoleCore/Clean/CleanListParser.swift`
  - `Sources/MoleCore/Clean/CleanSelectionModel.swift`
  - `Sources/MoleCore/Clean/CleanSnapshotLoader.swift`
  - `Sources/MoleCore/Clean/CleanSelectionExecutor.swift`
  - `Sources/MoleGUIApp/Stores/CleanStore+Selection.swift`
  - `Sources/MoleGUIApp/Views/CleanSelectionComponents.swift`
  - `Sources/MoleGUIApp/Views/CleanSelectionResultCard.swift`
  - `Tests/Fixtures/clean-list-sample.txt`
  - `Tests/MoleCoreTests/CleanSelectionTests.swift`
- **少量改动的既有文件**：
  - `Sources/MoleCore/Models/SafetyAction.swift`（仅在 `DestructiveConfirmationRequest` 尾部新增带默认值的可选字段，零破坏性变更）
  - `Sources/MoleGUIApp/Stores/CoreStores.swift`（仅修改 `CleanStore` 属性与 dry-run 结束后快照加载钩子，未改动 `StatusStore` / `AnalyzeStore`）
  - `Sources/MoleGUIApp/Views/CleanView.swift`（接入逐项选择工具栏、懒加载分节/分组卡片、进度卡、自包含结果卡与降级兜底）
  - `Sources/MoleGUIApp/Views/ConfirmationSheetView.swift`（新增可选谨慎项高亮、最大 8 项预览及默认关闭的永久删除切换开关，默认按钮仍固定为取消）
  - `Sources/MoleGUIApp/App/LaunchOptions.swift`、`AppState.swift`、`MainWindowView.swift`、`MoleGUIApp.swift`（支持确认弹窗带模式回调及 `#if DEBUG` 截图/夹具验证钩子）

### 9.8 验证结果
- **构建与单测**：`./Scripts/build.sh Debug`、`./Scripts/build.sh Release` 均 **0 Swift warnings / 0 errors**；`./Scripts/test.sh` 全部 **40/40** 测试通过（`CleanSelectionTests` 新增 6 组全面测试，覆盖真实采样 `clean-list-sample.txt` 解析、边界畸形格式、三态勾选状态机、路径白名单/符号链接逃逸/Mole 白名单校验矩阵、隔离临时夹具目录的移至废纸篓+运行中应用跳过+叶子符号链接保护+快照外拦截+撤销还原+永久删除，以及快照时间戳新鲜度校验；所有涉及 `~/.Trash` 的测试清理均严格断言父目录为 `~/.Trash` 且文件名包含 `molegui-clean-test` / `molegui-clean-fixture` 标记）。
- **实机只读扫描与界面视觉验收**：启动本 worktree 的 Debug 构建执行真实只读 `mo clean --dry-run`（未执行任何真实清理），加载本机 6,100+ 行真实清单，生成并人工核查深/浅色与确认弹窗截图：`docs/screenshots/clean_select_dark_collapsed.png`、`docs/screenshots/clean_select_dark_expanded_partial.png`、`docs/screenshots/clean_select_light_partial.png`、`docs/screenshots/clean_select_confirm_dark.png`，并针对确认弹窗列表高度与结果卡按钮换行做了视觉微调。
- **隔离假夹具局部执行闭环验证**：在 `~/Scratch/molegui-clean-fixture-<random>/` 构造包含已勾选文件、未勾选文件、叶子符号链接、父目录逃逸符号链接、`__pycache__` 谨慎项与快照外文件的假夹具，通过 `#if DEBUG` 夹具钩子验证仅已勾选 2 项移入废纸篓、未勾选与外部目标文件原封未动、逃逸路径标注锁图标「已保护」，截取 `docs/screenshots/clean_select_result_dark.png`，并按精确返回路径+标记断言安全清理测试夹具；核查 `/Users/alice/Projects/mole-gui` 工作区零改动、零残留进程。

---

## 10. Stage p8 清理进行中体验：进度舞台、流式心跳、协作取消与完成过渡

### 10.1 解决的核心体验问题
此前在「系统清理」点击确认「清理所选…」后，仅在滚动区顶部展示一张小横幅卡片，且 `CleanExecutionProgress` 缺少已处理字节数与已用时、在批量较大时按步长节流并嵌套 `Task { @MainActor }`，当单个大目录 `FileManager.trashItem` 耗时数十秒时界面显得静默甚至假死，完成后又瞬间跳变至结果卡。

### 10.2 核心架构与不卡顿保证（`MoleCore`）
1. **扩展 `CleanExecutionProgress`（`Sources/MoleCore/Clean/CleanSelectionExecutor.swift`）**：
   - 新增 `processedBytes`、`totalBytes`、`currentItemBytes`、`currentSection`、`phaseLabel`、`elapsed`、`currentItemStartedAt`、`isHeartbeat`、`isIndeterminate`、`recentCompletedPaths`（最近 6 条已完成路径）、`byteFraction` / `countFraction` / `fraction`、`estimatedRemaining`、`formattedElapsed`（`mm:ss`）与 `formattedETA`；完整遵守 `Sendable` 与 `Equatable`。
2. **专用后台队列 + `AsyncStream` + 5 Hz 心跳定时器（`LiveCleanSelectionExecutor.startExecution`）**：
   - 全部文件校验、`lstat` 与 `FileManager.trashItem` / `removeItem` 均运行在独立串行 `DispatchQueue`（使用线程独立 `FileManager()` 实例，绝不阻塞 `@MainActor`，亦不占用 Swift 并发协作线程池）；`CleanStore` 在启动前于主线程一次性快照运行中应用列表，后台 I/O 线程不再访问 `NSWorkspace`。
   - 每处理一项均在**开始前立即**（保证耗时数秒的大目录全程显示当前路径）和**完成后立即**向 `AsyncStream<CleanExecutionProgress>` 推送事件，并由独立 `DispatchSourceTimer`（默认 200ms = 5 Hz）在单项阻塞期间持续推送心跳以更新已用时。
   - **协作取消（`CleanExecutionHandle.cancel()`）**：设置线程安全取消标志，等待正在执行的单个 `trashItem` / `removeItem` 完成后安全中止，保留已移入项目并返回 `wasCancelled == true` 的部分结果。
   - **Store 单消费者流式接收**：`CleanStore`、`UninstallStore` 与 `PurgeStore` 均以单一 `@MainActor` `for await` 任务消费进度流（小文件高频批处理自动以 25 Hz 节流合并、关键里程碑立即刷新），杜绝按项嵌套 `Task { @MainActor }` 堆积。
3. **卸载与 CLI 流式解析同构接入**：
   - `LiveTrashRemover` 同步迁出至独立后台 `DispatchQueue`，`CompositeTrashCoordinator.startMoveToTrash` 提供同构 `AsyncStream<CleanExecutionProgress>`、5 Hz 心跳与协作取消（并在进入管理员授权阶段明确标注「等待系统管理员授权移至废纸篓…」）。
   - `CleanDryRunTextParser.parseLiveExecutionProgress` 与 `PurgeDryRunTextParser.parseLiveExecutionProgress` 增量解析 `mo clean` / `mo purge --yes` 实时输出（分节名、已完成分类/目录数、实时释放字节、最新日志行），不伪造虚假百分比；`CleanExecutionResult` 与 `PurgeExecutionResult` 新增 `wasCancelled` 字段，取消时终止整个子进程组（无孤儿 `clean.sh`）并产出部分取消结果卡。
4. **仅限 `#if DEBUG` 的可视化调试钩子（`DebugHookConfig` / `LaunchOptions`）**：
   - 新增 `-MoleGUICleanProgressDelayMS <n>`（仅作用于 `~/Scratch/` 假夹具，在后台线程分段休眠，Release 构建自动忽略）、`-MoleGUICleanProgressBatchDir <dir>`、`-MoleGUIShowMockMoleCleanProgress`（纯合成日志流，绝不执行真实 `mo clean`）及 `-MoleGUIForceReduceMotion`。

### 10.3 共享进度舞台与完成过渡动效（`Sources/MoleGUIApp`）
1. **一等公民页面状态（`OperationProgressStage.swift`）**：
   - 确认弹窗关闭瞬间，**系统清理（逐项清理 + 全量 `mo clean`）**、**项目清理（`mo purge --yes`）** 与 **卸载应用（右侧详情栏）** 立即切换为专属进行中舞台，完整替换原勾选列表（保留侧栏与精简底部状态栏）。
   - 视觉遵循 `DESIGN.md`：大号渐变圆环（确定进度按 `processedBytes / totalBytes` 填充并带柔和光点轨迹；不确定 CLI 流采用流动轨道弧且不虚构百分比；废纸篓为蓝→青渐变，永久删除为紫→橙红警示渐变），实时展示当前路径（`~` 缩写中间省略）、`已处理 n / N 项`、`已处理 X / 预计 Y`、确定/流动进度条、`已用时 mm:ss`、平滑 ETA、最近已完成路径滚动条，以及醒目单一的「取消清理」按钮。
   - **完成过渡动效（约 0.75 秒）**：批次结束后不瞬间跳变，先在进度舞台内将圆环补满至 100%、弹出完成/取消徽标并将字节数平滑计数递增（`CountingBytesText`）至最终结果，随后淡入过渡至 `CleanSelectionResultCard` / `celebrationCard` / 卸载与项目清理结果卡；完整保留 p6 语义（废纸篓可恢复 + 「在废纸篓中显示」+「撤销」；永久删除醒目标注「永久删除 · 不进废纸篓 · 不可撤销」）。
   - **完整尊重「减弱动态效果」（`accessibilityReduceMotion`）**：关闭粒子轨迹、旋转高光、列表滑入与计数动画，切换为静态圆环、清晰确定进度条、静态指示器与直接数值更新，并跳过 0.75s 过渡停留。
2. **侧栏与页面数字一致性微调**：
   - 修复 `MainWindowView` 侧栏「清理」徽标在逐项清理完成后仍显示旧 `report` 体积的细节，改为优先读取最新 `cleanStore.snapshot?.totalMeasuredBytes` 并在全量清理进行中自动隐藏，确保全页数字同源一致。

### 10.4 构建、单元测试、安全夹具与截图验证结果
- **构建与测试**：`./Scripts/build.sh Debug`、`./Scripts/build.sh Release` 均 **0 Swift warnings / 0 errors**；`./Scripts/test.sh` 全部 **51/51** 单元测试通过（含 `CleanProgressStreamTests` 新增 5 项测试：有序开始/完成事件与字节单调递增、处理 `k` 项后协作取消保留剩余磁盘文件、`itemDelay` 注入下 5 Hz 心跳与耗时递增、脱离 `MainActor` 后台线程执行断言，以及 `mo clean` / `mo purge` 增量进度解析与延迟钩子校验）。
- **假夹具实机渲染截图与安全验证（仅操作 `~/Scratch/molegui-p8-fixture-*` 下 48 个假文件）**：
  - 使用 Debug 构建配合 `-MoleGUICleanFixtureDir`、`-MoleGUICleanAutoConfirmFixture`、`-MoleGUICleanProgressDelayMS 80` 与 `-MoleGUICleanProgressBatchDir` 生成并人工逐张核验 5 张 2x Retina 截图：
    - `docs/screenshots/p8_progress_dark.png`（深色进行中：渐变环 + 光点 + 进度条 + 实时路径 + 最近已处理 + ETA + 单一取消按钮）
    - `docs/screenshots/p8_progress_light.png`（浅色进行中）
    - `docs/screenshots/p8_progress_reduce_motion.png`（减弱动态模式：无光点、无旋转指示器、清晰确定条与数字）
    - `docs/screenshots/p8_progress_complete_dark.png`（完成后结果卡与侧栏数字同步更新）
    - `docs/screenshots/p8_progress_moclean_dark.png`（全量 `mo clean` 合成日志流进行中：橙红永久删除标识、轨道环、流动条、实时分类统计与日志行，未执行真实 `mo clean`）
  - **录屏说明（`screencapture` TCC 限制）**：实测 `screencapture` 在当前终端无 macOS 屏幕录制权限（返回 `could not create image from display`），按规范不强行绕过或弹窗索权，未生成 `p8_progress.mov`，以全部 5 张 2x Retina 视图快照作为视觉验收证据。
  - **废纸篓与环境安全复核**：仅按 `FileManager.trashItem` 精确返回的 48 条路径逐一断言 `parent == ~/.Trash` 且文件名包含 `molegui-p8-fixture` 后移除，随后删除 `~/Scratch/molegui-p8-fixture-*` 目录；`~/Scratch` 无残留 p8 夹具，用户真实 `~/.Trash` 未被清空，用户正在运行的 Release `MoleGUI`（PID `78361`）保持存活且零孤儿 `mo` / `clean.sh` / Debug 进程。

## 10. Stage p9 — 修复侧栏标签与体积徽标竖排换行（2026-12-05）

**根因**：侧栏本身往往仍有约 220–250pt 宽度，但标题 `VStack`、导航 `Text` 与「1.04 GB」徽标都是可压缩的多行文本，和 `Spacer` 一起参与 `HStack` 宽度分配时会被分到极窄的提议宽度，于是「Mole 清理」「卸载应用」按字换行、徽标一行一个字符，右侧大片空白。`99f517b` 让清理徽标更常出现，问题更明显。另外本机曾持久化过 `148pt` 的 `NSSplitView` 侧栏宽度，低于设计最小值。

**修复**：
- 标题与导航标签：`lineLimit(1)` + `layoutPriority(1)`；徽标再加 `fixedSize(horizontal: true)`，避免被压成竖排。
- 次要防护：启动时校验并改写过窄的 `NSSplitView Subview Frames`；`WindowChromeStabilizer` 给侧栏加上 212–256pt 宽度约束，并在恢复过窄宽度时把分割条推回设计宽度。`SidebarColumnMetrics` 带单元测试。

---

## 11. Stage p10 卸载应用与操作后结果页布局/交互全量审计与根因修复

### 11.1 真实用户 Bug 复现与实机几何证据
- **用户反馈现象**：在「卸载应用」页卸载「Sample App」后，整个窗口内容仿佛向上滚走——页面大标题「卸载应用」、4 个分类标签、拖拽区及结果卡 Hero 均跑出窗口顶部之外；右侧面板顶部仅见「已移入废纸篓的项目 (2 项)」且下方出现大片空白；左侧侧栏顶部也被截断，从「系统优化」开始显示。
- **实机 Debug 窗口几何探针复现（修改代码前）**：
  - 使用独立假夹具 `~/Scratch/molegui-p10-fixture/Dummy P10 molegui-p10-fixture.app` 在真实 `NSWindow`（`1180×760`）中复现完整卸载流程，直接捕获到精确根因帧数据：
    - 卸载进行中：`AppKitPlatformViewHost<NavigationSplitRepresentable> frame={{0, 0}, {1180, 760}}`（正常）
    - 切换至卸载结果卡瞬间：`NavigationSplitRepresentable` 暴涨至 **`frame={{0, -382}, {1180, 1556}}`**（高度比窗口高出 796pt、整体上移 `382pt`，导致侧栏前 6 项及 Logo 顶出视口恰从「系统优化」起显，右侧 Hero 顶出视口恰从「已移入废纸篓的项目」起显，且结果卡内部 `HostingScrollView` 被拉伸至 `1112pt` 形成大片空白）。
    - 在 `1100×640` 矮窗选中受保护插件 `NPClientBinding` 时，同类机制同样使 `NavigationSplitRepresentable` 暴涨至 **`frame={{0, -105}, {1100, 934}}`**。

### 11.2 审计发现与根因
1. **零宽最小尺寸查询撑爆 `NavigationSplitView`（核心根因）**：
   - `fullPostTrashResultCard` 顶部 Hero 中两段较长中文 `Text` 以及 `statusBanner`（受保护横幅）位于非滚动区且带有 `.fixedSize(horizontal: false, vertical: true)`。SwiftUI/AppKit 在计算 `NavigationSplitView` 细节栏最小高度（`sizeThatFits(width: 0)`）时，会按零宽逐字换行累加数十行高度，直接把 `NavigationSplitRepresentable` 最小高度推至 `1556pt`（或 `934pt`），超出 `NSWindow` 高度后被居中偏移至 `y = -382`（连同侧栏一起顶出窗口顶部）。
   - 此前 `DebugSnapshotCanvas`（`ImageRenderer`）使用静态 `HStack` 而非真实 `NavigationSplitView`，因此快照未能暴露该问题。
2. **`NavigationSplitView` 缺少列级尺寸隔离边界**：`MainWindowView` 的侧栏与细节栏未用 `GeometryReader` + `minHeight: 0` 隔离，任意子视图的最小高度异常都会向上穿透影响整个分栏窗口与侧栏原点。
3. **滚动容器缺少状态切换复位与分支隔离**：`MoleScrollContainer` 为裸 `ScrollView`，缺少 `ScrollViewReader` 顶锚复位机制；`UninstallView` 细节栏各状态切换也未绑定独立 `.id`，容易残留上一状态的滚动位置。
4. **卸载结果卡短列表留白与窄窗排版**：当仅移入 2–3 项时，结果卡下方存在大块视觉空洞；同时在 `1100×640` 窗口下，关联文件汇总行的「含 N 项需管理员授权」徽标存在水平拥挤风险，`missingAppStateCard` 在矮窗下也缺乏滚动保护。
5. **系统清理与项目清理结果态页头未固定**：`CleanView` 与 `PurgeView` 原先将 `PageHeaderView` 放在 `MoleScrollContainer` 内部，滚动列表后页头会滚出视口，切换至进度/结果态时也不会自动滚回顶部。

### 11.3 修复内容
1. **架构级防溢边界（`MainWindowView.swift`）**：
   - 为 `NavigationSplitView` 的侧栏与细节栏统一包裹 `GeometryReader` + `.frame(minHeight: 0, maxHeight: .infinity)` + `.clipped()`（背景 `MoleCanvasBackground` 仍保留在透明标题栏安全区），从结构上彻底阻断子视图最小高度向上撑爆 `NavigationSplitRepresentable`；浮动 Toast 改为 `.overlay(alignment: .bottom)`，完整保留 p6 `WindowChromeStabilizer` 与 p9 `SidebarColumnMetrics`。
   - 优化侧栏内部排布，使 `MoleScrollContainer` 仅包裹导航项列表，顶部 Logo 与底部迷你磁盘环在任意窗口高度下严格固定。
2. **可复位滚动容器（`Components.swift`）**：
   - 为 `MoleScrollContainer` 新增可选 `resetID: AnyHashable? = nil` 参数与 `ScrollViewReader` 顶部锚点自动复位（`onAppear` / `onChange(of: resetID)`），同时完整保留 `moleStaticSnapshotMode` 静态渲染行为；修复 `PreviewModeBanner` 中「预览模式」胶囊在窄宽下的竖排挤压并移除不安全的零宽 `.fixedSize(horizontal: false, vertical: true)`。
3. **卸载应用全状态与结果卡重构（`UninstallInspectorLayoutState.swift`、`UninstallView.swift`、`UninstallStore.swift`、`OperationProgressStage.swift`）**：
   - 新增纯函数模型 `UninstallInspectorMode`（`MoleCore`），统一驱动细节栏分支 `.id(mode.branchIdentity)`、滚动复位令牌 `mode.scrollResetToken` 与左侧列表选中高亮 `mode.highlightedInventoryAppID`（结果卡、「已移除」与空态不残留幽灵高亮；撤销还原后同步复位列表滚动）。
   - 移除 `UninstallView` 与 `OperationProgressStage` 中所有触发零宽高度爆炸的 `.fixedSize(horizontal: false, vertical: true)`，改为安全 `.lineLimit(...)` + `.layoutPriority(1)`。
   - 升级 `fullPostTrashResultCard`：顶部固定 Hero + 3 项紧凑指标芯片（移入项数 / 涉及体积 / 恢复保障），中间可独立滚动列表内置「下一步建议」卡片（预览下一款待查应用与一键跳转，消除短列表空洞），底部固定「在废纸篓中显示」「撤销」「完成并查看下一款」操作栏。
   - 优化关联文件管理员提示排版（独立第二行无溢出）、`missingAppStateCard` / `emptyInspectorState` 矮窗滚动兜底与 `OperationProgressStage` 紧凑环尺寸，并在 `1180×760` 与 `1100×640` 双尺寸下验证无裁剪。
4. **系统清理与项目清理结果态同构加固（`CleanView.swift`、`PurgeView.swift`、`OperationPageScrollToken`）**：
   - 将 `PageHeaderView` 固定于 `MoleScrollContainer` 之外，接入 `OperationPageScrollToken` 在预览 / 进度 / 结果切换时自动滚回顶部；为无残留列表的结果态补充「清理后建议操作」快捷卡片（磁盘概览 / 磁盘分析 / 历史记录），底部主按钮「重新扫描」始终触手可及。

### 11.4 构建、单元测试、实机假夹具审计与安全复核
- **构建与测试**：`./Scripts/build.sh Debug`、`./Scripts/build.sh Release` 均 **0 Swift warnings / 0 errors**；`./Scripts/test.sh` 全部 **59/59** 单元测试通过（新增 `UninstallLayoutAuditTests` 4 组测试，覆盖 `UninstallInspectorMode` 状态切换/高亮/滚动令牌、`OperationPageScrollToken`、p10 假夹具安全守卫以及视图源码级布局不变量回归检查）。
- **实机 `NSWindow` 全状态几何审计（仅操作 `~/Scratch/molegui-p10-fixture/` 假夹具）**：
  - 使用 Debug 构建在真实窗口中顺序验证 12 个检查点（空态、选中假夹具、确认弹窗开启、进度舞台、卸载后结果卡 `1180×760` 与 `1100×640`、撤销后还原、「已移除」态、受保护插件 `NPClientBinding` `1180×760` 与 `1100×640`、清理结果态、项目清理结果态），实测 **`LAYOUT_INVARIANTS_PASSED`（0 violations）**：所有状态下 `NavigationSplitRepresentable.frame` 均严格等于 `{{0, 0}, {windowWidth, windowHeight}}`，无工具栏渗出，右侧滚动条在进入结果卡前手动滚下后自动归零复位。
  - 已保存并逐张人工核验 10 张 2x Retina 验收截图至 `docs/screenshots/`：
    - `p10_uninstall_idle_dark.png`、`p10_uninstall_selected_dark.png`、`p10_uninstall_protected_dark.png`
    - `p10_uninstall_result_dark.png`、`p10_uninstall_result_light.png`、`p10_uninstall_result_short_dark.png`（`1100×640` 矮窗）
    - `p10_uninstall_undo_dark.png`
    - `p10_uninstall_removed_dark.png`（通过 `#if DEBUG` 缺失路径夹具触发真实 `rescanInspectedApp` 路径截取）
    - `p10_clean_result_dark.png`、`p10_purge_result_dark.png`（通过 `#if DEBUG` 合成结果夹具钩子截取，**未执行**任何真实 `mo clean` 或 `mo purge --yes`）
- **安全与环境确认**：
  - 全程仅针对自建假夹具 `Dummy P10 molegui-p10-fixture.app` 及其 2 项假残留执行移入废纸篓与撤销测试；撤销后所有 3 项已自动移回原路径，随后仅删除了上述假夹具目录与文件。
  - **未触碰用户真实废纸篓**（包括 `Sample App`、`Example App`、`ExampleTwo.app` 及任何原有项目）；
  - **未终止、重启或干扰用户正在运行的 Release `MoleGUI`（PID `76827` 保持存活）**；验证结束后无残留 Debug `MoleGUI` 或 `mo` 子进程，`/Applications` 与真实用户应用完好无损。

---

## 12. Stage p11 恢复主窗口原生红绿灯按钮（关闭 / 最小化 / 缩放）

### 12.1 实机诊断（修改代码前，AppKit + 进程内 AX 探针）
针对用户在 `abe38f9` Release 构建中反馈的「为啥界面没有关闭按钮」，在未改动任何生产 UI 代码前启动 Debug 实机窗口执行 AppKit 视图树与进程内 `AXUIElement` 诊断：
- **窗口属性**：`styleMask = 0x800f`（包含 `.titled`、`.closable`、`.miniaturizable`、`.resizable`、`.fullSizeContentView`），`titleVisibility = .hidden (1)`，`titlebarAppearsTransparent = true`，`titlebarSeparatorStyle = .none (1)`，`toolbar = nil`，`frame = {{137, 101}, {1180, 760}}`，`contentLayoutRect = {{0, 0}, {1180, 728}}`（标题栏高度 `32pt`）。
- **结论：按钮“存在但被父标题栏容器隐藏”（非缺失、非单纯被侧栏遮挡）**：
  - 三个标准按钮均存在且自身 `isHidden == false`、`alphaValue == 1.0`、`isEnabled == true`：
    - `close` (`_NSThemeCloseWidget`)：`winRect = {{9, 737}, {14, 14}}`、`screenRect = {{146, 838}, {14, 14}}`
    - `miniaturize` (`_NSThemeWidget`)：`winRect = {{32, 737}, {14, 14}}`、`screenRect = {{169, 838}, {14, 14}}`
    - `zoom` (`_NSThemeZoomWidget`)：`winRect = {{55, 737}, {14, 14}}`、`screenRect = {{192, 838}, {14, 14}}`
  - 但其祖先视图链为：`_NSThemeCloseWidget(hidden=false, alpha=1.00) -> NSTitlebarView(hidden=false, alpha=0.00) -> NSTitlebarContainerView(hidden=true, alpha=1.00) -> NSThemeFrame`。因此 `btn.isHiddenOrHasHiddenAncestor == true`，所有红绿灯按钮不可见。
  - 在 `NSThemeFrame` 中 `NSTitlebarContainerView` 因 `isHidden == true` 被跳过，导致 `NSThemeFrame.hitTest(closeCenter)` 直接穿透命中下方的 `NSHostingView<ModifiedContent<ColumnView, NavigationPaneModifier<SidebarStyleContext>>>`，按钮既看不见也无法点击。

### 12.2 根因
1. **核心根因**：Stage p6 为抑制侧栏切换按钮而在 `MainWindowView.swift` 的侧栏、细节栏与 `NavigationSplitView` 上添加了 `.toolbar(.hidden, for: .windowToolbar)`。在 macOS `.windowStyle(.hiddenTitleBar)` 窗口下，该修饰符会令 SwiftUI/AppKit 将整个 `NSTitlebarContainerView` 置为 `isHidden = true` 并将 `NSTitlebarView.alphaValue` 置为 `0.0`，连带隐藏了原生红绿灯按钮。此前 p1–p10 的 `DebugSnapshotCanvas`（`ImageRenderer`）使用静态手绘红黄绿圆点，未能暴露真实 `NSThemeFrame` 中的红绿灯缺失。
2. **次要视觉细节**：原侧栏将 `.background(.ultraThinMaterial)` 放在受 `safeAreaInsets.top`（`32pt`）约束的 `GeometryReader` 内部，导致侧栏顶部 `32pt` 标题栏条带与下方材质之间出现水平接缝；同时侧栏顶部标志仅硬编码 `.padding(.top, 10)` 而未联动真实窗口标题栏高度与安全区。

### 12.3 修复内容
1. **恢复真实标题栏与红绿灯可见性（`Sources/MoleGUIApp/Views/MainWindowView.swift`）**：
   - 移除 `MainWindowView` 中三处 `.toolbar(.hidden, for: .windowToolbar)`，保留 `.windowStyle(.hiddenTitleBar)`、`.toolbar(removing: .sidebarToggle)`（继续隐藏侧栏切换按钮）与 `.toolbarBackground(.hidden, for: .windowToolbar)`（保持标题栏透明）。
   - 强化 `WindowChromeStabilizer`：确保 `styleMask` 始终包含 `.closable` / `.miniaturizable` / `.resizable`；在非全屏模式下确保三个 `standardWindowButton` 及其标题栏祖先容器永不被隐藏或透明化，并上报真实窗口标题栏高度（`window.frame.height - window.contentLayoutRect.height`）；完整保留 p6 `titleVisibility = .hidden` / 透明标题栏、p9 侧栏宽度防护与 p10 `GeometryReader` + `minHeight: 0` 列级隔离边界。
2. **侧栏安全区顶部留白与无缝材质（`Sources/MoleCore/Layout/SidebarColumnMetrics.swift`、`MainWindowView.swift`）**：
   - 新增可单测纯函数 `SidebarColumnMetrics.sidebarHeaderTopPadding(windowTitlebarHeight:appliedTopSafeArea:)`，根据真实标题栏高度与已生效安全区计算顶部留白，确保「Mole 清理」标志始终位于红绿灯下方、绝不重叠。
   - 将侧栏 `.background(.ultraThinMaterial, ignoresSafeAreaEdges: [.top, .bottom])` 移至 `GeometryReader` 外层，消除顶部 `32pt` 水平接缝，同时仅对标题栏下方的 `GeometryReader` 内容施加 `.clipped()`，不影响前方 `NSTitlebarContainerView` 中的红绿灯命中测试。
3. **扩展实机 `NSWindow` 布局不变量钩子与回归单测（`MoleGUIApp.swift`、`LaunchOptions.swift`、`PostCleanupFlowTests.swift`、`SidebarColumnMetricsTests.swift`、`UninstallLayoutAuditTests.swift`）**：
   - 扩展 `checkLiveWindowInvariants`：在原有 p10 `NavigationSplitRepresentable` 零偏移/等高与侧栏宽度校验基础上，新增对 `.titled/.closable/.miniaturizable/.resizable`、三个 `standardWindowButton` 非空/`isHidden == false`/`isHiddenOrHasHiddenAncestor == false`/祖先 `alphaValue > 0.9`、`isEnabled == true`、左上角标题栏区域几何边界以及 `NSThemeFrame.hitTest(buttonCenter)` 必须直达按钮本身（绝不被侧栏遮挡）的强断言。
   - 新增 `#if DEBUG` 实机审计入口 `-MoleGUIP11TrafficAuditDir` 与基于 `NSThemeFrame` 的真实窗口快照工具 `captureLiveThemeFramePNG`（直接捕获真实 AppKit 红绿灯而非手绘假圆点）。

### 12.4 构建、单测、实机验收与安全复核
- **构建与单测**：`./Scripts/build.sh Debug`、`./Scripts/build.sh Release` 均 **0 Swift warnings / 0 errors**；`./Scripts/test.sh` 全部 **60/60** 单元测试通过（含新增 `testSidebarHeaderTopPaddingRespectsTitlebarHeightAndSafeArea` 及禁止 `.toolbar(.hidden, for: .windowToolbar)` 与红绿灯不变量源码回归检查）。
- **实机全页面与状态不变量审计（纯只读，零清理/零废纸篓操作）**：
  - 在真实 Debug `NSWindow` 上依次验证全部 10 个页面（概览深/浅色、清理及合成结果态、卸载应用空态/选中真实应用只读/受保护插件 `NPClientBinding` `1180×760` 与 `1100×640`/「已移除」态、磁盘分析、项目清理及合成结果态、安装包、系统优化、系统状态、历史记录、设置），输出 **`LAYOUT_INVARIANTS_PASSED (0 violations across all pages, states, and traffic-light checks)`**；修复后 `themeFrame.hitTest(center)` 对 `close` / `miniaturize` / `zoom` 分别准确命中 `_NSThemeCloseWidget` / `_NSThemeWidget` / `_NSThemeZoomWidget`，且所有状态 `NavigationSplitRepresentable.frame` 保持 `{{0, 0}, {windowWidth, windowHeight}}`。
  - 已保存并人工逐张核验真实 `NSThemeFrame` 验收截图至 `docs/screenshots/`：
    - `p11_traffic_overview_dark.png`（概览页深色：红黄绿三键清晰可见，侧栏材质无接缝，「Mole 清理」标志位于三键下方）
    - `p11_traffic_uninstall_dark.png`（卸载应用页深色：红绿灯清晰可见，运行中应用横幅与列表正常）
    - `p11_traffic_uninstall_protected_dark.png`（受保护插件 `NPClientBinding` 深色：无上移、无侧栏切换按钮、红绿灯清晰可见）
    - `p11_traffic_settings_dark.png`（偏好设置页深色：红绿灯清晰可见）
- **安全与环境确认**：
  - 本阶段全程未执行任何真实清理、卸载或废纸篓操作，未触碰 `~/.Trash`；
  - **未终止、退出或干扰用户正在运行的 Release `MoleGUI`（PID `35447` 全程保持存活）**；验证结束时无残留 Debug `MoleGUI` 或 `mo` 子进程。



---

## 13. Stage p12 磁盘分析：标记待删除 + 审核清单 + 安全移至废纸篓与撤销

### 13.1 核心领域模型与路径安全引擎（`MoleCore`）
1. **聚合色块支持（`AnalyzeEntry.isAggregate`、`SquarifiedTreemap`）**：
   - `AnalyzeEntry` 新增 `isAggregate: Bool`（默认 `false`，完全兼容 `mo analyze --json` 解码）。
   - 当单目录已测量子项超过 `maxTiles`（默认 40）时，`SquarifiedTreemap` 自动将尾部小项合并为一个「其他 N 项」聚合块，真实保留体积占比且禁止直接标记删除。
2. **严格路径安全校验器（`Sources/MoleCore/Analyze/AnalyzePathValidator.swift`）**：
   - 统一校验逻辑路径与父目录符号链接解析路径（防范父目录符号链接逃逸与指向受保护区的叶子符号链接），并只读加载 `~/.config/mole/whitelist`。
   - 硬性拒绝：卷根目录 `/`、外接磁盘 `/Volumes/*`、系统目录（`/System`、`/usr`、`/bin`、`/sbin`、`/etc`、`/private/etc`、`/dev`、`/cores`、`/opt`、`/private/var/db`、`/Library` 系统内部目录、`/Applications/Utilities`）、`com.apple.*` 受保护项与受保护应用（含 MoleGUI 自身与官方 Mole）、用户主目录根路径 `~`、其他用户主目录、用户资源库根目录 `~/Library` 及标准用户目录根路径（进入子项后允许）、`~/.Trash`、`~/.config/mole`，以及当前运行的 MoleGUI 应用包/仓库目录及其所有上级祖先目录。
3. **会话级标记模型与父子去重（`Sources/MoleCore/Analyze/AnalyzeMarkSession.swift`）**：
   - 以标准化绝对路径在当前扫描会话中持久保存标记状态，跨目录钻取与面包屑跳转保持一致。
   - 聚合项、当前分析根目录、外接卷与受保护路径均拒绝标记并返回明确中文原因；标记父目录时自动合并并去重已标记的子目录/子文件，杜绝体积重复计算；已随上级标记的子项清晰标示「已随上级标记」且禁止重复单独切换。
   - 提供 `affectedCacheKeys(for:existingCacheKeys:)`，精准计算移至废纸篓或撤销后需失效的缓存路径（目标路径、全部上级祖先、下级子目录与全盘概览）。
4. **后台废纸篓执行器与精准撤销（`Sources/MoleCore/Analyze/AnalyzeTrashExecutor.swift`）**：
   - 抽象 `AnalyzeTrashExecuting` 与 `AnalyzeTrashRestoring` 协议以便单测注入 Mock 与临时假废纸篓目录。
   - `LiveAnalyzeTrashExecutor` 在独立串行后台 `DispatchQueue` 执行，执行前逐项复核 `AnalyzePathValidator` 并以 `lstat` 检测存在性（不跟随叶子符号链接），仅调用 `FileManager.trashItem(at:resultingItemURL:)` 移至废纸篓并记录精确 `resultingItemURL`，同时以 `AsyncStream<CleanExecutionProgress>` + 5 Hz 心跳与协作取消驱动 p8 `OperationProgressStage`。
   - `LiveAnalyzeTrashRestorer` 严格按记录的 `trashPath` 放回原路径（复核安全校验且绝不覆盖同名文件，绝不扫描 `~/.Trash`）。
5. **致谢与参考说明**：新增仓库根目录 `THIRD_PARTY_NOTICES.md`（MIT 协议致谢 DiskTree），并在 `DESIGN.md` 中补充产品参考条目。

### 13.2 磁盘分析界面升级与布局不变量维护（`MoleGUIApp`）
1. **状态扩展（`CoreStores.swift`、`AnalyzeStore+Marking.swift`、`AppState.swift`）**：
   - 为 `AnalyzeStore` 接入 `AnalyzeMarkSession`、确认请求构建、后台移至废纸篓进度流、完成过渡、精准撤销、受影响祖先缓存失效自动重扫，以及 `onEnvironmentMutated` 回调联动刷新侧栏磁盘可用空间（`statusStore.refreshOnce()`）与历史记录（`historyStore.load()`）。
2. **矩形树图与列表标记体验（`TreemapCanvasView.swift`、`AnalyzeView.swift`、`Components.swift`）**：
   - 支持悬停或点击选中任意色块/列表行后按 **空格键（Space）**（由作用域化 `AnalyzeSpaceKeyMonitor` 监听，不干扰文本输入与弹窗）或右键菜单（「标记删除」/「取消标记」）切换标记。
   - 已标记色块与列表行呈现高辨识度琥珀色渐变填充、发光边框、右上角白色勾选徽章与「待删除」标签；聚合项与受保护项在提示（tooltip）、详情条按钮与右键菜单/Toast 中清晰说明不可标记原因。
   - 按 p10/p11 布局不变量将 `PageHeaderView` 固定于 `MoleScrollContainer(resetID:)` 之外（新增 `OperationPageScrollToken.analyze`），并在页头右侧展示「待删除 N 项 · X GB」琥珀色入口按钮；同步加固 `MoleSegmentedPicker` 单行防换行避免「矩形树图」在紧凑宽度下折行。
3. **审核清单弹窗、共享确认、进度舞台与结果卡（`AnalyzeReviewSheet.swift`、`AnalyzeRemovalResultCard.swift`）**：
   - 点击「待删除 N 项 · X GB」打开玻璃质感 `AnalyzeReviewSheet`：展示完整路径、体积、文件/文件夹类型图标、访达定位、单项取消标记、清空全部、去重总计，主按钮「移到废纸篓…」衔接共享 `ConfirmationSheetView`（默认焦点「取消」、废纸篓可恢复说明，不含永久删除）→ 复用 p8 `OperationProgressStage` → p6 风格 `AnalyzeRemovalResultCard`（移入数量与体积、跳过/失败折叠明细、「在废纸篓中显示」、「撤销」、自动刷新下方树图与侧栏空间）。

### 13.3 构建、单元测试、实机假夹具验证与安全复核
- **构建与单测**：`./Scripts/build.sh Debug`、`./Scripts/build.sh Release` 均 **0 Swift warnings / 0 errors**；`./Scripts/test.sh` 全部 **68/68** 单元测试通过（`AnalyzeMarkingTests` 新增 8 项测试，覆盖路径安全校验矩阵与父目录符号链接逃逸、聚合项/当前根目录/受保护路径拒绝、父目录合并子项去重与总计计算、树图溢出聚合块生成、祖先缓存失效、注入 Mock 移除器 + 隔离临时假废纸篓目录的真实 `LiveAnalyzeTrashRestorer` 撤销与防覆盖测试，以及 `AnalyzeView` p10 布局不变量源码检查）。
- **实机假夹具闭环验证与截图（仅操作 `~/Scratch/molegui-p12-fixture/` 下 5 个假文件/目录）**：
  - 使用 Debug 构建执行 `-MoleGUIP12AuditDir` + `-MoleGUIP12FixtureDir ~/Scratch/molegui-p12-fixture`，调用只读 `mo analyze --json` 扫描夹具目录，标记 2 项假目录（共 `21.0 MB`）、打开审核清单、经确认移至废纸篓（`moved=2, skipped=0, failed=0`）、验证结果卡与树图自动刷新，随后调用「撤销」将 2 项完整还原至原路径（`restored=2, failures=0`）。
  - 全程实机 `NSWindow` 几何与红绿灯探针在扫描、标记、审核弹窗、确认弹窗、结果卡（`1180×760` 与 `1100×640`）与撤销后状态全部通过：**`P12_AUDIT_PASSED (0 layout/traffic-light violations)`**。
  - 已保存并逐张人工核验 4 张 2x Retina 验收截图至 `docs/screenshots/`：
    - `docs/screenshots/p12_mark_dark.png`（深色：琥珀色已标记色块与勾选徽章、页头「待删除 2 项 · 21.0 MB」按钮、详情条与琥珀列表行）
    - `docs/screenshots/p12_mark_light.png`（浅色模式对比验收）
    - `docs/screenshots/p12_review_dark.png`（审核清单弹窗：完整路径、图标、大小、单项取消、清空全部与「移到废纸篓…」）
    - `docs/screenshots/p12_result_dark.png`（p6 风格结果卡：「在废纸篓中显示」「撤销」「完成」及下方自动刷新后的剩余 3 项树图）
- **安全与环境确认**：
  - 2 项假目录已通过应用内「撤销」完整移回 `~/Scratch/molegui-p12-fixture/`，随后仅删除了 `~/Scratch/molegui-p12-fixture/` 目录；**全程未触碰用户真实 `~/.Trash` 或任何真实用户文件**。
  - **未终止或干扰用户正在运行的 Release `MoleGUI`（PID `31050` 全程保持存活）**；验证结束时无残留 Debug `MoleGUI` 或 `mo` 子进程。

---

## 14. Stage p13 清空废纸篓 + 磁盘分析永久删除（仅限用户主动确认的破坏性操作）

### 14.1 核心协议与执行引擎（`MoleCore`）
1. **可注入废纸篓清空协议与实现（`Sources/MoleCore/Trash/TrashEmptyingService.swift`）**：
   - 新增领域模型 `TrashSummary`（废纸篓大小、项目数、估算标记、FDA 权限状态）、`TrashEmptyFailure`、`TrashEmptyResult`（精确释放量、移除项数、部分失败明细、用户取消标记、FDA/自动化权限拒绝降级提示）以及 `TrashEmptying` 协议。
   - **`LiveTrashEmptier`**：
     - 只读探测 `~/.Trash` 均在独立后台队列完成（自动排除 `.DS_Store`、不跟随符号链接）；当缺少 macOS「完全磁盘访问权限（FDA）」导致 `~/.Trash` 不可读时平静降级（回退显示 `mo status --json` 的 `trashSize` 并在弹窗内引导前往系统设置授权）。
     - 面向真实 `~/.Trash` 时优先调用系统访达 `NSAppleScript`（`tell application "Finder" to empty trash`，无需 FDA 且同步刷新系统废纸篓状态），遇用户取消（`-128`）立即中止不重试；若访达自动化权限受限且 `~/.Trash` 可直接读取，则平滑回退为逐项 `FileManager.removeItem` 并完整汇报锁定/占用项的部分失败明细；任何指向自定义临时目录的实例默认关闭 AppleScript，绝不触碰真实 `~/.Trash`。
     - 内置目录安全守卫（`validateTrashDirectoryTarget`），拒绝 `/`、`~`、`/Volumes/*` 及所有系统目录。
   - **`MockTrashEmptier`**：线程安全可脚本化 Mock，供单元测试与调试预览注入。
2. **磁盘分析永久删除引擎（`Sources/MoleCore/Analyze/AnalyzeTrashExecutor.swift`）**：
   - 扩展 `AnalyzeRemovalMode`（`.moveToTrash` / `.permanentDelete`）、`AnalyzeDeletedItemRecord` 与 `AnalyzePermanentDeleting` 协议。
   - `LiveAnalyzeTrashExecutor.startPermanentDelete(...)` 在独立后台串行队列执行：复用 p12 同一份 `AnalyzePathValidator`（拒绝 `/Volumes/*`、系统目录、`com.apple.*`、主目录/`~/Library` 根、符号链接逃逸、应用自身及上级祖先、Mole 白名单），并额外做 `~/.Trash` 路径双重兜底拦截（绝不批量操作废纸篓内容）；经 `lstat` 检测后仅对已校验标记路径逐项调用 `FileManager.removeItem`（不跟随叶子符号链接、不调用 Shell `rm`），同步以 `AsyncStream<CleanExecutionProgress>` + 5 Hz 心跳与协作取消驱动进度舞台。
   - 永久删除产出的 `AnalyzeRemovalResult` 强制置空 `trashRecords`、`canUndo == false`、`canRevealInTrash == false`，杜绝伪造撤销。

### 14.2 独立破坏性二次确认与多入口界面联动（`MoleGUIApp`）
1. **独立清空废纸篓确认弹窗（`EmptyTrashConfirmationSheet.swift`）**：
   - 展示当前废纸篓大小与项目数、醒目红色破坏性样式、明确警示文案「**永久删除，无法恢复**」，默认焦点始终在「**取消**」；未授 FDA 时平静展示说明并提供「打开完全磁盘访问设置」入口；已知为空时自动禁用确认按钮。
   - 由 `AppState` 统一协调 `requestEmptyTrashConfirmation()` / `executeConfirmedEmptyTrash()`，清空成功后自动刷新 `StatusStore`（概览废纸篓大小与侧栏磁盘可用空间）、`HistoryStore` 与 `AnalyzeStore` 缓存，并隐藏已失效的废纸篓「撤销」按钮。
2. **「清空废纸篓…」全应用入口覆盖**：
   - **概览页（`OverviewView`）**：在磁盘环卡片的「废纸篓」指标正下方新增「清空废纸篓…」操作胶囊。
   - **磁盘分析页（`AnalyzeView`）**：在页头操作区新增「更多选项（`⋯`）」菜单，内置「清空废纸篓…」与「在访达中打开废纸篓」。
   - **操作后废纸篓结果卡**：在 p12 磁盘分析结果卡（`AnalyzeRemovalResultCard`）、p6 卸载应用完整/部分结果卡（`UninstallView`）、SmartDelete 悬浮面板结果栏（`SmartDeletePanelController`）及系统清理废纸篓结果卡（`CleanSelectionResultCard`）均提供「清空废纸篓…」入口。
3. **磁盘分析「永久删除…」独立更强二次确认（`AnalyzeReviewSheet.swift`、`PermanentDeleteConfirmationSheet.swift`、`AnalyzeView.swift`、`AnalyzeRemovalResultCard.swift`）**：
   - 在 p12「待删除审核清单」页脚新增独立红色描边按钮「永久删除…」（同时保持「移到废纸篓…」为主按钮，视觉优先引导可恢复路径）。
   - 点击「永久删除…」后切换至独立 `PermanentDeleteConfirmationSheet`：红色不可逆警示横幅、`FileManager.removeItem` 操作说明、待删除路径明细，以及默认未勾选的强制二次确认复选框「**我已了解无法恢复（以上 N 项将被永久删除，不进废纸篓）**」——未勾选前「永久删除」按钮保持禁用，默认焦点始终在「取消」。
   - 确认执行后复用 p8 `OperationProgressStage`（`.permanent` 警示渐变）并在 `AnalyzeRemovalResultCard` 中呈现「永久删除 · 不进废纸篓 · 不可撤销」「已永久释放 X」结果卡及可展开明细。

### 14.3 构建、单元测试、实机安全预览与布局验收结果
- **构建与单测**：`./Scripts/build.sh Debug`、`./Scripts/build.sh Release` 均 **0 Swift warnings / 0 errors**；`./Scripts/test.sh` 全部 **76/76** 单元测试通过（`TrashEmptyAndPermanentDeleteTests` 新增 8 项隔离测试，覆盖独立临时“废纸篓”目录探测与清空且不跟随外部符号链接、锁定目录部分失败汇报、无权限目录 FDA 优雅降级、危险目录安全拦截、`MockTrashEmptier`、`LiveAnalyzeTrashExecutor.startPermanentDelete` 路径校验矩阵含 `~/.Trash`/`/Volumes`/系统/符号链接逃逸/白名单拒绝、协作取消保留剩余文件，以及永久删除结果禁用撤销断言）。
- **只读确认弹窗实机验收与截图（严格拦截执行，零真实删除、零触碰 `~/.Trash`）**：
  - 使用 Debug 构建执行 `-MoleGUIP13AuditDir` + `-MoleGUIP13FixtureDir ~/Scratch/molegui-p13-fixture`，在真实 `NSWindow` 中按顺序检验概览页、清空废纸篓确认弹窗（夹具数据 `1.84 GB · 17 项`，`debugEmptyTrashIntercepted = true` 拦截确认并取消）、磁盘分析（`1180×760` 与 `1100×640`）、待删除审核清单与永久删除确认弹窗（`debugPermanentDeleteIntercepted = true` 拦截确认并取消）。
  - 实机布局与红绿灯探针全部通过：**`P13_AUDIT_PASSED (0 layout/traffic-light violations; both destructive sheets previewed, intercepted & cancelled with 0 files touched)`**。
  - 已保存并逐张人工核验 4 张 2x Retina 验收截图至 `docs/screenshots/`：
    - `docs/screenshots/p13_empty_trash_confirm_dark.png`（深色：清空废纸篓独立确认弹窗，显示废纸篓大小 `1.84 GB`、项目数 `17 项`、「永久删除，无法恢复」警示、默认「取消」与红色确认按钮）
    - `docs/screenshots/p13_empty_trash_confirm_light.png`（浅色模式对比验收）
    - `docs/screenshots/p13_delete_permanently_confirm_dark.png`（深色：磁盘分析永久删除独立确认弹窗，显示待删路径清单、默认未勾选的「我已了解无法恢复」二次确认复选框、禁用态红色按钮与默认「取消」）
    - `docs/screenshots/p13_review_dark.png`（深色：升级后的待删除审核清单，同时提供「永久删除…」与主按钮「移到废纸篓…」）
- **安全与环境确认**：
  - **全程未清空、未修改用户真实 `~/.Trash`，亦未对任何真实用户文件或假夹具执行永久删除**；审核完成后确认假夹具文件 100% 完好，随后仅清理了临时夹具目录 `~/Scratch/molegui-p13-fixture`。
  - **未终止或干扰用户正在运行的 Release `MoleGUI`（PID `31050` 全程保持存活）**；验证结束时无残留 Debug `MoleGUI` 或 `mo` 子进程。

---

## 15. Stage p14 原生 Swift 并发磁盘扫描器（替代目录级 `mo analyze`）与诚实基准测试

### 15.1 核心架构与扫描语义（`MoleCore`）
采用纯 Swift 6 + Darwin POSIX/VFS 系统调用实现（无需引入 Rust 构建链与跨语言 FFI，直接编译进 `MoleCore` 且满足 `SWIFT_STRICT_CONCURRENCY=complete`）：
1. **macOS 批量元数据读取器（`Sources/MoleCore/Analyze/MacOSBulkDirReader.swift`）**：
   - 使用 `open(..., O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)` 拒绝符号链接目录，通过 `getattrlistbulk(2)` + 每工作线程复用的 64 KB 8 字节对齐缓冲区单次系统调用批量获取目录内全部条目的 `name / dev / objtype / flags / fileid / linkcount / allocsize / datalength`，并使用 `loadUnaligned` 安全解析 4 字节对齐内核记录。
   - **挂载点设备号准确防护**：对目录条目始终使用 `fstatat(dirfd, name, &st, AT_SYMLINK_NOFOLLOW)` 获取挂载后的真实 `st_dev`，避免 `getattrlistbulk` 返回被覆盖挂载点的父卷 `dev_t` 导致误跨卷。
   - **无缝降级**：若文件系统在首次 `getattrlistbulk` 返回 `ENOTSUP` / `ENOSYS` / `EINVAL`（或测试指定 `useBulkAPI: false`），在产出任何条目之前透明切换至 `fdopendir` + `readdir` + `fstatat(AT_SYMLINK_NOFOLLOW)`，绝不重复计数。
2. **有界并发扫描引擎与紧凑内存树（`Sources/MoleCore/Analyze/NativeDiskScanner.swift`、`DiskMeasureMode.swift`）**：
   - **有界并发（默认 4 工作线程）**：独立并发 `DispatchQueue` 工作池 + `NSCondition` LIFO 目录栈，全部内核系统调用无锁执行，不阻塞 `@MainActor` 亦不占用 Swift 并发协作线程池；每目录扫描完毕后单次加锁合并状态，配合 5 Hz 心跳定时器通过 `AsyncStream<NativeDiskScanProgress>` 流式推送已扫描文件数、目录数、体积、当前目录与已用时，并支持毫秒级协作取消（`NativeDiskScanHandle.cancel()`）。
   - **统计语义严格正确**：
     - **硬链接仅计一次**：按 `(st_dev, st_ino)` 集合去重多链接普通文件（`st_nlink > 1`），`allocatedBytes` 与 `apparentBytes` 仅计入一次，绝不重复计费。
     - **不跟随符号链接**：根目录为符号链接时直接拒绝，遍历中不进入符号链接目录亦不计入目标文件体积。
     - **不跨设备（`st_dev`）**：忽略与扫描根目录 `st_dev` 不同的挂载卷条目。
     - **跳过云端占位 / 无本地数据项（`SF_DATALESS`）**：不进入 iCloud 云端占位目录（记录至 `unreadablePaths` 标记不完整，不触发下载），跳过 `SF_DATALESS` 云端占位文件。
     - **不可读路径诚实汇报**：捕获 `EACCES` / `EPERM` 等读取错误，记录精确路径与原因（上限 200 条 + 准确总计数），将受影响节点标为 `.unavailable` 并将所有上级祖先与根目录标为 `.partial`。
   - **单次扫描采集全部三种度量指标**：扁平节点数组（`NativeDiskScanTree.Node`，侵入式 `firstChild`/`nextSibling` 链表无每目录字典堆开销）同步保存 `allocatedBytes`（实际占用）、`apparentBytes`（文件大小）与 `fileCount`（文件个数），通过单趟 O(N) 自底向上归约汇总，支持直接投影任意子目录的 Top-N + 聚合桶（`其他 N 项`）快照；切换度量模式或钻取已扫描子树均为 **<1 ms 瞬时响应**（零重扫）。
3. **Treemap 与模型扩展（`MoleModels.swift`、`SquarifiedTreemap.swift`、`THIRD_PARTY_NOTICES.md`）**：
   - `AnalyzeEntry` 保留 `size` 为实际占用字节（保证 p12/p13 待删除标记总计始终为真实字节数，绝不将文件数误作字节），新增向后兼容的可选字段 `apparentSize`、`fileCount` 及 `metricValue(for:)`；`AnalyzeSnapshot` 新增 `totalApparentSize`、`totalFileCount`、`unreadablePaths`、`totalUnreadableCount`、`skippedCloudCount`、`isNativeScan`。
   - `SquarifiedTreemap.layout(..., measureMode:)` 支持按三种度量权重计算面积与聚合桶；`THIRD_PARTY_NOTICES.md` 补充对 `tobi/disktree` `getattrlistbulk` 方案的 MIT 致谢。

### 15.2 磁盘分析界面升级（`MoleGUIApp`）
- **总览与目录扫描分工（`CoreStores.swift`、`AnalyzeStore+Marking.swift`）**：
  - 全盘概览（`path == nil`）继续使用 `mo analyze --json` 保留系统聚合分类与 Mole 洞察标签；
  - 所有目录扫描与下钻（主目录 / 应用程序 / 资源库 / 任意子目录 / `/Volumes/*` 只读外接卷）全面切换为 `LiveNativeDiskScanner`，并维护有界缓存（最多 4 棵根目录树）及删除/撤销后的祖先失效联动；`/Volumes/*` 保持严格只读（允许原生扫描，禁用一切标记与删除）。
- **页头度量切换、实时进度与不可读路径面板（`AnalyzeView.swift`、`TreemapCanvasView.swift`、`UnreadablePathsSheet.swift`）**：
  - 在固定页头下方新增紧凑控制条（仍在 `MoleScrollContainer` 之外，严格维持 p10/p11 布局与红绿灯不变量）：左侧提供「实际占用 / 文件大小 / 文件个数」分段控件，中间展示可点击的「不完整 · N 处不可读」徽标（完整扫描时展示原生扫描耗时），右侧保留「矩形树图 / 列表」切换。
  - 目录扫描中展示原生进度卡片/刷新横幅（实时文件数、目录数、已统计占用、当前目录、耗时与「取消扫描」按钮）。
  - 新增 `UnreadablePathsSheet` 弹窗列出全部不可读路径、错误码/云端占位说明、访达定位及「完全磁盘访问设置」快捷入口；详情条同时展示三种指标对照（`实际占用 X · 文件大小 Y · N 个文件`）。

### 15.3 诚实只读基准测试（`~/Projects`，Apple Silicon arm64）
使用独立 Release `-O` 基准程序（直连 `build/DerivedData/Build/Products/Release/MoleCore.framework`，4 工作线程，`getattrlistbulk`）与 `/opt/homebrew/bin/mo analyze --json ~/Projects` 对比，均通过 `/usr/bin/time -l` 实测（只读，未修改任何文件或 Mole 缓存）：

- **测试目录**：`~/Projects`（实测含 **792,711** 个普通文件、**111,092** 个目录、**6,636** 处重复硬链接、总实际占用 **123.91 GB** / 逻辑大小 **122.00 GB**，0 处不可读）。
- **缓存状态说明**：先执行 1 次只读预热使操作系统 VFS/inode 缓存进入温态（原生扫描冷 VFS 预热首轮 `4.30s`；此后 3 轮均为温 OS VFS 缓存）。值得注意的是，`mo analyze` 自身在 `~/.cache/mole/analyzer/` 维护**持久化磁盘缓存**（首轮 `mo` 命中较少缓存耗时 `4.76s`，随后复跑命中磁盘缓存降至 `0.50s`），而原生 Swift 扫描器每轮均为**无持久化缓存的完整实时遍历**。

| 方案与运行条件 | Run 1 耗时 | Run 2 耗时 | Run 3 耗时 | 中位耗时 | 峰值常驻内存（Peak RSS） | 统计文件数 | 统计总字节 |
|---|---|---|---|---|---|---|---|
| `mo analyze --json ~/Projects`（**首次/冷分析器缓存**，仅 1 轮对照） | 4.76s | — | — | 4.76s | 42.41 MB | 414,173 | 122.74 GB (`total_size`) |
| `mo analyze --json ~/Projects`（**命中 `~/.cache/mole/analyzer` 磁盘缓存**，温 VFS，3 轮） | 0.65s | 0.50s | 0.50s | **0.50s** | **19.75–20.34 MB** | 414,173 | 122.80 GB (`total_size`) |
| **Native Swift Scanner**（Release `-O`，4 线程，`getattrlistbulk`，无磁盘缓存，温 VFS，3 轮） | 2.03s | 2.06s | 2.03s | **2.03s** | **259.25–260.59 MB** | **792,711** | **123.91 GB**（实际）/ **122.00 GB**（逻辑） |

**客观结论与权衡（不夸大）**：
1. **无缓存全量实扫速度与完整度**：在无持久化分析缓存的真实全目录遍历中，原生 Swift 扫描器（温 VFS `2.03s` / 冷 VFS `4.30s`）快于首次 `mo analyze`（`4.76s`），且扫描了全部 `792,711` 个文件（`mo analyze` 仅统计 `414,173` 个文件），同步计算出实际占用、逻辑大小与文件个数三套指标并去重 `6,636` 处硬链接；完成后应用内任意下钻与切换统计模式均为 **<1 ms 内存直出**（无需再次拉起子进程）。
2. **重复扫描耗时与内存权衡**：当重复扫描同一目录时，`mo analyze` 凭借 `~/.cache/mole/analyzer` 持久化磁盘缓存更快（`0.50s`）；且因为 `mo analyze --json` 只保留单层汇总（33 条顶层结果），其峰值 RSS 仅约 `20 MB`，而原生扫描器因在内存中保留全部 ~90.4 万个文件/目录节点用于瞬时下钻，峰值 RSS 约为 `260 MB`。后续若需扫描数百万文件的整盘根目录，可借鉴 DiskTree `index.rs` 将叶子节点落盘至临时 SQLite 索引以进一步压低常驻内存。

### 15.4 构建、单元测试、实机布局审计与安全复核
- **构建与单测**：`./Scripts/build.sh Debug`、`./Scripts/build.sh Release` 均 **0 Swift warnings / 0 errors**；`./Scripts/test.sh` 全部 **85/85** 单元测试通过（零运行时 QoS 优先级反转警告；`NativeDiskScannerTests` 新增 9 项隔离临时目录/合成测试，覆盖 `getattrlistbulk` 与 `fstatat` 降级逐字段一致、>64KB 多缓冲区目录、硬链接单次计数、符号链接不跟随与根链接拒绝、16 MiB 稀疏文件实际占用 vs 文件大小排序差异、文件个数模式与树图面积/聚合桶、`chmod 000` 不可读目录与不完整标记、`SF_DATALESS` 云端占位与跨设备隔离、以及进度流与协作取消）。
- **实机假夹具布局审计与截图（仅只读扫描 `~/Scratch/molegui-p14-fixture/`，零删除/零触碰废纸篓）**：
  - 使用 Debug 构建执行 `-MoleGUIP14AuditDir` + `-MoleGUIP14FixtureDir ~/Scratch/molegui-p14-fixture`，依次检查 `1180×760` 与 `1100×640` 下的实际占用、文件个数、文件大小、打开/关闭不可读路径弹窗及原生红绿灯命中，输出 **`P14_AUDIT_PASSED (0 layout/traffic-light violations across allocated/apparent/count/incomplete states)`**。
  - 已保存并人工逐张核验 4 张 2x Retina 验收截图至 `docs/screenshots/`：
    - `docs/screenshots/p14_measure_allocated_dark.png`（深色：实际占用模式，页头三模式分段控件、`不完整 · 1 处不可读` 徽标、硬链接去重后的 `build-cache`、`restricted-vault` 灰色斜纹、详情条三指标同显）
    - `docs/screenshots/p14_measure_allocated_light.png`（浅色模式对比验收）
    - `docs/screenshots/p14_measure_count_dark.png`（深色：瞬时切换至文件个数模式，`many-tiny-configs` 280 个文件成为主色块，总计 `340+ 个文件` 全局一致）
    - `docs/screenshots/p14_incomplete_dark.png`（深色：不可读路径清单弹窗，精确列出 `~/Scratch/molegui-p14-fixture/restricted-vault`、`errno 13` 与完全磁盘访问设置入口）
- **安全与环境确认**：
  - 全程未执行任何清理、移至废纸篓或永久删除操作，未触碰用户真实 `~/.Trash` 或任何真实用户文件；验证结束后已恢复 `restricted-vault` 权限并仅删除了 `~/Scratch/molegui-p14-fixture/` 目录。
  - **未终止或干扰用户正在运行的 Release `MoleGUI`（PID `31050` 全程保持存活）**；验证结束时无残留 Debug `MoleGUI` 或 `mo` 子进程。


---

## 16. Stage p15 磁盘分析导航打磨：缩放平移、目录过渡动效、折叠面包屑、键盘导航、上次目录记忆与 80 项列表分页筛选

### 16.1 核心导航与分页引擎（`MoleCore`）
1. **面包屑构造与中间折叠算法（`Sources/MoleCore/Analyze/AnalyzeNavigation.swift`）**：
   - 新增 `AnalyzeBreadcrumb`、`AnalyzeBreadcrumbBuilder` 与 `AnalyzeBreadcrumbCollapseResult`：基于当前目录路径自动构造完整面包屑（`全盘概览 → ~ → ...` 或 `全盘概览 → / → ...`）并统一推导 `Alt+↑` 的上级目录目标（`parentTarget`），保证面包屑与返回上级完全一致。
   - 借鉴 DiskTree `breadcrumbs.ts` 的自适应中间折叠策略（`collapse(crumbs:availableWidth:)`）：宽屏展示完整路径；路径较深时始终保留根项、中间折叠菜单（`⋯ N`）与最贴近当前位置的末尾祖先链，确保深层路径不溢出、任意折叠祖先均可通过菜单一键直达。
2. **矩形树图矢量相机（`TreemapCameraState`）**：
   - 支持 `1.0x–8.0x` 缩放、`Cmd+=` / `Cmd+-`（`1.5x` 步进）、`Cmd+0` 复位、围绕锚点的捏合缩放以及缩放态拖动平移；内置有限性与边界钳制（`clampedOffset`），确保 `1.0x` 时平移归零、缩放时绝不拖出空白边距或产生非有限坐标。
3. **键盘导航与 2D 空间选区（`AnalyzeKeyboardSelectionNavigator`）**：
   - 列表视图支持 `↑/↓/←/→` 线性切换；矩形树图支持基于几何中心与正交带重叠度评分的 2D 空间方向键导航（边缘自动按布局序降级，永不卡死）。
4. **全目录无截断直出、80 项分页与跨页筛选（`NativeDiskScanTree.allDirectEntries`、`AnalyzeListPagination`）**：
   - 为 `NativeDiskScanTree` 新增无截断的 `allDirectEntries(at:mode:)`，彻底解除原 200 项列表截断上限。
   - `AnalyzeListPagination.paginate(entries:filterQuery:pageIndex:pageSize: 80)` 在**整个目录**范围内执行不区分大小写与音调符号的名称筛选（自动排除合成聚合项），并按每页 **80 项**稳定切片与页码钳制；目录总占用数字始终反映完整扫描结果。
5. **上次浏览目录持久化（`AnalyzeLastDirectoryStore`）**：
   - 通过 `UserDefaults`（`MoleGUI.analyze.lastDirectory`）持久化上次浏览的目录；重新打开磁盘分析页时若该目录仍存在则自动恢复完整面包屑并自动扫描，若已被移除则自动清理陈旧记录并回退至全盘概览；自动化调试运行自动禁用写入以免污染用户偏好。

### 16.2 界面交互升级与减弱动态适配（`MoleGUIApp`）
1. **矩形树图缩放、平移、目录过渡与点击进入（`TreemapCanvasView.swift`、`CoreStores.swift`）**：
   - 支持触控板双指捏合（`MagnifyGesture`）+ 缩放态拖动平移（`DragGesture`）+ `Cmd+=` / `Cmd+-` / `Cmd+0` 与右下角 `− 100% +` 悬浮控制条；采用**矢量空间坐标变换 + 可见区域标签吸附**，放大至 `225%+` 时小色块自然展开并呈现清晰 1x Retina 文字与细描边，不会出现位图模糊或长色块标题滚出视口。
   - 进入/返回目录支持带方向感的非对称缩放淡入淡出过渡（下钻放大进入、返回缩小退回），并在系统「减弱动态效果」（`accessibilityReduceMotion`）或调试强制减弱动态下自动降级为无动效瞬时切换；切换目录或统计模式自动复位缩放与平移。
   - 点击未选中色块或列表行立即选中（高亮青色边框并在详情条提示「再点或按 ⏎ 进入」）；**再次点击已选中目录**（或双击 / 按 `Enter`）直接进入，消除 SwiftUI 双击 300ms 单击延迟。
2. **全局作用域快捷键（`AnalyzeView.swift` `AnalyzeKeyboardMonitor`）**：
   - 在磁盘分析页（无弹窗且未处于筛选输入框编辑态时）统一响应：方向键移动选区、`Enter` 进入选中目录、`⌥↑`（`Alt+↑`）返回上级、`Space` 切换待删除标记（完整保留 p12 语义），以及 `Cmd+=` / `Cmd+-` / `Cmd+0` 缩放控制；筛选输入框内支持 `Esc` 退出焦点恢复键盘导航。
3. **自动扫描尊重取消与 80 项分页筛选清单（`AnalyzeView.swift`、`CoreStores.swift`、`AppState.swift`、`MainWindowView.swift`）**：
   - `AnalyzeStore.autoScanOnOpenIfNeeded()` 在首次打开页面时恢复上次目录并自动扫描；若用户主动点击「取消扫描」（`didUserCancelScan`），展示平静取消空态且不再后台重启扫描。
   - 面包屑栏新增左侧 `↑` 返回上级按钮与 `GeometryReader` 固定高度自适应折叠菜单（`⋯ N`）；列表卡片顶部内置全目录名称筛选框（带清除按钮），顶部与底部均提供 `上一页 / 第 X / Y 页 / 下一页` 分页栏（`LazyVStack` 流畅渲染 80 行）。

### 16.3 构建、单元测试、实机布局审计与安全复核
- **构建与单测**：`./Scripts/build.sh Debug`、`./Scripts/build.sh Release` 均 **0 Swift warnings / 0 errors**；`./Scripts/test.sh` 全部 **92/92** 单元测试通过（`AnalyzeNavigationTests` 新增 7 项测试，覆盖完整面包屑与 `Alt+↑` 上级路径推导、深路径中间折叠与还原一致性、树图缩放/锚点/平移边界钳制与非有限值防护、列表与 2D 树图方向键选区、205+ 项 80 项分页与跨页全目录筛选、`NativeDiskScanTree.allDirectEntries` 超过 200 项无截断返回，以及 `AnalyzeLastDirectoryStore` 持久化与陈旧目录回退）。
- **实机假夹具布局审计与截图（仅只读扫描 `~/Scratch/molegui-p15-fixture/`，零删除/零触碰废纸篓）**：
  - 使用 Debug 构建执行 `-MoleGUIP15AuditDir` + `-MoleGUIP15FixtureDir ~/Scratch/molegui-p15-fixture`，依次验证深层路径折叠面包屑（10 级路径折叠中间 7 级、`1180×760` 与 `1100×640` 双尺寸）、`Alt+↑` 返回上级、225% 缩放与平移（`offset = (-260, -60)`）、215 项目录 80 项分页（3 页：`1–80` / `81–160` / `161–215`）及跨第 3 页筛选匹配，全部通过 p10/p11 几何与红绿灯命中校验：**`P15_AUDIT_PASSED (0 layout/traffic-light violations across breadcrumbs/zoom/paging/filter/ascend states)`**。
  - 已保存并人工逐张核验 4 张 2x Retina 验收截图至 `docs/screenshots/`：
    - `docs/screenshots/p15_breadcrumbs_dark.png`（深色：深层路径中间折叠 `⋯ 6` 面包屑、`↑` 返回上级按钮、青色选中态与「再点或按 ⏎ 进入」提示）
    - `docs/screenshots/p15_breadcrumbs_light.png`（浅色模式对比验收）
    - `docs/screenshots/p15_zoom_dark.png`（深色：225% 矢量缩放与平移后高清 1x 标签渲染、右上角平移提示胶囊与右下角 `− 225% +` 缩放控件）
    - `docs/screenshots/p15_list_paging_dark.png`（深色：215 项目录 80 项分页第 2 / 3 页 `第 81–160 项`、上下分页栏与全目录筛选框）
- **安全与环境确认**：
  - 全程未执行任何清理、移至废纸篓或永久删除操作，未触碰用户真实 `~/.Trash` 或任何真实用户文件；验证结束后仅删除了临时假夹具目录 `~/Scratch/molegui-p15-fixture/` 与临时审计输出目录 `build/p15-audit/`。
  - **未终止或干扰用户正在运行的 Release `MoleGUI`（PID `31050` 全程保持存活）**；验证结束后无残留 Debug `MoleGUI` 或 `mo` 子进程。

---

## 17. Stage p16 磁盘分析分类着色、类型徽标与图例筛选

### 17.1 纯函数分类引擎与模型扩展（`MoleCore`）
1. **12 大磁盘文件/目录分类体系（`Sources/MoleCore/Analyze/DiskItemClassifier.swift`）**：
   - 新增 `DiskItemCategory`（12 类）与 `DiskCategoryBreakdown`，借鉴 DiskTree `src/disk.ts` 的路径分类优先级思路（具体子目录规则优先于宽泛祖先路径），完整覆盖：**代码仓库**（直接包含 `.git` 或项目清单/源码文件）、**Git 对象**（`.git` 目录、`.git/objects`、裸仓 `*.git`）、**缓存**（`Caches`、`.cache`、`node_modules/.cache`、`__pycache__`、`Homebrew/downloads` 等）、**构建产物**（`DerivedData`、`build`、`dist`、`target`、`.next`、`.xcarchive` 等）、**依赖**（`node_modules`、`Pods`、`.venv`、`vendor`、`pkg/mod` 等）、**工具链**（`.rustup`、`.cargo`、`Xcode`、`CoreSimulator`、`SDKs`、`Homebrew` 等）、**媒体**（图片/视频/音频扩展名与媒体资料库）、**压缩包与安装包**（`zip`/`dmg`/`pkg`/`iso`/`tar.gz`/`xip` 等）、**文档**（`pdf`/`docx`/`md`/`txt`/`pages`/`xlsx` 等）、**应用**（`.app`/`.prefPane`/插件与 `/Applications`）、**系统**（`/System`、`/usr`、`/bin`、`/sbin`、`/private/var/db`、`/Library/Apple` 等，自动兼容 macOS `standardizingPath` 将 `/private/var/*` 折叠为 `/var/*`）、**其他**（未归类条目与聚合项）。
   - **原生扫描树零额外 I/O 传递 `.git` 子目录提示（`NativeDiskScanner.swift`、`MoleModels.swift`）**：`NativeDiskScanTree.directoryHintNames(of:)` 直接遍历内存节点链表收集 `.git`/`HEAD`/`objects`/`refs` 与项目清单标记，在投影 `AnalyzeEntry` 时写入可选 `category` 字段；保持 `AnalyzeEntry` 向后兼容 `mo analyze --json` 解码与既有单测。
   - **分类汇总与跨页联合筛选（`DiskItemClassifier.summarize`、`AnalyzeNavigation.swift`）**：`summarize(entries:measureMode:)` 按当前统计口径（实际占用 / 文件大小 / 文件个数）汇总各类条目数、体积与占比并剔除聚合项；`AnalyzeListPagination.paginate` 支持 `categoryFilter` 与文本关键词联合跨全目录筛选及 80 项分页。
   - **安全不变量（仅展示）**：分类完全只读、仅用于界面展示，**绝不**修改 `AnalyzePathValidator`、`AnalyzeMarkSession` 或任何删除校验规则。
   - **致谢同步**：已更新仓库根目录 `THIRD_PARTY_NOTICES.md` 与 `DESIGN.md` 中的 DiskTree 路径分类参考说明。

### 17.2 界面分类着色、图例筛选与徽标体验（`MoleGUIApp`）
1. **深/浅双模和谐色板（`Theme.swift`）**：在 `MolePalette.categoryColor(for:)` 中为 12 个分类定制高对比度、与 `DESIGN.md` 一致的深色与浅色色值，保证白色色块文字与彩色胶囊徽标在深/浅模式下均清晰可读。
2. **类型图例、交互式筛选胶囊与「按类别着色」开关（`AnalyzeClassificationViews.swift`、`CoreStores.swift`、`AnalyzeView.swift`）**：
   - 新增原生 SwiftUI `WrappingFlowLayout` 自适应多行流式图例栏 `AnalyzeClassificationLegendBar`：展示「全部」与当前目录出现的全部类型胶囊（色点、中文名、当前口径体积、项数），右侧提供「**按类别着色**」开关（也在页头 `⋯` 菜单中提供快捷入口）。
   - 点击任意类型胶囊即可切换筛选：列表仅保留匹配类型（并与名称筛选框、80 项分页无缝协同），矩形树图同步**高亮匹配色块并将其他非匹配色块淡化去饱和**；再次点击或点击「全部 / 显示全部」一键恢复；切换目录时自动清除筛选。
3. **全场景分类徽标（`TreemapCanvasView.swift`、`AnalyzeView.swift`）**：
   - 矩形树图色块内部（中等及以上色块）展示半透明玻璃类型徽标，悬停 Tooltip 附带 `[分类名]`；开启「按类别着色」时色块与列表条按类型着色，关闭时回退至原有 8 色体积排序色板；已标记待删除的琥珀色高亮与不可测量灰色斜纹继续保持最高视觉优先级。
   - 树图下方详情条（Inspector Strip）与明细列表每一行均展示对应的彩色 `DiskCategoryBadgeView` 胶囊徽标。

### 17.3 构建、单元测试、实机布局审计与安全复核
- **构建与单测**：`./Scripts/test.sh` 全部 **109/109** 单元测试通过（`DiskClassificationTests` 新增 **17** 项测试，覆盖全部 12 个分类、`node_modules/.cache` 与 `DerivedData` 优先级、`NativeDiskScanTree` `.git` 直接子项提示传播、多口径汇总排序、分类+文本联合分页筛选，以及分类绝不改变 `AnalyzePathValidator` 保护路径拒绝的安全不变量）；`./Scripts/build.sh Debug` 与 `./Scripts/build.sh Release` 均 **0 Swift warnings / 0 errors**。
- **实机假夹具布局审计与截图（仅只读扫描 `~/Scratch/molegui-p16-fixture/`，零删除/零触碰废纸篓）**：
  - 使用 Debug 构建执行 `-MoleGUIP16AuditDir` + `-MoleGUIP16FixtureDir ~/Scratch/molegui-p16-fixture`，检出全部 11 类夹具条目（含通过 `.git` 子项自动识别为「代码仓库」的 `nebula-studio`），在 `1180×760` 与 `1100×640` 双尺寸、深/浅色模式、「按类别着色」开/关、树图与列表模式激活「构建产物」筛选及清除筛选全流程中全部通过 p10/p11 几何与红绿灯命中校验：**`P16_AUDIT_PASSED (0 layout/traffic-light violations across classification/light/filter/toggle/list states)`**。
  - 已保存并人工逐张核验 4 张 2x Retina 验收截图至 `docs/screenshots/`：
    - `docs/screenshots/p16_classification_dark.png`（深色：按类别着色的 11 类矩形树图、两行自适应图例筛选胶囊、「按类别着色」开关、色块内分类徽标与详情条「代码仓库」徽标）
    - `docs/screenshots/p16_classification_light.png`（浅色模式对比验收）
    - `docs/screenshots/p16_filter_dark.png`（深色：点击「构建产物」筛选后，高亮 3 个绿色构建产物色块、淡化其他 11 个非匹配色块，顶部显示已筛选胶囊与「显示全部」入口）
    - `docs/screenshots/p16_list_filter_dark.png`（深色：列表视图下保留图例筛选卡片，过滤后 3 行列表均带类型色标、分类徽标与匹配计数）
- **安全与环境确认**：
  - 全程未执行任何清理、移至废纸篓或永久删除操作，未触碰用户真实 `~/.Trash` 或任何真实用户文件；验证结束后仅删除了临时假夹具目录 `~/Scratch/molegui-p16-fixture/` 与临时审计输出目录 `build/p16-audit/`。
  - **未终止或干扰用户正在运行的 Release `MoleGUI`（PID `31050` 全程保持存活）**；验证结束后无残留 Debug `MoleGUI` 或 `mo` 子进程。


---

## 18. Stage p17 持久化 SQLite 磁盘索引、增量重扫、整盘启动卷扫描与索引管理

### 18.1 紧凑型 SQLite 持久化索引与有界内存查询（`MoleCore`）
1. **零第三方依赖的系统 `libsqlite3` 引擎（`project.yml`、`DiskIndexModels.swift`、`DiskIndexDatabase.swift`）**：
   - `MoleCore` 链接系统 `libsqlite3.tbd`（无第三方包），按扫描根目录与卷 UUID/fsid 哈希（`DiskIndexVolumeIdentity`）在 `~/Library/Application Support/MoleGUI/index/` 下生成独立 `.sqlite`（WAL 模式、`PRAGMA mmap_size = 0`、`PRAGMA cache_size = -8192`、`PRAGMA temp_store = FILE`），严格控制常驻内存上限。
   - 使用 `PRAGMA user_version = 1` 管理表结构版本；遇到版本不匹配或数据库损坏时自动安全清除并重建，不留脏数据。
   - **近满盘空间压缩策略（`DiskIndexCompactionPolicy`）**：所有目录完整入库（`nodes` 表存整型 `id/parent`、位压缩 `flags`（含 `isDir/scanStatus/category/isHardLink`）与相对名称，不存重复全路径，仅建必要索引 `idx_nodes_parent_name`）；普通文件仅保留大于阈值（标准目录 `>= 512 KiB` 或每目录前 10 个较大文件；整盘 `/` 模式 `>= 1 MiB` 或每目录前 6 个）的个体行，其余小文件按目录与 p16 12 类 `DiskItemCategory` 聚合写入 `dir_aggregates WITHOUT ROWID` 表。这样在显著压缩 DB 体积的同时，确保三种统计口径（实际占用 / 文件大小 / 文件个数）、树图/列表「其他 N 项」聚合桶与 p16 分类汇总全部 **100% 精确**。
   - 内置自定义 SQLite 标量函数 `mole_contains_fold`，支持不区分大小写与音调符号的跨页全目录名称筛选；UI 仅通过 `DiskIndexQuerySession`（16 目录小容量 LRU 缓存）直接从 SQLite 查询有界矩形树图快照、80 项列表分页及分类统计，扫描器与 UI 均不再在内存中保留整棵目录树。
2. **有界并发写入、增量重扫与删除/撤销同步（`IndexedDiskScanner.swift`、`FSEventsHistoryReader.swift`）**：
   - 扫描采用 4 并发 `getattrlistbulk` 工作线程 + 容量 128 的有界背压通道 + 单一 SQLite 批量事务写入线程（每批 256 目录、每目录包裹 `autoreleasepool` 释放临时对象），结束后在 SQLite 内按 `id DESC` 分批 512 目录完成零整树内存的自底向上归约，并执行 `PRAGMA wal_checkpoint(TRUNCATE)` 与按需 `VACUUM` 回收空闲页。
   - **双层增量更新**：优先读取 `FSEventsCopyUUIDForDevice` 与持久化的 `fsEventsLastEventID`，通过 `FSEventStreamCreate(..., sinceWhen:, kFSEventStreamCreateFlagNone)` 回放历史变更目录并仅重扫受影响目录（遇到新增深层目录仅刷新最近已存在可读祖先的直接项并递归新子目录，避免误重扫未变更兄弟树；在 `/` 上自动将 `/System/Volumes/Data/...` 与 `/var` / `/tmp` / `/etc` 归一化为真实目录路径）；当卷 UUID 变化、事件回绕或历史不可用时自动降级为按目录 `(dev, ino, mtime_sec, mtime_nsec)` 比对的增量遍历（未变更目录直接复用其直接文件与聚合桶，同时仍对子目录 `lstat` 捕获孙级变更）。
   - **操作后索引闭环**：在磁盘分析执行「移至废纸篓」「永久删除」或「撤销还原」后，后台直接调用 `applyRemovedPaths` / `applyRestoredPaths` 删除失效子树、重扫受影响父目录并向上重新归约祖先节点，无需全量重扫即可即时刷新视图。
3. **整个启动卷（`/`）APFS 固件链接处理与安全索引管理（`WholeVolumeScanPolicy`、`DiskIndexManager.swift`）**：
   - 扫描 `/`（Macintosh HD）时通过 `WholeVolumeScanPolicy` 自动跳过 `/System/Volumes/Data`（防止 `/Users`、`/Applications`、`/Library`、`/private`、`/opt` 等 APFS 固件链接被重复统计）、`/Volumes` 及所有其他挂载设备（`st_dev != rootDevice`）、`/dev`、`/.vol`、`/.nofollow`、`/.resolve`、`/home` 与系统辅助卷；`/private/var/vm` 仅只读计入并受删除保护；跳过 `SF_DATALESS` 云端占位不触发下载；收集不可读路径并展示「完全磁盘访问权限」设置入口。
   - `DiskIndexManager` 在执行任何索引删除前均通过 `validateIndexFileForDeletion` 严格规范化并校验路径：仅允许删除 `~/Library/Application Support/MoleGUI/index/`（或单测注入临时目录）内的常规 `.sqlite` / `.sqlite-wal` / `.sqlite-shm` 文件，硬性拒绝符号链接、目录及任何外部路径；自动清理 30 天未访问的索引，并按 2 GB 总容量上限以最旧优先淘汰。
   - 已在 `THIRD_PARTY_NOTICES.md` 与 `DESIGN.md` 中补充对 DiskTree `index.rs` 有界 SQLite 索引思路的致谢。

### 18.2 磁盘分析与偏好设置界面升级（`MoleGUIApp`）
- **`AnalyzeStore` + `AnalyzeView.swift`**：
  - 全盘概览页顶部新增醒目玻璃卡片入口「**扫描整个磁盘**」，面包屑快捷区同步增加「整个磁盘（`/`）」按钮；扫描全盘时展示 APFS 固件链接去重与只读范围说明，不可读横幅补充一键打开「完全磁盘访问」设置按钮。
  - 加载已落盘 SQLite 索引时绝不静默展示旧数据，自动呈现「**使用 `<yyyy-MM-dd HH:mm>` 的缓存索引**」横幅（标注索引范围、DB 体积与 FSEvents 支持状态），提供主操作「**更新**」（增量重扫）与「**完整重新扫描**」（强制重建）；扫描进度条同步显示阶段文案与增量复用目录数。
- **`SettingsView.swift` + `AppState.swift` → 索引管理**：
  - 在偏好设置页新增「**索引管理**」卡片：展示索引总数、磁盘总占用（含 `-wal`/`-shm`）与 30 天 / 2 GB 自动整理策略；逐项列出根目录（含全盘/FSEvents 徽标）、上次扫描时间、文件/目录数（千位分隔）、单库大小与单项删除按钮，并提供「自动整理」与「清除索引」按钮。

### 18.3 诚实只读基准测试（Release `-O`，Apple Silicon arm64，`/usr/bin/time -l`）
在 Release `-O` 下编译独立基准程序直连 `build/DerivedData/Build/Products/Release/MoleCore.framework`（4 工作线程、`getattrlistbulk`），全部为只读遍历（`~/Scratch` 变更测试仅触碰自建假夹具 `~/Scratch/molegui-p17-fixture`）；测试全程监控 `/System/Volumes/Data` 可用空间保持在 **85 GiB**（远高于 60 GB 安全红线），并在记录数据后删除了全部基准专用索引文件。

| 场景与方案 | Run 1 | Run 2 | Run 3 | 中位耗时 | 峰值 RSS（Peak RSS） | 索引磁盘大小 | 字节/节点（存储 / 逻辑） | 统计规模与复用情况 |
|---|---|---|---|---|---|---|---|---|
| **对照**：p14 内存原生扫描 `~/Projects`（无持久化） | 2.03s | 2.06s | 2.03s | **2.03s** | **259–261 MB** | 0（纯内存） | — | 792,711 文件 / 111,092 目录 |
| **对照**：`mo analyze --json ~/Projects`（命中磁盘缓存） | 0.65s | 0.50s | 0.50s | **0.50s** | **19.8–20.3 MB** | 外置缓存 | — | 414,173 文件（仅顶层） |
| **p17 SQLite 首次全量索引 `~/Projects`**（标准压缩） | 10.50s（冷VFS） | 6.86s | 6.93s | **6.93s** | **83.8–86.7 MB**（足迹 76–79 MB） | **41.9 MB** | **99.4 B** / **47.3 B** | 779,453 文件 + 107,804 目录（421,719 存储节点，465,538 小文件聚合，6,636 硬链接去重，0 不可读） |
| **p17 无变更增量重扫 `~/Projects`（FSEvents）** | 0.011s | 0.014s | 0.012s | **0.012s** | **8.6 MB**（足迹 2.6 MB） | **41.9 MB** | **99.4 B** / **47.2 B** | 复用 **107,804 / 107,804** 目录（0 重扫） |
| **p17 无变更增量重扫 `~/Projects`（mtime 回退）** | 1.632s | 1.663s | 1.645s | **1.645s** | **62.1–62.3 MB**（足迹 56.2 MB） | **41.9 MB** | **99.4 B** / **47.2 B** | 复用 **107,804 / 107,804** 目录（0 重扫） |
| **p17 `~/Scratch` 首次全量索引**（含 p17 假夹具） | 9.53s | — | — | 9.53s | **95.0 MB**（足迹 80.2 MB） | **26.1 MB** | **104.1 B** / **34.2 B** | 636,524 文件 + 125,792 目录（250,644 存储节点，511,672 聚合） |
| **p17 `~/Scratch` 修改假夹具后增量（FSEvents）** | 0.013s | — | — | **0.013s** | **17.9 MB**（足迹 11.6 MB） | **26.1 MB** | **104.0 B** / **34.2 B** | 复用 **125,791** 目录，仅重扫 **1** 变更目录（精确 `+128 KiB`） |
| **p17 `~/Scratch` 修改假夹具后增量（mtime 回退）** | 2.180s | — | — | **2.180s** | **79.0 MB**（足迹 72.9 MB） | **26.1 MB** | **104.0 B** / **34.2 B** | 复用 **125,791** 目录，仅重扫 **1** 变更目录（精确 `+256 KiB`） |
| **p17 整盘启动卷 `/` 首次全量索引**（未授 FDA，整盘压缩） | 111.40s | — | — | **111.40s** | **191.6 MB**（足迹 149.7 MB） | **345.6 MB**（329 MiB） | **96.7 B** / **41.6 B** | **6,926,798** 文件 + **1,381,253** 目录（831 万项，699.9 GB，50,140 硬链接去重，995 处未授 FDA 不可读） |
| **p17 整盘启动卷 `/` 增量重扫（FSEvents）** | 5.21s（5分钟系统活动） | 0.073s（16 活跃目录） | 0.016s（1 活跃目录） | **0.073s** | **17.9–54.4 MB** | **345.2 MB** | **96.6 B** / **41.6 B** | 复用 **1,381,037–1,381,267** 目录（仅重扫 1–231 活跃目录） |

**客观结论与权衡**：
1. **内存与空间大幅受控**：`~/Projects` 全量建库峰值 RSS 从 p14 内存版的 `260 MB` 降至 **`84–87 MB`**（降幅 ~67%）；即便扫描包含 **831 万项（700 GB）** 的整个启动卷 `/`，峰值 RSS 仅 **`191.6 MB`**（低于旧版仅扫 `~/Projects` 的内存），且紧凑型 SQLite 索引仅占 **`345.6 MB`**（平均 `96.7 B/存储节点`、`41.6 B/逻辑项`）。
2. **首次建库 vs 增量重扫权衡**：首次建立持久化 SQLite 索引因需实时分类、事务落盘与库内归约，耗时（`~/Projects` 温缓存 `6.93s`）慢于纯内存 p14（`2.03s`）；但建库完成后，日常无变更或局部变更的 **FSEvents 增量更新仅需 `11–16 ms`**（比温缓存 `mo analyze` 的 `0.50s` 快 ~40 倍，比整盘全扫快上千倍），即便在无 FSEvents 时降级至 mtime 目录比对也只需 `1.65s` / `62 MB RSS`。
3. **基准专用清理**：上述基准在临时目录生成的索引库（最大为整盘 `/` 的 `345.6 MB`）已于测量完成后全部删除，`/System/Volumes/Data` 剩余空间保持 `85 GiB`。

### 18.4 构建、单元测试、实机布局审计与安全复核
- **构建与单测**：`./Scripts/test.sh` 全部 **117/117** 单元测试通过（`DiskIndexTests` 新增 **8** 项隔离临时目录/临时库测试，覆盖建库与 `PRAGMA user_version` 版本不匹配自动重建、80 项有界分页与名称/类型筛选、小文件聚合桶精确性与分类汇总、与 p14 内存扫描器三口径/硬链接/符号链接/稀疏文件/不可读目录逐项等价校验、mtime 回退与 FSEvents 增量更新及未变更子树复用计数断言、删除与撤销后祖先更新、索引目录前缀安全校验/符号链接逃逸拦截/30 天过期淘汰与清除，以及整盘 APFS 固件链接跳过策略）；`./Scripts/build.sh Debug` 与 `./Scripts/build.sh Release` 均 **0 Swift warnings / 0 errors**。
- **实机布局与红绿灯审计及验收截图（隔离目录 `~/Scratch/molegui-p17-fixture/`，零触碰真实索引与 `~/.Trash`）**：
  - 使用 Debug 构建执行 `-MoleGUIP17AuditDir` + `-MoleGUIP17IndexDir` 在真实 `NSWindow`（`1180×760` 与 `1100×640`）依次检验整盘 `/` 视角、缓存索引横幅、FSEvents 增量更新、设置页「索引管理」（深/浅双模）与原生红绿灯命中，全部通过：**`P17_AUDIT_PASSED (0 layout/traffic-light violations across whole-disk/cached-banner/incremental/settings-index dark+light states)`**。
  - 已保存并逐张人工核验 4 张 2x Retina 验收截图至 `docs/screenshots/`：
    - `docs/screenshots/p17_whole_disk_dark.png`（深色：整盘启动卷 `/` 真实索引结果，APFS 固件链接去重提示、已统计 `700 GB+`、不可读路径与「完全磁盘访问」入口、分类着色矩形树图）
    - `docs/screenshots/p17_cached_banner_dark.png`（深色：「使用 2026-12-06 22:46 的缓存索引」横幅、`支持 FSEvents 增量更新` 徽标、「更新」与「完整重新扫描」按钮及下方分类树图）
    - `docs/screenshots/p17_settings_index_dark.png`（深色：设置 → 「索引管理」卡片，列出全盘 `Macintosh HD (/)` 与工作区索引、体积、扫描时间、文件/目录数、自动整理与「清除索引」）
    - `docs/screenshots/p17_settings_index_light.png`（浅色模式对比验收）
- **安全与环境确认**：
  - 全程未触碰用户真实 `~/.Trash`、未执行任何真实清理或删除用户文件、未修改 `~/Library/Application Support/MoleGUI/index/`；验证结束后已彻底清理 `~/Scratch/molegui-p17-fixture/` 与 `build/p17-audit/`。
  - **未终止或干扰用户正在运行的 Release `MoleGUI`（PID `9536` 全程保持存活）**；验证结束时无残留 Debug `MoleGUI` 或 `mo` 子进程。
