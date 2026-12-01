# LuxLink 全面液态玻璃（macOS 26+ Liquid Glass）UI 重构设计文档

**日期**：2026-12-01  
**状态**：待评审确认（Draft for Builder Check & User Approval）  
**目标平台**：macOS 26.0+（Apple Silicon arm64，原生 Liquid Glass SDK）

---

## 1. 意图与设计目标（Intent & Goals）

将 LuxLink 的全部用户界面组件按照苹果 macOS 26+ 最新人机界面规范（Liquid Glass / Tahoe HIG）进行全面重构，使这款双屏亮度联动与硬件控制工具在视觉材质、层级结构、空间几何和交互触感上与最新 macOS 原生系统设置及控制中心保持一致。

### 核心目标
1. **严格分层**：将「液态玻璃（Liquid Glass）」聚焦在悬浮导航层、工具栏集群、控制中心微件交互与系统级浮窗（OSD / 遮罩浮钮），滚动内容层保持清爽、高对比度的系统分组卡片与同心圆角。
2. **全表面覆盖**：完整重构 LuxLink 现有的四大视觉载体：
   - 独立「主设置」窗口（窗口容器、侧边栏、工具栏、6 个功能分区与校准曲线）
   - 菜单栏弹出面板（顶栏、底部条及全部 10 个可定制微件）
   - 双屏顶部亮度提示条（OSD 胶囊）
   - 软件黑屏与清洁遮罩的恢复浮钮
3. **保留全部既有能力**：100% 保留现有的双屏校准算法、DDC/CI 控制、10 个状态栏组件的开关与排序持久化、5 语言本地化体系、CLI 命令及零权限快捷键，不破坏任何持久化数据与业务模型。

### 非目标（Non-goals）
- 不修改底层 DDC/CI 通信协议（`DDCProtocol` / `DDCController`）、Gamma 计算公式、校准曲线插值算法、快捷键监听或 CLI 协议。
- 不修改 `MenuBarConfiguration`、`CalibrationPoint`、`DisplayPreset`、`BrightnessSchedule` 的编码格式，确保已有用户配置无需迁移即可加载。
- 不新增独立于现有功能之外的业务模块（如多外接屏独立通道调度等后端架构变更）。

### 反目标（Anti-goals）
- **禁止“全域堆玻璃”**：不得把主设置滚动列表里的静态参数卡片全部套用 `.glassEffect()`，防止多层折射叠穿造成对比度劣化、图表折线模糊和滚动掉帧。
- **禁止硬编码破坏明暗适应**：不得使用写死的浅色/深色边框或纯白底色，所有玻璃染色、分割线和轨道色均需自适应系统浅色/深色模式、动态壁纸及系统强调色。

---

## 2. 方案对比与选型（Approaches）

| 方案 | 架构描述 | 权衡与取舍 | 结论 |
|---|---|---|---|
| **方案一：苹果原生态分层重构（System Settings + Control Center 范式）** | 部署基线升级至 macOS 26.0+；主设置采用透明标题栏、全高悬浮液态玻璃侧边栏、原生玻璃 `.toolbar`（取代底部固定 `.bar`）、软滚动边缘过渡、同心圆角分组内容卡；状态栏弹出面板按 Control Center 瓷砖/滑块重排；OSD 与黑屏浮钮改用原生 `NSGlassEffectView`。 | 视觉与交互最贴近 macOS 26+ 原生应用，玻璃层与内容层职责清晰、可读性与性能最佳，代码无兼容包袱；代价是放弃对 macOS 14/15 的运行兼容。 | **已选定**（用户明确选择方案 1） |
| 方案二：全域玻璃卡片流 + 保留底部操作栏 | 所有设置卡片与曲线容器也包裹在玻璃容器中，保留底部保存/扫描栏（改为底部悬浮玻璃条）。 | 玻璃感最浓、保留了底部按钮习惯；但违背 Apple HIG“不在滚动内容卡大面积叠玻璃”的原则，图表与文字对比度受背景影响大，GPU 合成开销高。 | 放弃 |
| 方案三：双轨兼容版重构 | 界面按方案一重构，但通过 `#available(macOS 26, *)` + 旧版 `.regularMaterial` / `NSVisualEffectView` 回退维持 `macOS 14.0` 部署目标。 | 兼顾旧系统运行；但需维护双套样式代码与条件分支，且在较老 SDK 下无法直接编译新 API，旧系统体验也无法真正统一。 | 放弃 |

