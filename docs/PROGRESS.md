# MoleGUI 开发进度记录

> 注：早期阶段（p1–p17）的内部开发日志已于发布前整理提交 `c98fef8` 中归档至 Git 历史；本文档从 Stage p18 起继续记录后续阶段的设计与验证。

---

## Stage p18：内置 Mole 运行时（解析器、隔离属性准备、偏好设置 UI 与合规致谢）

### 1. 设计与实现概览

- **运行时解析器（`Sources/MoleCore/Runner/MoleBinaryLocator.swift`）**：
  - 新增 `MoleRuntimeSource`（`custom` / `bundled` / `system`）、`MoleRuntimePreference`（`automatic` / `bundled` / `system` / `custom`）与 `MoleRuntimeResolution`（`path`、`source`、`fellBackFrom`）。
  - `MoleBinaryLocator.resolve(preference:customPath:bundledDirectory:systemCandidates:pathEnv:disableSystem:fileManager:)` 全部依赖可注入，纯函数且不依赖 AppKit。
  - **自动优先级**：非空且可执行的自定义路径 > 内置运行时（`Contents/Resources/mole/mo`，需满足必需文件与可执行权限校验）> 系统版（`/opt/homebrew/bin/mo`、`/usr/local/bin/mo`、`~/.local/bin/mo` 及 `PATH`）。
  - 显式选择 `bundled` / `system` / `custom` 时优先仅解析目标来源；不可用时自动按上述顺序回退并记录 `fellBackFrom`，供设置页橙色告警。
  - **配置迁移**：新增 `MoleGUI.moleRuntimePreference`（默认 `automatic`）；对老版本已填写 `MoleGUI.customMolePath` 且尚未写入偏好键的用户，自动迁移为 `.custom`，保留原有行为；同时若在 `.automatic` 模式下保留了自定义路径，仍按 `custom > bundled > system` 生效。
  - 新增隐藏启动参数 `--no-system-mole`（`LaunchOptions.noSystemMole`），禁用系统来源并在运行子进程时将 `PATH` 收敛为 `/usr/bin:/bin:/usr/sbin:/sbin`，便于在已安装 Homebrew 的开发机上验证“无 Homebrew 环境开箱即用”。

- **内置运行时准备与隔离属性（Quarantine）发现（`Sources/MoleCore/Runner/BundledMoleRuntime.swift`）**：
  - **实机隔离属性问题**：通过浏览器下载发布 zip 后，macOS 会给应用包内所有文件打上 `com.apple.quarantine` 扩展属性；当 MoleGUI 启动内置 `mo` 并间接运行带隔离属性的 Mach-O 辅助程序（`bin/analyze-go`、`bin/status-go`）时，Gatekeeper 会弹出“Apple 无法验证 analyze-go…”弹窗并阻塞子进程；清除该属性后可立即无阻塞运行。此外，若用户直接从 `~/Downloads` 打开未移动的隔离应用，macOS 会以只读 AppTranslocation 路径挂载应用包，导致就地 `removexattr` 失败。
  - **处理策略**：`BundledMoleRuntime.prepare(...)` 在非主线程执行、幂等、线程安全并缓存结果，`AppState.refreshBinaryInfo()` 在首次 `--version` 前先行 `await`：
    1. 校验 `Bundle.main.resourceURL/mole` 是否包含必需文件（`mo`、`mole`、`lib/core/common.sh`、`bin/analyze-go`、`bin/status-go`），缺失则标记为不可用。
    2. 通过 `getxattr` / `removexattr`（`XATTR_NOFOLLOW`）配合 `FileManager` 遍历检查是否存在 `com.apple.quarantine`；如存在则优先就地递归清除并复检。
    3. 若就地清除后仍有残留（只读卷 / AppTranslocation），则将整个运行时复制到 `~/Library/Application Support/MoleGUI/mole-runtime/<VERSION>-<CFBundleVersion>/`（缺失 `.ready` 标记或校验失败时仅重建该目标子目录，绝不删除任何其他文件），在副本上清除隔离属性、补齐 `mo`/`mole`/`bin/*` 可执行权限（`0755`）并写入 `.ready` 标记后启用副本。
  - 同步解析 `VERSION` 与 `SOURCE.txt`（`BundledMoleMetadata`），提取版本号、许可证路径与精确上游源码标签链接（`https://github.com/tw93/Mole/tree/V<VERSION>`）。

- **禁止内置运行时自更新（`Sources/MoleCore/Runner/MoleRunner.swift`）**：
  - `LiveMoleRunner` 暴露 `resolution()` 并保留 `binaryPath()` 兼容。
  - 当解析来源为 `.bundled` 时，`LiveMoleRunner.run` 拦截 `update`、`remove`、`touchid` 子命令并抛出 `MoleRunnerError.blockedForBundledRuntime`（中文提示：`内置的 Mole 随 MoleGUI 一起更新，请升级 MoleGUI`）；界面不提供任何更新入口。

- **界面更新（`MoleGUIApp`）**：
  - **设置 →「Mole CLI 配置」卡片（`SettingsView.swift`）**：新增 `自动 / 内置 / Homebrew·系统 / 自定义` 分段控制器、版本胶囊旁的来源徽标（`内置` / `Homebrew` / `自定义`）、当前解析路径、内置版说明“随 MoleGUI 发布，更新请升级 MoleGUI”、回退橙色提示、各来源可用性与异步探测版本号列表（后台探测并缓存，不阻塞 UI）；自定义路径输入框仅在选中「自定义」时展示；底部新增「Mole 许可证与源码」（`NSWorkspace` 打开 `Resources/mole/LICENSE`）与精确源码标签跳转按钮（`V1.75.0`）。
  - **侧栏底部（`Components.swift`）**：当来源为内置时在 `Mole <version>` 右侧显示紧凑的 `内置` 胶囊标记。
  - **缺失引导页（`MoleMissingView.swift`）**：仅在内置、系统与自定义均不可用时展示，更新文案说明内置运行时缺失（应用包损坏请重新下载，或开发者构建请先运行 `./Scripts/fetch-mole.sh` 再运行 `./Scripts/build.sh`）以及 `brew install mole` 备选方案，保留用户主动触发的 Homebrew 安装按钮。

### 2. 如何升级内置的固定版本 Mole

