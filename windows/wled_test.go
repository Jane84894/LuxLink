package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"testing"
)

func TestWLEDLocalJSON(t *testing.T) {
	const sample = `{"info":{"brand":"WLED","leds":{"seglc":[4,5]}},"state":{"on":true,"bri":128,"seg":[{"id":0,"cct":11,"lc":1},{"id":1,"cct":128},{"id":3,"cct":1900,"lc":4}]}}`
	var writes []map[string]any
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/json" {
			t.Errorf("unexpected path %s", r.URL.Path)
		}
		if r.Method == "GET" {
			w.Write([]byte(sample))
			return
		}
		var payload map[string]any
		if err := json.NewDecoder(r.Body).Decode(&payload); err != nil {
			t.Error(err)
		}
		writes = append(writes, payload)
		w.Write([]byte(`{"success":true}`))
	}))
	defer s.Close()
	c, err := newWLEDClient(strings.TrimPrefix(s.URL, "http://"))
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	st, err := c.Read(ctx)
	if err != nil || st != (wledState{On: true, Brightness: 50, CCT: 128, SupportsCCT: true, MixedCCT: true, SegmentID: 1}) {
		t.Fatalf("state %+v, %v", st, err)
	}
	for _, e := range []error{c.SetPower(ctx, false), c.SetBrightness(ctx, 70), c.SetCCT(ctx, 255)} {
		if e != nil {
			t.Fatal(e)
		}
	}
	var want []map[string]any
	json.Unmarshal([]byte(`[{"on":false,"udpn":{"nn":true}},{"bri":179,"udpn":{"nn":true}},{"seg":[{"id":1,"cct":255},{"id":3,"cct":10091}],"udpn":{"nn":true}}]`), &want)
	if !reflect.DeepEqual(writes, want) {
		t.Fatalf("writes: %#v", writes)
	}
}

func TestWLEDGuards(t *testing.T) {
	for _, addr := range []string{"8.8.8.8", "example.local", "http://10.0.0.1", "192.168.1.1/foo", "127.0.0.1"} {
		if _, err := newWLEDClient(addr); err == nil {
			t.Errorf("accepted forbidden address %q", addr)
		}
	}
	for _, response := range []string{`{"info":{"brand":"Other"},"state":{"on":true,"bri":255}}`, `{"info":{"brand":"WLED"},"state":{"on":false,"bri":128,"seg":[{"id":0,"cct":12}]}}`} {
		t.Run(response, func(t *testing.T) {
			s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.Method != "GET" {
					t.Error("unexpected hardware write")
				}
				w.Write([]byte(response))
			}))
			defer s.Close()
			c, err := newWLEDClient(strings.TrimPrefix(s.URL, "http://"))
			if err != nil {
				t.Fatal(err)
			}
			ctx := context.Background()
			if c.SetBrightness(ctx, 25) == nil || c.SetCCT(ctx, 20) == nil {
				t.Fatal("invalid operation accepted")
			}
			if strings.Contains(response, "Other") && c.SetPower(ctx, true) == nil {
				t.Fatal("non-WLED power accepted")
			}
		})
	}
}

func TestWLEDRejectsRedirectAndNegativeAck(t *testing.T) {
	for _, redirect := range []bool{false, true} {
		s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.URL.Path != "/json" {
				t.Errorf("followed redirect")
				return
			}
			if redirect {
				http.Redirect(w, r, "/other", http.StatusTemporaryRedirect)
				return
			}
			if r.Method == "GET" {
				w.Write([]byte(`{"info":{"brand":"WLED"},"state":{"on":true,"bri":55}}`))
				return
			}
			w.Write([]byte(`{"success":false}`))
		}))
		c, err := newWLEDClient(strings.TrimPrefix(s.URL, "http://"))
		if err == nil {
			err = c.SetPower(context.Background(), true)
		}
		s.Close()
		if err == nil {
			t.Fatal("expected error")
		}
	}
}
