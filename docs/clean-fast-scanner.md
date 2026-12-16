# 原生并行清理预扫核心（FastCleanScanner）设计说明

本文档说明 `MoleCore` 中原生清理预扫引擎（Stage p23a）的架构、规则来源、安全不变式、体积计量语义、与内置 Mole 1.75.0 的已知差异，以及对账工具用法。

---

## 1. 背景与性能目标

性能审计显示，本机调用内置 Mole 1.75.0 `mo clean --dry-run` 需耗时 **87–94 s**，其中 99.8% 消耗在 Bash 脚本派生 3,916 个子进程（`perl` 443 次、`find` 582 次、`du` 107 次、`pgrep` 184 次）以及先测体积再按运行中应用丢弃等路径上。

`FastCleanScanner` 在 `MoleCore` 层以纯原生 Swift 6 并发 + Darwin 系统调用实现等价或更严格的预扫，目标：

- 相比 `mo clean --dry-run` 提速 **≥ 10×**（实测冷启 6.51 s、热启均 **4.43 s → 19.7× 提速**，可选 `allocatedBlocks` 模式 **3.16 s → 27.5×**）；
- 首批分类结果在 **0.12–0.14 s** 内通过流式接口输出；
- 产出的 `CleanSnapshot` 与现有 `CleanListParser`、`CleanPathValidator`、`CleanSelectionModel`、`CleanSelectionExecutor` 100% 兼容；
- **安全不变式**：绝不列出 Mole 1.75.0 不会列出的受保护路径、白名单路径或运行中应用缓存；且**不修改** `vendor/mole-runtime/` 中任何 GPL-3.0 脚本。

---

## 2. 模块架构

核心实现位于 `Sources/MoleCore/Clean/`：

| 文件 | 职责 |
|---|---|
| `MoleRuleData.swift` | 运行时读取内置 Mole 规则脚本（`MoleRuleSource`、`MoleShellArrayParser`、`MoleProtectionRules`），编译为内存前缀/精确集合与 `CompiledGlobSet`，实现 `MolePathProtectionEngine` 保护与白名单判定（对不可读/断链白名单 fail-closed）。 |
| `FastCleanProcessSnapshot.swift` | 扫描开始时一次采样进程表（`proc_listallpids` + `proc_pidpath` + `proc_pidinfo(PROC_PIDT_SHORTBSDINFO)` + `sysctl(KERN_PROCARGS2)` + `NSWorkspace.shared.runningApplications`，~70 ms、0 子进程），使用预小写 UTF-8 + `memmem` 与归属缓存提供 O(N) 内存查询及 `SingletonLock` 活锁判定。 |
| `FastCleanSizer.swift` | 基于 `getattrlistbulk(2)` + `FSOPT_ATTR_CMN_EXTENDED` 内联请求 `ATTR_CMNEXT_PRIVATESIZE`（零逐文件 `getattrlist` 系统调用），支持 `.apfsPrivateSize`（默认）与 `.allocatedBlocks` 双模式；内置 `getfsstat(MNT_NOWAIT)` 同设备挂载点隔离、目录内/跨目录硬链接去重、单目标超时、协作式取消与 `MacOSBulkDirReader` 回退。 |
| `FastCleanTargets.swift` | 移植 Mole 所有写入 `clean-list.txt` 的 12 个分类枚举规则，在测体积前过滤运行中应用/活锁/实时 SQLite/受保护路径；对项目缓存目录采用 12 并发 work-stealing `opendir`/`readdir`（云盘根按需检查 `SF_DATALESS` 跳过未下载占位符）+ 并行嵌套 `.git` 检查 + 批量 `git -C <repo> ls-files -z` 已追踪文件排除。 |
| `FastCleanScanner.swift` | 扫描编排器与流式 API（`scan()` / `scanStream() -> AsyncThrowingStream<FastCleanScanEvent, Error>`），支持全部依赖注入（`homeDirectory`、`darwinUserCacheDirectory`、`ruleSource`、`whitelistURL`、`processSnapshotProvider`、`appNameResolver`、`nowProvider`），按 Mole 规范章节顺序以 `(dev, ino)` 去重并计算 `coveredBy` 祖先归属。 |
| `CleanListParser.swift` | 公开 `CleanRawRecord` 与 `buildSnapshot(sectionOrder:rawRecords:...)`，使 `FastCleanScanner` 与文本解析器复用同一套分组、排序、中文本地化与风险分级管线。 |

