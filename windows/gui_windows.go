//go:build windows

package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

var kernel32 = syscall.NewLazyDLL("kernel32.dll")
var gdi32 = syscall.NewLazyDLL("gdi32.dll")
var moduleHandle = kernel32.NewProc("GetModuleHandleW")
var registerClass = user32.NewProc("RegisterClassExW")
var createWindow = user32.NewProc("CreateWindowExW")
var defaultProc = user32.NewProc("DefWindowProcW")
var getMessage = user32.NewProc("GetMessageW")
var translateMessage = user32.NewProc("TranslateMessage")
var dispatchMessage = user32.NewProc("DispatchMessageW")
var postMessage = user32.NewProc("PostMessageW")
var postQuit = user32.NewProc("PostQuitMessage")
var sendMessage = user32.NewProc("SendMessageW")
var showWindow = user32.NewProc("ShowWindow")
var getText = user32.NewProc("GetWindowTextW")
var setText = user32.NewProc("SetWindowTextW")
var enableWindow = user32.NewProc("EnableWindow")
var loadCursor = user32.NewProc("LoadCursorW")
var isDialogMessage = user32.NewProc("IsDialogMessageW")
var stockObject = gdi32.NewProc("GetStockObject")
var setDPIAware = user32.NewProc("SetProcessDPIAware")

const (
	idSave = 100 + iota
	idScan
	idReadDDC
	idBright
	idContrast
	idVolume
	idMac
	idHDMI1
	idHDMI2
	idDP2
	idReadWLED
	idOnWLED
	idOffWLED
	idBrightWLED
	idCCTWLED
	idFollowWLED
	idFindMac
	idPairMac
	idLogin
	idOpenQuick
)
const jobMessage = 0x8001

type windowClass struct {
	size, style                                               uint32
	proc                                                      uintptr
	classExtra, windowExtra                                   int32
	instance, icon, cursor, background, menu, name, smallIcon uintptr
}
type winMsg struct {
	window         uintptr
	message        uint32
	wParam, lParam uintptr
	timestamp      uint32
	x, y           int32
	private        uint32
}

type jobResult struct {
	action func()
	err    error
	status string
}
type bridgeGUI struct {
	h, controlParent, instance, font                 uintptr
	path                                             string
	monitor, status, pairStatus, peerSelect, login   uintptr
	paired                                           Config
	peers                                            []pairPeer
	tray                                             trayUI
	background, titleFont, smallTitleFont            uintptr
	dpi                                              int
	headings                                         map[uintptr]bool
	wledAddress, wledBrightness, wledCCT, wledStatus uintptr
	values                                           [3]uintptr
	buttons                                          []uintptr
	items                                            []uintptr
	done                                             chan jobResult
	cancel                                           context.CancelFunc
	busy                                             bool
	followWLED, powerNotify                          uintptr
	pendingPower                                     byte
	hasPendingPower                                  bool
}

func put(h uintptr, s string) {
	p, _ := syscall.UTF16PtrFromString(strings.ReplaceAll(s, "\x00", ""))
	setText.Call(h, uintptr(unsafe.Pointer(p)))
	runtime.KeepAlive(p)
}
func take(h uintptr) string {
	var v [512]uint16
	getText.Call(h, uintptr(unsafe.Pointer(&v[0])), uintptr(len(v)))
	return strings.TrimSpace(syscall.UTF16ToString(v[:]))
}
func (g *bridgeGUI) control(class, caption string, style uint32, x, y, w, h, id int) uintptr {
	c, _ := syscall.UTF16PtrFromString(class)
	t, _ := syscall.UTF16PtrFromString(caption)
	parent := g.h
	if g.controlParent != 0 {
		parent = g.controlParent
	}
	out, _, _ := createWindow.Call(0, uintptr(unsafe.Pointer(c)), uintptr(unsafe.Pointer(t)), uintptr(0x50000000|style), uintptr(g.dp(x)), uintptr(g.dp(y)), uintptr(g.dp(w)), uintptr(g.dp(h)), parent, uintptr(id), g.instance, 0)
	runtime.KeepAlive(c)
	runtime.KeepAlive(t)
	if out != 0 {
		sendMessage.Call(out, 0x30, g.font, 1)
	}
	return out
}
func (g *bridgeGUI) label(s string, x, y, w int) uintptr {
	return g.control("STATIC", s, 0, x, y, w, 23, 0)
}
func (g *bridgeGUI) button(s string, id, x, y, w int) uintptr {
	h := g.control("BUTTON", s, 0x10000, x, y, w, 28, id)
	g.buttons = append(g.buttons, h)
	return h
}
func (g *bridgeGUI) edit(x, y, w int, password bool) uintptr {
	flags := uint32(0x00810080)
	if password {
		flags |= 0x20
	}
	h := g.control("EDIT", "", flags, x, y, w, 26, 0)
	g.items = append(g.items, h)
	sendMessage.Call(h, 0x00c5, 400, 0)
	return h
}