升级内置 Mole 时无需修改 Swift 代码，只需更新固定版本配置并重新拉取构建：
1. 编辑 `Scripts/mole-runtime.env`，更新：
   - `MOLE_VERSION`（例如 `"1.76.0"`）
   - `MOLE_TAG`（例如 `"V1.76.0"`）
   - `MOLE_SRC_SHA256`（对应 `https://github.com/tw93/Mole/archive/refs/tags/<MOLE_TAG>.tar.gz` 的 SHA-256）
   - `MOLE_BIN_ARM64_SHA256`（对应 `https://github.com/tw93/Mole/releases/download/<MOLE_TAG>/binaries-darwin-arm64.tar.gz` 的 SHA-256）
2. 运行 `./Scripts/fetch-mole.sh --force` 验证并刷新 `vendor/mole-runtime/`（自动重新生成 `VERSION` 与 `SOURCE.txt`）。
3. 运行 `./Scripts/build.sh Debug`（或 `Release`）与 `./Scripts/verify-bundle.sh` 验证签名及在隔离 `PATH` 下的运行结果，并同步更新 `README.md` 与 `THIRD_PARTY_NOTICES.md` 中的版本号与校验和。

### 3. 测试与实机验收

- **单元测试（`./Scripts/test.sh`）**：全部 **127/127** 通过（原有 117 项 + `BundledMoleRuntimeTests` 新增 10 项，仅使用隔离临时目录与假脚本，0 Swift 警告），覆盖：
  - 解析器优先级（`custom > bundled > system`、`PATH` 查找）、显式偏好与 `fellBackFrom` 回退记录、不可执行内置被忽略、全不可用返回 `nil`、`--no-system-mole` 禁用系统来源、老版本 `customMolePath` 偏好迁移；
  - `BundledMoleRuntime.prepare` 就地移除 `com.apple.quarantine`（`setxattr` 注入）与幂等缓存、就地移除失败时复制到 `Application Support/MoleGUI/mole-runtime/<VERSION>-<BUILD>/` 与 `.ready` 重建保护、缺失辅助二进制返回不可用；
  - 内置来源拦截 `update`/`remove`/`touchid` 抛出 `blockedForBundledRuntime`；
  - `VERSION` 与 `SOURCE.txt` 解析与回退。
- **构建与包校验（仅 Debug，未触碰或终止用户正在运行的 Release `MoleGUI`）**：
  - `./Scripts/build.sh Debug` 0 warnings / 0 errors，输出 `build/Debug/MoleGUI.app`（内置 `Contents/Resources/mole`，ad-hoc 签名严格校验通过）。
  - `./Scripts/verify-bundle.sh build/Debug/MoleGUI.app` 通过（在 `PATH=/usr/bin:/bin:/usr/sbin:/sbin` 隔离环境下通过 `--version`、`status --json` 与临时目录 `analyze --json`）；另实测隔离 `PATH` 下内置 `mo clean --dry-run` 只读预览正常输出。
- **实机布局与红绿灯审计及截图**：
  - 使用 Debug 应用执行 `--no-system-mole -MoleGUIP18AuditDir ~/Scratch/mole-gui-shots`，`P18_AUDIT_PASSED`（`1180×760` 与 `1100×640` 窗口下 0 布局/红绿灯违规，自动解析内置 `1.75.0`，`--no-system-mole` 下系统项禁选并正确触发回退警告）。
  - 验收截图已保存并人工核验于 `~/Scratch/mole-gui-shots/p18_*.png`（含深色/浅色内置态、回退告警态、自定义输入框态及含 Homebrew 双版本探测态）。

---

## Stage p19：接入 Sparkle 2 应用内自动更新

### 1. 设计与实现概览

- **更新服务封装（`Sources/MoleGUIApp/Services/UpdaterService.swift`）**：
  - 使用 `@preconcurrency import Sparkle` 与 `@MainActor @Observable final class UpdaterService` 封装 `SPUStandardUpdaterController(startingUpdater: true, updaterDelegate:, userDriverDelegate: nil)`，在 Swift 6.0 严格并发（含 Xcode 16.4 CI）下 0 警告编译通过。
  - 通过独立强持有的 `@MainActor` 代理 `MoleUpdaterDelegateProxy` 实现 `SPUUpdaterDelegate`（避免 `SPUStandardUpdaterController` 弱引用导致代理释放），并通过 KVO（`NSKeyValueObservation`）在主线程同步 `canCheckForUpdates`、`automaticallyChecksForUpdates`、`automaticallyDownloadsUpdates` 与 `lastUpdateCheckDate`，同时暴露 `currentVersion`（`CFBundleShortVersionString`）、`buildNumber`（`CFBundleVersion`）与 `checkForUpdates()`。
  - 在 `updaterWillRelaunchApplication(_:)` 回调中触发 `appState.cancelAllTasks()`，确保 Sparkle 准备重启替换应用包前干净终止所有运行中任务与子进程。
  - 保护自定义无标题栏窗口的外观刷新逻辑：`AppState.applyWindowAppearance()` 仅修改 `titleVisibility == .hidden` 且非 `NSPanel` / 非 Sparkle（`SU*`/`SPU*`）的主窗口背景色，确保 Sparkle 原生弹窗与进度框在深浅模式下均正常显示。

- **应用菜单与设置页 UI**：
  - **应用菜单（`Sources/MoleGUIApp/App/MoleGUIApp.swift`）**：在 `CommandGroup(after: .appInfo)` 下新增「检查更新…」（位于「关于 MoleGUI」正下方），独立 `CheckForUpdatesCommandView` 观察 `updaterService.canCheckForUpdates` 并在不可检查时禁用。
  - **设置页「软件更新」卡片（`Sources/MoleGUIApp/Views/SettingsView.swift`）**：沿用 `GlassCard` 与 DESIGN.md 深浅配色，放置于「界面外观」卡片下方、紧邻「Mole CLI 配置」：
    - 顶部展示标题、自动检查状态胶囊（`每日自动检查` / `仅手动检查`）与主渐变按钮「立即检查更新」（检查中显示加载态并禁用）；
    - 信息栏展示 `当前版本`（如 `1.1.0（build 86）`）与 `上次检查时间`（本地化中文相对/绝对时间，未检查时显示 `尚未检查`）；
    - 提供「自动检查更新」与「自动下载并安装更新」开关（关闭前者时，后者及文字清晰置灰禁用且保留原偏好值）；`MoleSwitch` 同步补齐 `@Environment(\.isEnabled)` 禁用态视觉反馈；
    - 底部注明「更新通过 EdDSA 签名校验，来源 GitHub Releases」。
  - **纯格式化工具（`Sources/MoleCore/Utilities/UpdateSettingsFormatter.swift`）**：抽离版本文案与上次检查时间格式化函数，便于纯单元测试覆盖。