---

## 3. 运行时加载规则 vs 手工移植逻辑

遵循「优先运行时读取 Mole 规则数据、降低升级漂移」原则，所有规则均在代码中标注了对应 `vendor/mole-runtime/<file>:<line>`。

### 3.1 运行时从内置 Mole 动态解析（不执行任何 Shell 代码）

| Mole 规则数据 | 源文件位置 | 用途 |
|---|---|---|
| `SYSTEM_CRITICAL_BUNDLES` | `vendor/mole-runtime/lib/core/app_protection_data.sh` | 系统关键组件 Bundle ID 保护 |
| `APPLE_UNINSTALLABLE_APPS` | `vendor/mole-runtime/lib/core/app_protection_data.sh` | 系统不可卸载应用集合 |
| `ENDPOINT_SECURITY_BUNDLE_PREFIXES` | `vendor/mole-runtime/lib/core/app_protection_data.sh` | 终端安全/EDR 代理缓存保护前缀（如 CrowdStrike、SentinelOne 等） |
| `DATA_PROTECTED_BUNDLES` | `vendor/mole-runtime/lib/core/app_protection_data.sh` | 密码库、VPN、IDE、AI 工具、聊天与虚拟化数据保护清单 |
| `DEFAULT_WHITELIST_PATTERNS` | `vendor/mole-runtime/lib/core/base.sh` | 用户未自定义白名单时的默认保护规则（含 `FINDER_METADATA`） |
| `SAFETY_WHITELIST_PATTERNS` | `vendor/mole-runtime/lib/core/base.sh` | 即使存在用户白名单也**无条件合并**的安全底线规则 |
| `MOLE_PURGE_DEFAULT_SEARCH_PATHS` | `vendor/mole-runtime/lib/clean/purge_shared.sh` | 项目缓存默认搜索根目录 |
| `MOLE_PURGE_PROJECT_INDICATORS` | `vendor/mole-runtime/lib/clean/purge_shared.sh` | 项目根目录标识文件（`package.json`、`pubspec.yaml`、`.git` 等） |
| `~/.config/mole/whitelist` | 用户配置（镜像 `base.sh:473-559`） | 支持 `~`/`$HOME` 展开、glob、父子目录双向保护、拒绝 `..` 与系统路径；文件存在但不可读或断链时抛出 `MoleRuleLoadError.unreadableWhitelist`（fail-closed） |

### 3.2 手工移植的规则与 Mole 源码对应关系

| 功能模块 | 对应 Mole 源码位置 |
|---|---|
| 保护函数（`is_critical_system_component`、`should_protect_data`、`is_endpoint_security_cache_path`、`is_orbstack_runtime_path`、`holds_compiled_model_cache`、`_mole_is_shared_home_state_root`、`_is_wechat_web_profile_cache_child`、`should_protect_path`、`is_path_whitelisted`） | `vendor/mole-runtime/lib/core/app_protection.sh:70-732`, `lib/core/base.sh:473-559`, `lib/core/file_ops.sh` |
| 非特权 `lsof` fail-closed 语义（`_mole_complete_lsof_mode`）与实时 SQLite/反向域名缓存占用判定 | `vendor/mole-runtime/lib/core/file_ops.sh:706-768`, `lib/clean/app_caches.sh:104-295` |
| 12 个清理章节的目标枚举（`User essentials`、`App caches`、`Browsers`、`Cloud & Office`、`Developer tools`、`Apps & utilities`、`Virtualization`、`Application Support`、`App leftovers`、`Apple Silicon updates`、`Device backups & firmware`、`Time Machine`） | `vendor/mole-runtime/bin/clean.sh:301-495`, `lib/clean/user.sh`, `lib/clean/app_caches.sh`, `lib/clean/caches.sh`, `lib/clean/dev.sh` |
| 项目缓存扫描（`__pycache__` 需含 `.pyc`/`.pyo`、Flutter `.dart_tool` + 兄弟 `build/`、嵌套 `.git` 跳过、已追踪文件 `git ls-files` 保护） | `vendor/mole-runtime/lib/clean/dev.sh:5700-6280` |
| APFS 独占体积 + 硬链接归因 + 1 KiB 向上取整（`_cleanup_path_sizes_kb`） | `vendor/mole-runtime/bin/clean.sh:761-809` |
| 预扫账本 `(dev, ino)` 去重与 `counted under` 祖先归属（`emit_deduplicated_dry_run_ledger`） | `vendor/mole-runtime/bin/clean.sh:301-348` |