---

## 3. 平台基准与工程配置变更

由于全面采用 macOS 26+ 原生 Liquid Glass API（`glassEffect`、`GlassEffectContainer`、`GlassButtonStyle`、`ConcentricRectangle`、`scrollEdgeEffectStyle`、`ToolbarSpacer`、`NSGlassEffectView`、`NSBezelStyle.glass`），需同步更新部署目标与工程配置：

1. **`project.yml`**：`deploymentTarget.macOS` 与 `MACOSX_DEPLOYMENT_TARGET` 从 `"14.0"` 升级为 `"26.0"`。
2. **`LuxLink/App/Info.plist`**：`LSMinimumSystemVersion` 从 `14.0` 升级为 `26.0`。
3. **`Scripts/build_and_install.sh`**：`swiftc` 参数 `-target arm64-apple-macosx14.0` 更新为 `-target arm64-apple-macosx26.0`。
4. **`Package.swift`**：`// swift-tools-version: 6.2`，`platforms` 更新为 `[.macOS(.v26)]`（使纳入 `LuxLinkCore` 的 `BrightnessOSDController` 与 `DisplayVisualController` 可直接使用 macOS 26 AppKit API，无需散落 `@available`）。
5. **`.github/workflows/release.yml` 与文档**：
   - `README.md` / `README.en.md` 系统要求更新为 **macOS 26 Tahoe 或更高版本**。
   - `.github/workflows/release.yml` 现有 `runs-on: macos-15` 无法提供 macOS 26 SDK，需更新为 `macos-26`（若 GitHub Actions 尚无对应标签，则在设计中明确标记需在具备 macOS 26 SDK / Xcode 26 的环境构建发布包）。

---

## 4. 统一设计系统（Design System）

新建 `LuxLink/Views/DesignSystem/LuxDesignSystem.swift`，集中沉淀视觉令牌与复用组件，避免视图间重复散落圆角、边距与材质定义。

### 4.1 几何与层级原则
- **同心圆角（Concentric Geometry）**：
  - 主设置区块卡片外容器圆角基数 `16pt`（使用 `RoundedRectangle(cornerRadius: 16, style: .continuous)` 配合 `.containerShape(.rect(cornerRadius: 16, style: .continuous))`，内部嵌入式子行/网格卡片使用 `ConcentricRectangle(corners: .concentric(minimum: .fixed(10)), isUniform: true)`），让容器与内部高亮行天然保持同心距。
  - 状态栏弹出微件卡片圆角 `14pt`，内部按钮/标签胶囊使用 `.capsule` 或同心圆角 `9pt`–`10pt`。
- **双层材质分工**：
  - **导航与悬浮控制层（Liquid Glass）**：窗口侧边栏、窗口工具栏按钮集群、状态栏控制中心瓷砖/胶囊按钮组、步进圆钮集群、OSD 浮窗、黑屏恢复浮钮。
  - **数据与表单内容层（Crisp Semantic Surface）**：主设置分组卡底色采用自适应语义填充 `Color(nsColor: .controlBackgroundColor).opacity(0.55)`（暗/亮模式自动调整）并辅以 `0.5pt` `Color.primary.opacity(0.08)` 描边；内部子项行使用 `Color.primary.opacity(0.035)`（高亮选中时使用 `Color.accentColor.opacity(0.14)` + 主题色描边）。

### 4.2 共享基础组件
1. `LuxSectionCard<HeaderAccessory: View, Content: View>`：
   - 替换旧版 `SettingsCard`。
   - 顶部为清晰的标题栏：`Image(systemName:)`（带轻量色彩图标或 `.hierarchical` 渲染）+ `.font(.headline)` 标题 + 可选右侧辅助控件（如「生效中」状态胶囊、切换器、复位按钮），下方为统一 `12pt` 间距内容区，`padding(16)`。