const uiBackground = 0x00faf8f5

func (g *bridgeGUI) dp(n int) int {
	if g.dpi == 0 {
		return n
	}
	return (n*g.dpi + 48) / 96
}
func (g *bridgeGUI) heading(s string, x, y, w int) uintptr {
	h := g.control("STATIC", s, 0, x, y, w, 34, 0)
	f := g.smallTitleFont
	if s == "LuxLink" || s == "LuxLink 设置" {
		f = g.titleFont
	}
	if f != 0 {
		sendMessage.Call(h, 0x30, f, 1)
	}
	g.headings[h] = true
	return h
}
func (g *bridgeGUI) staticColor(dc, h uintptr) uintptr {
	setBkColor.Call(dc, uiBackground)
	color := uintptr(0x00413831)
	if g.headings[h] {
		color = 0x00834922
	}
	setTextColor.Call(dc, color)
	return g.background
}
func uiFont(px int, weight uintptr) uintptr {
	face, _ := syscall.UTF16PtrFromString("Microsoft YaHei UI")
	f, _, _ := createFont.Call(uintptr(-px), 0, 0, 0, weight, 0, 0, 0, 1, 0, 0, 5, 0, uintptr(unsafe.Pointer(face)))
	runtime.KeepAlive(face)
	return f
}
func (g *bridgeGUI) controls() {
	g.heading("LuxLink 设置", 26, 16, 470)
	g.label("显示器、Mac 协同和局域网灯光", 27, 55, 650)
	g.button("快捷面板", idOpenQuick, 538, 20, 109)
	g.heading("01   显示器", 26, 86, 650)
	g.monitor = g.control("COMBOBOX", "", 0x00210042, 27, 119, 379, 340, 0)
	g.items = append(g.items, g.monitor)
	sendMessage.Call(g.monitor, 0x0141, 127, 0)
	g.button("重新发现", idScan, 419, 119, 109)
	g.button("读回参数", idReadDDC, 538, 119, 109)
	for i, f := range monitorFeatures {
		x := 27 + i*210
		g.label(f.label, x, 174, 53)
		g.values[i] = g.edit(x+58, 170, 50, false)
		g.label("%", x+114, 174, 20)
		g.button("应用", idBright+i, x+137, 169, 62)
	}
	g.label("输入切换放在托盘快捷面板，点击右下角 LuxLink 图标打开。", 27, 211, 670)
	g.heading("02   Mac 协同配对", 26, 250, 650)
	g.label("先在 Mac 的 LuxLink 配对页开启配对，再在这里查找。", 27, 284, 647)
	g.peerSelect = g.control("COMBOBOX", "", 0x00210003, 27, 317, 379, 230, 3050)
	g.items = append(g.items, g.peerSelect)
	g.button("查找 Mac", idFindMac, 419, 316, 109)
	g.button("开始配对", idPairMac, 538, 316, 109)
	g.pairStatus = g.label("尚未配对", 27, 356, 649)
	g.heading("03   WLED 灯光", 26, 391, 650)
	g.label("设备地址", 27, 431, 88)
	g.wledAddress = g.edit(120, 426, 268, false)
	g.button("刷新", idReadWLED, 400, 426, 70)
	g.button("开灯", idOnWLED, 480, 426, 70)
	g.button("关灯", idOffWLED, 561, 426, 70)
	g.label("亮度 %", 27, 476, 87)
	g.wledBrightness = g.edit(120, 471, 53, false)
	g.button("应用亮度", idBrightWLED, 182, 471, 92)
	g.label("色温 0–255", 315, 476, 102)
	g.wledCCT = g.edit(420, 471, 55, false)
	g.button("应用色温", idCCTWLED, 486, 471, 92)
	g.followWLED = g.control("BUTTON", "随 Windows 控制台亮屏/息屏（需保存）", 0x10003, 27, 509, 565, 24, idFollowWLED)
	g.items = append(g.items, g.followWLED)
	g.wledStatus = g.label("填入局域网 IPv4 后刷新。色温需设备支持。", 27, 541, 660)
	g.login = g.control("BUTTON", "登录 Windows 时自动启动到托盘", 0x10003, 27, 579, 551, 25, idLogin)
	g.button("保存设置", idSave, 538, 578, 109)
	g.status = g.control("STATIC", "", 0, 27, 617, 635, 48, 0)
	if loginEnabled() {
		sendMessage.Call(g.login, 0x00f1, 1, 0)
	}
	if c, err := loadConfig(g.path); err == nil {
		g.paired = c
		put(g.monitor, c.MonitorDescription)
		g.updatePairStatus()
	} else if !os.IsNotExist(err) {
		g.statusSet("读取配置失败；可重新配对。")
	}
	if b, err := os.ReadFile(filepath.Join(filepath.Dir(g.path), "wled-address.txt")); err == nil && len(b) < 256 {
		put(g.wledAddress, string(b))
	}
	if b, err := os.ReadFile(filepath.Join(filepath.Dir(g.path), "wled-follow.txt")); err == nil && string(b) == "enabled" {
		sendMessage.Call(g.followWLED, 0x00f1, 1, 0)
		if err := g.registerPower(); err != nil {
			g.statusSet(err.Error())
		}
	}
}
func (g *bridgeGUI) config() Config { c := g.paired; c.MonitorDescription = take(g.monitor); return c }
func (g *bridgeGUI) statusSet(s string) {
	put(g.status, s)
	if g.tray.status != 0 {
		put(g.tray.status, s)
	}
}
func (g *bridgeGUI) busySet(b bool) {
	g.busy = b
	var val uintptr
	if !b {
		val = 1
	}
	for _, h := range g.buttons {
		enableWindow.Call(h, val)
	}
	for _, h := range g.items {
		enableWindow.Call(h, val)
	}
}
func (g *bridgeGUI) job(status string, fn func(context.Context) jobResult) {
	g.pairJob(status, 16*time.Second, fn)
}
func (g *bridgeGUI) pairJob(status string, timeout time.Duration, fn func(context.Context) jobResult) {
	if g.busy {
		return
	}
	g.statusSet(status)
	g.busySet(true)
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	g.cancel = cancel
	go func() {
		defer cancel()
		result := fn(ctx)
		g.done <- result
		postMessage.Call(g.h, jobMessage, 0, 0)
	}()
}
func (g *bridgeGUI) confirm(text string) bool {
	body, _ := syscall.UTF16PtrFromString(text)
	title, _ := syscall.UTF16PtrFromString("LuxLink")
	owner := g.h
	if g.tray.h != 0 {
		if v, _, _ := isWindowVisible.Call(g.tray.h); v != 0 {
			owner = g.tray.h
			g.tray.held = true
			defer func() { g.tray.held = false }()
		}
	}
	r, _, _ := messageBoxW.Call(owner, uintptr(unsafe.Pointer(body)), uintptr(unsafe.Pointer(title)), 0x4|0x20|0x100)
	runtime.KeepAlive(body)
	runtime.KeepAlive(title)
	return r == 6
}
func (g *bridgeGUI) scan() {
	old := take(g.monitor)
	g.job("正在发现显示器…", func(_ context.Context) jobResult {
		ms, err := readPhysicalMonitors()
		if err != nil {
			return jobResult{err: err}
		}
		defer closeMonitors(ms)
		var names []string
		seen := map[string]bool{}
		for _, m := range ms {
			n := monitorName(m)
			if n != "" && !seen[strings.ToLower(n)] {
				seen[strings.ToLower(n)] = true
				names = append(names, n)
			}
		}
		return jobResult{status: "显示器列表已更新。请选中目标显示器。", action: func() {
			sendMessage.Call(g.monitor, 0x014b, 0, 0)
			for _, n := range names {
				p, _ := syscall.UTF16PtrFromString(n)
				sendMessage.Call(g.monitor, 0x0143, 0, uintptr(unsafe.Pointer(p)))
				runtime.KeepAlive(p)
			}
			if old == "" && len(names) == 1 {
				sendMessage.Call(g.monitor, 0x014e, 0, 0)
			} else {
				put(g.monitor, old)
			}
		}}
	})
}
func (g *bridgeGUI) readMonitor() {
	name := take(g.monitor)
	g.job("正在读回显示器参数…", func(_ context.Context) jobResult {
		var v [3]string
		var input string
		err := withMonitor(name, func(m physicalMonitor) error {
			for i, f := range monitorFeatures {
				cur, max, e := readFeature(m, f.code)
				if e == nil && max > 0 && max <= 65535 && cur <= max {
					v[i] = strconv.Itoa(int((cur*100 + max/2) / max))
				}
			}
			if cur, _, e := readFeature(m, inputFeature); e == nil {
				input = fmt.Sprintf("；当前设备报告输入 0x%02X", cur)
			}
			return nil
		})
		return jobResult{err: err, status: "读取完成，留空表示未读到或不支持" + input, action: func() {
			for i, s := range v {
				put(g.values[i], s)
			}
		}}
	})
}
func (g *bridgeGUI) setMonitor(i int) {
	n, err := strconv.Atoi(take(g.values[i]))
	if err != nil || n < 0 || n > 100 {
		g.statusSet("请输入 0–100 的整数。")
		return
	}
	name := take(g.monitor)
	g.job("正在写入显示器参数…", func(_ context.Context) jobResult {
		return jobResult{err: writeFeaturePercent(name, i, n), status: "已发送设置命令。可点「读回参数」检查。"}
	})
}
func (g *bridgeGUI) switchInput(id int) {
	c := g.config()
	if c.MonitorDescription == "" {
		g.statusSet("请先选择目标显示器。")
		return
	}
	if id == idMac {
		if _, err := c.validate(); err != nil {
			g.statusSet(err.Error())
			return
		}
		if !g.confirm("先恢复 Mac 的外屏输出。只有收到 Mac 确认后，才会发送 DP1 切换命令。现在切回 Mac 吗？") {
			return
		}
		g.job("正在等待 Mac 确认外屏…", func(ctx context.Context) jobResult {
			err := withMonitor(c.MonitorDescription, func(physicalMonitor) error { return nil })
			if err == nil {
				err = runSwitch(ctx, func(ctx context.Context) error { return requestRestore(ctx, c) }, func() error { return writeDP1(c.MonitorDescription) })
			}
			return jobResult{err: err, status: "已发送 DP1 切换命令，请以显示器画面为准。"}
		})
		return
	}
	code := map[int]uintptr{idHDMI1: 0x11, idHDMI2: 0x12, idDP2: 0x10}[id]
	g.job("正在发送输入源命令…", func(_ context.Context) jobResult {
		return jobResult{err: writeInput(c.MonitorDescription, code), status: "已发送输入源命令，请以显示器画面为准。"}
	})
}