---

## 4. 关键安全与性能设计决策

1. **先判运行态再测体积**：`CleanProcessSnapshot` 一次性拉取全部进程（含 `NSWorkspace.runningApplications` 的精确 `bundleIdentifier`），所有受保护应用（Chrome、Xcode、Filo、VS Code、微信/企业微信、Bettbox、Warp 等）及带活跃 `SingletonLock` 的 Electron/Chromium 应用在枚举阶段即被跳过，彻底避免 Mole 曾出现的「耗时 15 s 测完 Filo 缓存再丢弃」问题。
2. **非特权 `lsof` fail-closed 对齐**：Mole 的 `_mole_complete_lsof_mode` 探测 `lsof -F pu -p 1`；普通用户（`geteuid() != 0`）下返回不完整，因此 Mole 拒绝清理所有沙盒 `Containers`/`Group Containers` 缓存、顶层含 `.db`/`.sqlite`/`.sqlite3` 的反向域名缓存以及 `.ipsw` 固件。`FastCleanProcessSnapshot.hasCompleteOpenHandleVisibility` 严格镜像此 fail-closed 行为。
3. **CLI 工具在 `PATH` 中时的行为对齐**：Mole 对 `bun`、`uv`、`mise` 等工具仅在对应命令不在 `PATH` 时才回退 `safe_clean` 写入 `clean-list.txt`。`FastCleanEnumerationContext.isExecutableInPath(_:)` 以零子进程本地 `access(X_OK)` 精确对齐。
4. **体积模式选择（`.apfsPrivateSize` vs `.allocatedBlocks`）**：
   - `.apfsPrivateSize`（**默认**）：通过 `getattrlistbulk(fd, &attrList, buf, bufSize, FSOPT_ATTR_CMN_EXTENDED)` 直接按批读取 `ATTR_CMNEXT_PRIVATESIZE`，排除 APFS 克隆共享块，实测对 `swiftpm`（324 MB）、`react-native-skia`（5.2 MB）等重度克隆目录与 Mole 误差为 **0 MB**，全量热启扫描仅 **4.43 s**。
   - `.allocatedBlocks`（可选）：仅读 `ATTR_FILE_ALLOCSIZE`，热启 **3.16 s**，但会高估 APFS 克隆共享块体积。

---

## 5. 与 Mole 1.75.0 的已知差异

| 差异项 | 说明 |
|---|---|
| 跳过 `Large files` 与 `Project artifacts` | Mole 中这两节仅输出终端 `⊙` 提示，不写入 `clean-list.txt`，且 `MoleGUI` 本身忽略；省略后直接节省 ~12 s。 |
| 跳过 `brew cleanup --dry-run` 等慢速外部 CLI | 仅打印终端摘要而不写入 `clean-list.txt`（Mole 中耗时 ~4.7 s）；`FastCleanScanner` 主链路不派生任何 Homebrew 子进程。 |
| 项目缓存不再因 6 秒超时截断 | 本机上 Mole 在 6 s 超时截断了 `~/Dropbox`、`~/dev_tools`、`~/Refs`、`~/Scratch` 4 个目录的扫描；`FastCleanScanner` 并行遍历全部完成（对账证实多出的项目缓存项均符合 Mole 规则且 166/166 曾在 Mole p22 审计中出现）。 |
| 更严格的运行中应用保护 | `NSWorkspace.runningApplications` 提供原生 `bundleIdentifier` 精确识别，能拦截 `pgrep` 漏判的运行中 App（如本机运行中的 `Bettbox` 与 `Warp` 对应缓存，均安全跳过）。 |
| `App leftovers` / `Time Machine` | 保持严格安全边界（非交互、无 `sudo`、不触碰 `/Volumes`），仅在明确命中 Mole 规则且安全校验通过时产出。 |

---

## 6. 对账与基准验证（Parity Harness）

仓库提供可独立运行、严格只读的对账工具：

```bash
./Scripts/clean-parity.sh --mole-runs 2 --fast-runs 3 --size-mode apfs
```