- **跨更新内置 Mole 运行时保护（`Sources/MoleCore/Runner/BundledMoleRuntime.swift`）**：
  - Sparkle 替换应用包后，新包内含新版本 `Contents/Resources/mole`；在只读/AppTranslocation 回退复制路径下，`BundledMoleRuntime` 按 `~/Library/Application Support/MoleGUI/mole-runtime/<VERSION>-<CFBundleVersion>/` 建目录。
  - 新增单元测试 `testBundledPrepareCreatesFreshFallbackCopyWhenBuildNumberChanges` 验证即便内置 Mole `VERSION` 未变、仅 `CFBundleVersion` 递增（如 `100` → `101`），也会创建全新目录副本并载入新包内容，不会复用旧构建副本。

### 2. Debug 端到端测试钩子（仅 `#if DEBUG` 生效）

在 `Sources/MoleCore/Safety/DebugHookConfig.swift` 与 `Sources/MoleGUIApp/App/LaunchOptions.swift` 中实现，**Release 构建完全编译剔除并无条件忽略**：

- `-MoleGUIFeedURL <url>`：通过 `SPUUpdaterDelegate.feedURLString(for:)` 动态覆盖更新源（仅接受合法 `http`、`https`、`file` URL，配合 `Info.plist` 中的 `NSAllowsLocalNetworking` 支持本地 `http://127.0.0.1:<port>/appcast.xml` 端到端联调）。
- `-MoleGUICheckForUpdatesOnLaunch`：应用启动约 2 秒后自动调用 `updaterService.checkForUpdates()` 弹出交互式检查窗口。
- `-MoleGUICheckForUpdatesInBackgroundOnLaunch`：应用启动约 2 秒后自动调用 `updaterService.checkForUpdatesInBackground()` 触发静默后台检查。
- 自动化截图/布局审计模式（`isAutomatedDebugRun == true`）下通过 `updater(_:mayPerform:)` 拦截非显式触发的后台定时检查，避免无头审计期间向 GitHub 发起多余请求，同时保持 `canCheckForUpdates == true` 与正常按钮状态。

### 3. 发布流程、版本号与签名私钥管理

- **自动发布链路（`.github/workflows/release.yml`）**：
  1. 推送 `vX.Y.Z` tag（需与 `Sources/MoleGUIApp/Resources/Info.plist` 中的 `CFBundleShortVersionString` 一致）；
  2. CI 检出完整 Git 历史（`fetch-depth: 0`），运行 `./Scripts/build.sh Release` 与 `./Scripts/verify-bundle.sh`；
  3. 打包 `MoleGUI-<VERSION>-macos-arm64.zip` 与 `.sha256` 后，从 GitHub Secret `SPARKLE_PRIVATE_KEY` 通过标准输入传给 Sparkle 的 `generate_appcast --ed-key-file -`（私钥绝不落盘或打印）完成 EdDSA 签名并生成 `appcast.xml`；
  4. 将 zip、sha256 与 `appcast.xml` 一并上传至 GitHub Release；客户端从 `https://github.com/wszf/mole-gui/releases/latest/download/appcast.xml` 读取更新。
- **单调递增构建号**：`CFBundleVersion`（`CURRENT_PROJECT_VERSION`）由 `Scripts/build.sh` 自动设为 `git rev-list --count HEAD`（支持 `BUILD_NUMBER` 覆盖），保证每次新提交/发版严格递增，满足 Sparkle 版本比较要求。
- **私钥备份提醒**：EdDSA 私钥同时保存在本机登录钥匙串账号 `molegui-wszf-mole-gui` 中，如需备份请运行：
  ```bash
  build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys --account molegui-wszf-mole-gui -x <备份文件路径>
  ```
  **切勿将私钥文件提交到 Git 仓库。**

### 4. 测试、构建与实机审计验收

- **单元测试（`./Scripts/test.sh`）**：全部 **132/132** 通过（原有 127 项 + `UpdateSettingsTests` 新增 4 项 + `BundledMoleRuntimeTests` 新增 1 项，0 Swift 警告），覆盖版本与上次检查时间中文格式化、Debug 钩子参数解析与 URL 校验、Release 构建无条件忽略更新钩子、以及新构建号触发内置 Mole 回退副本重建。
- **Debug 构建（`./Scripts/build.sh Debug`，未构建或干扰正在运行的 Release 应用）**：0 Swift 警告 / 0 错误，输出 `build/Debug/MoleGUI.app`（`CFBundleVersion=86`，ad-hoc 严格签名通过）。
- **布局与红绿灯审计及截图**：
  - 执行 `./build/Debug/MoleGUI.app/Contents/MacOS/MoleGUI --no-system-mole -MoleGUIP18AuditDir ~/Scratch/mole-gui-shots`，`P18_AUDIT_PASSED`（含新增「软件更新」卡片、`1180×760` 与 `1100×640`、开启与关闭「自动检查更新」状态，0 布局/红绿灯违规），且已验证 `-MoleGUIFeedURL http://127.0.0.1:18999/appcast.xml` 成功覆盖 `updater.feedURL`。
  - 深色、浅色与自动检查关闭态验收截图保存并人工核验于 `~/Scratch/mole-gui-shots/p19_settings_*.png`。

---

## Stage p20：仅使用内置 Mole 引擎（彻底移除引擎选项与系统/自定义回退）

### 1. 背景与决策

用户明确决定 MoleGUI 始终使用应用包内预置的 Mole 运行时（`MoleGUI.app/Contents/Resources/mole`），不再保留自动/内置/Homebrew·系统/自定义等无意义的引擎切换选项、系统探测逻辑与 Homebrew 安装引导。保留 `BundledMoleRuntime` 的隔离属性（`com.apple.quarantine`）就地清除与只读/AppTranslocation 场景下的 `Application Support` 副本回退机制。

### 2. 移除内容与重构详情

- **解析器与执行器精简（`Sources/MoleCore/Runner/MoleBinaryLocator.swift`、`MoleRunner.swift`）**：
  - 删除 `MoleRuntimePreference`、`MoleRuntimeSource`、`MoleRuntimeResolution`、`MoleBinaryInfo`、系统候选路径列表、`PATH` 查找、自定义路径解析、`fellBackFrom` 回退机制、`probeVersion`、`--no-system-mole` / `-MoleGUINoSystemMole` 启动参数以及 `AppState` 中的多候选探测与 `installMoleViaHomebrew()` / `brewInstallLog` / `isInstallingViaBrew` 流程。
  - `MoleBinaryLocator.resolveBundledBinary(bundledDirectory:fileManager:)` 成为唯一解析入口：校验必需脚本与辅助程序存在且可执行后返回 `<preparedBundledDirectory>/mo`，否则返回 `nil`。
  - `LiveMoleRunner` 仅绑定内置目录，并无条件拦截 `update`、`remove`、`touchid` 子命令（`MoleRunnerError.blockedForBundledRuntime`）；`MoleRunnerError.binaryNotFound` 错误文案改为提示内置组件损坏并重新下载 MoleGUI（移除所有 Homebrew 提示）。
  - **仅测试可见的注入点**：在 `LiveMoleRunner` 中保留 `internal init(testExecutableURL:)` 与 `internal init(testBinaryResolver:)`，仅可通过单元测试的 `@testable import MoleCore` 注入假脚本；对 `MoleGUIApp` 目标、界面、UserDefaults、环境变量与 Release 启动参数均不可见且不可达。
