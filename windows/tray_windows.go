//go:build windows

package main

import (
	"context"
	"fmt"
	"runtime"
	"strconv"
	"syscall"
	"unsafe"
)

var shell32 = syscall.NewLazyDLL("shell32.dll")
var comctl32 = syscall.NewLazyDLL("comctl32.dll")
var shellNotify = shell32.NewProc("Shell_NotifyIconW")
var shellRect = shell32.NewProc("Shell_NotifyIconGetRect")
var registerMessage = user32.NewProc("RegisterWindowMessageW")
var loadIcon = user32.NewProc("LoadIconW")
var getCursorPos = user32.NewProc("GetCursorPos")
var monitorFromPoint = user32.NewProc("MonitorFromPoint")
var getMonitorInfo = user32.NewProc("GetMonitorInfoW")
var setWindowPos = user32.NewProc("SetWindowPos")
var isWindowVisible = user32.NewProc("IsWindowVisible")
var foregroundWindow = user32.NewProc("SetForegroundWindow")
var setFocus = user32.NewProc("SetFocus")
var createPopupMenu = user32.NewProc("CreatePopupMenu")
var appendMenu = user32.NewProc("AppendMenuW")
var trackPopupMenu = user32.NewProc("TrackPopupMenu")
var destroyMenu = user32.NewProc("DestroyMenu")
var destroyWindow = user32.NewProc("DestroyWindow")
var findWindow = user32.NewProc("FindWindowW")
var initCommonControlsEx = comctl32.NewProc("InitCommonControlsEx")
var createFont = gdi32.NewProc("CreateFontW")
var createSolidBrush = gdi32.NewProc("CreateSolidBrush")
var setTextColor = gdi32.NewProc("SetTextColor")
var setBkColor = gdi32.NewProc("SetBkColor")
var deleteObject = gdi32.NewProc("DeleteObject")
var getDpiForWindow = user32.NewProc("GetDpiForWindow")

const (
	trayMessage         = 0x8010
	showSettingsMessage = 0x8011
	idSettings          = 301
	idQuit              = 302
	idQuickBrightness   = 303
	idQuickSlider       = 304
	idQuickRead         = 305
)

type winPoint struct{ x, y int32 }
type winRect struct{ left, top, right, bottom int32 }

func (r winRect) native() popupRect {
	return popupRect{int(r.left), int(r.top), int(r.right), int(r.bottom)}
}

type monitorInfo struct {
	size          uint32
	monitor, work winRect
	flags         uint32
}
type notifyIdentifier struct {
	size uint32
	hwnd uintptr
	id   uint32
	guid [16]byte
}
type notifyIcon struct {
	size               uint32
	hwnd               uintptr
	id, flags, message uint32
	icon               uintptr
	tip                [128]uint16
	state, stateMask   uint32
	info               [256]uint16
	version            uint32
	infoTitle          [64]uint16
	infoFlags          uint32
	guid               [16]byte
	balloon            uintptr
}
type trayUI struct {
	h, status, caption, slider, value, monitor uintptr
	ready, held                                bool
	width, height, dpi                         int
	taskbarCreated                             uint32
}