脚本会在同一终端上下文下按应用真实环境（`PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin`、`NO_COLOR=1 TERM=dumb CLICOLOR=0`、`stdin /dev/null`）先后运行内置 `mo clean --dry-run`（用 `CleanListParser` 解析 `clean-list.txt`）与 `FastCleanScanner`，并输出耗时对比、章节差异、`only-in-Mole`、`only-in-new` 以及大项体积差。

本机实测汇总（详见 git 排除的审计报告 `ops/reports/clean-scanner-parity.md`）：

- **耗时**：Mole 1.75.0 均 **87.03 s**（两次：86.79 s / 87.27 s）→ `FastCleanScanner`（`.apfsPrivateSize`）冷启 **6.51 s**、热启均 **4.43 s**（**19.7× 提速**），首批结果 **0.12–0.14 s**。
- **对账**：613 个共有主条目中 **0** 处章节不一致；非项目缓存类别 `only-in-new` 为 **0**；178 个项目缓存 `only-in-new` 全部来自 Mole 6 s 超时截断的 4 个根目录且满足 Mole 全部安全条件；`only-in-Mole` 仅 4 项（均为 0 B，为更严格的运行中应用保护）。

---

## 7. 应用层接入、缓存、权威安全门控与选择→执行映射（Stage p23b）

Stage p23b 将 `FastCleanScanner` 完整接入 `MoleGUIApp`，并增加本地缓存、后台 Mole 权威安全核验门控及 Swift 外壳并发/增量解析优化。

### 7.1 模块与数据流

| 组件 | 位置 | 职责 |
|---|---|---|
| `CleanPreviewCacheStore` | `Sources/MoleCore/Clean/CleanPreviewCacheStore.swift` | 将最近一次完成的快速预览快照以版本化 JSON（`schemaVersion = 1`，含 `scannedAt`、`moleRuntimeVersion`、白名单 SHA-256 指纹 `whitelistHash`、`homeDirectory`）原子持久化到 `~/Library/Application Support/MoleGUI/clean-preview-cache-v1.json`。版本、白名单变更或白名单不可读（断链/权限拒绝）时自动失效并清理缓存。 |
| `CleanMoleVerificationGate` | `Sources/MoleCore/Clean/CleanMoleVerificationGate.swift` | 执行「先预览、后权威核验、Fail-Closed 门控」策略；对账快速预览与后台 `mo clean --dry-run` 产出的 `clean-list.txt`，计算可执行路径交集与全量 `mo clean` 快捷路径准入条件。 |
| `CleanPreviewCoordinator` | `Sources/MoleCore/Clean/CleanPreviewCoordinator.swift` | 统一编排「冷/热缓存加载 → `FastCleanScanning` 逐分类流式推送 → 缓存持久化 → 低优先级后台 `mo clean --dry-run` 核验 → 权威对账与取消」，被 `CleanStore` 直接复用并在 `MoleCoreTests` 中以假扫描器/假 Runner 完整单测。 |
| `IncrementalCleanTextParser` / `IncrementalCleanTextStreamProcessor` | `Sources/MoleCore/Parsers/TextParsers.swift` | 按行增量解析 Mole 输出（`O(chunk)`），脱离 `@MainActor` 运行，彻底消除 `executeConfirmedClean` 与后台 Mole 输出流每块全量重解析的 `O(N²)` 主线程卡顿。 |
| `CachedAppBundleNameResolver` | `Sources/MoleCore/Clean/CleanListParser.swift` | 线程安全、懒加载、60 s TTL 缓存的 `/Applications` `Info.plist` 解析器；每次扫描在后台线程采样一次并被快速预扫与后台 Mole 核验复用，不在 `@MainActor` 上执行任何磁盘扫描。 |
| `CleanScanTimingLogger` | `Sources/MoleCore/Clean/CleanScanTimingLogger.swift` | 始终输出 `OSSignposter`（`com.wszf.MoleGUI` / `CleanScan`），并在显式设置环境变量 `MOLEGUI_CLEAN_TIMING_LOG` 时将实机耗时事件以 JSONL 落盘（未设置时零文件 I/O 开销）。 |

### 7.2 权威安全核验策略（Fail-Closed Default）

鉴于对账中 Mole 1.75.0 会因 6 s 超时跳过部分大型项目根目录（导致快速扫描发现若干未出现在本次 Mole 输出中的项目缓存，含 `~/Scratch` 下 12 项未由 Mole 历史运行佐证的 `__pycache__`），MoleGUI 采用**严格的 Mole 权威核验门控（Fail-Closed）**：