- **废弃配置键自动清理**：
  - 新增 `MoleBinaryLocator.clearLegacyRuntimeDefaults(in:)`，并在 `AppState.init` 启动时静默移除 `MoleGUI.customMolePath` 与 `MoleGUI.moleRuntimePreference`（无迁移界面，键不存在时安全无操作）。
- **界面简化（`SettingsView.swift`、`Components.swift`、`MainWindowView.swift`、`MoleMissingView.swift`）**：
  - **设置页**：移除页面右上角「重新检测 Mole」按钮与整张「Mole CLI 配置」卡片（分段选择器、自定义路径输入框、回退警告、多来源可用性表），替换为精简只读「Mole 引擎」信息卡片：展示 `内置 Mole <version> · GPL-3.0`、「随 MoleGUI 一起更新」，以及「许可证」（打开 `Resources/mole/LICENSE`）和「源码（V<VERSION>）」（打开精确上游标签）两个按钮。
  - **侧栏底部**：简化为 `Mole <version>`，去掉多余的「内置」徽标。
  - **内置组件异常页（`MoleMissingView`）**：改写为纯错误恢复页「App 内置组件损坏，请重新下载 MoleGUI」，提供「重新下载 MoleGUI」（打开 `https://github.com/wszf/mole-gui/releases/latest`）与「重试」（重新执行 `BundledMoleRuntime.prepare(forceRefresh: true)`），并将 `BundledMolePreparationResult.unavailableReason` 收纳在默认折叠的「诊断信息」区域，彻底移除 Homebrew 安装命令与按钮。
- **文档更新**：更新 `README.md`，移除所有 `brew install mole` / Homebrew 版 / 自定义路径说明，明确内置 Mole 1.75.0 开箱即用且始终使用，保留 GPL-3.0 许可证与精确源码标签说明；`THIRD_PARTY_NOTICES.md` 已仅描述内置 Mole，无需修改。

### 3. 测试、构建与实机审计验收

- **单元测试（`./Scripts/test.sh`）**：全部 **133/133** 通过（0 Swift 警告），`BundledMoleRuntimeTests` 已转为纯内置语义，覆盖：
  - 内置目录完整且可执行 ⇒ 解析成功；目录缺失 / `mo` 不可执行 / 缺少或不可执行辅助二进制 / 缺少核心脚本 ⇒ 返回 `nil`；
  - `clearLegacyRuntimeDefaults` 清理 `MoleGUI.customMolePath` 与 `MoleGUI.moleRuntimePreference` 且保留其他偏好；
  - `BundledMoleRuntime.prepare` 隔离属性就地清除、幂等缓存、`Application Support` 副本回退与 `CFBundleVersion` 变更重建；
  - `LiveMoleRunner` 拦截 `update` / `remove` / `touchid`、`binaryNotFound` 无 Homebrew 提示、以及 `internal` 测试注入点执行假脚本。
- **Debug 构建与包校验（仅 Debug，未触碰或终止用户运行的 Release `MoleGUI`）**：
  - `./Scripts/build.sh Debug` 0 Swift 警告 / 0 错误，输出 `build/Debug/MoleGUI.app`（`CFBundleVersion=89`）。
  - `./Scripts/verify-bundle.sh build/Debug/MoleGUI.app` 通过（隔离 `PATH` 下内置 Mole 1.75.0 运行正常）。
- **布局审计与截图**：
  - 执行 `./build/Debug/MoleGUI.app/Contents/MacOS/MoleGUI -MoleGUIP20AuditDir ~/Scratch/mole-gui-shots`，`P20_AUDIT_PASSED`（`1180×760` 与 `1100×640` 窗口下 0 布局/红绿灯/运行时违规）。
  - 深色与浅色设置页截图已保存并人工核验于 `~/Scratch/mole-gui-shots/p20_settings_dark.png` 与 `~/Scratch/mole-gui-shots/p20_settings_light.png`。

---

## Stage p21：完全磁盘访问权限（Full Disk Access）检测与引导

### 1. 设计与实现概览

macOS 未提供直接弹窗申请完全磁盘访问权限（TCC Full Disk Access）的系统 API，应用需要通过只读探针检测当前授权状态，并清晰引导用户前往系统设置完成开启。

- **只读权限探针与跳转链（`Sources/MoleCore/Permissions/FullDiskAccessChecker.swift`）**：
  - `FullDiskAccessChecker`（纯 `MoleCore`，无 UI、无副作用、候选路径与探测闭包全可注入）：按优先级依次对以下 TCC 受保护文件执行 `open(path, O_RDONLY)` + 读取 1 字节 + `close`：
    1. `~/Library/Application Support/com.apple.TCC/TCC.db`
    2. `~/Library/Safari/Bookmarks.plist`
    3. `/Library/Application Support/com.apple.TCC/TCC.db`
  - 判定规则：`EPERM` / `EACCES` ⇒ `.denied`；打开并读取 1 字节成功 ⇒ `.granted`；`ENOENT` ⇒ 继续尝试下一个候选；全部缺失 ⇒ `.unknown`（按不打扰策略处理，不弹横幅）。绝不写入文件、不打印任何文件内容、绝不触碰 `/Volumes` 或 `~/.Trash`。
  - **系统设置打开回退链（`FullDiskAccessSettingsTargets`）**：集中维护并可单测验证的 URL 顺序：
    1. `x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles`
    2. `x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles`
    3. `/System/Applications/System Settings.app`（及旧版 `/System/Applications/System Preferences.app` 兜底）
    - `AppState.openFullDiskAccessSettings()` 统一调用该回退链（覆盖概览横幅、设置页、磁盘分析不可读面板、SmartDelete 与清空废纸篓弹窗等所有入口）；新增 `AppState.revealAppInFinder()` 调用 `NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])` 方便拖拽添加 App。