2. `LuxSliderRow`：
   - 替换旧版 `ParameterSliderRow`，保留标题、副标题说明、右对齐 `.monospacedDigit()` 数值读数与系统原生 `Slider`（macOS 26 下原生呈玻璃滑块轨道/滑钮）。
3. `LuxStatusBadge`：
   - 统一胶囊徽标（协议 `HDMI`/`DP/USB-C`、连接状态绿/橙点、`零下压暗` 紫调、`微调中` 橙调、`主屏`、`端点`），统一字号 `.caption2.weight(.medium)`，轻量透明染色底色 + 半透明同色描边。
4. `LuxSwitchRow` / 统一开关规范：
   - 所有布尔开关统一采用 `.toggleStyle(.switch)`（紧凑空间使用 `.controlSize(.small)` 或 `.mini`），全面淘汰老式 `.checkbox`（包括状态栏底部「开机自启」、对比度「联动」、画质页「作用于内置屏幕」）。
5. **玻璃按钮规范**：
   - 主提交/记录按钮：`.buttonStyle(.glassProminent)`
   - 次级操作/功能触发按钮：`.buttonStyle(.glass)`
   - 关联按钮组（如内置屏 `-`/`+`、预设芯片、输入源芯片、顶部工具栏操作组）：包裹在 `GlassEffectContainer(spacing: 6)` 中，触发邻近玻璃融合与物理按压形变。

---

## 5. 各核心组件详细重构方案

### 5.1 独立「主设置」窗口（Main Settings）

#### 5.1.1 窗口容器（`MainSettingsWindowController.swift`）
- `styleMask` 升级为 `[.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]`。
- `window.titlebarAppearsTransparent = true`
- `window.toolbarStyle = .unified`
- `window.titleVisibility = .visible`
- 窗口默认尺寸：`width: 860, height: 620`，最小尺寸 `minSize: NSSize(width: 780, height: 560)`。

#### 5.1.2 整体骨架（`MainSettingsView.swift`）
- **悬浮侧边栏**：
  - 使用 `NavigationSplitView` 原生列宽 `min: 186, ideal: 210, max: 240`，macOS 26 自动呈现为通透的悬浮液态玻璃侧边栏。
  - 侧边栏顶部应用信息卡保留 App Icon（带轻微圆角与阴影）+ `LuxLink` + 副标题（当前同步模式或版本简介），无任何分隔线阻断。
  - `List(MainSettingsCategory.allCases, selection: $selectedCategory)` 使用 `.listStyle(.sidebar)`，图标统一 `.symbolRenderingMode(.hierarchical)` 呈现柔和色彩层次。
- **详情区与原生工具栏（取代旧 `detailHeader` 与底部 `.bar`）**：
  - **移除**滚动区顶部的冗余 `detailHeader` 与窗口底部的 `Divider() + settingsBottomBar` 灰色通栏。
  - 使用 `.navigationTitle(selectedCategory.title)` 与 `.navigationSubtitle(displaySubtitle)` 直接由统一透明标题栏承载页面标题与当前连接概览（如 `"DELL U2723QE · DP/USB-C"` 或 `"未检测到外接显示器"`）。
  - 滚动内容区使用 `ScrollView`，应用 `.scrollEdgeEffectStyle(.soft, for: [.top, .bottom])`，内容顶端与底端自然渗入窗口玻璃边缘。
  - **窗口 `.toolbar` 玻璃操作组**：
    - `ToolbarItem(placement: .automatic)`：连接状态胶囊（绿/橙指示灯 + 显示器协议标签）。
    - `ToolbarSpacer(.flexible)`
    - `ToolbarItemGroup(placement: .primaryAction)`：
      - 「重新扫描显示器」按钮（图标 `arrow.clockwise` + 标签，`.buttonStyle(.glass)`）。
      - 「保存全部配置」主按钮（图标 `checkmark.circle.fill` + 标签，`.buttonStyle(.glassProminent)`）。
  - **轻量浮动状态提示（替代底栏文字）**：
    - 在详情视图底部安全区使用 `ZStack(alignment: .bottom)` 叠加一个不抢焦点的玻璃胶囊浮条（仅当 `engine.statusNote` 非空，或简短显示上次保存时间时呈现，`.glassEffect(.regular, in: .capsule)` + 内边距与柔和阴影；可点击关闭或自动淡化，不遮挡操作区，滚动区底部额外留出 `bottom: 52pt` 内边距确保卡片底部不被遮盖）。