1. **缓存快照严格只读**：热启动或进入清理页时若命中有效缓存，立即展示快照并在顶部横幅标明「上次扫描于 HH:mm · 正在后台刷新」，所有复选框与底部清理按钮锁定禁用，**绝不可直接执行删除**。
2. **快速预扫实时流式呈现**：`FastCleanScanner.scanStream()` 按分类完成即刻推送 UI（首批分类 ~0.14–0.16 s 到达、完整预扫 ~4.5–6.1 s），所有条目先标记为 `.pendingVerification`；用户可立即浏览、展开、搜索与预勾选，但底部清理按钮保持禁用（「安全核验中…」）。
3. **后台权威 Mole 干跑核验**：快速预览完成后立即在低优先级（`.utility`、可随时取消、不阻塞 UI）后台运行内置 `mo clean --dry-run`，由 `CleanSnapshotLoader` 读取最新生成的 `~/.config/mole/clean-list.txt`，经 `CleanMoleVerificationGate.reconcile` 逐项对账：
   - **Mole 已列出**（精确命中或被 Mole 已列出的祖先目录覆盖，且非 `.blocked`）：标记 `.verified`，开放执行。注意**禁止用 Mole 列出的子路径反推放行更宽的父目录**。
   - **Mole 未列出**（包括 Mole 因 6 s 超时跳过的项目根目录、或任何保护规则/运行状态分歧）：标记 `.unverifiedByMole`（UI 显示「未经 Mole 核验」锁定徽章与原因悬停说明），**自动取消勾选、禁用复选框、从可执行集合中剔除**。
   - **Mole 核验超时、取消或非零退出**：全量条目 Fail-Closed 锁定为 `.unverifiedByMole`，禁止清理，并提供「重试安全核验」按钮。
   - **仅 Mole 列出、快速扫描已跳过**（如运行中的 `Bettbox`/`Warp` 缓存）：保持快速扫描更严格的排除结果，不自动加回（实际可执行集始终为 `Fast ∩ Mole`，严格不宽于任一方）。

### 7.3 精确的「勾选 → 执行」映射

| UI 状态 / 用户操作 | `canExecuteSelection` | 执行路径 | 传给执行器的允许路径集 |
|---|---|---|---|
| 展示过期缓存（`isShowingStaleCache == true`） | `false` | 拒绝执行 | `∅` |
| 快速预扫进行中（`isScanning == true`） | `false` | 拒绝执行 | `∅` |
| 后台 Mole 核验中或失败/取消（`!verificationState.isVerified`） | `false` | 拒绝执行 | `∅` |
| 已核验 + 移至废纸篓（默认） | `true`（`selectedCount > 0`） | `CleanSelectionExecutor` 逐项 `FileManager.trashItem` | `Fast ∩ Mole`（仅 `.verified` 且 `.isExecutable` 项），执行前再次逐项跑 `CleanPathValidator.validateForExecution` + 运行中应用跳过 |
| 已核验 + 永久删除 + **非精确全选**（部分勾选、存在锁定未核验项、或 `moleOnlyItemCount > 0`） | `true` | `CleanSelectionExecutor` 逐项 `FileManager.removeItem` | 同上（严格仅删除已勾选且经 Mole 核验的条目） |
| 已核验 + 永久删除 + **精确全选**（`isEntireSnapshotSelected == true` 且 `selectedPaths == molePrimaryPathSet` **严格集合相等**，非夹具模式） | `true` | 内置 `mo clean` 快捷路径 | 仅当 UI 勾选集合与 Mole 最新 `clean-list.txt` 主路径集合完全一致时才允许调用 `mo clean`，避免清理快速扫描未展示的条目 |

### 7.4 Swift 外壳优化与实机 Release 测量

