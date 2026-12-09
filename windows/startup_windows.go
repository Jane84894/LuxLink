//go:build windows

package main

import (
	"fmt"
	"os"
	"runtime"
	"strings"
	"syscall"
	"unsafe"
)

var advapi = syscall.NewLazyDLL("advapi32.dll")
var regSet = advapi.NewProc("RegSetValueExW")
var regDelete = advapi.NewProc("RegDeleteValueW")

func runKey(access uint32) (syscall.Handle, error) {
	key, _ := syscall.UTF16PtrFromString(`Software\Microsoft\Windows\CurrentVersion\Run`)
	var out syscall.Handle
	err := syscall.RegOpenKeyEx(syscall.HKEY_CURRENT_USER, key, 0, access, &out)
	return out, err
}
func loginEnabled() bool {
	h, err := runKey(syscall.KEY_QUERY_VALUE)
	if err != nil {
		return false
	}
	defer syscall.RegCloseKey(h)
	n, _ := syscall.UTF16PtrFromString("LuxLinkWindows")
	var typ, size uint32
	return syscall.RegQueryValueEx(h, n, nil, &typ, nil, &size) == nil && typ == 1 && size > 2
}
func loginStart(enabled bool) error {
	h, err := runKey(syscall.KEY_SET_VALUE)
	if err != nil {
		return err
	}
	defer syscall.RegCloseKey(h)
	n, _ := syscall.UTF16PtrFromString("LuxLinkWindows")
	var rc uintptr
	if enabled {
		path, err := os.Executable()
		if err != nil {
			return err
		}
		if strings.Contains(path, "\"") {
			return fmt.Errorf("无效程序路径")
		}
		v, _ := syscall.UTF16FromString("\"" + path + "\" --tray")
		rc, _, _ = regSet.Call(uintptr(h), uintptr(unsafe.Pointer(n)), 0, 1, uintptr(unsafe.Pointer(&v[0])), uintptr(2*len(v)))
		runtime.KeepAlive(v)
	} else {
		rc, _, _ = regDelete.Call(uintptr(h), uintptr(unsafe.Pointer(n)))
		if rc == 2 {
			rc = 0
		}
	}
	runtime.KeepAlive(n)
	if rc != 0 {
		return syscall.Errno(rc)
	}
	return nil
}
