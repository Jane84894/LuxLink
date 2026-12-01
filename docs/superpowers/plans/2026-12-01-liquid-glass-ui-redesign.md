# LuxLink macOS 26 Liquid Glass UI Redesign Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Redesign every user-facing UI surface of LuxLink (Main Settings window + 6 tabs, Menu Bar popover + 10 widgets, Dual-Screen Top OSD, and BlackOut recovery button) to strictly follow Apple's macOS 26+ Liquid Glass Human Interface Guidelines.

**Architecture:** Raise the deployment baseline to macOS 26.0+ and introduce a shared `LuxDesignSystem.swift` token and component layer separating floating Liquid Glass navigation/controls (`NavigationSplitView`, `.toolbar`, `GlassEffectContainer`, `.glass`/`.glassProminent`, `NSGlassEffectView`) from crisp, high-contrast semantic content cards using concentric corner radii (`ConcentricRectangle`). Preserve all existing DDC/CI, Gamma, calibration, preset, shortcut, CLI, and 5-language localization contracts without breaking saved user preferences.

**Tech Stack:** Swift 5 language mode (`swift-tools-version: 6.2` in SwiftPM / Swift 6.3 toolchain), SwiftUI (macOS 26 SDK), AppKit (`NSGlassEffectView`, `NSWindow.ToolbarStyle.unified`), Swift Charts, XcodeGen, `swiftc` build pipeline (`Scripts/build_and_install.sh`).