- **状态与持久化（`Sources/MoleCore/Permissions/FullDiskAccessState.swift`、`AppState.swift`）**：
  - `@MainActor @Observable` 的 `FullDiskAccessState` 在应用启动、`NSApplication.didBecomeActiveNotification` 回到前台、进入设置页以及点击「重新检测」时自动刷新状态。
  - 持久化键值（`UserDefaults`）：
    - `MoleGUI.fda.lastGrantedBuild`：最近一次确认已授权时的 `CFBundleVersion`；
    - `MoleGUI.fda.dismissedBuild`：点击「稍后」暂收横幅时的 `CFBundleVersion`（仅对当前构建生效；构建号升级或权限状态发生翻转时自动重新展示）。
  - `needsReauthorizationHint`：当前未授权且存在历史 `lastGrantedBuild`（典型场景：应用更新/重签后 TCC 授权失效）。
  - `shouldShowOverviewBanner`：仅在 `status == .denied` 且当前构建未点击「稍后」时展示（`.unknown` 不打扰）。

- **界面引导（`OverviewView.swift`、`SettingsView.swift`）**：
  - **概览页非阻塞引导横幅**：置于页头下方、Hero 磁盘环上方，不挤压内容且严格保持 p10/p11 窗口与红绿灯不变式；包含橙色盾牌图标、「授予完全磁盘访问权限，扫描更完整」、一句原因说明、主按钮「打开“完全磁盘访问权限”设置」、次按钮「在访达中显示 App」与「稍后」按钮；触发 `needsReauthorizationHint` 时展示醒目的「更新后需要重新授权」提示条。
  - **设置页「权限」卡片（`GlassCard`）**：位于「界面外观」下方，展示「完全磁盘访问」与状态胶囊（`已授权` 绿 / `未授权` 橙 / `未知` 灰）；未授权时展示 3 步精简操作指引、必要时的更新后重新授权提示，以及「打开“完全磁盘访问权限”设置」「在访达中显示 App」「重新检测」按钮；已授权时隐藏步骤，展示平静的绿色确认提示。

### 2. 子进程权限继承与 DEBUG 验证钩子

- **子进程归因说明**：MoleGUI 均通过 `ProcessGroupExecutor`（`posix_spawn`）派生内置 `mo` 子进程，macOS TCC 会将子进程的文件访问归因于负责进程（MoleGUI.app），因此 MoleGUI 获得完全磁盘访问权限后，内置 `mo` 子进程会自动继承该权限。
- **仅 `#if DEBUG` 编译生效的验证参数（Release 无条件忽略）**：
  - `-MoleGUIFDAProbe`：在应用启动时对比进程内 `FullDiskAccessChecker` 与经由 `ProcessGroupExecutor` 启动的只读 1 字节子进程 `/usr/bin/head -c 1 <candidate>`，打印结果后干净退出（不读取或打印文件内容、不触发任何扫描）。本机 Debug 构建实测输出：
    ```text
    FDA_PROBE in_process=denied candidate=/Users/wszf/Library/Safari/Bookmarks.plist
    FDA_PROBE child_process=denied exit_code=1 candidate=/Users/wszf/Library/Safari/Bookmarks.plist match=true
    ```
    （`~/Library/Application Support/com.apple.TCC/TCC.db` 返回 `ENOENT` 后，进程内与子进程均按顺序回退至 `~/Library/Safari/Bookmarks.plist` 并一致返回 `denied`，`match=true`。）
  - `-MoleGUIFDAForceStatus granted|denied|unknown` 与 `-MoleGUIFDAForceLastGrantedBuild <n>`：用于截图和审计模拟不同权限与更新重授权态，且不写入真实 `UserDefaults`。
  - `-MoleGUIP21AuditDir <dir>`：自动审计概览横幅与设置「权限」卡片的深浅色及 `1180×760` / `1100×640` 布局与红绿灯不变式。

### 3. 测试、构建与实机验收

- **单元测试（`./Scripts/test.sh`）**：全部 **145/145** 通过（原有 133 项 + `FullDiskAccessTests` 新增 12 项，0 Swift 警告），覆盖：
  - 探针默认候选顺序与安全边界（不含 `/Volumes` 与 `~/.Trash`）、注入探针的 `granted` / `EPERM` / `EACCES` / `ENOENT` 顺延 / 全缺失 `.unknown` 及临时文件 POSIX 1 字节探测；
  - `FullDiskAccessState` 按构建号暂收横幅、升级构建号重新展示、同构建号权限翻转（`denied → granted → denied` 与 `unknown → denied`）重新展示、跨版本 `needsReauthorizationHint` 与 `.unknown` 不打扰策略；
  - `FullDiskAccessSettingsTargets` URL 回退链顺序与逐级降级逻辑；
  - `DebugHookConfig.parseFDADebugHooks` 仅在 Debug 生效、Release 无条件忽略。
- **Debug 构建（`./Scripts/build.sh Debug`，未构建 Release、未触碰 `/Applications` 或用户正在运行的 Release 应用，未打开系统设置）**：0 Swift 警告 / 0 错误，输出 `build/Debug/MoleGUI.app`（`CFBundleVersion=95`）。
- **实机探针、布局审计与截图验收**：
  - `-MoleGUIFDAProbe` 实测 `in_process=denied` 与 `child_process=denied` 一致（`match=true`）。
  - `-MoleGUIP21AuditDir ~/Scratch/mole-gui-shots` 输出 `P21_AUDIT_PASSED`（0 布局/红绿灯/状态违规），原有 `-MoleGUIP20AuditDir` 回归亦 `P20_AUDIT_PASSED`。
  - 验收截图已保存并人工核验于 `~/Scratch/mole-gui-shots/p19_fda_*.png`（涵盖概览未授权横幅深/浅色、概览更新后重授权横幅、设置权限卡片未授权深/浅色、重授权态与已授权平静态，以及独立 CLI `-MoleGUIFDAForceStatus` / `-MoleGUIFDAForceLastGrantedBuild` 验证截图）。

---

## Stage p23a：原生并行清理预扫核心（MoleCore + 对账工具）

### 1. 设计与实现概览

针对性能审计发现内置 Mole 1.75.0 `mo clean --dry-run` 在本机耗时 87–94 s（99.8% 消耗在 3,916 个 Bash 子进程与测体积后丢弃）的瓶颈，在 `MoleCore` 层实现纯原生 Swift 6 并行清理预扫核心（本阶段仅含 `MoleCore`、单元测试、对账工具与文档，未接入 UI 替换，且**未修改** `vendor/mole-runtime/` 任何文件）：