func initControls() {
	if initCommonControlsEx.Find() != nil {
		return
	}
	v := [2]uint32{8, 4}
	initCommonControlsEx.Call(uintptr(unsafe.Pointer(&v[0])))
}
func messageNumber(name string) uint32 {
	p, _ := syscall.UTF16PtrFromString(name)
	r, _, _ := registerMessage.Call(uintptr(unsafe.Pointer(p)))
	runtime.KeepAlive(p)
	return uint32(r)
}
func (g *bridgeGUI) installTray() bool {
	d := notifyIcon{hwnd: g.h, id: 1, flags: 1 | 2 | 4, message: trayMessage}
	d.size = uint32(unsafe.Sizeof(d))
	d.icon, _, _ = loadIcon.Call(0, 32512)
	copy(d.tip[:], syscall.StringToUTF16("LuxLink · 显示器快捷控制"))
	v, _, _ := shellNotify.Call(0, uintptr(unsafe.Pointer(&d)))
	g.tray.ready = v != 0
	if g.tray.ready {
		d.version = 4
		shellNotify.Call(4, uintptr(unsafe.Pointer(&d)))
	}
	return g.tray.ready
}
func (g *bridgeGUI) trayRemove() {
	if !g.tray.ready {
		return
	}
	d := notifyIcon{hwnd: g.h, id: 1}
	d.size = uint32(unsafe.Sizeof(d))
	shellNotify.Call(2, uintptr(unsafe.Pointer(&d)))
	g.tray.ready = false
}
func (g *bridgeGUI) trayEvent(b uintptr) {
	switch uint32(b) & 0xffff {
	case 0x0202, 0x0400, 0x0401:
		g.toggleQuick()
	case 0x0205, 0x007b:
		g.trayMenu()
	}
}
func (g *bridgeGUI) settings() {
	showWindow.Call(g.tray.h, 0)
	showWindow.Call(g.h, 9)
	foregroundWindow.Call(g.h)
}
func (g *bridgeGUI) trayMenu() {
	showWindow.Call(g.tray.h, 0)
	m, _, _ := createPopupMenu.Call()
	if m == 0 {
		return
	}
	defer destroyMenu.Call(m)
	for i, s := range []string{"打开设置", "退出 LuxLink"} {
		p, _ := syscall.UTF16PtrFromString(s)
		appendMenu.Call(m, 0, uintptr(idSettings+i), uintptr(unsafe.Pointer(p)))
		runtime.KeepAlive(p)
	}
	var pt winPoint
	getCursorPos.Call(uintptr(unsafe.Pointer(&pt)))
	foregroundWindow.Call(g.h)
	v, _, _ := trackPopupMenu.Call(m, 0x0102, uintptr(pt.x), uintptr(pt.y), 0, g.h, 0)
	postMessage.Call(g.h, 0, 0, 0)
	if v == idSettings {
		g.settings()
	} else if v == idQuit {
		destroyWindow.Call(g.h)
	}
}
func (g *bridgeGUI) toggleQuick() {
	if g.tray.h == 0 {
		return
	}
	if v, _, _ := isWindowVisible.Call(g.tray.h); v != 0 {
		showWindow.Call(g.tray.h, 0)
		return
	}
	var point winPoint
	getCursorPos.Call(uintptr(unsafe.Pointer(&point)))
	anchor := winRect{point.x, point.y, point.x, point.y}
	if shellRect.Find() == nil {
		key := notifyIdentifier{hwnd: g.h, id: 1}
		key.size = uint32(unsafe.Sizeof(key))
		shellRect.Call(uintptr(unsafe.Pointer(&key)), uintptr(unsafe.Pointer(&anchor)))
		if anchor == (winRect{}) {
			anchor = winRect{point.x, point.y, point.x, point.y}
		}
	}
	// POINT by value occupies one eight-byte argument on Windows x64.
	pt := uint64(uint32((anchor.left+anchor.right)/2)) | uint64(uint32((anchor.top+anchor.bottom)/2))<<32
	mon, _, _ := monitorFromPoint.Call(uintptr(pt), 2)
	mi := monitorInfo{size: uint32(unsafe.Sizeof(monitorInfo{}))}
	v, _, _ := getMonitorInfo.Call(mon, uintptr(unsafe.Pointer(&mi)))
	if v == 0 {
		return
	}
	x, y := placePopup(anchor.native(), mi.work.native(), g.tray.width, g.tray.height, 8)
	put(g.tray.monitor, take(g.monitor))
	setWindowPos.Call(g.tray.h, ^uintptr(0), uintptr(x), uintptr(y), uintptr(g.tray.width), uintptr(g.tray.height), 0x40)
	foregroundWindow.Call(g.tray.h)
	setFocus.Call(g.tray.slider)
	if !g.busy {
		g.quickRead()
	}
}
func (g *bridgeGUI) quickRead() {
	name := take(g.monitor)
	if name == "" {
		g.statusSet("请在设置中选择显示器。")
		return
	}
	g.job("正在读取显示器亮度…", func(_ context.Context) jobResult {
		var percent uint32
		err := withMonitor(name, func(m physicalMonitor) error {
			cur, upper, e := readFeature(m, 0x10)
			if e != nil || upper == 0 || upper > 65535 || cur > upper {
				return fmt.Errorf("无法读取该显示器的 DDC 亮度")
			}
			percent = (cur*100 + upper/2) / upper
			return nil
		})
		return jobResult{err: err, status: "已读回显示器亮度", action: func() { g.quickValue(int(percent)); put(g.values[0], strconv.Itoa(int(percent))) }}
	})
}
func (g *bridgeGUI) quickValue(n int) {
	sendMessage.Call(g.tray.slider, 0x0405, 1, uintptr(n))
	put(g.tray.value, fmt.Sprintf("%d%%", n))
}
func (g *bridgeGUI) quickApply() {
	v, _, _ := sendMessage.Call(g.tray.slider, 0x0400, 0, 0)
	put(g.values[0], strconv.Itoa(int(v)))
	g.setMonitor(0)
}
func (g *bridgeGUI) makeQuick(cursor uintptr) error {
	initControls()
	class, _ := syscall.UTF16PtrFromString("LuxLinkQuickWindow")
	cb := syscall.NewCallback(func(h uintptr, m uint32, w, l uintptr) uintptr {
		switch m {
		case 0x0006:
			if uint16(w) == 0 && !g.tray.held {
				showWindow.Call(h, 0)
			}
		case 0x0010:
			showWindow.Call(h, 0)
			return 0
		case 0x0138:
			r := g.staticColor(w, l)
			if r != 0 {
				return r
			}
		case 0x0114:
			if l == g.tray.slider {
				v, _, _ := sendMessage.Call(l, 0x0400, 0, 0)
				put(g.tray.value, fmt.Sprintf("%d%%", v))
				return 0
			}
		case 0x0111:
			switch int(w & 0xffff) {
			case idSettings:
				g.settings()
			case idQuickRead:
				if !g.busy {
					g.quickRead()
				}
			case idQuickBrightness:
				if !g.busy {
					g.quickApply()
				}
			case idMac, idHDMI1, idHDMI2, idDP2:
				if !g.busy {
					g.switchInput(int(w & 0xffff))
				}
			}
			return 0
		}
		r, _, _ := defaultProc.Call(h, uintptr(m), w, l)
		return r
	})
	wc := windowClass{proc: cb, instance: g.instance, background: g.background, cursor: cursor, name: uintptr(unsafe.Pointer(class))}
	wc.size = uint32(unsafe.Sizeof(wc))
	if v, _, e := registerClass.Call(uintptr(unsafe.Pointer(&wc))); v == 0 {
		return e
	}
	g.tray.width, g.tray.height = g.dp(354), g.dp(257)
	h, _, e := createWindow.Call(0x00000088, uintptr(unsafe.Pointer(class)), 0, 0x80800000, 0, 0, uintptr(g.tray.width), uintptr(g.tray.height), g.h, 0, g.instance, 0)
	runtime.KeepAlive(class)
	if h == 0 {
		return e
	}
	g.tray.h = h
	g.controlParent = h
	g.tray.caption = g.heading("LuxLink", 14, 11, 212)
	g.button("设置", idSettings, 274, 11, 64)
	g.tray.monitor = g.label("", 14, 43, 321)
	g.label("亮度", 14, 71, 50)
	g.tray.value = g.label("—", 281, 71, 55)
	g.tray.slider = g.control("msctls_trackbar32", "", 0x00010010, 12, 96, 233, 25, idQuickSlider)
	g.items = append(g.items, g.tray.slider)
	sendMessage.Call(g.tray.slider, 0x0406, 1, 100<<16)
	g.button("应用", idQuickBrightness, 251, 95, 87)
	g.label("输入源", 14, 135, 85)
	g.button("切回 Mac · DP1", idMac, 14, 158, 126)
	g.button("HDMI 1", idHDMI1, 146, 158, 60)
	g.button("HDMI 2", idHDMI2, 211, 158, 62)
	g.button("DP 2", idDP2, 278, 158, 60)
	g.tray.status = g.control("STATIC", "待连接", 0, 14, 200, 323, 44, 0)
	g.controlParent = 0
	return nil
}
