//go:build windows

package main

import (
	"fmt"
	"unsafe"
)

var monitorFeatures = [...]struct {
	code  uintptr
	label string
}{
	{0x10, "亮度"}, {0x12, "对比度"}, {0x62, "音量"},
}

func readFeature(m physicalMonitor, code uintptr) (uint32, uint32, error) {
	if err := getVCP.Find(); err != nil {
		return 0, 0, err
	}
	var current, max uint32
	ok, _, err := getVCP.Call(m.Handle, code, 0, uintptr(unsafe.Pointer(&current)), uintptr(unsafe.Pointer(&max)))
	if ok == 0 {
		return 0, 0, err
	}
	return current, max, nil
}

func withMonitor(name string, fn func(physicalMonitor) error) error {
	ms, err := readPhysicalMonitors()
	if err != nil {
		return err
	}
	defer closeMonitors(ms)
	m, err := findMonitor(ms, name)
	if err != nil {
		return err
	}
	return fn(m)
}

func writeFeaturePercent(name string, feature int, percent int) error {
	f := monitorFeatures[feature]
	return withMonitor(name, func(m physicalMonitor) error {
		_, max, err := readFeature(m, f.code)
		if err != nil {
			return fmt.Errorf("无法读取%s，未写入：%v", f.label, err)
		}
		raw, err := monitorPercentToRaw(percent, int(max))
		if err != nil {
			return err
		}
		ok, _, err := setVCP.Call(m.Handle, f.code, uintptr(raw))
		if ok == 0 {
			return fmt.Errorf("写入%s失败：%v", f.label, err)
		}
		return nil
	})
}
