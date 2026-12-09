//go:build windows

package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

var (
	user32              = syscall.NewLazyDLL("user32.dll")
	dxva2               = syscall.NewLazyDLL("dxva2.dll")
	messageBoxW         = user32.NewProc("MessageBoxW")
	enumDisplayMonitors = user32.NewProc("EnumDisplayMonitors")
	numberPhysical      = dxva2.NewProc("GetNumberOfPhysicalMonitorsFromHMONITOR")
	getPhysical         = dxva2.NewProc("GetPhysicalMonitorsFromHMONITOR")
	destroyPhysical     = dxva2.NewProc("DestroyPhysicalMonitor")
	setVCP              = dxva2.NewProc("SetVCPFeature")
	getVCP              = dxva2.NewProc("GetVCPFeatureAndVCPFeatureReply")
)

const useDP1 = 0x0f
const inputFeature = 0x60

type physicalMonitor struct {
	Handle      uintptr
	Description [128]uint16
}

func dialog(body string, flags uintptr) uintptr {
	title, _ := syscall.UTF16PtrFromString("LuxLink · 切回 Mac")
	text, _ := syscall.UTF16PtrFromString(strings.ReplaceAll(body, "\x00", ""))
	r, _, _ := messageBoxW.Call(0, uintptr(unsafe.Pointer(text)), uintptr(unsafe.Pointer(title)), flags)
	return r
}

func readPhysicalMonitors() ([]physicalMonitor, error) {
	for _, p := range []*syscall.LazyProc{enumDisplayMonitors, numberPhysical, getPhysical, destroyPhysical, setVCP} {
		if err := p.Find(); err != nil {
			return nil, err
		}
	}
	var out []physicalMonitor
	var enumerationErr error
	callback := syscall.NewCallback(func(hmonitor, hdc, rect, data uintptr) uintptr {
		var count uint32
		ok, _, winerr := numberPhysical.Call(hmonitor, uintptr(unsafe.Pointer(&count)))
		if ok == 0 || count == 0 || count > 64 {
			enumerationErr = fmt.Errorf("无法完整枚举 Windows 识别到的显示器：%v", winerr)
			return 0
		}
		group := make([]physicalMonitor, count)
		ok, _, winerr = getPhysical.Call(hmonitor, uintptr(count), uintptr(unsafe.Pointer(&group[0])))
		if ok == 0 {
			enumerationErr = fmt.Errorf("读取物理显示器列表失败：%v", winerr)
			return 0
		}
		out = append(out, group...)
		return 1
	})
	ok, _, err := enumDisplayMonitors.Call(0, 0, callback, 0)
	if ok == 0 || enumerationErr != nil {
		closeMonitors(out)
		if enumerationErr != nil {
			return nil, enumerationErr
		}
		return nil, err
	}
	return out, nil
}

func closeMonitors(ms []physicalMonitor) {
	for _, m := range ms {
		destroyPhysical.Call(m.Handle)
	}
}

func monitorName(m physicalMonitor) string {
	return syscall.UTF16ToString(m.Description[:])
}

func findMonitor(ms []physicalMonitor, name string) (physicalMonitor, error) {
	var candidate physicalMonitor
	n := 0
	for _, m := range ms {
		if strings.EqualFold(monitorName(m), name) {
			candidate = m
			n++
		}
	}
	if n != 1 {
		return physicalMonitor{}, fmt.Errorf("选定显示器匹配到 %d 台，本次未切源；请重新列出显示器", n)
	}
	return candidate, nil
}

func writeDP1(name string) error { return writeInput(name, useDP1) }

func writeInput(name string, input uintptr) error {
	ms, err := readPhysicalMonitors()
	if err != nil {
		return err
	}
	defer closeMonitors(ms)
	m, err := findMonitor(ms, name)
	if err != nil {
		return err
	}
	ok, _, winerr := setVCP.Call(m.Handle, inputFeature, input)
	if ok == 0 {
		return fmt.Errorf("Windows DDC/CI 写入失败（%v）。请观察当前显示器输入，不会自动重试。", winerr)
	}
	return nil
}

