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


