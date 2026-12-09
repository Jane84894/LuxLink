# LuxLink

[简体中文](README.md) · English

LuxLink is a macOS menu bar app that adjusts an external monitor’s hardware backlight to follow your MacBook’s built-in display. You can also follow a day and night schedule, adjust external displays independently, or dim them as a group.

## Screenshots

**Main Settings**

![LuxLink Main Settings showing sync modes, display brightness, and transition settings](docs/screenshots/main-settings-en.png)

**Brightness Calibration**

![LuxLink brightness mapping curve with calibration points for the built-in and external displays](docs/screenshots/brightness-calibration-en.png)

## Features

- **Brightness sync.** Match gray and white swatches at three brightness levels to build a calibration curve. LuxLink remembers each monitor’s curve, minimum brightness, and sync mode.
- **Multi-display dimming and hold.** Adjust each monitor or control a brightness group with individual offsets. Hold the current brightness for 15, 30, or 60 minutes.
- **Low-light tools.** Software dimming continues below 0% hardware brightness. LuxLink also offers a warmer night mode, an optional brightness indicator on both screens, and a blackout mode for screen cleaning.
- **Display controls.** LuxLink uses DDC/CI for external backlight control when available and falls back to software dimming automatically. Contrast, volume, RGB gain, and input source depend on DDC/CI support. Main Settings also includes resolution, refresh rate, primary display, and mirroring options.
- **Setup and shortcuts.** Save presets, customize the menu bar controls, launch at login, and export or import settings as JSON. LuxLink also supports keyboard shortcuts and command-line control.

## Requirements

- An Apple silicon Mac running macOS 26 Tahoe (macOS 26.0+) or later. Brightness sync requires an active MacBook built-in display.
- For hardware controls, both the external monitor and the connection must support DDC/CI. LuxLink detects available DDC/CI paths over DisplayPort, USB-C, and HDMI. Each confidently matched DDC/CI channel supports hardware dimming. Other extended displays use software dimming. Contrast, volume, input source, and RGB controls target the primary external display.
- Building from source requires the Xcode command-line tools. Native Shortcuts actions require a full Xcode build. If XcodeGen is installed, the build script also regenerates the Xcode project.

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
3. Choose the synced mode and use the MacBook’s brightness keys. The external monitor follows the calibration curve. To adjust how the two screens match, open **Main Settings** and run the Display Calibration Assistant or add points to the curve manually.
4. For scheduled dimming, choose the clock mode and configure the times and brightness levels in the display scheduling settings. For direct control, choose manual mode and use the external brightness slider.

Negative values on the external brightness slider use software dimming. Use `⌥F1` or `⌃⌥↓` to dim, and `⌥F2` or `⌃⌥↑` to brighten. These shortcuts require no Accessibility permission.

When LuxLink shows **Software Dimming**, the slider, brightness sync, and clock schedule continue to dim the external image. In this mode, 100% corresponds to the monitor’s current backlight setting. The fallback works independently on external displays in extended desktop mode.

Turn on **Force Software Dimming** under **Main Settings → Sync and Advanced** to start using software dimming for external displays immediately. Turn it off to prefer DDC/CI with automatic fallback to software dimming.

On macOS 26 and later, enable both switches under **Main Settings → Sync and Advanced → Brightness Overlay on Both Displays** to replace the macOS overlay when using the built-in display brightness keys. Click **Grant Accessibility Access**, allow LuxLink in System Settings, then return to LuxLink. Launch the same installed copy at `/Applications/LuxLink.app`. macOS may ask you to grant access again after updating an ad hoc-signed build. Maintainers with a signing certificate can set `LUXLINK_SIGN_IDENTITY` to use a consistent signing identity.

### Multiple displays, diagnostics, and Shortcuts

- Open **Main Settings → Displays and Schedule → Display Brightness Profiles** to set each external display’s mode, minimum, group membership, and offset. Calibration requires the built-in display and extended mode.
- Open **Multi-display brightness** in the menu bar to adjust each display or the group. **Hold Brightness** pauses automatic dimming until the chosen time expires.
- If brightness control fails, copy a report from **Main Settings → Configuration & System**. It includes recent DDC activity, reconnects, and transitions to software dimming, with display names and serial numbers omitted.
- A full Xcode build provides **Set External Display Brightness** and **Apply Display Preset** under LuxLink in macOS Shortcuts. With a command-line-tools build, use a **Run Shell Script** action while LuxLink is running. For example, run `/Applications/LuxLink.app/Contents/MacOS/LuxLink set brightness 45` or `/Applications/LuxLink.app/Contents/MacOS/LuxLink preset '夜间护眼'`. If the app is elsewhere, use its actual path.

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

The `mode` command and software dimming require the menu bar app to be running. Use `status` to check the built-in display brightness, the external monitor’s DDC/CI connection, and the hardware values the monitor reports.

## Release builds

Run **Build macOS release** manually in GitHub Actions to build the Apple silicon DMG and ZIP. Pushing a version tag that starts with `v`, such as `v1.0.0`, publishes both packages and the installation instructions to the corresponding GitHub Release. [Build workflow](.github/workflows/release.yml)

### WLED LAN Lighting Integration

Enter the WLED controller's local network IPv4 address under **Main Settings → Display & Schedule**. You can first click **Test Connection** for a read-only check. When **Turn on when the display wakes, turn off when it sleeps** is enabled, while LuxLink is running it controls the power of the entire controller in response to macOS display sleep and wake events. It does not change brightness, color temperature, presets, or segment configuration. After changing the address, re-enable the integration. The Mac and WLED must be able to communicate; reserving a fixed address for the controller in your router is recommended. Turning off an external display with its physical button may not trigger a macOS display sleep event. If the computer disconnects from the network before entering system sleep, the command to turn the lights off may not be delivered.

Under **Main Settings → Menu Bar Components**, you can enable and reorder the **WLED Color Temperature Slider**. You can also adjust color temperature directly under **Display & Schedule**. The slider reads the actual WLED state and adjusts all CCT-capable LED strips on the same controller together. It changes only color temperature—not power or brightness—and operates independently of the display wake integration.

### Built-in display only

Choose **Use Built-in Display Only** from the Input Source controls to temporarily remove external displays from the Mac desktop without unplugging them. Switch the monitor back to the Mac input before choosing **Restore External Displays**. This experimental feature does not switch the monitor input for you. [Usage and recovery notes](docs/internal-display-only.md).
