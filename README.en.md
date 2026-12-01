# LuxLink

[简体中文](README.md) · English

LuxLink is a macOS menu bar app that adjusts an external monitor’s hardware backlight to follow your MacBook’s built-in display. You can also dim on a day and night schedule or control the external monitor manually.

## Screenshots

**Main Settings**

![LuxLink Main Settings showing sync modes, display brightness, and transition settings](docs/screenshots/main-settings-en.png)

**Brightness Calibration**

![LuxLink brightness mapping curve with calibration points for the built-in and external displays](docs/screenshots/brightness-calibration-en.png)

## Features

- **Brightness sync.** A custom calibration curve maps the MacBook’s brightness to the external monitor so you can match how the screens look at both low and high brightness. Transition speed and easing are adjustable.
- **Low-light tools.** Software dimming continues below 0% hardware brightness. LuxLink also offers a warmer night mode, an optional brightness indicator on both screens, and a blackout mode for screen cleaning.
- **Display controls.** Use DDC/CI to set external brightness and, when supported, contrast, volume, RGB gain, and input source. Main Settings also lets you choose available resolutions and refresh rates, change the primary display, and toggle mirroring.
- **Setup and shortcuts.** Save presets, customize the menu bar controls, launch at login, and export or import settings as JSON. LuxLink also supports keyboard shortcuts and command-line control.

## Requirements

- An Apple silicon Mac running macOS 26 Tahoe (macOS 26.0+) or later. Brightness sync requires an active MacBook built-in display.
- For hardware controls, both the external monitor and the connection must support DDC/CI. LuxLink detects available DDC/CI paths over DisplayPort, USB-C, and HDMI. Hardware controls currently target one detected external monitor.
- Building from source requires the Xcode command-line tools. If XcodeGen is installed, the build script also regenerates the Xcode project.

## Installation

Download the DMG or ZIP for Apple silicon from GitHub Releases. [GitHub Releases](https://github.com/Jane84894/LuxLink/releases/latest)

### Install from the DMG (recommended)

1. Open **LuxLink-macos-arm64.dmg**.
2. Drag **LuxLink.app** onto the **Applications** shortcut in the disk image window.
3. Eject the disk image and open LuxLink from Applications. Its icon appears in the macOS menu bar.

### Install from the ZIP

Download and extract **LuxLink-macos-arm64.zip**, drag **LuxLink.app** into Applications, then open it from there.

The release build is ad hoc signed. If macOS shows a developer verification alert on first launch, confirm the download source and follow Apple's instructions. [Apple Support](https://support.apple.com/en-us/102445)

### Build from source

Clone the repository and build the app in Terminal.

```sh
git clone https://github.com/Jane84894/LuxLink.git
cd LuxLink
./Scripts/build_and_install.sh
open build/LuxLink.app
```

To install the app in `/Applications`, run the commands below. This replaces any existing copy of LuxLink at that path.

```sh
./Scripts/build_and_install.sh --install
open /Applications/LuxLink.app
```

## Getting started

1. Connect the external monitor. If its on-screen settings have a DDC/CI option, make sure it is enabled.
2. Open LuxLink and click its icon in the macOS menu bar. Check that the panel lists your monitor as connected. If the monitor is missing, click the rescan button at the top of the panel. If you use a dock or adapter, try connecting the monitor directly to your Mac and scanning again.
3. Choose the synced mode and use the MacBook’s brightness keys. The external monitor follows the calibration curve. To adjust how the two screens match, open **Main Settings** and add points to the calibration curve.
4. For scheduled dimming, choose the clock mode and configure the times and brightness levels in the display scheduling settings. For direct control, choose manual mode and use the external brightness slider.

Negative values on the external brightness slider use software dimming. Use `⌥F1` or `⌃⌥↓` to dim, and `⌥F2` or `⌃⌥↑` to brighten. These shortcuts require no Accessibility permission.

On macOS 26 and later, enable both switches under **Main Settings → Sync and Advanced → Brightness Overlay on Both Displays** to replace the macOS overlay when using the built-in display brightness keys. Click **Grant Accessibility Access**, allow LuxLink in System Settings, then return to LuxLink.

### Interface language

In **Main Settings → Configuration & System → App language**, choose Simplified Chinese, English, Japanese, Korean, or Spanish. LuxLink follows your macOS language preferences by default and falls back to English. Changes take effect immediately and persist after you reopen LuxLink.

### Command line

The installer creates a `luxlink` command when `/opt/homebrew/bin` exists and is writable. You can also run the executable inside the app bundle by replacing `luxlink` below with `/Applications/LuxLink.app/Contents/MacOS/LuxLink`.

```sh
luxlink status
luxlink set brightness 55
luxlink mode manual
luxlink --help
```

The `mode` command requires the menu bar app to be running. Use `status` to check the built-in display brightness, the external monitor’s DDC/CI connection, and the hardware values the monitor reports.

## Release builds

Run **Build macOS release** manually in GitHub Actions to build the Apple silicon DMG and ZIP. Pushing a version tag that starts with `v`, such as `v1.0.0`, publishes both packages and the installation instructions to the corresponding GitHub Release. [Build workflow](.github/workflows/release.yml)
