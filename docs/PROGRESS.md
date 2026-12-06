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