func saveLocal(path string, data []byte) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	f, err := os.CreateTemp(dir, ".luxlink-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	_, writeErr := f.Write(data)
	closeErr := f.Close()
	if writeErr != nil {
		return writeErr
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(f.Name(), path)
}
func (g *bridgeGUI) save() {
	c := g.config()
	w := take(g.wledAddress)
	checked, _, _ := sendMessage.Call(g.followWLED, 0x00f0, 0, 0)
	if checked == 1 && w == "" {
		g.statusSet("要跟随屏幕，须先填写并保存 WLED 地址。")
		return
	}

	if w != "" {
		if _, err := newWLEDClient(w); err != nil {
			g.statusSet(err.Error())
			return
		}
	}
	b, err := json.MarshalIndent(c, "", "  ")
	if err == nil {
		err = saveLocal(g.path, b)
	}
	if err == nil {
		err = saveLocal(filepath.Join(filepath.Dir(g.path), "wled-address.txt"), []byte(w))
	}
	if err != nil {
		g.statusSet("配置未全部保存：" + err.Error())
		return
	}
	flag := "disabled"
	if checked == 1 {
		flag = "enabled"
	}
	if err := saveLocal(filepath.Join(filepath.Dir(g.path), "wled-follow.txt"), []byte(flag)); err != nil {
		g.statusSet("未能保存亮屏/息屏设置：" + err.Error())
		return
	}
	if checked == 1 {
		if err := g.registerPower(); err != nil {
			g.statusSet(err.Error())
			return
		}
	} else {
		g.unregisterPower()
	}
	g.statusSet("配置已保存在此 Windows 用户的本地应用目录。")
}

func (g *bridgeGUI) wled(id int) {
	c, err := newWLEDClient(take(g.wledAddress))
	if err != nil {
		g.statusSet(err.Error())
		return
	}
	var v int
	if id == idBrightWLED || id == idCCTWLED {
		field, max := g.wledBrightness, 100
		if id == idCCTWLED {
			field, max = g.wledCCT, 255
		}
		v, err = strconv.Atoi(take(field))
		if err != nil || v < 0 || v > max {
			g.statusSet(fmt.Sprintf("请输入 0–%d 的整数。", max))
			return
		}
	}
	g.job("正在与 WLED 通信…", func(ctx context.Context) jobResult {
		switch id {
		case idOnWLED, idOffWLED:
			err = c.SetPower(ctx, id == idOnWLED)
		case idBrightWLED:
			err = c.SetBrightness(ctx, v)
		case idCCTWLED:
			err = c.SetCCT(ctx, v)
		}
		if err != nil {
			return jobResult{err: err}
		}
		state, err := c.Read(ctx)
		if err != nil && id != idReadWLED {
			return jobResult{err: fmt.Errorf("设备已确认命令，但读取新状态失败：%v", err)}
		}
		if err != nil {
			return jobResult{err: err}
		}
		return jobResult{status: "WLED 状态已更新。", action: func() {
			power := "关灯"
			if state.On {
				power = "开灯"
			}
			color := "色温不支持"
			if state.SupportsCCT {
				color = "色温 " + strconv.Itoa(state.CCT)
				if state.MixedCCT {
					color += "（各分段不同，显示首段）"
				}
				put(g.wledCCT, strconv.Itoa(state.CCT))
			} else {
				put(g.wledCCT, "")
			}
			put(g.wledBrightness, strconv.Itoa(state.Brightness))
			put(g.wledStatus, fmt.Sprintf("%s  |  亮度 %d%%  |  %s", power, state.Brightness, color))
		}}
	})
}

func launchGUI(path string, hidden bool) error {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	if setDPIAware.Find() == nil {
		setDPIAware.Call()
	}
	instance, _, _ := moduleHandle.Call(0)
	className, _ := syscall.UTF16PtrFromString("LuxLinkBridgeSettingsV2")
	if existing, _, _ := findWindow.Call(uintptr(unsafe.Pointer(className)), 0); existing != 0 {
		if !hidden {
			postMessage.Call(existing, showSettingsMessage, 0, 0)
		}
		return nil
	}
	dpi := 96
	if p := user32.NewProc("GetDpiForSystem"); p.Find() == nil {
		if v, _, _ := p.Call(); v != 0 {
			dpi = int(v)
		}
	}
	g := &bridgeGUI{path: path, instance: instance, dpi: dpi, done: make(chan jobResult, 1), headings: map[uintptr]bool{}}
	g.font = uiFont(g.dp(15), 400)
	if g.font == 0 {
		g.font, _, _ = stockObject.Call(17)
	}
	g.smallTitleFont = uiFont(g.dp(18), 700)
	g.titleFont = uiFont(g.dp(23), 700)
	g.background, _, _ = createSolidBrush.Call(uiBackground)
	g.tray.taskbarCreated = messageNumber("TaskbarCreated")
	title, _ := syscall.UTF16PtrFromString("LuxLink · Windows 显示器与灯光")
	cb := syscall.NewCallback(func(h uintptr, m uint32, w, l uintptr) uintptr {
		switch m {
		case g.tray.taskbarCreated:
			if m != 0 {
				g.installTray()
				return 0
			}
		case 0x0010:
			if g.tray.ready {
				showWindow.Call(g.h, 0)
				return 0
			}
		case trayMessage:
			g.trayEvent(l)
			return 0
		case showSettingsMessage:
			g.settings()
			return 0
		case 0x0138:
			return g.staticColor(w, l)
		case 2:
			g.trayRemove()
			g.unregisterPower()
			if g.cancel != nil {
				g.cancel()
			}
			postQuit.Call(0)
			return 0
		case 0x0218:
			if w == 0x8013 && g.powerNotify != 0 && l != 0 {
				g.handlePower(l)
				return 1
			}
		case jobMessage:
			select {
			case r := <-g.done:
				g.busySet(false)
				g.cancel = nil
				if r.err != nil {
					g.statusSet(r.err.Error())
				} else {
					if r.status != "" {
						g.statusSet(r.status)
					}
					if r.action != nil {
						r.action()
					}
				}
				g.drainPower()
			default:
			}
			return 0
		case 0x0111:
			id := int(w & 0xffff)
			if g.busy || (w>>16)&0xffff != 0 {
				break
			}
			switch id {
			case idOpenQuick:
				g.toggleQuick()
			case idSave:
				g.save()
			case idFindMac:
				g.discoverMac()
			case idPairMac:
				g.pairMac()
			case idLogin:
				v, _, _ := sendMessage.Call(g.login, 0x00f0, 0, 0)
				if err := loginStart(v == 1); err != nil {
					reset := uintptr(0)
					if loginEnabled() {
						reset = 1
					}
					sendMessage.Call(g.login, 0x00f1, reset, 0)
					g.statusSet(err.Error())
				} else if v == 1 {
					g.statusSet("已启用登录自动启动。")
				} else {
					g.statusSet("已关闭登录自动启动。")
				}
			case idScan:
				g.scan()
			case idReadDDC:
				g.readMonitor()
			case idBright, idContrast, idVolume:
				g.setMonitor(id - idBright)
			case idMac, idHDMI1, idHDMI2, idDP2:
				g.switchInput(id)
			case idReadWLED, idOnWLED, idOffWLED, idBrightWLED, idCCTWLED:
				g.wled(id)
			}
			return 0
		}
		r, _, _ := defaultProc.Call(h, uintptr(m), w, l)
		return r
	})
	cursor, _, _ := loadCursor.Call(0, 32512)
	wc := windowClass{proc: cb, instance: instance, background: g.background, cursor: cursor, name: uintptr(unsafe.Pointer(className))}
	wc.size = uint32(unsafe.Sizeof(wc))
	if a, _, e := registerClass.Call(uintptr(unsafe.Pointer(&wc))); a == 0 {
		return fmt.Errorf("无法注册窗口：%v", e)
	}
	h, _, e := createWindow.Call(0, uintptr(unsafe.Pointer(className)), uintptr(unsafe.Pointer(title)), 0x00ca0000, 0x80000000, 0x80000000, uintptr(g.dp(692)), uintptr(g.dp(712)), 0, 0, instance, 0)
	runtime.KeepAlive(className)
	runtime.KeepAlive(title)
	if h == 0 {
		return fmt.Errorf("无法创建窗口：%v", e)
	}
	g.h = h
	g.controls()
	defer func() {
		for _, h := range []uintptr{g.smallTitleFont, g.titleFont, g.background} {
			if h != 0 {
				deleteObject.Call(h)
			}
		}
	}()
	if err := g.makeQuick(cursor); err != nil {
		g.statusSet("未能创建托盘快捷面板：" + err.Error())
		hidden = false
	}
	if g.tray.h != 0 && !g.installTray() {
		g.statusSet("系统未能添加托盘图标。")
		hidden = false
	}
	if !hidden {
		showWindow.Call(h, 5)
	}
	g.scan()
	var msg winMsg
	for {
		m, _, e := getMessage.Call(uintptr(unsafe.Pointer(&msg)), 0, 0, 0)
		if int32(m) == -1 {
			return fmt.Errorf("界面消息错误：%v", e)
		}
		if m == 0 {
			return nil
		}
		target := h
		if v, _, _ := isWindowVisible.Call(g.tray.h); v != 0 {
			target = g.tray.h
		}
		handled, _, _ := isDialogMessage.Call(target, uintptr(unsafe.Pointer(&msg)))
		if handled == 0 {
			translateMessage.Call(uintptr(unsafe.Pointer(&msg)))
			dispatchMessage.Call(uintptr(unsafe.Pointer(&msg)))
		}
	}
}
