# MoleGUI

[![CI](https://github.com/wszf/mole-gui/actions/workflows/ci.yml/badge.svg)](https://github.com/wszf/mole-gui/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/wszf/mole-gui)](https://github.com/wszf/mole-gui/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-lightgrey)
![Swift 6](https://img.shields.io/badge/Swift-6-orange)

**MoleGUI** 是 [Mole](https://github.com/tw93/mole)（开源命令行 Mac 清理工具）的原生图形界面，使用 **Swift 6 + SwiftUI** 编写。**内置 Mole 1.75.0，开箱即用，始终运行内置引擎，无需安装 Homebrew。**它把 `mo` 命令的扫描结果做成可以逐项勾选的界面：先预览、再确认，默认移到废纸篓，可以撤销。

> **English summary:** MoleGUI is a native SwiftUI front-end for the [Mole](https://github.com/tw93/mole) CLI, with Mole 1.75.0 bundled unmodified out of the box and always used as the built-in engine. It adds per-item and per-category selection for cleaning, an AppCleaner-style uninstaller, a disk-usage treemap with a persistent SQLite index (inspired by [disktree](https://github.com/huacnlee/disktree)), project purge, installer cleanup, system optimization, live status and history. Everything is preview-first, moves files to the Trash by default and asks for confirmation before any destructive step. Requires macOS 14+ on Apple silicon (no Homebrew required). MoleGUI is MIT licensed; the bundled Mole CLI remains GPL-3.0.

![概览](docs/images/overview.png)

## 功能

- **概览**：磁盘占用环、预计可清理空间、健康评分和各模块的快捷入口。
- **系统清理**：每个分类、子分类和单个文件都有勾选框，支持全选、搜索、按大小/名称排序、只看已勾选。安全的缓存默认勾上，“谨慎”项目默认不勾，白名单里的文件锁定。Mole 本身不能只清理某一项，所以部分勾选时由 MoleGUI 自己把你勾的文件移到废纸篓；全部勾选才交给 `mo clean`。
- **清理进度**：清理在后台运行，有进度环、当前文件、已用/预计时间，可以随时取消。
- **卸载应用**：类似 AppCleaner，扫描应用本体和残留文件（缓存、偏好设置、插件、小组件等），逐项勾选后移到废纸篓，完成后给出结果卡并支持撤销。系统应用和受保护项目不能卸载。
- **SmartDelete**：（默认关闭）检测到你把 `.app` 拖进废纸篓后，提示扫描并清理它的残留文件。
- **磁盘分析**：矩形树图和列表两种视图，支持实际占用/文件大小/文件个数三种统计方式、缩放平移、面包屑、按文件类型着色和筛选；在图上用空格标记要删的项目，在审阅清单里核对后移到废纸篓，也可以清空废纸篓或永久删除（单独确认）。扫描结果存在本地 SQLite 索引里，再次打开时增量更新，可以扫描整块启动盘。
- **项目清理**：查找 `node_modules`、`build`、`target` 等旧的构建产物。
- **安装包**：查找遗留的 `.dmg` / `.pkg` / `.iso` / `.zip`。
- **系统优化**、**系统状态**、**历史记录**、**偏好设置**。

| 磁盘分析（按类型着色） | 本地索引与增量更新 |
|---|---|
| ![磁盘分析](docs/images/disk-analysis.png) | ![索引](docs/images/disk-index.png) |

| 清理进度 | SmartDelete |
|---|---|
| ![清理进度](docs/images/clean-progress.png) | ![SmartDelete](docs/images/smartdelete.png) |

| 系统优化 | 偏好设置 |
|---|---|
| ![优化](docs/images/optimize.png) | ![设置](docs/images/settings.png) |


## 下载

从 [Releases](https://github.com/wszf/mole-gui/releases/latest) 下载：推荐 `MoleGUI-*-macos-arm64.dmg`（打开后把 `MoleGUI.app` 拖进「应用程序」），也可以下载 `MoleGUI-*-macos-arm64.zip` 解压后使用，两者都附有 `.sha256` 校验文件。**内置 Mole 1.75.0 并始终运行内置引擎，开箱即用，无需安装 Homebrew**。发布版使用项目自签名证书签名（同一张证书，更新后系统授权一般会保留）、未经 Apple 公证；第一次打开如果被 Gatekeeper 拦截，可在访达中按住 Control 点击应用并选择「打开」，或执行 `xattr -dr com.apple.quarantine MoleGUI.app`。需要 macOS 14+ 与 Apple silicon。

## 自动更新

从 `1.1.0` 起内置 [Sparkle 2](https://sparkle-project.org/) 应用内自动更新：

- 默认每天自动检查一次 GitHub Releases 上的更新源，所有更新包均经过 EdDSA 签名校验。
- 可随时在应用菜单「MoleGUI → 检查更新…」或「偏好设置 → 软件更新」中手动检查，也可关闭自动检查或开启后台自动下载安装。
- `1.0.0` 版本不包含自动更新模块，需从 Releases 手动下载一次 `1.1.0`，之后即可在应用内自动更新。

## 环境要求

### 直接使用
- macOS 14.0 及以上，Apple silicon（`arm64`）
- 无需 Homebrew：应用包内已内置 Mole 1.75.0（GPL-3.0）并始终作为唯一内置引擎使用，随 MoleGUI 一同更新

### 从源码构建
- macOS 14.0 及以上，Apple silicon（`arm64`）
- Xcode 16+（Swift 6）
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)：`brew install xcodegen`
- 构建脚本会自动下载并校验固定版本的 Mole 运行时（`Scripts/fetch-mole.sh`，SHA-256 校验）并打入应用包；应用仅运行内置组件，若缺失或损坏会提示重新下载。

## 构建与测试

```bash
brew install xcodegen

./Scripts/test.sh            # 单元测试，只使用模拟数据和临时目录，不会删除真实文件
./Scripts/build.sh Release   # 拉取校验内置 Mole、生成 MoleGUI.xcodeproj 并构建，输出 build/Release/MoleGUI.app
open build/Release/MoleGUI.app
```

项目文件由 `project.yml` 生成，不提交 `.xcodeproj`。本地构建默认 ad-hoc 签名（可用环境变量 `SIGN_IDENTITY`/`SIGN_KEYCHAIN` 指定证书），没有 Apple 开发者证书；第一次打开如果被 Gatekeeper 拦截，可以在“系统设置 → 隐私与安全性”里放行。

## 安全模型

1. **先预览、后确认**：扫描只用 `--dry-run` / `--json` / `--list` 等只读模式。
2. **确认弹窗**：所有会删除或修改文件的操作都要确认，默认焦点在“取消”，并写明要执行的内容和预计释放的空间。
3. **默认移到废纸篓**：可以恢复。永久删除和“清空废纸篓”需要单独确认。移到废纸篓后，要清空废纸篓才会真正释放磁盘空间。
4. **受保护路径**：系统路径、`/Volumes` 外接磁盘、用户主目录本身、Apple 系统应用、白名单中的文件都不能被勾选删除；符号链接逃逸会被拦截。
5. **不使用 sudo**：不请求管理员密码。需要管理员权限的项目会交给 Finder 的系统授权弹窗处理。
6. **诚实的数据**：读不到或部分读到的目录会标出来，不会显示成 0 B。

## 权限

- **完全磁盘访问（可选）**：不开也能用，但扫描整块硬盘或 `~/Library` 中受保护的目录时会漏掉一部分，清理预估会偏小。Mole 子进程由 MoleGUI 启动，会自动继承 MoleGUI 的完全磁盘访问权限。
  - **授权路径**：在「概览」顶部提示横幅（可点「稍后」暂收）或「偏好设置 → 权限」卡片中点击**「打开“完全磁盘访问权限”设置」**，打开 MoleGUI 开关；如果列表中没有 MoleGUI，可点击**「在访达中显示 App」**后点 `+` 或直接把应用拖入列表，随后按系统提示「稍后重新打开」或点击「重新检测」。
  - **更新后可能需要重新授权**：macOS 按应用代码签名记录 TCC 授权，应用更新或重新构建后原有授权可能失效；此时 MoleGUI 会提示重新授权，只需在系统设置列表中关闭再重新打开 MoleGUI（或删除后重新添加）即可。
- **访达自动化**：只在卸载需要管理员授权的项目时，用来请求 Finder 把它们移到废纸篓。

## 目录结构

```
Sources/MoleCore      核心逻辑：Mole 命令封装、解析、扫描与索引、清理/卸载执行、安全校验
Sources/MoleGUIApp    SwiftUI 界面
Tests/MoleCoreTests   单元测试（Tests/Fixtures 里是脱敏后的样例数据）
Scripts               构建、测试、图标生成
DESIGN.md             界面设计规范
```

## 致谢

- [Mole](https://github.com/tw93/mole)（tw93，GPL-3.0）：所有清理能力都来自它。MoleGUI 将未修改的 Mole 1.75.0 作为独立的 GPL-3.0 程序随应用包一并分发（仅作为外部子进程调用，不链接其代码）；对应完整源码位于 [https://github.com/tw93/Mole/tree/V1.75.0](https://github.com/tw93/Mole/tree/V1.75.0)，完整许可证与来源说明附于应用包内（`Contents/Resources/mole/LICENSE` 与 `SOURCE.txt`），详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
- [disktree](https://github.com/huacnlee/disktree)（huacnlee，MIT）及其上游 [tobi/disktree](https://github.com/tobi/disktree)（MIT）：磁盘分析里的标记审阅、批量扫描和索引思路参考了它们。详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
- [Sparkle](https://sparkle-project.org/)（MIT）：提供应用内自动更新与 EdDSA 签名校验能力。详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
- [AppCleaner](https://freemacsoft.net/appcleaner/)：卸载流程的交互灵感。

本项目是非官方的第三方图形界面，与 Mole 的作者没有隶属关系。

## 许可证

[MIT](LICENSE) © 2026 wszf
