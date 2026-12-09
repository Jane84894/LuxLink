//go:build windows

package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net"
	"runtime"
	"strconv"
	"syscall"
	"time"
	"unsafe"
)

func (g *bridgeGUI) updatePairStatus() {
	if g.paired.Address == "" {
		put(g.pairStatus, "尚未配对")
		return
	}
	put(g.pairStatus, "已配对 · "+g.paired.Address)
}
func (g *bridgeGUI) discoverMac() {
	g.job("正在查找局域网内处于配对模式的 Mac…", func(ctx context.Context) jobResult {
		ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
		defer cancel()
		peers, err := discoverPairPeers(ctx)
		if err != nil {
			return jobResult{err: err}
		}
		status := "没有找到 Mac，请检查两台电脑是否同一局域网、Mac 是否开启配对。"
		if len(peers) > 0 {
			status = "找到 Mac，请选中对应设备后点「开始配对」。"
		}
		return jobResult{status: status, action: func() {
			g.peers = peers
			sendMessage.Call(g.peerSelect, 0x014b, 0, 0)
			for _, peer := range peers {
				p, _ := syscall.UTF16PtrFromString(peer.Name + "  ·  " + peer.Host)
				if p != nil {
					sendMessage.Call(g.peerSelect, 0x0143, 0, uintptr(unsafe.Pointer(p)))
					runtime.KeepAlive(p)
				}
			}
			if len(peers) == 1 {
				sendMessage.Call(g.peerSelect, 0x014e, 0, 0)
			}
		}}
	})
}
func (g *bridgeGUI) pairMac() {
	if take(g.monitor) == "" {
		g.statusSet("先选择目标显示器，再开始配对。")
		return
	}
	n, _, _ := sendMessage.Call(g.peerSelect, 0x0147, 0, 0)
	if n >= uintptr(len(g.peers)) {
		g.statusSet("请先查找并选择 Mac。")
		return
	}
	peer := g.peers[n]
	g.job("正在向 Mac 请求配对…", func(ctx context.Context) jobResult {
		session, err := beginPair(ctx, peer)
		if err != nil {
			return jobResult{err: err}
		}
		return jobResult{status: "", action: func() {
			if !g.confirm("Mac 也应显示以下配对码：\r\n\r\n" + session.Code + "\r\n\r\n仅当两边完全相同才继续。两个代码一致吗？") {
				g.statusSet("已取消配对。")
				return
			}
			g.confirmPair(session)
		}}
	})
}
func (g *bridgeGUI) confirmPair(session *pairSession) {
	monitor := take(g.monitor)
	if monitor == "" {
		g.statusSet("先选择目标显示器，再开始配对。")
		return
	}
	g.pairJob("等待你在 Mac 点击确认…", 58*time.Second, func(ctx context.Context) jobResult {
		if err := session.Confirm(ctx); err != nil {
			return jobResult{err: err}
		}
		ticker := time.NewTicker(650 * time.Millisecond)
		defer ticker.Stop()
		for {
			r, done, err := session.Poll(ctx)
			if err != nil {
				return jobResult{err: err}
			}
			if done {
				c := Config{Address: net.JoinHostPort(r.Host, strconv.Itoa(r.Port)), CertificateSHA256: r.Fingerprint, Token: r.Token, MonitorDescription: monitor}
				if _, err := c.validate(); err != nil {
					return jobResult{err: err}
				}
				b, err := json.MarshalIndent(c, "", "  ")
				if err == nil {
					err = saveLocal(g.path, b)
				}
				if err != nil {
					return jobResult{err: err}
				}
				return jobResult{status: "配对完成，可以从托盘切回 Mac。", action: func() { g.paired = c; g.updatePairStatus() }}
			}
			select {
			case <-ticker.C:
			case <-ctx.Done():
				return jobResult{err: fmt.Errorf("配对超时，请在 Mac 重新开启配对")}
			}
		}
	})
}