- **运行时规则加载与内存保护引擎（`Sources/MoleCore/Clean/MoleRuleData.swift`）**：
  - `MoleRuleSource` + `MoleShellArrayParser` 在运行时直接从内置 `Contents/Resources/mole`（或开发态 `vendor/mole-runtime`）解析 `SYSTEM_CRITICAL_BUNDLES`、`APPLE_UNINSTALLABLE_APPS`、`ENDPOINT_SECURITY_BUNDLE_PREFIXES`、`DATA_PROTECTED_BUNDLES`、`DEFAULT_WHITELIST_PATTERNS`、`SAFETY_WHITELIST_PATTERNS`、`MOLE_PURGE_DEFAULT_SEARCH_PATHS`、`MOLE_PURGE_PROJECT_INDICATORS`（零 Shell 执行），并与 `~/.config/mole/whitelist` 合并（对不可读/断链白名单 fail-closed 抛出 `MoleRuleLoadError.unreadableWhitelist`）。
  - `CompiledGlobSet` + `MolePathProtectionEngine` 移植 Mole 保护与白名单判定（含关键系统组件、数据保护、EDR 代理缓存、OrbStack 运行时、共享主目录状态根、Chromium `Service Worker/ScriptCache`、ML 编译模型缓存 `com.apple.e5rt.e5bundlecache` 及 SQLite 判定）。
- **一次性原生进程快照（`Sources/MoleCore/Clean/FastCleanProcessSnapshot.swift`）**：
  - 通过 `proc_listallpids` + `proc_pidpath` + `proc_pidinfo(PROC_PIDT_SHORTBSDINFO)` + `sysctl(KERN_PROCARGS2)` + `NSWorkspace.shared.runningApplications` 在扫描开始时一次采样全部进程（~70 ms、0 子进程），使用预小写 UTF-8 `memmem` 在**测体积之前**跳过运行中应用与活跃 `SingletonLock`；并以 `hasCompleteOpenHandleVisibility`（`geteuid() == 0`）镜像 Mole 非特权 `lsof` fail-closed 语义。
- **原生并行体积测量（`Sources/MoleCore/Clean/FastCleanSizer.swift`）**：
  - 通过 `getattrlistbulk(2)` + `FSOPT_ATTR_CMN_EXTENDED` 内联请求 `ATTR_CMNEXT_PRIVATESIZE`（零逐文件 `getattrlist` 系统调用），支持 `.apfsPrivateSize`（默认，精确排除 APFS 克隆共享块）与 `.allocatedBlocks` 双模式，并内置 `getfsstat(MNT_NOWAIT)` 同设备挂载点隔离、硬链接去重、单目标超时、协作式取消与 `MacOSBulkDirReader` 回退。
- **目标枚举与并行项目缓存扫描（`Sources/MoleCore/Clean/FastCleanTargets.swift`）**：
  - 按 Mole 源码（均标注 `vendor/mole-runtime/<file>:<line>`）移植全部写入 `clean-list.txt` 的 12 个章节；跳过不写入 `clean-list.txt` 的 `Large files`、`Project artifacts` 与 Homebrew CLI；对项目缓存目录采用 12 并发 work-stealing `opendir`/`readdir`（云盘根按需检测 `SF_DATALESS`）+ 并行嵌套 `.git` 检查 + 批量 `git ls-files -z` 已追踪文件排除。
- **流式扫描与账本复用（`Sources/MoleCore/Clean/FastCleanScanner.swift`、`CleanListParser.swift`）**：
  - 提供 `scan()` 与可取消 `scanStream() -> AsyncThrowingStream<FastCleanScanEvent, Error>`，按章节完成即时推送局部 `CleanSnapshot`，最终按 Mole 规范章节顺序以 `(dev, ino)` 去重并计算 `coveredBy`，经 `CleanListParser.buildSnapshot` 产出与 `CleanSelectionModel` / `CleanPathValidator` 100% 兼容的数据模型。
- **对账工具与设计文档**：
  - 新增 `Scripts/clean-parity-harness.swift` 与 `Scripts/clean-parity.sh`（只读同环境双跑对比并产出统计），补充设计文档 `docs/clean-fast-scanner.md`。

### 2. 实机基准、对账与测试验收

- **本机同环境双跑对账（`./Scripts/clean-parity.sh --mole-runs 2 --fast-runs 3 --size-mode apfs`）**：
  - **内置 Mole 1.75.0**：86.789 s / 87.265 s（平均 **87.027 s**；p22 冷启 94.36 s）。
  - **`FastCleanScanner`（默认 `.apfsPrivateSize`）**：冷启 **6.512 s**，热启 4.409 s / 4.441 s（平均 **4.425 s → 19.7× 提速**），首批结果 **0.120–0.143 s**。
  - **`FastCleanScanner`（可选 `.allocatedBlocks`）**：3.203 s / 3.056 s / 3.269 s（热启均 **3.163 s → 27.5× 提速**）。
  - **一致性**：613 个共有主条目中 **0** 处章节不一致；非项目缓存类别 `only-in-new` 为 **0**；178 个项目缓存 `only-in-new` 全部来自 Mole 6 s 超时截断的 4 个根目录（其中 `~/Dropbox` 58、`~/dev_tools` 76、`~/Refs` 32 共 166/166 经 p22 `run1-clean-list.txt` 验证 Mole 本身也会列出，`~/Scratch` 12 项均为未追踪含 `.pyc` 的 `__pycache__`）；`only-in-Mole` 仅 4 项（均为 0 B，为 `NSWorkspace` 拦截运行中 `Bettbox`/`Warp` 等更严格保护）；APFS 克隆目录体积误差 0 MB。
- **单元测试（`./Scripts/test.sh`）**：全部 **155/155** 通过（原有 145 项 + `FastCleanScannerTests` 新增 10 项，0 Swift 警告），覆盖夹具规则解析、内置 `vendor/mole-runtime` 规则加载、保护引擎、用户白名单覆盖与安全合并、断链/不可读白名单 fail-closed、端到端夹具枚举（含 Git 已追踪文件与嵌套 `.git` 保护、`bun` in PATH、`SingletonLock` 与标记门控）、运行中应用先跳后测、硬链接/符号链接/KiB 取整计量、流式推送与 `coveredBy` 去重及协作式取消。
- **Debug 与 Release 构建（未触碰 `/Applications/MoleGUI.app`）**：`./Scripts/build.sh Debug` 与 `./Scripts/build.sh Release` 均 0 Swift 警告 / 0 错误通过并完成 ad-hoc 严格签名校验。

---

