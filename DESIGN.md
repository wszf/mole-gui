# MoleGUI 设计方向（Design Direction）

> 目标：做一个**有真正设计品质**的原生 macOS 清理工具界面，而不是“给命令行套个壳”。
> 参考来自 Dribbble 的 Mac 清理类设计稿，以及几款口碑较好的原生 Mac 存储工具。
> 本文件是 UI 的权威规范；和实现冲突时以本文件为准。

## 1. 参考（References）

### Dribbble
| 参考 | 链接 | 借鉴点 |
|---|---|---|
| Mac Cleaning app dashboard — Mahrukh Parvez | https://dribbble.com/shots/15707372-Mac-Cleaning-app-dashboard | 深靛蓝底 + 橙/蓝强调色的配色（调色板 `#07031A #1D1B6A #373AAA #575466 #848AC2 #ABA4BC #E4E9F5 #E24C35`）；暗色清理仪表盘的整体氛围 |
| Gradient Ring — Flow | https://dribbble.com/shots/14446678-Gradient-Ring | 蓝→青渐变圆环的画法：圆头端点、柔和外发光、环内大数字 |
| Dashboard - Cloud Storage | https://dribbble.com/shots/14396043-Dashboard-Cloud-Storage | 存储类仪表盘的卡片网格、侧边栏导航、用量条 |
| Storage Cleaner Dark（Dribbble “iCloud” 标签页内） | https://dribbble.com/tags/icloud | 暗色清理器：大号环形进度 + 分类列表 |
| Cleaner — heartbeat Team（Dribbble “mac os dashboard” 搜索内） | https://dribbble.com/search/mac-os-dashboard | 清理结果页的庆祝感（大数字“已释放”） |
| CleanMyMac X UI Refresh / Space Lens Illustration — MacPaw | https://dribbble.com/tags/cleanmymac | 每个模块用不同渐变背景区分；超椭圆（squircle）图标；空间透镜（treemap/sunburst） |
| Mac UI 标签 | https://dribbble.com/tags/mac-ui | macOS 窗口比例、工具栏、侧栏质感 |

> 注：Dribbble 页面拒绝了自动抓取，以上链接来自搜索结果，具体画面以链接页面为准。下面的规范把这些参考转成了可执行的设计决定。

### 原生 Mac 存储工具（产品层面的补充参考）
- DiskFox（https://diskfox.app/releases）：首页=磁盘占用环（中间显示可用空间）+ 旁边“可清理 X”+ 一个“查看”按钮；下面是快速清理卡片；**同一页面的数字必须互相一致**；未测量的空间用灰色斜纹表示。
- DiskMapper（https://diskmapper.app/）：sunburst / treemap 两种可视化切换，面包屑下钻，最大文件面板，权限不足时诚实提示。
- DiskTree（https://github.com/huacnlee/disktree，MIT）：磁盘分析中的空格键标记删除、父目录合并子项去重、待删除审核清单与废纸篓安全移除、折叠面包屑、80 项列表分页、路径分类着色与图例筛选，以及有界内存 SQLite 持久化磁盘索引与增量更新思路。
- Sector（https://github.com/kewldan/sector）：macOS 26 Liquid Glass 外观、spring 动画、尊重“减弱动态效果”。
- DustPan（https://github.com/marvelousempire/dustpan）：侧栏分类带迷你安全等级环；右侧实时活动日志。
- CleanMyMac X 设计复盘（https://www.uisdc.com/cleanmymac-x-design）：每个模块不同渐变、半透明大图标配动画。

## 2. 整体布局

- 窗口：默认 1180×760，最小 1000×660。原生标题栏（透明/与内容融合），traffic lights 保留。
- `NavigationSplitView` 两栏：
  - **侧栏**（220pt，可折叠，`.sidebar` 材质 + 轻微 vibrancy）：顶部 App 标识（超椭圆 Mole 图标 + “Mole 清理”）；导航项：概览、清理、卸载应用、磁盘分析、项目清理、安装包、系统优化、系统状态、历史记录；底部固定一个**迷你磁盘环**（显示可用空间，>90% 变橙红）+ Mole 版本号。
  - **内容区**：每个页面顶部是大标题 + 副标题（一句解释），右上角主操作按钮（扫描 / 重新扫描）。
- 内容区用**卡片网格**组织：每组信息一张卡片（圆角 16–20pt 连续圆角，细 1px 描边 + 柔和阴影）。

## 3. 配色（Design tokens）

以 Dribbble “Mac Cleaning app dashboard” 的调色板为基础：

