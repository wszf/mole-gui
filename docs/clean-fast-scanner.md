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