#### 5.1.3 六个功能分区细化
1. **同步与详细参数（`SyncParametersSettingsSection`）**：
   - **工作模式与双屏联动**：分段 `Picker`（`.segmented`）+ 单行模式说明；内置屏亮度行右侧使用 `GlassEffectContainer` 组合 `-` / `+` 圆形或胶囊玻璃按钮 + 等宽百分比；外接屏 `-85% ~ 100%` 滑块动态着色（`< 0` 为 `.purple`，`>= 0` 为 `.accentColor`），底部左为硬件/软件拆解标签，右为「记录为当前曲线校准点」（`.glassProminent`）。
   - **过渡缓冲与平滑参数**：改用 macOS 系统设置标准 `LabeledContent` 两列对齐行布局（左侧文字说明，右侧菜单 `Picker`），行间用内缩分割线隔开。
   - **轮询、DDC 与零下步进**：3 个 `LuxSliderRow` 在统一 `LuxSectionCard` 中垂直排列，中间由内缩 `Divider` 分隔。
   - **双屏顶部亮度提示条（OSD）**：
     - 两项主开关（开启双屏 OSD、替代系统 OSD）改为整洁开关行；
     - macOS 26 辅助功能权限未授权提示升级为圆角警告横幅（柔和橙/蓝色语义底色 + 左侧信息图标 + 右侧 `.buttonStyle(.glass)`「授予辅助功能权限」按钮）；
     - 停留时长滑块 + 右对齐「预览双屏提示条」（`.buttonStyle(.glass)`）。
2. **状态栏组件（`MenuBarLayoutSettingsSection`）**：
   - **快速布局模板**：3 张等宽可选模板瓷砖（`极简双屏` / `简洁标准` / `全能控制`），内部图标+名称+说明，套用高光选中状态，置于 `GlassEffectContainer` 中支持按压反馈。
   - **全局显示选项**：2 项统一 `.switch` 开关行。
   - **组件管理与排序列表**：
     - 保留右侧上/下移动按钮（升级为 `.buttonStyle(.glass)` `.controlSize(.small)` 圆形/紧凑箭头）与 `.switch` 开关；
     - 额外支持直接上下拖拽排序（通过 SwiftUI 列表拖拽或 `onDrag` / `onDrop` 重排 `menuBarConfiguration.components`，确保指针操作与键盘/辅助按钮均可用）；
     - 底部呈现顺序预览改用可换行徽标流或简洁箭头路径条。
3. **双屏校准曲线（`CalibrationSettingsSection` + `CalibrationCurveView`）**：
   - **映射曲线卡片**：头部保留「平滑样条 / 分段折线」`.segmented` 切换；预设模板（线性标准 / 柔和暗部 / 暗部提亮 / 零下夜用）使用 `GlassEffectContainer` 内并列 `.glass` 胶囊按钮；右侧「收起/展开锚点」改用带方向箭头的轻量胶囊按钮。
   - **Chart 视觉升级**：保留 0% 虚线、双色渐变区域（正区 `accentColor` 到零下 `purple`）、端点与锚点散点及橙色实时工作点；Chart 背景置于微暗/微亮同心内框中，提升网格与标签对比度。
   - **锚点列表**：简化行卡片背景（同心圆角 `8pt`），左侧内屏→外屏对齐，右侧徽标与红色系 `-` 删除按钮清晰克制。
   - **写入自定义锚点卡片**：内置屏与外接屏两栏分别配以清晰 `Slider` + `Stepper`，下方「按上方数值写入锚点」（`.glassProminent`）与「按当前实时双屏亮度记录」（`.glass`）。
