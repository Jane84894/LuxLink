# LuxLink

简体中文 · [English](README.en.md)

LuxLink 是一款 macOS 菜单栏工具，可让外接显示器的硬件背光跟随 MacBook 内置屏幕亮度。也可以按昼夜定时调光，或手动控制外接屏。

## 软件截图

**同步与详细参数**

![LuxLink 主设置中的同步模式、双屏亮度和过渡参数](docs/screenshots/main-settings-zh.png)

**双屏校准曲线**

![LuxLink 的内外屏亮度映射曲线和校准锚点](docs/screenshots/brightness-calibration-zh.png)

## 主要功能

- **双屏亮度联动**。用自定义校准曲线把 MacBook 内屏亮度映射到外接屏，分别校准低亮和高亮时的观感。可调节过渡速度和缓动曲线。
- **低亮度与夜间使用**。外接屏硬件背光降到 0% 后可继续用软件压暗，也可启用暖色护眼、双屏亮度提示条和清洁黑屏。
- **显示器控制**。通过 DDC/CI 调节外接屏亮度，并在硬件支持时控制对比度、音量、RGB 增益和输入源。还能在主设置里选择系统提供的分辨率与刷新率，切换主屏和镜像。
- **日常配置**。保存场景预设，自定义菜单栏组件，设置登录时启动，以及用 JSON 文件备份和导入配置。也可以通过快捷键和命令行控制。

## 系统要求

- Apple 芯片 Mac，运行 macOS 26 Tahoe（macOS 26.0+）或更高版本。双屏联动需要可用的 MacBook 内置屏幕。
- 外接屏硬件控制需要显示器和连接通道支持 DDC/CI。LuxLink 会探测 DP、USB-C 和 HDMI 路径下可用的 DDC/CI 通道。当前硬件控制针对一台识别到的外接屏。
- 从源码构建需要 Xcode 命令行工具。装有 XcodeGen 时，构建脚本也会重新生成 Xcode 工程。

## 安装

从 GitHub Releases 下载适用于 Apple 芯片 Mac 的 DMG 或 ZIP 安装包。[GitHub Releases](https://github.com/Jane84894/LuxLink/releases/latest)

### 使用 DMG 安装（推荐）

1. 打开 **LuxLink-macos-arm64.dmg**。
2. 在弹出的磁盘窗口中，将 **LuxLink.app** 拖到 **Applications** 文件夹快捷方式。
3. 推出 LuxLink 磁盘映像，然后从「应用程序」打开 LuxLink。启动后可在 macOS 菜单栏找到它。

### 使用 ZIP 安装

下载并解压 **LuxLink-macos-arm64.zip**，将 **LuxLink.app** 拖到「应用程序」文件夹，再从该文件夹打开应用。

发布包使用 ad hoc 签名。首次打开如果遇到 macOS 的开发者验证提示，可在确认来源后按苹果的步骤打开应用。[Apple 支持](https://support.apple.com/zh-cn/102445)

### 从源码构建

在终端克隆仓库并构建应用。

```sh
git clone https://github.com/Jane84894/LuxLink.git
cd LuxLink
./Scripts/build_and_install.sh
open build/LuxLink.app
```

如需将应用安装到 `/Applications`，运行下面的命令。安装会替换该路径下已有的 LuxLink。

```sh
./Scripts/build_and_install.sh --install
open /Applications/LuxLink.app
```

## 开始使用

1. 连接外接屏。在显示器本身的设置菜单里找到 DDC/CI 开关时，确认它已开启。
2. 打开 LuxLink，点击 macOS 菜单栏中的 LuxLink 图标，确认面板显示外接屏已连接。若未识别，点击面板顶部的重新扫描按钮。使用扩展坞或转接器时，也可以尝试将显示器直连 Mac，再扫描一次。
3. 在**同步模式**中选择**双屏联动**，用 MacBook 的亮度键改变内屏亮度。外接屏会按校准曲线跟随。需要调整两屏的亮度对应关系时，打开**主设置 → 双屏校准曲线**，添加校准点。
4. 如果想按时间调光，选择**昼夜定时**并在**主设置 → 屏幕与昼夜定时**中设置时间和亮度。希望自行控制外接亮度时，选择**纯手动**并使用外接屏亮度滑块。

外接亮度滑块的负值表示软件压暗。也可以用 `⌥F1` 或 `⌃⌥↓` 降低亮度，用 `⌥F2` 或 `⌃⌥↑` 恢复亮度。快捷键无需辅助功能权限。

在 macOS 26 及以上版本，要让内屏亮度键只显示 LuxLink 提示条，请在**主设置 → 同步与详细参数 → 双屏顶部亮度提示条（OSD）**开启两个开关，点击**授予辅助功能权限**。在系统设置中允许 LuxLink 后，返回 LuxLink 即可。

### 界面语言

在**主设置 → 配置保存与系统 → 界面语言**中选择简体中文、英语、日语、韩语或西班牙语。默认跟随 macOS 的语言偏好，找不到匹配的语言时使用英语。切换即时生效，重新打开 LuxLink 后会保留选择。

### 命令行

安装脚本会在 `/opt/homebrew/bin` 存在且可写时创建 `luxlink` 命令。也可以直接运行应用内的可执行文件，将下面的 `luxlink` 替换为 `/Applications/LuxLink.app/Contents/MacOS/LuxLink`。

```sh
luxlink status
luxlink set brightness 55
luxlink mode manual
luxlink --help
```

`mode` 需要菜单栏应用正在运行。运行 `status` 可查看内置屏亮度、外接屏的 DDC/CI 通道和支持读取的硬件值。

## 发布构建

在 GitHub Actions 中手动运行 **Build macOS release** 可生成 Apple 芯片版 DMG 和 ZIP。推送以 `v` 开头的版本标签（如 `v1.0.0`）会将两个文件上传到对应的 GitHub Release，并附上安装说明。[构建工作流](.github/workflows/release.yml)