- **启动并发化**：`AppState.loadInitialDataAfterRuntimeReady()` 将 `statusStore.refreshOnce()`（`mo status --json`）与 `cleanStore.startDryRunScan()` 并发启动（实测两者启动间隔 0.3 ms），消除原先 1.1–5.4 s 的串行等待；热启动缓存更在 `bootstrap()` 初期即同步呈现（20–50 ms）。
- **实机 Release（`build/Release/MoleGUI.app`，3 轮冷启 + 3 轮热启，vs 87–94 s 基线）**：
  - **冷启（清缓存）**：启动至首批分类可见 **0.77–0.86 s**（扫描起 **0.15–0.16 s**）；启动至完整快速预览 **6.38–6.42 s**（中位 **6.42 s**，扫描起中位 **5.79 s → 15.1× 提速**）；后台 Mole 权威核验 **86.9–88.9 s**（非阻塞）。
  - **热启（有缓存）**：启动至缓存首屏可见 **0.32–0.79 s**（`bootstrap` 起 **20–50 ms**）；刷新首批分类替换缓存（扫描起 **0.14–0.32 s**）；完整新鲜预扫 **4.52–6.13 s**（均 **5.48 s → 16.0× 提速**）；后台 Mole 权威核验 **87.5 s**。

---

## 8. 明确安全项免等 Mole 核验即时可清理（Stage p24 · 分级信任门控）

Stage p24 在保持「Mole 权威核验优先」与逐项执行期复核不变的前提下，将预扫条目在规则命中点显式划分为 **SAFE（可立即清理）** 与 **FUZZY（等待 Mole 核验）** 两级：快速预扫完成后，明确安全的常规缓存/日志条目**立即开放勾选与清理**（耗时从 ~88–94 s 缩短至 **5.7–6.4 s**），而项目缓存、启发式遍历目录与模糊命名项继续锁定至后台 Mole 1.75.0 干跑核验列出后才解锁。

### 8.1 显式分类枚举与精确白名单（`FastCleanTargetKind` → `FastCleanTrustLevel`）

分类定义在 `Sources/MoleCore/Clean/CleanSelectionModels.swift`（`FastCleanTargetKind` 与 `FastCleanTrustLevel`），由 `FastCleanTargets` 在匹配每条 Mole 规则的瞬间显式标注（`appendEligible` / `appendVisibleChildren` 将 `targetKind` 设为必填参数，编译期杜绝漏标；任何未分类或旧版文本解析条目默认 `.unclassified` → **`.fuzzy`（Fail-Closed）**）：