4. **画质与场景预设（`ColorAndPresetTabView` + 辅助工具卡）**：
   - **场景预设卡片**：2 列等宽 `LuxSelectableTile` 网格，自定义预设右上角支持轻量删除按钮；底部新预设输入框与「保存当前」（`.glassProminent`）对齐。
   - **夜间护眼 / 系统显示联动 / 硬件 RGB 增益 / 对比度与音量**：全部纳入统一 `LuxSectionCard` 规范，`夜间护眼作用域` 从 `.checkbox` 升级为 `.switch`，RGB 增益滑块保留红/绿/蓝独立着色。
5. **屏幕与昼夜定时（`DisplayManagementTabView`）**：
   - **信号输入源**：自适应 5 键瓷砖网格（`DisplayPort 1/2`、`HDMI 1/2`、`USB-C`），已选输入源以 `.glassProminent` / 主题染色突显，未连接时保持明确禁用态。
   - **昼夜定时计划**：在白天/夜晚起点（`Stepper`）与白天/夜晚亮度（`Slider`）之上，增设一条简洁的 24 小时昼夜亮度色带预览条（基于 `schedule.evaluate(minuteOfDay:)` 采样绘制），直观反映日出/日落过渡区间。
   - **分辨率与多屏配置**：每台显示器独立同心圆角内卡，顶部展示硬件图标 + 名称 + `主屏` 徽标 + 「设为主屏」玻璃按钮，下方为全宽对齐的分辨率/刷新率 `Picker`。
6. **配置保存与系统（`ConfigAndSystemSettingsSection`）**：
   - **语言**：`LabeledContent` 规范下拉菜单。
   - **备份与恢复**：保存（`.glassProminent`）、导出/导入（`.glass`），右侧「恢复默认设置」使用 `.tint(.red)` + `.buttonStyle(.glass)` 警示区隔。
   - **系统与硬件诊断**：`LabeledContent` 键值列表 + 等宽 CLI 终端命令卡（带可选中复制与轻量「复制命令」玻璃图标按钮）。

---

### 5.2 状态栏弹出控制面板（Menu Bar Popover）

#### 5.2.1 整体形态（`MenuBarContentView.swift`）
- **弹窗宿主**：继续使用 SwiftUI `MenuBarExtra(..., style: .window)`，在 macOS 26 上自动具备系统级 Liquid Glass 弹出窗圆角与边缘光晕。
- **宽度与间距**：面板宽度调整为 `356pt`，内边距 `14pt`，卡片间距 `10pt`；当启用组件超过 4 个时，滚动区最大高度 `470pt` 并应用 `.scrollEdgeEffectStyle(.soft, for: [.top, .bottom])`。
- **Control Center 风格顶栏（`headerSection`）**：
  - 左侧：在线状态圆点（绿色/橙色）+ `LuxLink` + 外接屏名称及连接协议微徽标。
  - 右侧：使用 `GlassEffectContainer(spacing: 6)` 放置圆形/胶囊玻璃按钮组：
    - 「主设置」按钮（`gearshape.fill`，紧凑玻璃圆钮 + Tooltip，代替占宽度的长文字按钮，腾出显示器名称展示空间）
    - 「重新扫描」按钮（`arrow.clockwise`，玻璃圆钮）
    - 「同步总开关」（`.switch`，`.controlSize(.small)`）
- **空状态提示**：若用户关闭了全部组件，使用居中玻璃图标提示卡 + `.glassProminent` 按钮「在主设置中启用状态栏组件」。
- **精简底栏（`footerSection`）**：
  - 状态反馈条（受 `showCompactFooterStatus` 控制）。
  - 底部操作行：左侧「开机自启」由 `.checkbox` 升级为紧凑 `.switch`（`.controlSize(.mini)`）；右侧「保存配置」与「退出」使用 `.buttonStyle(.glass)` `.controlSize(.small)` 胶囊按钮。