**Spec:** [docs/superpowers/specs/2026-12-01-liquid-glass-ui-redesign-design.md](file:///Users/chenyanqi/Desktop/display/docs/superpowers/specs/2026-12-01-liquid-glass-ui-redesign-design.md)

## Global Constraints

- Target platform is `macOS 26.0+` (`arm64-apple-macosx26.0`, `LSMinimumSystemVersion = 26.0`, `platforms: [.macOS(.v26)]`).
- Keep Swift 5 language mode (`swiftLanguageModes: [.v5]` in `Package.swift`, `-swift-version 5` in `Scripts/build_and_install.sh`, `SWIFT_VERSION: "5.0"` in `project.yml`).
- Strictly enforce Liquid Glass layering: apply `.glassEffect()` / `GlassEffectContainer` / `.buttonStyle(.glass)` / `NSGlassEffectView` only to navigation chrome, toolbars, interactive popover controls/tiles, and system overlays; NEVER wrap scrollable content cards (`LuxSectionCard`) in `.glassEffect()`.
- All boolean toggles across settings and the menu bar popover MUST use `.toggleStyle(.switch)` (no `.checkbox`).
- Use concentric corner geometry (`ConcentricRectangle(corners: .concentric(minimum: .fixed(10)), isUniform: true)` inside `.containerShape(.rect(cornerRadius: 16, style: .continuous))` for cards) and adaptive semantic colors (no hardcoded white/black borders that break light/dark appearance switching).
- Keep all existing models (`MenuBarConfiguration`, `CalibrationPoint`, `DisplayPreset`, `BrightnessSchedule`, `OSDItemState`), DDC/CI protocols, Gamma math, CLI subcommands, and existing localization keys intact; synchronize any new UI copy across all 5 `.lproj/Localizable.strings` (`zh-Hans`, `en`, `ja`, `ko`, `es`).

## Review Focus

1. **macOS 26 SDK & Swift 5 build parity across all toolchains**: Updating `Package.swift` to `6.2` / `.macOS(.v26)` and adopting macOS 26 APIs (`NSGlassEffectView`, `ConcentricRectangle`, `ToolbarSpacer`) must compile cleanly under both `swift build` (`LuxLinkCore`) and `./Scripts/build_and_install.sh` (`LuxLink.app`) without Swift 6 strict concurrency errors or missing frameworks. -> Pinned by Task 1 & Task 3 build checks.
2. **OSD & BlackOut adaptive appearance & non-activating behavior**: Migrating `OSDPillContentView` to `NSGlassEffectView` and `OverlayBlackWindow` to dark-tinted `NSGlassEffectView` must preserve `OSDItemState` progress math, purple sub-zero tinting, live Light/Dark mode switching via `viewDidChangeEffectiveAppearance()`, and `ignoresMouseEvents = true` / Esc exit behavior. -> Pinned by Task 3 runtime verification script.
3. **Main Settings toolbar, window title sync, and floating toast scroll clearance**: Moving status, rescan, and save controls into `.toolbar` + floating `LuxFloatingToast` must update `NSWindow.title` and `.navigationSubtitle` when switching `AppLanguage`, keep primary controls clickable at `minSize (780x560)`, and reserve `52pt` bottom scroll padding so the toast never obscures the last card's interactive controls. -> Pinned by Task 5 live app verification.
4. **Menu Bar Popover 356pt width & 5-language overflow**: Replacing `QuickActionsWidget` with 3 glass tiles and replacing `.checkbox` with `.switch` at `356pt` popover width must not clip or wrap awkwardly in longer languages (`en`, `es`) and must preserve drag/arrow reordering and visibility toggles in `MenuBarConfiguration`. -> Pinned by Task 4 & Task 5 verification across locales.
5. **Calibration domain & 24-hour schedule preview strip accuracy**: Adding the `BrightnessSchedule` 24-hour preview strip in `DisplayManagementTabView` and restyling `CalibrationCurveView` must accurately reflect midnight wraparound schedules (`nightStartMinute > dayStartMinute` or transition spanning `00:00`) and `-85...100` domain bounds. -> Pinned by Task 5 `schedule.evaluate(minuteOfDay:)` domain test.

---

### Task 1: Platform Baseline, Build Pipeline & 5-Language Localization Additions

**Files:**
- Modify: `project.yml:5-14`
- Modify: `Package.swift:1-56`
- Modify: `LuxLink/App/Info.plist:25-26`
- Modify: `Scripts/build_and_install.sh:22-32`
- Modify: `.github/workflows/release.yml:17-26`
- Modify: `README.md:24-28`
- Modify: `README.en.md:24-28`
- Modify: `LuxLink/Resources/zh-Hans.lproj/Localizable.strings`
- Modify: `LuxLink/Resources/en.lproj/Localizable.strings`
- Modify: `LuxLink/Resources/ja.lproj/Localizable.strings`
- Modify: `LuxLink/Resources/ko.lproj/Localizable.strings`
- Modify: `LuxLink/Resources/es.lproj/Localizable.strings`

**Interfaces:**
- Produces: macOS 26.0 build targets across XcodeGen, SwiftPM (`LuxLinkCore`), and `swiftc`, plus localization keys:
  - `"复制命令"` / `"已复制"`
  - `"拖拽或使用右侧箭头调整显示顺序"`
  - `"24 小时亮度曲线预览"`
  - `"当前状态"`
  - `"未连接外接显示器"` (verify if existing key `"未检测到外接显示器"` suffices — reuse existing `"未检测到外接显示器"`!)

- [ ] **Step 1: Update deployment target to macOS 26.0 across manifests and build script**
  - `project.yml`: set `options.deploymentTarget.macOS: "26.0"` and `settings.base.MACOSX_DEPLOYMENT_TARGET: "26.0"`.
  - `LuxLink/App/Info.plist`: set `LSMinimumSystemVersion` string to `26.0`.
  - `Scripts/build_and_install.sh`: update echo comment to `macOS 26.0+` and `-target arm64-apple-macosx26.0`.
  - `Package.swift`: set `// swift-tools-version: 6.2`, `platforms: [.macOS(.v26)]`, and add `swiftLanguageModes: [.v5]` on the package so Swift 5 semantics remain active for `LuxLinkCore` and `LuxLinkTests`.

- [ ] **Step 2: Update CI workflow and README system requirements**
  - `.github/workflows/release.yml`: update `runs-on: macos-15` to `runs-on: macos-26` with a comment noting macOS 26 SDK requirement for Liquid Glass APIs.
  - `README.md` and `README.en.md`: update minimum OS requirement from macOS 14 Sonoma to macOS 26 Tahoe (`macOS 26.0+`).

- [ ] **Step 3: Add new UI copy keys consistently to all 5 `.lproj/Localizable.strings`**
  - Add alphabetically/cleanly to `zh-Hans`, `en`, `ja`, `ko`, and `es` `Localizable.strings`:
    - `"复制命令"` (Copy Command / コマンドをコピー / 명령 복사 / Copiar comando)
    - `"已复制"` (Copied / コピー済み / 복사됨 / Copiado)
    - `"拖拽调整顺序或使用右侧箭头排序"` (Drag rows or use the arrows to reorder / ドラッグまたは矢印で順序を変更 / 드래그하거나 화살표로 순서 변경 / Arrastra o usa las flechas para reordenar)
    - `"24 小时亮度曲线预览"` (24-Hour Brightness Preview / 24時間輝度プレビュー / 24시간 밝기 미리보기 / Vista previa de brillo 24 h)

- [ ] **Step 4: Verify manifests, localization syntax, and baseline builds**
  - Run:
    ```bash
    for f in LuxLink/Resources/*.lproj/Localizable.strings; do plutil -lint "$f"; done
    swift build
    ./Scripts/build_and_install.sh
    ```
  - Expected: All 5 `plutil -lint` checks output `OK`, `swift build` exits `0`, and `build/LuxLink.app` builds and passes `codesign --verify --deep --strict`.

- [ ] **Step 5: Commit Task 1**
  ```bash
  git add project.yml Package.swift LuxLink/App/Info.plist Scripts/build_and_install.sh .github/workflows/release.yml README.md README.en.md LuxLink/Resources/*.lproj/Localizable.strings LuxLink.xcodeproj
  git commit -m "build: bump deployment target to macOS 26.0 and sync new localization keys"
  ```

---

### Task 2: Liquid Glass Design System Layer (`LuxDesignSystem.swift`)

**Files:**
- Create: `LuxLink/Views/DesignSystem/LuxDesignSystem.swift`

**Interfaces:**
- Produces (public/internal within app target `LuxLink/Views/`):
  - `enum LuxDesignMetrics`: `cardCornerRadius: CGFloat = 16`, `popoverCardCornerRadius: CGFloat = 14`, `innerMinimumRadius: CGFloat = 10`, `cardPadding: CGFloat = 16`, `popoverCardPadding: CGFloat = 11`, `sectionSpacing: CGFloat = 14`, `popoverSpacing: CGFloat = 10`, `popoverWidth: CGFloat = 356`
  - `struct LuxSectionCard<Accessory: View, Content: View>: View` — `init(title: String, systemImage: String, iconTint: Color = .accentColor, @ViewBuilder accessory: () -> Accessory = { EmptyView() }, @ViewBuilder content: () -> Content)` (semantic grouped background + concentric container shape + hairline border; NEVER `.glassEffect()`)
  - `struct LuxPopoverCard<Content: View>: View` — `init(padding: CGFloat = LuxDesignMetrics.popoverCardPadding, @ViewBuilder content: () -> Content)` (clean crisp card for popover data/slider sections with concentric container shape)
  - `struct LuxSliderRow: View` — `init(title: String, subtitle: String? = nil, valueText: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double = 1, tint: Color = .accentColor, onEditingChanged: (Bool) -> Void = { _ in })`
  - `struct LuxSwitchRow: View` — `init(_ title: String, subtitle: String? = nil, isOn: Binding<Bool>, controlSize: ControlSize = .small)` (strictly `.toggleStyle(.switch)`)
  - `struct LuxStatusBadge: View` — `init(_ text: String, tint: Color = .accentColor, systemImage: String? = nil, showsDot: Bool = false)`
  - `struct LuxSelectableTile<Content: View>: View` — `init(isSelected: Bool, tint: Color = .accentColor, action: @escaping () -> Void, @ViewBuilder content: () -> Content)` (concentric inner highlight tile)
  - `struct LuxFloatingToast: View` — `init(message: String, systemImage: String = "checkmark.circle.fill", tint: Color = .accentColor, onDismiss: (() -> Void)? = nil)` (renders inside `.glassEffect(.regular, in: .capsule)`)
  - `struct LuxDisplayConnectionPill: View` — `init(display: ExternalDisplayInfo?, compact: Bool = false)`

- [ ] **Step 1: Implement `LuxDesignSystem.swift`**
  - Create `LuxLink/Views/DesignSystem/LuxDesignSystem.swift` defining `LuxDesignMetrics` and the 8 reusable view primitives above using macOS 26 SwiftUI APIs (`ConcentricRectangle(corners: .concentric(minimum: .fixed(LuxDesignMetrics.innerMinimumRadius)), isUniform: true)`, `.containerShape(.rect(cornerRadius: ..., style: .continuous))`, `.glassEffect(.regular, in: .capsule)`, `.symbolRenderingMode(.hierarchical)`).
  - Ensure `LuxSectionCard` and `LuxPopoverCard` use `Color(nsColor: .controlBackgroundColor).opacity(0.58)` + `0.5pt` `Color.primary.opacity(0.08)` stroke so text and Swift Charts stay sharp in both Light and Dark mode without double-glass blur.

- [ ] **Step 2: Verify compilation of `LuxDesignSystem.swift` in app target**
  - Run: `./Scripts/build_and_install.sh`
  - Expected: `swiftc` compiles all Swift files including `LuxLink/Views/DesignSystem/LuxDesignSystem.swift` cleanly with zero errors.

- [ ] **Step 3: Commit Task 2**
  ```bash
  git add LuxLink/Views/DesignSystem/LuxDesignSystem.swift
  git commit -m "feat(ui): add macOS 26 Liquid Glass design system primitives"
  ```

---

### Task 3: AppKit System Overlays — Dual-Screen OSD & BlackOut Recovery Pill

**Files:**
- Modify: `LuxLink/Services/BrightnessOSDController.swift:36-386`
- Modify: `LuxLink/Services/DisplayVisualController.swift:205-258`

**Interfaces:**
- Consumes: macOS 26 AppKit `NSGlassEffectView` (`style: .regular`, `cornerRadius`, `tintColor`, `contentView`), existing `OSDItemState` and `BlackOutOverlayManager` public contracts.
- Preserves verbatim: `OSDItemState`, `BrightnessOSDController.show(builtInPercent:externalPercent:externalName:hideDelay:suppressSystemOSD:)`, `hideImmediately()`, `cleanup()`, `isVisible`, `lastStatesByDisplayID`, `BlackOutOverlayManager.activate(on:title:onExit:)`, `deactivate()`, `isActive`.

- [ ] **Step 1: Upgrade `OSDPillContentView` in `BrightnessOSDController.swift` to `NSGlassEffectView`**
  - Update `BrightnessOSDController` geometry constants to `panelWidth = 280`, `panelHeight = 40`, `topMargin = 12`.
  - Replace `NSVisualEffectView` (`material = .hudWindow`) and manual `borderColor = .white.withAlphaComponent(0.22)` with `NSGlassEffectView`:
    - Configure `glassView.style = .regular`, `glassView.cornerRadius = frame.height / 2`, and embed a transparent `contentContainer` inside `glassView.contentView`.
    - In `apply(state:)`: set `glassView.tintColor = state.isSubZero ? NSColor.systemPurple.withAlphaComponent(0.24) : nil`; apply adaptive `NSColor.systemPurple` vs `NSColor.labelColor` on icon, value label, and `fillLayer`.
    - Override `viewDidChangeEffectiveAppearance()` to re-apply adaptive `trackLayer` and `fillLayer` colors (`NSColor.labelColor.withAlphaComponent(0.15)` / `.0.90`) immediately when system theme toggles.
    - Keep `layoutTrackGeometry()` and `updateFillWidth(progress:animated:)` (`0.08s` `easeOut`) crisp and centered inside the `40pt` capsule.

- [ ] **Step 2: Upgrade `OverlayBlackWindow` in `DisplayVisualController.swift` to dark-tinted `NSGlassEffectView`**
  - Replace the plain `.rounded` `NSButton` with a `NSGlassEffectView` capsule (`style = .regular`, `cornerRadius = 18`, `tintColor = NSColor(white: 0.18, alpha: 0.52)`) anchored at `centerX` and `bottomAnchor - 48`, containing a borderless icon + text `NSButton` (`arrow.uturn.backward` symbol + `L10n.interpolate("{0} · 点击此处或按 Esc 恢复显示", hintTitle)`, `NSColor.white.withAlphaComponent(0.86)`) with generous horizontal/vertical padding (`18pt` / `9pt`).

- [ ] **Step 3: Build `LuxLinkCore` and `LuxLink.app`, and run an automated AppKit overlay runtime smoke check**
  - Run `swift build` and `./Scripts/build_and_install.sh`.
  - Run a temporary Swift smoke check against `.build/debug` (`swift -I .build/arm64-apple-macosx/debug -L .build/arm64-apple-macosx/debug -lLuxLinkCore ...` or inline Swift check via `NSApplication.shared` if headless-safe) verifying:
    1. `OSDItemState` hardware (`64%`) and sub-zero (`-34%`) progress/text assertions match.
    2. `BrightnessOSDController().show(...)`, `isVisible == true`, `lastStatesByDisplayID`, and `hideImmediately()` execute without crash.
    3. `BlackOutOverlayManager()` initializes and `deactivate()` completes cleanly.
  - Expected: `swift build` and `./Scripts/build_and_install.sh` succeed with zero errors, and runtime verification exits `0`.

- [ ] **Step 4: Commit Task 3**
  ```bash
  git add LuxLink/Services/BrightnessOSDController.swift LuxLink/Services/DisplayVisualController.swift
  git commit -m "feat(ui): migrate OSD pill and BlackOut exit control to NSGlassEffectView"
  ```

---

### Task 4: Menu Bar Popover & Control Center Widgets

**Files:**
- Modify: `LuxLink/App/LuxLinkApp.swift:17-37`
- Modify: `LuxLink/Views/MenuBarContentView.swift:1-161`
- Modify: `LuxLink/Views/MenuBarWidgetsView.swift:1-435`

**Interfaces:**
- Consumes: `LuxDesignMetrics`, `LuxPopoverCard`, `LuxSliderRow`, `LuxSwitchRow`, `LuxStatusBadge`, `LuxDisplayConnectionPill` from Task 2; `SyncEngine` observable properties/actions; `MenuBarComponentID` routing in `MenuBarWidgetRenderer`.

- [ ] **Step 1: Redesign `MenuBarContentView.swift` in Control Center style**
  - Set popover width to `LuxDesignMetrics.popoverWidth` (`356pt`), outer padding `14pt`, vertical spacing `10pt`.
  - Rebuild `headerSection`:
    - Left: `LuxDisplayConnectionPill(display: engine.connectedDisplay, compact: true)` stacked cleanly under `LuxLink` title.
    - Right: `GlassEffectContainer(spacing: 6)` containing circular/pill icon buttons (`gearshape.fill` for Main Settings, `arrow.clockwise` for rescan) using `.buttonStyle(.glass)` + `.controlSize(.small)`, paired with the sync master `Toggle` (`.toggleStyle(.switch)`, `.controlSize(.small)`).
  - Apply `.scrollEdgeEffectStyle(.soft, for: [.top, .bottom])` on the `ScrollView` when `visibleComponents.count > 4` (`maxHeight: 470`).
  - Update `emptyComponentsNotice` with centered SF Symbol + `.buttonStyle(.glassProminent)`.
  - Rebuild `footerSection`:
    - Compact status feedback line (when `showCompactFooterStatus` and `statusNote` non-empty).
    - Replace `.toggleStyle(.checkbox)` on `"开机自启"` with compact `.toggleStyle(.switch)` (`.controlSize(.mini)`).
    - Update `"保存配置"` and `"退出"` buttons to `.buttonStyle(.glass)` `.controlSize(.small)`.

- [ ] **Step 2: Redesign all 10 widgets in `MenuBarWidgetsView.swift`**
  - Wrap each card widget in `LuxPopoverCard` (consistent `14pt` outer / concentric inner geometry) while applying Liquid Glass specifically to interactive action controls:
    1. `ModePickerWidget`: native `.segmented` `Picker` + crisp subtitle + transition speed `LuxStatusBadge`.
    2. `BuiltInBrightnessWidget`: header with `LuxStatusBadge` (`零下压暗`) + `GlassEffectContainer(spacing: 4)` wrapping `-`/`+` `.buttonStyle(.glass)` buttons + monospaced percentage; smooth capsule-shaped `ProgressView` track tinted `.purple` when sub-zero.
    3. `ExternalBrightnessWidget`: dynamic icon (`moon.zzz.fill` / `sun.max.fill`), `微调中` badge, full-width `Slider`, hardware/sub-zero breakdown, `"校准点 +"` (`.buttonStyle(.glassProminent)`) and conditional `"恢复"` (`.buttonStyle(.glass)` with `.glassEffectTransition(.matchedGeometry)` inside `GlassEffectContainer`).
    4. `QuickActionsWidget`: 3-column equal-width **Control Center icon tiles** inside `GlassEffectContainer(spacing: 8)` (`补光灯`, `外接息屏`, `清洁黑屏`), each a vertical icon+caption button styled with `.glassEffect(.regular.tint(isActive ? .yellow.opacity(0.38) : nil).interactive(), in: .rect(cornerRadius: 13, style: .continuous))` so tiles merge fluidly and show warm amber glass when Facelight is active.
    5. `ContrastWidget`: replace `.checkbox` `"联动"` with compact interactive toggle switch (`.toggleStyle(.switch)`, `.controlSize(.mini)`) + `Slider`.
    6. `VolumeWidget`: dynamic icon (`speaker.slash` when `0`, `speaker.wave.2` otherwise) + `Slider`.
    7. `NightModeWidget`: `.switch` toggle + smooth animated expansion of warm-orange tinted `Slider`.
    8. `PresetsCompactWidget`: horizontal `ScrollView` of `GlassEffectContainer` `.buttonStyle(.glass)` `.controlSize(.small)` preset capsules.
    9. `InputSourceCompactWidget`: `GlassEffectContainer` row/wrap of input pills; active input uses `.buttonStyle(.glassProminent)` while inactive use `.buttonStyle(.glass)`.
    10. `MiniCurveWidget`: clean Swift Charts line+point preview inside `LuxPopoverCard` with crisp dashed 0% rule and glowing current operating point.

- [ ] **Step 3: Build and verify Menu Bar UI**
  - Run: `./Scripts/build_and_install.sh`
  - Expected: Compiles cleanly with zero warnings/errors in `LuxLinkApp.swift`, `MenuBarContentView.swift`, and `MenuBarWidgetsView.swift`.

- [ ] **Step 4: Commit Task 4**
  ```bash
  git add LuxLink/App/LuxLinkApp.swift LuxLink/Views/MenuBarContentView.swift LuxLink/Views/MenuBarWidgetsView.swift
  git commit -m "feat(ui): redesign menu bar popover and 10 widgets in Control Center glass style"
  ```

---

### Task 5: Main Settings Window Chrome, Toolbar & All 6 Settings Views

**Files:**
- Modify: `LuxLink/Views/MainSettingsWindowController.swift:47-73`
- Modify: `LuxLink/Views/MainSettingsView.swift:1-161`
- Modify: `LuxLink/Views/MainSettingsSectionsView.swift:1-618`
- Modify: `LuxLink/Views/CalibrationCurveView.swift:1-207`
- Modify: `LuxLink/Views/ColorAndPresetTabView.swift:1-242`
- Modify: `LuxLink/Views/DisplayManagementTabView.swift:1-205`

**Interfaces:**
- Consumes: `LuxDesignSystem.swift` primitives (`LuxSectionCard`, `LuxSliderRow`, `LuxSwitchRow`, `LuxStatusBadge`, `LuxSelectableTile`, `LuxFloatingToast`, `LuxDisplayConnectionPill`).
- Preserves: `MainSettingsWindowController.openSettings()`, `MainSettingsCategory` cases, all `SyncEngine` bindings & `NSSavePanel` / `NSOpenPanel` export/import flows.

- [ ] **Step 1: Upgrade `MainSettingsWindowController.swift` window chrome**
  - Set `styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]`.
  - Set `window.titlebarAppearsTransparent = true`, `window.toolbarStyle = .unified`, `window.titleVisibility = .visible`.
  - Set default `contentRect` to `860 × 620` and `minSize` to `NSSize(width: 780, height: 560)`.
  - Ensure `updateWindowTitle` keeps `window.title` (and `window.subtitle` if needed via SwiftUI `.navigationTitle` / `.navigationSubtitle`) localized on language change.

- [ ] **Step 2: Upgrade `MainSettingsView.swift` to floating sidebar + native glass toolbar + floating toast**
  - Keep `NavigationSplitView` (`navigationSplitViewColumnWidth(min: 186, ideal: 210, max: 240)`).
  - Integrate the LuxLink app icon + title + subtitle cleanly at the top of the sidebar without hard dividers; use `.symbolRenderingMode(.hierarchical)` on sidebar `Label` icons.
  - Remove `detailHeader`, bottom `Divider()`, and `settingsBottomBar` (`background(.bar)`).
  - Add `.navigationTitle(selectedCategory.title)` and `.navigationSubtitle(...)` reflecting connected display name or disconnected state.
  - Add `.toolbar` with:
    - `ToolbarItem(placement: .automatic)` showing `LuxDisplayConnectionPill(display: engine.connectedDisplay)`
    - `ToolbarSpacer(.flexible)`
    - `ToolbarItemGroup(placement: .primaryAction)` inside `GlassEffectContainer` (or native macOS 26 toolbar glass items): `"重新扫描显示器"` (`arrow.clockwise`, `.buttonStyle(.glass)`) and `"保存全部配置"` (`checkmark.circle.fill`, `.buttonStyle(.glassProminent)`).
  - Configure detail `ScrollView` with `.scrollEdgeEffectStyle(.soft, for: [.top, .bottom])` and extra bottom padding (`52pt`) so scrolled cards clear the floating bottom `LuxFloatingToast` (which displays `engine.statusNote` or `"上次保存：{0}"` when relevant inside `.glassEffect(.regular, in: .capsule)`).

- [ ] **Step 3: Refactor `MainSettingsSectionsView.swift` (Sync, MenuBarLayout, Calibration wrapper, Config & System)**
  - Replace all `SettingsCard` / `ParameterSliderRow` calls with `LuxSectionCard` / `LuxSliderRow` / `LuxSwitchRow`.
  - In `SyncParametersSettingsSection`:
    - Group `-` / `+` built-in brightness buttons in `GlassEffectContainer(spacing: 4)` using `.buttonStyle(.glass)`.
    - Use `LabeledContent` rows for `响应速度` and `缓动曲线` menu pickers.
    - Restyle the macOS 26 Accessibility permission warning into a semantic warning callout row with `.buttonStyle(.glass)` `"授予辅助功能权限"` button.
    - Use `.buttonStyle(.glassProminent)` for `"记录为当前曲线校准点"` and `.buttonStyle(.glass)` for `"预览双屏提示条"`.
  - In `MenuBarLayoutSettingsSection`:
    - Replace layout preset buttons with 3 equal `LuxSelectableTile` cards inside `GlassEffectContainer`.
    - Replace hardcoded `Color(nsColor: .controlBackgroundColor).opacity(0.65)` rows with concentric `ConcentricRectangle` inner rows, add drag-and-drop reordering (`onMove` or `draggable`/`dropDestination` updating `engine.menuBarConfiguration.moveComponents(...)`) alongside `.buttonStyle(.glass)` up/down arrow buttons and `.switch` toggles.
    - Display the localized helper hint (`L10n.text("拖拽调整顺序或使用右侧箭头排序")`).
  - In `CalibrationSettingsSection`:
    - Use `LuxSectionCard` + aligned `Slider`/`Stepper` columns + `.glassProminent` / `.glass` action buttons.
  - In `ConfigAndSystemSettingsSection`:
    - Use `LabeledContent` for Language picker and Hardware Diagnostics table.
    - Style Save (`.glassProminent`), Export/Import (`.glass`), and Reset Defaults (`.buttonStyle(.glass).tint(.red)`).
    - Add a copyable CLI command card with a `"复制命令"` `.buttonStyle(.glass)` button writing to `NSPasteboard.general` and showing `"已复制"` feedback.

- [ ] **Step 4: Refactor `CalibrationCurveView.swift`, `ColorAndPresetTabView.swift`, and `DisplayManagementTabView.swift`**
  - `CalibrationCurveView`: remove standalone `.quaternary` background when hosted inside `LuxSectionCard` (or support compact container styling cleanly), wrap curve preset buttons in `GlassEffectContainer` with `.buttonStyle(.glass)`, style list rows with concentric inner geometry and clear delete controls.
  - `ColorAndPresetTabView`: use `LuxSectionCard` for Presets, Night Mode (replacing `.checkbox` with `LuxSwitchRow`), System Display links, and Hardware RGB Gain; use `LuxSelectableTile` for the 2-column preset grid; `.buttonStyle(.glassProminent)` for `"保存当前"`.
  - `DisplayManagementTabView`: use `LuxSectionCard` for Input Source (`LuxSelectableTile` / `.glassProminent` on active input), Clock Schedule (add a crisp 24-hour gradient bar sampled via `engine.schedule.evaluate(minuteOfDay:)` from `0..<1440` showing day/night transitions + `L10n.text("24 小时亮度曲线预览")`), and Multi-Display Topology (concentric subcards with `LuxStatusBadge` for `"主屏"` and `.buttonStyle(.glass)` action buttons).

- [ ] **Step 5: End-to-end build, localization, CLI, and live app verification**
  - Regenerate Xcode project and build full `.app`:
    ```bash
    ./Scripts/build_and_install.sh
    ```
  - Verify binary arch, signature, and 5-language CLI `--help`:
    ```bash
    test "$(lipo -archs build/LuxLink.app/Contents/MacOS/LuxLink)" = arm64
    codesign --verify --deep --strict build/LuxLink.app
    for lang in zh-Hans en ja ko es; do
      build/LuxLink.app/Contents/MacOS/LuxLink --help -LuxLink.appLanguage "$lang" | head -n 1
    done
    ```
  - Run a quick `swift` verification script checking `BrightnessSchedule.evaluate(minuteOfDay:)` wraparound behavior (`0..<1440`) and `OSDItemState` progress bounds (`-85...100`).
  - Launch `build/LuxLink.app` locally and verify Main Settings opens with Liquid Glass sidebar/toolbar, switch through all 6 tabs, trigger `"预览双屏提示条"` (confirming `NSGlassEffectView` pill appears), and confirm clean quit (`luxlink settings`, inspect, then terminate cleanly).

- [ ] **Step 6: Commit Task 5**
  ```bash
  git add LuxLink/Views/*.swift
  git commit -m "feat(ui): complete Liquid Glass redesign of Main Settings and all 6 tabs"
  ```

---

## Self-Review Checklist

1. **Spec coverage**:
   - Design doc Section 3 (macOS 26 baseline, `Package.swift` `swiftLanguageModes: [.v5]`, `release.yml`, READMEs) -> Task 1
   - Design doc Section 4 (Design system tokens & 8 primitives, concentric geometry, no double-glass) -> Task 2
   - Design doc Sections 5.3 & 5.4 (`BrightnessOSDController` `NSGlassEffectView` + `OverlayBlackWindow` dark glass pill) -> Task 3
   - Design doc Section 5.2 (Menu Bar popover + 10 Control Center widgets + `.switch` footer) -> Task 4
   - Design doc Section 5.1 (Main Settings window chrome + unified toolbar + floating sidebar + toast + 6 sections + drag/drop + 24h curve + CLI copy) -> Task 5
   - Design doc Section 6 (5-language parity, `.alert` destructive confirm, `.switch` everywhere) -> Tasks 1, 4, 5
2. **Step scan**: Every step specifies exact files, signatures, constraints, and runnable verification commands (`plutil -lint`, `swift build`, `./Scripts/build_and_install.sh`, `codesign --verify`, CLI 5-language check, runtime overlay & schedule verification).
3. **Type consistency**: `LuxDesignMetrics`, `LuxSectionCard`, `LuxPopoverCard`, `LuxSliderRow`, `LuxSwitchRow`, `LuxStatusBadge`, `LuxSelectableTile`, `LuxFloatingToast`, `LuxDisplayConnectionPill` names match identically across Tasks 2, 4, and 5.
4. **Review Focus coverage**: Every one of the 5 items in `## Review Focus` maps directly to a concrete verification check in Tasks 1, 3, 4, or 5.
5. **Proportion**: Concise, architectural, and unambiguous without pasting full code transcripts.
