package main

import (
	"context"
	"crypto/sha256"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
)

func TestFailsClosed(t *testing.T) {
	for _, c := range []struct {
		name      string
		status    int
		body      string
		badPin    bool
		wantWrite bool
	}{
		{"active", 200, "{\"state\":\"active\"}\n", false, true},
		{"pending", 200, "{\"state\":\"pending\"}", false, false},
		{"null", 200, "{\"state\":null}", false, false},
		{"duplicate", 200, "{\"state\":\"active\",\"state\":\"pending\"}", false, false},
		{"extra", 200, "{\"state\":\"active\",\"unrelated\":true}", false, false},
		{"trailing", 200, "{\"state\":\"active\"}{}", false, false},
		{"unauthorized", 401, "{\"state\":\"active\"}", false, false},
		{"wrong-status", 201, "{\"state\":\"active\"}", false, false},
		{"conflict", 409, "{\"state\":\"active\"}", false, false},
		{"redirect", 307, "", false, false},
		{"wrong-pin", 200, "{\"state\":\"active\"}", true, false},
		{"oversize", 200, "{\"state\":\"active\"}" + strings.Repeat(" ", 513), false, false},
	} {
		t.Run(c.name, func(t *testing.T) {
			var redirects atomic.Int32
			server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.URL.Path == "/redirected" {
					redirects.Add(1)
					fmt.Fprint(w, "{\"state\":\"active\"}")
					return
				}
				body, _ := io.ReadAll(r.Body)
				if r.URL.Path != "/v1/restore" || r.Method != "POST" || len(body) != 0 ||
					r.Header.Get("Authorization") != "Bearer "+strings.Repeat("ab", 32) {
					w.WriteHeader(400)
					return
				}
				if c.status == 307 {
					w.Header().Set("Location", "/redirected")
				}
				w.WriteHeader(c.status)
				fmt.Fprint(w, c.body)
			}))
			defer server.Close()
			d := sha256.Sum256(server.Certificate().Raw)
			if c.badPin {
				d[0] ^= 0xff
			}
			conf := Config{Address: strings.TrimPrefix(server.URL, "https://"), CertificateSHA256: fmt.Sprintf("%x", d), Token: strings.Repeat("ab", 32), MonitorDescription: "Mi Monitor"}
			writes := 0
			err := runSwitch(context.Background(), func(ctx context.Context) error { return requestRestore(ctx, conf) }, func() error { writes++; return nil })
			if c.wantWrite && (writes != 1 || err != nil) || !c.wantWrite && (writes != 0 || err == nil) || redirects.Load() != 0 {
				t.Fatalf("writes=%d, redirects=%d, err=%v", writes, redirects.Load(), err)
			}
		})
	}
}

func TestCancellationCannotWrite(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	called := false
	err := runSwitch(ctx, func(context.Context) error { cancel(); return nil }, func() error { called = true; return nil })
	if called || err == nil {
		t.Fatalf("write called=%t, err=%v", called, err)
	}
}

func TestAllowOnlyPairedIPv4Ranges(t *testing.T) {
	for _, ip := range []string{"127.0.0.1", "10.0.0.1", "172.31.8.1", "192.168.3.4", "100.64.0.1", "100.127.1.1"} {
		if !isPairedIPv4(ip) {
			t.Errorf("rejected %s", ip)
		}
	}
	for _, ip := range []string{"localhost", "::1", "::ffff:127.0.0.1", "1.1.1.1", "172.32.0.1", "100.128.0.1", "0.0.0.0", "169.254.0.1", "192.169.0.1"} {
		if isPairedIPv4(ip) {
			t.Errorf("allowed %s", ip)
		}
	}
}