func main() {
	configDir, err := os.UserConfigDir()
	if err != nil {
		dialog(err.Error(), 0x10)
		return
	}
	configPath := filepath.Join(configDir, "LuxLinkBridge", "config.json")
	if len(os.Args) == 1 || len(os.Args) == 2 && os.Args[1] == "--tray" {
		if err := launchGUI(configPath, len(os.Args) == 2); err != nil {
			dialog(err.Error(), 0x10)
		}
		return
	}
	if len(os.Args) == 2 && os.Args[1] == "--list" {
		ms, err := readPhysicalMonitors()
		if err != nil {
			dialog(err.Error(), 0x10)
			return
		}
		defer closeMonitors(ms)
		var names []string
		for _, m := range ms {
			names = append(names, monitorName(m))
		}
		dialog("请将 Mi Monitor 的完整名称填到配置：\r\n\r\n"+strings.Join(names, "\r\n")+"\r\n\r\n"+configPath, 0x40)
		return
	}
	if len(os.Args) == 2 && os.Args[1] == "--setup" {
		if err := openConfig(configPath); err != nil {
			dialog(err.Error(), 0x10)
		}
		return
	}
	c, err := loadConfig(configPath)
	if err != nil {
		dialog("先配对 Mac。用 --setup 打开配置，--list 列出显示器。\r\n\r\n"+err.Error(), 0x10)
		return
	}
	if _, err := c.validate(); err != nil {
		dialog(err.Error(), 0x10)
		return
	}
	ms, err := readPhysicalMonitors()
	if err == nil {
		_, err = findMonitor(ms, c.MonitorDescription)
		closeMonitors(ms)
	}
	if err != nil {
		dialog(err.Error(), 0x10)
		return
	}
	// Confirm by default; a named Windows shortcut can opt in to immediate action.
	quickSwitch := len(os.Args) == 2 && os.Args[1] == "--switch"
	if !quickSwitch {
		if dialog("先恢复 Mac 的外屏输出，确认后把显示器切到 DP1。\r\n\r\n要切回 Mac 吗？", 0x4|0x20|0x100) != 6 {
			return
		}
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	err = runSwitch(ctx, func(ctx context.Context) error { return requestRestore(ctx, c) },
		func() error { return writeDP1(c.MonitorDescription) })
	if err != nil {
		dialog(err.Error(), 0x10)
		return
	}
	if !quickSwitch {
		dialog("已发送 DP1 切换命令。是否切换成功，请以显示器上的画面为准。", 0x40)
	}
}

func loadConfig(path string) (Config, error) {
	var c Config
	f, err := os.Open(path)
	if err != nil {
		return c, err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return c, err
	}
	if info.Size() > 4096 {
		return c, errors.New("配置文件太大")
	}
	dec := json.NewDecoder(io.LimitReader(f, 4096))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&c); err != nil {
		return c, err
	}
	if _, err := dec.Token(); err != io.EOF {
		return c, errors.New("配置文件有多余内容")
	}
	return c, nil
}

func openConfig(path string) error {
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err == nil {
		_, err = f.WriteString("{\r\n  \"address\": \"\",\r\n  \"certificate_sha256\": \"\",\r\n  \"token\": \"\",\r\n  \"monitor_description\": \"\"\r\n}\r\n")
		closeErr := f.Close()
		if err != nil {
			return err
		}
		if closeErr != nil {
			return closeErr
		}
	} else if !os.IsExist(err) {
		return err
	}
	// Absolute executable path to avoid searching the user's working directory.
	r := os.Getenv("SystemRoot")
	if r == "" {
		return errors.New("未找到 Windows 系统目录")
	}
	return exec.Command(filepath.Join(r, "System32", "notepad.exe"), path).Start()
}
