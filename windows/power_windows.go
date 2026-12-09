//go:build windows

package main

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"unsafe"
)

var registerPowerNotification = user32.NewProc("RegisterPowerSettingNotification")
var readProcessMemory = kernel32.NewProc("ReadProcessMemory")
var unregisterPowerNotification = user32.NewProc("UnregisterPowerSettingNotification")

// GUID_CONSOLE_DISPLAY_STATE; device-notification recipient is a window handle.
var consoleDisplayGUID = [16]byte{0x56, 0x95, 0xe6, 0x6f, 0x4a, 0x70, 0xa0, 0x47, 0x8f, 0x24, 0xc2, 0x8d, 0x93, 0x6f, 0xda, 0x47}

type powerSetting struct {
	setting [16]byte
	length  uint32
	data    uint32
}

func (g *bridgeGUI) registerPower() error {
	if g.powerNotify != 0 {
		return nil
	}
	if err := registerPowerNotification.Find(); err != nil {
		return fmt.Errorf("系统不支持控制台屏幕通知：%v", err)
	}
	h, _, err := registerPowerNotification.Call(g.h, uintptr(unsafe.Pointer(&consoleDisplayGUID)), 0)
	if h == 0 {
		return fmt.Errorf("无法订阅控制台屏幕通知：%v", err)
	}
	g.powerNotify = h
	return nil
}
func (g *bridgeGUI) unregisterPower() {
	if g.powerNotify != 0 {
		unregisterPowerNotification.Call(g.powerNotify)
		g.powerNotify = 0
	}
	g.hasPendingPower = false
}
func (g *bridgeGUI) handlePower(ptr uintptr) {
	// The message carries an OS-owned address. Copy from our process rather
	// than treating an arbitrary LPARAM as a Go pointer.
	var setting powerSetting
	var copied uintptr
	size := unsafe.Sizeof(setting)
	ok, _, _ := readProcessMemory.Call(^uintptr(0), ptr, uintptr(unsafe.Pointer(&setting)), size, uintptr(unsafe.Pointer(&copied)))
	if ok == 0 || copied != size {
		return
	}
	if setting.setting != consoleDisplayGUID || setting.length != 4 || setting.data > 1 {
		return
	}
	g.hasPendingPower = true
	g.pendingPower = byte(setting.data)
	g.drainPower()
}
func (g *bridgeGUI) drainPower() {
	if !g.hasPendingPower || g.powerNotify == 0 || g.busy {
		return
	}
	on := g.pendingPower == 1
	g.hasPendingPower = false
	// Use only the explicitly saved device, not a partially edited address.
	b, err := os.ReadFile(filepath.Join(filepath.Dir(g.path), "wled-address.txt"))
	if err != nil || len(b) > 255 {
		return
	}
	c, err := newWLEDClient(string(b))
	if err != nil {
		return
	}
	g.job("正在同步控制台屏幕状态到 WLED…", func(ctx context.Context) jobResult {
		err := c.SetPower(ctx, on)
		power := "熄屏，已发关灯"
		if on {
			power = "亮屏，已发开灯"
		}
		return jobResult{err: err, status: power, action: func() { put(g.wledStatus, power+"；可刷新读回设备状态。") }}
	})
}