| `FastCleanTargetKind` | 信任级别 | 匹配来源（对应 Mole 1.75.0 规则） | 核验前是否可清理 |
|---|---|---|:-:|
| `userAppCache` | **SAFE** | `~/Library/Caches/<app>` 普通目录名或规范反向域名（`>=3` 段、标准前缀、末段 `>=4` 字符且存在非 `com` 佐证段，对应 `user.sh:340-398`），且扫描期已排除运行中应用、活 `SingletonLock`、SQLite、受保护项与白名单 | ✅ 是（快速扫描完成后） |
| `userAppLog` | **SAFE** | `~/Library/Logs/*`、`~/Library/Logs/DiagnosticReports/*`、`~/Library/DiagnosticReports/*`、`Library/Logs/{JetBrains,CoreSimulator,Zed,Claude,PCSX2,warp.log}` | ✅ 是 |
| `systemAppleCache` | **SAFE** | Mole 明确列出的 Apple/系统用户缓存（`Saved Application State`、`QuickLook`、`com.apple.iconservices*`、`GeoServices`、`com.apple.helpd`、`Messages` 预览/贴纸缓存等，`user.sh:1356-1408`） | ✅ 是 |
| `sandboxedContainerCache` | **SAFE** | Mole 明确列出的 `~/Library/Containers/<bundle>/Data/{Library/Caches,Library/Logs,tmp}` 及非模糊反向域名沙盒缓存（注：非特权用户下 Mole 仍按 `lsof` fail-closed 跳过通用容器扫描） | ✅ 是 |
| `browserCache` | **SAFE** | 明确浏览器缓存与配置子目录缓存叶节点（Safari、Chrome、Chromium、Edge、Arc、Dia、Brave、Helium、Yandex、Firefox、Opera、Vivaldi、Comet、Orion、Zen、QQBrowser3、BrowserOS，`user.sh:2205-2471`），均已先检运行态 | ✅ 是 |
| `cloudAndOfficeCache` | **SAFE** | 明确云盘与办公软件缓存（Dropbox、Google Drive、OneDrive、Word/Excel/PowerPoint/Outlook、iWork、WPS、Thunderbird、Mail，`user.sh:2474-2560`） | ✅ 是 |
| `developerToolFixedCache` | **SAFE** | 固定路径开发工具缓存（npm、pnpm、bun、tnpm、Yarn、pyenv/poetry/uv/ruff/mypy/pytest、mise、cargo/rustup、rbenv/gem/bundle/cpan、docker/kube/gcloud/azure、oh-my-zsh、前端缓存、Android/Xcode DerivedData/Products/IB Support/CoreSimulator/SwiftPM/Expo、Gradle、Clang ModuleCache、Composer/Bazel/Zig、数据库/API 工具缓存、Homebrew downloads） | ✅ 是 |
| `appUtilityExplicitCache` | **SAFE** | `app_caches.sh` 明确列出的具名应用缓存与 shell 临时文件（WeChat、Zoom、Telegram、Steam、Figma、Notion、Obsidian、Alfred、Ghostty、`.lesshst`、`.zcompdump*` 等） | ✅ 是 |
| `virtualizationCache` | **SAFE** | 明确虚拟化缓存（VMware Fusion、Parallels、UTM、VirtualBox `.cache`、Lima、Vagrant `tmp`，`user.sh:2700-2709`） | ✅ 是 |
| `appSupportExplicitCache` | **SAFE** | 明确匹配的 `Application Support` 缓存/日志子目录（VS Code、Cursor、Zed、CodeBuddy、Antigravity、Filo、Claude、Qoder、T3 Code、Discord、Slack、Teams、Figma、Steam、Minecraft、WeType、`group.com.apple.contentdelivery` 非批量日志；UI 仍按 `CleanPathValidator` 标为「谨慎」默认不勾选，需用户显式勾选） | ✅ 是（需手动勾选） |
| `projectCacheWalk` | **FUZZY** | 用户项目根目录启发式遍历产出的 `.dart_tool`、`__pycache__`、`.next/cache/*`、兄弟 `build/`（含 Mole 可能因 6 s 超时跳过的目录） | ❌ 否（锁定等待 Mole） |
| `appSupportHeuristicWalk` | **FUZZY** | Section 8 对任意 `~/Library/Application Support/<any-app>` 的通用启发式遍历及 `>100` 项批量未知大小目录 | ❌ 否（锁定等待 Mole） |
| `ambiguousReverseDNSCache` | **FUZZY** | `~/Library/Caches/<name>` 或容器中含 `.` 但不满足规范反向域名佐证条件的模糊名称（如 `com.foo`、`io.mpv`、`notion.id`、`main.kts.compiled.cache`） | ❌ 否（锁定等待 Mole） |
| `userTrash` | **FUZZY** | `~/.Trash/*` 顶层条目（使用 Mole `#1517` 豁免跳过 `should_protect_path`） | ❌ 否（锁定等待 Mole） |
| `recentItemsSharedFileList` | **FUZZY** | `~/Library/Application Support/com.apple.sharedfilelist/*.sfl2` | ❌ 否（锁定等待 Mole） |
| `obsoleteIDEExtension` | **FUZZY** | 解析 `~/.vscode/extensions` / `~/.cursor/extensions` 中 `.obsolete` JSON 得到的旧扩展目录 | ❌ 否（锁定等待 Mole） |
| `ageBasedHeuristicFile` | **FUZZY** | 按修改时间递归/通配筛出的文件（CrashReporter `>30d`、Cursor Agent 日志 `>7d`、更新残留 `>3d`、Handoff 剪贴板 `>60m`） | ❌ 否（锁定等待 Mole） |
| `appleSiliconUpdate` | **FUZZY** | Rosetta / Apple Silicon 系统邻近更新缓存（`/Library/Apple/...`、`com.apple.rosetta.update` 等） | ❌ 否（锁定等待 Mole） |
| `deviceFirmware` | **FUZZY** | `~/Library/iTunes/* Software Updates/*.ipsw` 设备固件包 | ❌ 否（锁定等待 Mole） |
| `unclassified` | **FUZZY** | **Fail-Closed 默认值**：任何未标注来源或旧版纯文本/旧缓存反序列化的条目 | ❌ 否（锁定等待 Mole） |

### 8.2 更新后的执行门控与「勾选 → 执行」映射