## Stage p23b：快速扫描接入应用、缓存快照、Mole 权威安全门控与实机测量

### 1. 实现概览

将 Stage p23a 的原生并行扫描器（`FastCleanScanner`）正式接入 `MoleGUIApp` 的预览与后台重扫链路，同时落地本地快照缓存、后台 Mole 权威安全核验门控及 Swift 外壳并发/增量解析优化（仍保持 `vendor/mole-runtime/` 零修改）：

- **流式预览接入与零位移状态横幅（`CleanStore`、`CleanStore+Selection.swift`、`CleanView.swift`、`CleanSelectionComponents.swift`、`OverviewView.swift`）**：
  - `CleanStore.startDryRunScan` 与清理/撤销后的 `startBackgroundDryRunRescan` 全面切换至 `CleanPreviewCoordinator` + `FastCleanScanner.scanStream()`，分类随扫描完成即时流式呈现在清单中，用户可立即展开、搜索与预勾选；
  - `CleanView` 顶部合并为单一定高状态横幅（内嵌固定 4 pt 进度轨），在「过期缓存刷新 → 流式扫描中 → 后台安全核验中 → 核验完成」切换间无向上内容位移，`OperationPageScrollToken.clean` 在预览态保持稳定避免滚动跳动。
- **版本化本地缓存（`Sources/MoleCore/Clean/CleanPreviewCacheStore.swift`）**：
  - 将上次完成的快速预览快照以版本化 JSON（`schemaVersion = 1`，含 `scannedAt`、`moleRuntimeVersion`、白名单 SHA-256 指纹 `whitelistHash`、`homeDirectory`）原子保存至 `~/Library/Application Support/MoleGUI/clean-preview-cache-v1.json`；
  - 启动/进入清理页命中有效缓存时立即展示，顶部标明「上次扫描于 HH:mm · 正在后台刷新」，所有复选框与清理按钮锁定禁用，待新扫描与核验完成后自动替换；运行时版本、白名单内容变更或白名单不可读/断链时自动失效并清理缓存。
- **权威 Mole 后台安全门控（`Sources/MoleCore/Clean/CleanMoleVerificationGate.swift`、`CleanPreviewCoordinator.swift`）**：
  - 快速预览完成后，在低优先级后台（`.utility`、可随时取消、不阻塞 UI）运行内置 `mo clean --dry-run` 作为权威核验；
  - 默认采用 Fail-Closed 策略：任何未被最新完成的 Mole `clean-list.txt` 列出的条目（含 Mole 6 s 超时跳过的项目根目录，如 `~/Scratch` / `~/Dropbox` / `~/dev_tools` / `~/Refs`）均标记 `.unverifiedByMole`（UI 显示「未经 Mole 核验」徽章与说明），自动取消勾选、禁用并从可执行集合剔除；核验失败或超时则全部锁定并支持一键「重试安全核验」；
  - 「全选 + 永久删除 → `mo clean`」快捷路径收紧为仅当勾选集合与 Mole 权威 `clean-list.txt` 主路径**严格集合相等**时才允许触发，否则一律走 `CleanSelectionExecutor` 逐项复核执行。
- **Swift 外壳优化**：
  - `AppState.loadInitialDataAfterRuntimeReady()` 并行启动 `statusStore.refreshOnce()` 与 `cleanStore.startDryRunScan()`（消除 1.1–5.4 s 串行等待），热启缓存提前在 `bootstrap()` 初期秒出；
  - 新增 `IncrementalCleanTextParser` / `IncrementalCleanTextStreamProcessor`，将 `executeConfirmedClean` 与后台 Mole 干跑的文本解析移出 `@MainActor` 并改为 `O(chunk)` 增量按行解析；
  - 新增 `CachedAppBundleNameResolver`（线程安全、懒加载、60 s TTL），避免在 `@MainActor` 构造配置时扫描 `/Applications` 并在同次扫描的预扫与 Mole 核验间共享结果；
  - 新增 `CleanScanTimingLogger`（`OSSignposter` + 环境变量 `MOLEGUI_CLEAN_TIMING_LOG` 门控 JSONL 记录）。

### 2. 测试、构建、实机耗时与 UI 验收

- **单元测试（`./Scripts/test.sh`）**：全部 **163/163** 通过（原有 155 项 + `CleanFastPreviewAppIntegrationTests` 新增 8 项，0 Swift 警告），覆盖缓存往返/版本与白名单失效/断链 Fail-Closed/缓存不可执行、Mole 分歧与超时锁定/父目录防越权放行/精确匹配 `mo clean` 快捷路径门控、假扫描器+假 Runner 的流式协调器全生命周期与取消/失败重试、增量文本解析器分块一致性及 `CachedAppBundleNameResolver` 缓存命中与失效。
- **构建（未触碰 `/Applications/MoleGUI.app`）**：`./Scripts/build.sh Debug` 与 `./Scripts/build.sh Release` 均 **0 Swift 警告 / 0 错误** 通过并完成 ad-hoc 严格签名校验。
- **实机 Release 测量（`build/Release/MoleGUI.app`，对比 87–94 s 基线）**：
  - **冷启（清缓存，3 轮）**：启动至首批分类可见 **0.771 s / 0.784 s / 0.857 s**（扫描起 **0.148–0.159 s**）；启动至完整快速预览 **6.382 s / 6.425 s / 9.768 s**（扫描起中位 **5.789 s → 15.1× 提速**）；`mo status --json` 与快速扫描并行启动（间隔 0.3 ms）；后台 Mole 权威核验 **88.89 s / 86.89 s**（非阻塞，自动锁定未列出项 13 项）。
  - **热启（缓存命中 598 KB，3 轮）**：启动至缓存首屏可见 **0.787 s / 0.368 s / 0.316 s**（`bootstrap` 起 **20–50 ms**）；新鲜扫描首批分类替换缓存（扫描起 **0.136–0.323 s**）；完整新鲜预扫 **4.524–6.132 s**（均 **5.482 s → 16.0× 提速**）；后台 Mole 权威核验 **87.46 s**（自动锁定未列出项 102 项）。
- **最终代码对账复跑（`./Scripts/clean-parity.sh --mole-runs 2 --fast-runs 3 --size-mode apfs`）**：
  - Mole 基线 88.374 s / 77.685 s（均 83.029 s）→ `FastCleanScanner` 7.357 s / 4.812 s / 4.396 s（热启均 **4.604 s → 18.0× 提速**，首批结果 **0.141–0.172 s**）；共有路径章节不一致 **0**、非项目缓存 `only-in-new` **0**、项目缓存 222 项全部来自 Mole 6 s 超时跳过的 5 个项目根（应用内由权威核验门控自动锁定保护）。
