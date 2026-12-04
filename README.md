# MoleGUI

**MoleGUI** 是开源 macOS 清理工具 [Mole CLI](https://github.com/tw93/mole)（`/opt/homebrew/bin/mo`）的原生 macOS 图形界面，基于 **Swift 6 + SwiftUI** 构建（支持 macOS 14+ / Apple Silicon），让你能够可视化地查看磁盘占用、预览所有可清理项与空间大小、显式确认后再执行清理，并实时观察执行进度与原始日志。

> MoleGUI 使用独立 Bundle ID（`com.wszf.MoleGUI`），与官方闭源版 `/Applications/Mole.app`（`com.tw93.MoleApp`）完全隔离、互不冲突。

## 核心功能

| 模块 | 底层 Mole 命令 | 交互模式 | 说明 |
|---|---|---|---|
| **概览 Overview** | `mo status --json` + `mo clean --dry-run` | 只读预览 | 大号渐变磁盘占用环（>90% 自动警示）、可清理空间总计、健康分、快速入口卡片网格 |
| **系统清理 Clean** | `mo clean --dry-run` → `mo clean` | 预览 + 二次确认执行 | 分节展示缓存/日志/开发工具分类、条目数、十进制大小与风险徽标，支持实时日志与释放前后对比 |
| **磁盘分析 Analyze** | `mo analyze --json [path]` | 只读可视化 | Squarified 矩形树图 + 列表切换、悬停详情、双击下钻与面包屑导航；灰色斜纹诚实标示受限/未测量目录 |
| **卸载应用 Uninstall** | `mo uninstall --list` / `--dry-run <app>` | 预览 + 终端移交 | 展示系统应用图标、体积、来源，支持搜索/排序/残留预览；一键复制命令并打开终端交互确认（默认移至废纸篓） |
| **项目清理 Purge** | `mo purge --dry-run` → `mo purge --yes` | 预览 + 二次确认 / 终端移交 | 扫描项目旧构建产物（`build` / `node_modules` / `.build` 等），支持确认后批量清理或移交终端逐项勾选 |
| **安装包 Installer** | `mo installer --dry-run` | 只读预览 + 终端移交 | 查找下载及缓存目录遗留的 `.dmg` / `.pkg` / `.iso` / `.zip`，支持访达定位或终端交互清理 |
| **系统优化 Optimize** | `mo optimize --dry-run` → `mo optimize` | 预览 + 二次确认执行 | 诊断并刷新 Finder 缩略图、图标缓存、登录项与 LaunchAgents（仅执行用户级维护，跳过 sudo 项） |
| **系统状态 Status** | `mo status --json` | 实时只读轮询（3s） | 健康分、CPU 单核实时柱状图、内存明细、磁盘 I/O、网络接口与代理、电池与功耗、高负载进程 |
| **历史记录 History** | `mo history --json` | 只读查询 | 查看近期扫描/清理会话与文件删除明细，快速定位日志目录 |
| **偏好设置 Settings** | `mo --version` | 本地配置 | 深色（默认推荐）/ 浅色 / 跟随系统外观切换、自定义 `mo` 路径、安全准则说明 |

## 界面预览

- 深色模式与浅色模式实机截图保存在 [`docs/screenshots/`](docs/screenshots/) 目录中。

## 环境要求

- macOS 14.0+（Apple Silicon `arm64`）
- Xcode 16+ / Swift 6
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）
- [Mole CLI](https://github.com/tw93/mole)（`brew install mole`，已验证版本 `1.75.0`）

如果尚未安装 `mo`，启动 MoleGUI 后会自动展示友好的中文引导页，并支持由用户主动点击通过 Homebrew 安装。

## 构建、测试与运行

```bash
# 1. 运行单元测试（使用 MockMoleRunner，绝不触发真实删除）
./Scripts/test.sh

# 2. 构建 Debug 版本（输出至 build/Debug/MoleGUI.app 并自动 ad-hoc 签名）
./Scripts/build.sh Debug

# 3. 构建 Release 版本（输出至 build/Release/MoleGUI.app 并自动 ad-hoc 签名）
./Scripts/build.sh Release

# 4. 启动应用
open build/Release/MoleGUI.app
```

### 调试启动参数（仅 Debug 构建生效）

```bash
# 指定启动页面与外观模式（均仅触发只读/dry-run 预览，绝不执行删除）
open build/Debug/MoleGUI.app --args -MoleGUIPage clean -MoleGUIAppearance dark
open build/Debug/MoleGUI.app --args -MoleGUIPage analyze -MoleGUIAppearance light
open build/Debug/MoleGUI.app --args -MoleGUIPage clean -MoleGUIShowConfirm
```

## 安全说明

1. **先预览、后确认**：所有自动扫描均严格以 `--dry-run` / `--json` / `--list` 只读模式运行，绝不静默删除或修改任何文件。
2. **显式二次确认弹窗**：所有会删除或修改文件的操作都必须经过统一确认 Sheet——默认焦点始终在「取消」，明确展示即将执行的完整 Mole 命令、预计释放空间及删除方式（如 `mo clean` / `mo purge --yes` 为**永久删除，不进废纸篓**）。
3. **无 sudo 提权**：应用不请求管理员密码或 `sudo`，自动跳过需 root 权限的系统级缓存与维护项，也不直接修改 `~/.config/mole` 白名单。
4. **外接磁盘只读保护**：`/Volumes/*` 挂载卷严格只读分析；底层 `PathSafety` 强制拦截 `--external` 及指向 `/Volumes` 的非分析命令，界面同步隐藏/禁用外接卷清理入口。
5. **诚实数据展示**：`mo analyze` 中因权限或系统保护标记为 `partial` / `unavailable` 的目录以灰色斜纹呈现并明确标示「部分测量 / 无法测量」，绝不显示为 `0 B`。