| UI 状态 / 用户操作 | `canExecuteSelection` | 执行路径 | 传给执行器的允许路径集 |
|---|---|---|---|
| 展示过期缓存（`isShowingStaleCache == true`） | `false` | 拒绝执行 | `∅`（即便缓存中含 SAFE 条目也全部强制锁定为 `.pendingVerification`） |
| 快速预扫进行中（`isScanning == true`） | `false` | 拒绝执行 | `∅` |
| 快速预扫完成、后台 Mole 核验中（`.verifyingWithMole`） | `true`（仅当已勾选的 SAFE 项 `>= 1`） | **始终走 `CleanSelectionExecutor` 逐项执行**（禁止 `mo clean` 快捷路径） | 仅 `trustLevel == .safe && verificationStatus == .readyBeforeVerification && risk != .blocked` 的集合；FUZZY 项标记「等待 Mole 核验」锁定不可选 |
| 后台 Mole 核验完成（`.verified`）+ 移至废纸篓 / 非精确全选永久删除 | `true`（已勾选可清理项 `>= 1`） | `CleanSelectionExecutor` 逐项执行 | `Fast ∩ Mole`（仅 `.verified`）；**Mole 永远优先**：若某条原本 SAFE 的项未被 Mole 列出，亦立即锁定为 `.unverifiedByMole` 并输出 `safe_classification_disagreement` 诊断日志 |
| 后台 Mole 核验完成（`.verified`）+ 永久删除 + **精确全选**（`selectedPaths == molePrimaryPathSet`） | `true` | 内置 `mo clean` 快捷路径 | 严格集合相等且无锁定/待核验项时才允许 |
| 后台 Mole 核验失败或被用户取消（`.verificationFailed`） | 仅当已勾选 SAFE 项 `>= 1` | `CleanSelectionExecutor` 逐项执行 | 所有 FUZZY/未分类项 Fail-Closed 锁定为 `.unverifiedByMole`；仅明确 SAFE 项仍保持可清理 |

> **逐项删除前复核（不变式增强）**：`LiveCleanSelectionExecutor` 对每一条待删路径在真正调用 `trashItem` / `removeItem` **之前**逐项执行：(1) `CleanPathValidator.validateForExecution`（结构校验、父目录符号链接逃逸、实时读取 `~/.config/mole/whitelist`、快照成员校验）；(2) 实时重新查询运行中应用（`LiveRunningAppsProvider` 覆盖 `Caches`/`Containers`/`HTTPStorages`/`WebKit`/`Logs`/`Saved Application State`）与 `Application Support/<App>/SingletonLock` 活 PID 校验，拦截扫描后或清理中途新启动的应用。

### 8.3 Stage p24 实机 Release 测量（`build/Release/MoleGUI.app`）

使用 `MOLEGUI_CLEAN_TIMING_LOG` 在本机实测 2 轮（原始日志位于 `ops/perf-audit/p24-real-app-timings/*.jsonl`，全程只读预览未执行删除）：

| 指标 | Run 1（冷启，等待至 `mole_verify_complete`） | Run 2（热启，缓存 0.405 s 秒出） | 对比旧版（需等 Mole 核验） |
|---|---:|---:|---|
| 扫描起 → 首批分类可见 | **0.157 s**（启动起 0.862 s） | **0.142 s**（启动起 0.889 s） | — |
| 扫描起 → 「清理所选」首次启用（`clean_selection_enabled`） | **5.680 s**（启动起 **6.385 s**） | **6.362 s**（启动起 **7.109 s**） | 从 **~93.9 s** 降至 **5.68–6.36 s（~15–16.5× 提速）** |
| 核验前可立即清理（SAFE） | **368 项 · 4.76 GB**（默认勾选 334 项 · **4.75 GB**） | **368 项 · 4.76 GB**（默认勾选 334 项 · **4.75 GB**） | 无需等待 88 s 即可清理全部常规缓存/日志 |
| 核验前锁定等待（FUZZY） | **412 项 · 5.47 GB**（锁定不可选） | **412 项 · 5.47 GB**（锁定不可选） | 项目缓存/启发式目录严格等待 Mole 核验 |
| 后台 Mole 核验完成（`mole_verify_complete`） | **88.18 s**（总 93.88 s）：核验通过 **678 项 · 8.84 GB**，锁定 102 项（超时项目根） | *(测至按钮启用即止)* | 仅 1 条 `.npm/_logs/*-debug-0.log` 因 88 s 期间被 npm 自行轮转消失触发 `safe_classification_disagreement` 诊断并自动锁定（0 规则误判） |