#### 5.2.2 十个可配置微件（`MenuBarWidgetsView.swift`）
保持 `MenuBarWidgetRenderer` 路由结构与 `menuBarConfiguration.components` 显隐顺序驱动逻辑，逐项重塑组件视觉：
1. **`ModePickerWidget`**：原生分段选择器 + 底部单行状态提示与过渡速度小徽标。
2. **`BuiltInBrightnessWidget`**：内置屏标题 + 零下徽标 + `GlassEffectContainer` 玻璃 `-`/`+` 按钮 + 等宽百分比；底部进度条改用圆润胶囊轨道，零下模式呈现紫色渐变。
3. **`ExternalBrightnessWidget`**：显示器名 + 动态图标（`moon.zzz.fill` / `sun.max.fill`）+ 微调中状态徽标 + 读数；全宽核心滑块；底部为硬件/压暗数值 + 「校准点 +」（`.glassProminent`）与按需出现的「恢复」（`.glass` + `.glassEffectTransition(.matchedGeometry)`）。
4. **`QuickActionsWidget`**：重构为 **3 列 Control Center 图标瓷砖**（`GlassEffectContainer(spacing: 8)` 内等宽圆角瓷砖：`补光灯`、`外接息屏`、`清洁黑屏`），每块瓷砖垂直排布居中图标与短标签，使用 `.glassEffect(...)` 交互玻璃；开启补光灯时瓷砖呈暖黄色玻璃染色。
5. **`ContrastWidget`**：标题 + 对比度百分比 + 「联动」由 `.checkbox` 改为紧凑型交互玻璃切换胶囊（或小型 `.switch`）+ 滑块。
6. **`VolumeWidget`**：音量图标 + 动态音量图标反馈（静音时 `speaker.slash`）+ 滑块。
7. **`NightModeWidget`**：护眼图标 + 色温读数 + `.switch`，开启后平滑展开色温强度滑块（带暖橙染色）。
8. **`PresetsCompactWidget`**：横向胶囊流，置于 `GlassEffectContainer` 中使用 `.glass` 小胶囊按钮。
9. **`InputSourceCompactWidget`**：输入源胶囊行，当前输入源以 `.glassProminent` 高亮。
10. **`MiniCurveWidget`**：精致迷你曲线卡片，移除过时边框，保留暗/亮模式清晰的渐变线与橙色当前工作点。

---

### 5.3 双屏顶部 OSD 提示条（`BrightnessOSDController.swift`）

将 AppKit 原生面板 `OSDPillContentView` 从旧版 `NSVisualEffectView(material: .hudWindow)` 全面迁移至 macOS 26 原生 `NSGlassEffectView`：
- **面板尺寸与位置**：微调为 `280 × 40pt`（顶部留白 `12pt`），左右内边距 `14pt`，视觉重心更平衡。
- **玻璃容器**：
  - 使用 `NSGlassEffectView` 作为 `pillView` 的主体玻璃背景：
    - `style = .regular`
    - `cornerRadius = frame.height / 2`（完整半圆胶囊）
    - 移除旧代码硬编码的 `layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor`（由 `NSGlassEffectView` 原生渲染物理高光边缘折射）。
  - 动态着色：
    - 正常亮度（`>= 0%`）：`tintColor = nil`，图标 `sun.max.fill` / `display`，前景使用高对比度自适应 `NSColor.labelColor`。
    - 零下压暗（`< 0%`）：`tintColor = NSColor.systemPurple.withAlphaComponent(0.24)`，图标切为 `moon.stars.fill`，图标/数值/填充条切为 `NSColor.systemPurple`。
- **进度条轨道与明暗适配**：
  - 保留 `CALayer` 高帧率宽度平滑动画（`0.08s easeOut`），在 `viewDidChangeEffectiveAppearance()` 中同步刷新轨道底色（`NSColor.labelColor.withAlphaComponent(0.15)`）与填充色，确保系统自动切换深浅模式后 HUD 不出现颜色滞后。
- **兼容契约**：`OSDItemState`、`BrightnessOSDController.show(...)`、`hideImmediately()`、`cleanup()` 等公开接口与单元测试行为完全保持不变。

---

### 5.4 黑屏与清洁模式恢复浮钮（`DisplayVisualController.swift`）