- **UI 截图与布局不变式审计（`-MoleGUIP23AuditDir ~/Scratch/mole-gui-shots`）**：
  - 全部 5 态（流式扫描中、快速完成核验中、核验完成深/浅色、缓存刷新态） live window 布局不变式 **0 违规**（红绿灯可见、标题栏稳定、侧栏不折行、主滚动区零内容位移）；
  - 验收截图保存并人工目检于 `~/Scratch/mole-gui-shots/p20_clean_*.png`。

---

## Stage p24：明确安全项免等 Mole 核验即时可清理（分级安全门控）

### 1. 设计与实现概览

在 Stage p23b 的原生快速扫描 + 后台 Mole 权威核验架构之上，落地「明确安全项快速扫描完成即可清理、模糊/启发式项等待 Mole 核验解锁」的分级安全策略（仍保持 `vendor/mole-runtime/` 零修改）：

- **显式规则来源分类（`Sources/MoleCore/Clean/CleanSelectionModels.swift`、`FastCleanTargets.swift`、`FastCleanScanner.swift`、`CleanListParser.swift`）**：
  - 新增 `FastCleanTrustLevel`（`.safe` / `.fuzzy`）与 `FastCleanTargetKind` 穷举白名单（共 10 类 SAFE 固定规则 + 10 类 FUZZY/默认未分类规则），在 `FastCleanTargets` 命中 Mole 规则的瞬间显式赋值（必填参数编译期兜底），未分类项默认 `.unclassified` → `.fuzzy`（Fail-Closed）；
  - 对 `~/Library/Caches/<name>` 与沙盒容器增加 `isAmbiguousReverseDNSCacheName(_:)` 校验，凡不符合反向域名佐证条件（如 `com.foo`、`io.mpv`、`main.kts.compiled.cache`）均归类 `.ambiguousReverseDNSCache`（FUZZY）；
  - 项目缓存遍历（`.projectCacheWalk`）、通用 `Application Support` 启发式遍历（`.appSupportHeuristicWalk`）、按时间扫描文件、`.obsolete` 扩展、废纸篓与系统更新/固件等均严格归类 FUZZY，锁定等待 Mole 核验。
- **分级门控与删除期实时复核（`CleanMoleVerificationGate.swift`、`CleanSelectionModel.swift`、`CleanPreviewCoordinator.swift`、`CleanSelectionExecutor.swift`、`CleanStore+Selection.swift`）**：
  - 过期缓存与快速扫描进行中始终不可清理（`canExecuteSelection == false`、允许集为 `∅`）；
  - 快速扫描完成后、Mole 核验结束前：SAFE 项标记 `.readyBeforeVerification` 并立即可选可清理，FUZZY 项标记 `.pendingVerification`（不可选、不可清理）；
  - 后台 Mole 核验完成后 **Mole 永远优先**：`Fast ∩ Mole` 解锁为 `.verified`，任何未被 Mole 列出的路径（含原判 SAFE 项）均锁定为 `.unverifiedByMole` 并触发 `safe_classification_disagreement` 诊断日志；
  - 「全选 + 永久删除 → `mo clean`」快捷路径仍严格限定仅在 `.verified` 且精确等于 Mole 主列表时启用，核验前一律走逐项执行；
  - `LiveCleanSelectionExecutor` 升级为在**每一项删除前**重新查询 `LiveRunningAppsProvider`（覆盖 `Caches`/`Containers`/`HTTPStorages`/`WebKit`/`Logs`/`Saved Application State`）并复核 `Application Support/<App>/SingletonLock` 活 PID，叠加原有 `CleanPathValidator.validateForExecution`。
- **界面清晰区分与计时扩展（`CleanView.swift`、`CleanSelectionComponents.swift`、`CleanPreviewCoordinator.swift`）**：
  - 状态横幅在核验中展示「可立即清理 N 项 · X GB；M 项等待 Mole 核验」，分组/条目分别显示「可立即清理」绿标与「等待 Mole 核验」锁标，底部「清理所选…」按钮在快速扫描完成后即刻启用；
  - `CleanScanTimingLogger` 扩展 `clean_selection_enabled`（含 `stage`、SAFE/FUZZY 数量与字节）及 `safe_classification_disagreement` 诊断事件；
  - 详细分类白名单表见 `docs/clean-fast-scanner.md` §8。

### 2. 测试、构建、实机测量与截图验收

- **单元测试（`./Scripts/test.sh`）**：全部 **167/167** 通过（新增 4 组覆盖全部 p24 场景的端到端与单元单测，0 Swift 警告，兼容 Xcode 16.4 / Swift 6.0），覆盖 SAFE 核验前可清理、项目/启发式/模糊名锁定直至核验、运行中应用与白名单/受保护项永不可清、过期缓存不可清、逐项删除前验证器+运行中应用实时复核、`mo clean` 快捷路径仅精确核验匹配放行、以及 SAFE 项与 Mole 分歧后自动锁定并记录诊断。
- **构建（未触碰 `/Applications/MoleGUI.app`）**：`./Scripts/build.sh Debug` 与 `./Scripts/build.sh Release` 均 **0 Swift 警告 / 0 错误** 通过并完成 ad-hoc 严格签名。
- **实机 Release 测量（`build/Release/MoleGUI.app`，2 轮只读干跑）**：
  - **到「清理所选」可用耗时**：Run 1（冷启）扫描起 **5.680 s**（启动起 **6.385 s**），Run 2（热启，缓存 0.405 s 秒出）扫描起 **6.362 s**（启动起 **7.109 s**），相比原先等待 88–94 s 核验提速 **15–16.5×**；
  - **可清理规模**：核验前立即可清理 **368 项 · 4.76 GB**（默认已选 334 项 · **4.75 GB**），同时锁定 **412 项 · 5.47 GB** 等待 Mole 核验；Run 1 后台 Mole 核验 88.18 s 完成后可清理扩展至 **678 项 · 8.84 GB**（102 项超时项目根继续锁定；1 条已由 npm 自行轮转消失的 `.npm/_logs/*-debug-0.log` 触发诊断并自动锁定，0 规则误判）。
- **UI 截图与布局不变式审计（`-MoleGUIP24AuditDir ~/Scratch/mole-gui-shots`）**：
  - 深/浅色核验前、展开混合分组、深/浅色核验完成态均通过 live window 布局不变式校验（0 违规、红绿灯可见、侧栏不折行、零向上位移），截图保存于 `~/Scratch/mole-gui-shots/p21_clean_*.png`。