| Token | 深色模式 | 浅色模式 | 用途 |
|---|---|---|---|
| `bg.base` | `#07031A` | `#F4F6FB` | 窗口底色（深色带极淡的靛蓝渐变） |
| `bg.card` | `#12103A` 80% + 材质 | `#FFFFFF` | 卡片 |
| `accent.primary` 渐变 | `#373AAA → #6C63FF` | `#373AAA → #5B54E6` | 主按钮、主环 |
| `accent.cyan` | `#3DD6F5` | `#1FB8D9` | 渐变环第二色、图表 |
| `accent.orange` | `#E24C35` | `#E24C35` | 警告、空间不足（>90%）、危险操作 |
| `text.primary` | `#E4E9F5` | `#14122B` | 主文字 |
| `text.secondary` | `#ABA4BC` | `#575466` | 次要文字 |
| `safe` / `review` / `caution` | 绿 `#34C759` / 琥珀 `#FFB020` / 红 `#E24C35` | 同 | 安全等级徽标 |

- 深色为默认推荐外观，同时完整支持浅色和“跟随系统”。
- 图表分类色：一组 8 色的和谐调色（靛蓝、紫、青、薄荷、琥珀、橙、粉、灰），在深浅模式下都保证对比度。

## 4. 核心视觉

### 4.1 概览页 Hero：大磁盘占用环
- 左侧一个 **大渐变圆环**（直径约 260–300pt，线宽 22–26pt，圆头端点）：
  - 底环为低透明度灰；已用部分用 `accent.primary → accent.cyan` 的角向渐变；占用 >90% 时渐变过渡到橙色/红色。
  - 环中间：**可用空间大数字**（SF Pro Rounded，56–64pt，等宽数字 `.monospacedDigit()`）+ “可用 / 共 926 GB”。
  - 出现时圆环从 0 动画扫到实际比例（spring，约 0.8s）。
- 右侧：**“可清理 X GB”** 大卡片 + 主按钮“查看可清理项”（只打开预览，不删除）。下面是健康分（来自 `mo status --json` 的 `health_score`）和一句状态说明。
- 下方：快速清理卡片网格（用户缓存、日志、开发者缓存、项目构建产物、安装包……每张卡片：图标、名称、大小、安全等级、进入预览）。

### 4.2 磁盘分析页：Treemap
- 用 `mo analyze --json [path]` 数据画 **squarified treemap**，块大小=占用；顶层块用分类色 + 轻微渐变 + 内描边；悬停高亮并显示 tooltip（名称、路径、大小、占比）。
- 双击下钻，顶部面包屑返回；可切换“矩形树图 / 列表”。
- `scan_status` 为 `partial`/`unavailable` 的条目用**灰色斜纹**并标注“部分测量 / 无法测量”，不能显示成 0。
- 外接磁盘 `/Volumes/*`：**只读分析**，界面上不提供任何删除入口。

### 4.3 清理页
- 左侧/上方：按 Mole 的分节（User essentials、App caches、Browsers、Developer tools…）分组的卡片列表，每项：名称、条目数、大小、风险等级徽标。
- 顶部一条**醒目的“预览模式”横幅**：“当前为预览，不会删除任何文件”。
- 底部固定操作栏：已选/可释放总计 + “开始清理…” 按钮（进入确认对话框）。

### 4.4 确认对话框（所有删除操作共用）
- 原生 sheet：标题“确认清理？”；列出将要执行的 Mole 命令（如 `mo clean`）和预计释放空间、涉及分类；醒目说明 `mo clean` 为**永久删除**（不进废纸篓）。
- 默认焦点在“取消”；确认按钮为红色破坏性样式，文案如“确认清理 X GB”。

### 4.5 进度与日志
- 执行时：环形/线性进度（不确定进度用流动渐变），实时滚动日志（等宽字体，深色“终端卡片”），可展开/收起。
- 完成页：大数字“已释放 X GB” + 前后可用空间对比，轻微庆祝动画（尊重减弱动态效果）。

## 5. 字体与图标
- 字体：SF Pro / SF Pro Rounded（大数字用 Rounded），数字一律 `.monospacedDigit()`。
- 图标：SF Symbols（层级渲染 / 多色），侧栏图标放在小的超椭圆渐变底上。
- 文件大小用十进制单位（GB/MB），与 Finder 一致。

## 6. 动效
- 页面切换：淡入 + 轻微位移（200–300ms）。
- 卡片悬停：上浮 2pt + 阴影加深（150ms）。
- 圆环/进度条：spring 动画；扫描中：环上有流动高光。
- 遵循系统“减弱动态效果”（`accessibilityReduceMotion`）时关闭非必要动画。

## 7. 质量底线
- 不允许出现默认 List 灰底 + 纯文字按钮的“原型感”界面。
- 深色与浅色都要截图检查；中文文案不能截断、不能溢出。
- 同一页面里的数字（环、卡片、总计）必须一致，来自同一份数据。