优化 `OverlayBlackWindow` 底部的恢复按钮：
- 保留纯黑无边框全屏遮罩及 `Esc` 退出监听。
- 将原本生硬的 `NSButton(bezelStyle: .rounded)` 替换为嵌在 `NSGlassEffectView`（`style = .regular`、`cornerRadius = 18`、`tintColor = NSColor(white: 0.18, alpha: 0.52)`）中的胶囊恢复控件（包含 `display` / `arrow.uturn.backward` 图标与「`{0} · 点击此处或按 Esc 恢复显示`」文案），或使用原生 `NSButton`（`bezelStyle = .glass`、`isBordered = true`）并配置透明感暗场配色，确保在全黑屏幕底部既不刺眼又能清晰辨识可点击区域。

---

## 6. 需要确认或由设计直接拍板的细节（Calls Made）

经技术评审检查后，以下工程与交互边界无需阻塞确认，已在本设计中直接拍板（请审阅时一并核对）：
1. **Swift 语言模式兼容（`Package.swift`）**：将 `Package.swift` 升至 `// swift-tools-version: 6.2` 与 `.macOS(.v26)` 时，显式保留 `swiftLanguageModes: [.v5]`，确保现有 `Models` / `Services` 在 Swift 5 语义下平稳编译，避免触发与界面无关的 Swift 6 严格并发改动。
2. **黑屏恢复浮钮实现方式（`OverlayBlackWindow`）**：采用 `NSGlassEffectView`（`style = .regular`、`cornerRadius = 18`、深色暗场染色 `NSColor(white: 0.18, alpha: 0.52)`）内嵌无边框高对比度文本与图标按钮，确保全黑背景下的眩光控制优于普通 `NSButton(bezelStyle: .glass)`。
3. **状态栏与表单开关控件统一**：全部「开机自启」、对比度「联动」及护眼「作用于内置屏幕」统一升级为 `.toggleStyle(.switch)`（淘汰传统 `.checkbox`），对齐 macOS 26 控件规范。
4. **重置确认弹窗**：继续沿用系统原生 `.alert(..., role: .destructive)`，在 macOS 26 下由系统自动呈现为原生液态玻璃确认弹窗。
5. **CI 发布配置处理（`.github/workflows/release.yml`）**：将工作流标签及文档说明同步对齐 macOS 26 SDK 要求（更新为 `macos-26`，并在发布前依赖具备 macOS 26 SDK 的 Runner 构建）。
6. **本地化键复用与 5 语同步**：优先复用已有 5 语本地化键；若有新增辅助文案（如「复制」「已复制」「拖拽或点击箭头调整顺序」），同步补齐 `zh-Hans` / `en` / `ja` / `ko` / `es` 五个 `Localizable.strings` 文件。
7. **构建与验证策略**：本地通过 `./Scripts/build_and_install.sh`（macOS 26.5 SDK、`arm64-apple-macosx26.0`）构建并实际运行验证 `build/LuxLink.app` 的全部界面；在仅有 CLT 环境的终端如实检验并汇报 SwiftPM 编译与测试可行性。

---

## 7. 影响文件清单

- **新增**：
  - `LuxLink/Views/DesignSystem/LuxDesignSystem.swift`
- **修改（UI 与视图控制器）**：
  - `LuxLink/App/LuxLinkApp.swift`
  - `LuxLink/Views/MainSettingsWindowController.swift`
  - `LuxLink/Views/MainSettingsView.swift`
  - `LuxLink/Views/MainSettingsSectionsView.swift`
  - `LuxLink/Views/MenuBarContentView.swift`
  - `LuxLink/Views/MenuBarWidgetsView.swift`
  - `LuxLink/Views/ColorAndPresetTabView.swift`
  - `LuxLink/Views/DisplayManagementTabView.swift`
  - `LuxLink/Views/CalibrationCurveView.swift`
- **修改（Service 中的 UI 组件）**：
  - `LuxLink/Services/BrightnessOSDController.swift`
  - `LuxLink/Services/DisplayVisualController.swift`
- **修改（工程配置、本地化与文档）**：
  - `project.yml`
  - `Package.swift`
  - `LuxLink/App/Info.plist`
  - `Scripts/build_and_install.sh`
  - `LuxLink/Resources/{zh-Hans,en,ja,ko,es}.lproj/Localizable.strings`
  - `.github/workflows/release.yml`
  - `README.md`、`README.en.md`
