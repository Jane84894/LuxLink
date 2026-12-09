package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"strconv"
	"strings"
	"time"
)

type wledClient struct {
	address  netip.Addr
	endpoint string
	client   *http.Client
}

type wledState struct {
	On          bool
	Brightness  int // percent, independent of On
	CCT         int // slider level, not Kelvin
	SupportsCCT bool
	MixedCCT    bool
	SegmentID   int // first eligible segment, or -1
}

type wledSegment struct {
	ID  int `json:"id"`
	CCT int `json:"cct"`
}

var errWLEDBrightnessOff = errors.New("turn on WLED before changing brightness")
var errWLEDCCTUnsupported = errors.New("no WLED segment reports adjustable color temperature")

func newWLEDClient(input string) (*wledClient, error) {
	raw := strings.TrimSpace(input)
	host, port, err := net.SplitHostPort(raw)
	explicitPort := err == nil
	if !explicitPort {
		host, port = raw, "80"
	}
	ip, err := netip.ParseAddr(host)
	n, portErr := strconv.ParseUint(port, 10, 16)
	if err != nil || !ip.Is4() || portErr != nil || n == 0 ||
		!(ip.IsPrivate() || (ip.IsLoopback() && explicitPort)) {
		return nil, errors.New("enter a local WLED IPv4 address, e.g. 192.168.1.100")
	}
	transport := &http.Transport{
		Proxy:             nil,
		DialContext:       (&net.Dialer{Timeout: 2 * time.Second}).DialContext,
		DisableKeepAlives: true,
	}
	return &wledClient{
		address:  ip,
		endpoint: "http://" + net.JoinHostPort(ip.String(), port) + "/json",
		client: &http.Client{
			Transport: transport, Timeout: 3 * time.Second,
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		},
	}, nil
}

// Match the Mac controller's on-link scope. Loopback with an explicit port
// is reserved for local diagnostics and tests.
func (c *wledClient) onLink() bool {
	if c.address.IsLoopback() {
		return true
	}
	ifaces, err := net.Interfaces()
	if err != nil {
		return false
	}
	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&(net.FlagLoopback|net.FlagPointToPoint) != 0 {
			continue
		}
		addrs, _ := iface.Addrs()
		for _, addr := range addrs {
			p, e := netip.ParsePrefix(addr.String())
			if e == nil && p.Addr().Is4() && p.Addr() != c.address && p.Bits() > 0 && p.Contains(c.address) {
				return true
			}
		}
	}
	return false
}

func (c *wledClient) json(ctx context.Context, method string, payload, result any) error {
	if !c.onLink() {
		return errors.New("WLED must be on the same local IPv4 subnet")
	}
	var body io.Reader
	if payload != nil {
		generated, err := json.Marshal(payload)
		if err != nil {
			return err
		}
		body = bytes.NewReader(generated)
	}
	req, err := http.NewRequestWithContext(ctx, method, c.endpoint, body)
	if err != nil {
		return err
	}
	req.Header.Set("Accept", "application/json")
	if payload != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	resp, err := c.client.Do(req)
	if err != nil {
		return fmt.Errorf("WLED connection failed: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fmt.Errorf("WLED HTTP %d", resp.StatusCode)
	}
	const maxResponse = 256 << 10
	content, err := io.ReadAll(io.LimitReader(resp.Body, maxResponse+1))
	if err != nil {
		return fmt.Errorf("WLED response read failed: %w", err)
	}
	if len(content) > maxResponse {
		return errors.New("WLED response too large")
	}
	if err := json.Unmarshal(content, result); err != nil {
		return fmt.Errorf("invalid WLED JSON: %w", err)
	}
	return nil
}

func (c *wledClient) read(ctx context.Context) (wledState, []wledSegment, error) {
	var reply struct {
		Info struct {
			Brand string `json:"brand"`
			LEDs  struct {
				Caps []int `json:"seglc"`
			} `json:"leds"`
		} `json:"info"`
		State struct {
			On         *bool `json:"on"`
			Brightness *int  `json:"bri"`
			Segments   []struct {
				ID  *int `json:"id"`
				CCT *int `json:"cct"`
				LC  *int `json:"lc"`
			} `json:"seg"`
		} `json:"state"`
	}
	if err := c.json(ctx, "GET", nil, &reply); err != nil {
		return wledState{}, nil, err
	}
	if !strings.EqualFold(reply.Info.Brand, "WLED") || reply.State.On == nil || reply.State.Brightness == nil ||
		*reply.State.Brightness < 0 || *reply.State.Brightness > 255 {
		return wledState{}, nil, errors.New("device did not report a valid WLED state")
	}
	bri := *reply.State.Brightness
	out := wledState{On: *reply.State.On, Brightness: (bri*100 + 127) / 255, SegmentID: -1}
	if bri > 0 && out.Brightness == 0 {
		out.Brightness = 1
	}
	var segments []wledSegment
	seen := make(map[int]bool)
	for _, seg := range reply.State.Segments {
		if seg.ID == nil || seg.CCT == nil {
			continue
		}
		id, val := *seg.ID, *seg.CCT
		if id < 0 || id > 255 || val < 0 || (val > 255 && (val < 1000 || val > 20000)) {
			continue
		}
		caps := 0
		// New builds expose the capability on each segment. On older
		// firmware use the equivalent info.leds.seglc segment bitmask.
		if seg.LC != nil {
			caps = *seg.LC
		} else if id < len(reply.Info.LEDs.Caps) {
			caps = reply.Info.LEDs.Caps[id]
		}
		if caps < 0 || caps&4 == 0 {
			continue
		}
		if seen[id] {
			return wledState{}, nil, errors.New("WLED reported a duplicate color segment")
		}
		seen[id] = true
		relative := val
		if val > 255 {
			relative = min(255, max(0, ((val-1900)*255+4095)/8191))
		}
		if !out.SupportsCCT {
			out.CCT = relative
			out.SupportsCCT = true
			out.SegmentID = id
		} else if out.CCT != relative {
			out.MixedCCT = true
		}
		segments = append(segments, wledSegment{ID: id, CCT: val})
	}
	return out, segments, nil
}

func (c *wledClient) Read(ctx context.Context) (wledState, error) {
	state, _, err := c.read(ctx)
	return state, err
}

func (c *wledClient) write(ctx context.Context, fields map[string]any) error {
	// This is per-request only; it does not change sync configuration.
	fields["udpn"] = map[string]bool{"nn": true}
	var ack struct {
		Success bool `json:"success"`
	}
	if err := c.json(ctx, "POST", fields, &ack); err != nil {
		return err
	}
	if !ack.Success {
		return errors.New("WLED did not confirm the change")
	}
	return nil
}

func (c *wledClient) SetPower(ctx context.Context, on bool) error {
	if _, err := c.Read(ctx); err != nil {
		return err
	}
	return c.write(ctx, map[string]any{"on": on})
}

func (c *wledClient) SetBrightness(ctx context.Context, percent int) error {
	if percent < 0 || percent > 100 {
		return errors.New("brightness must be 0–100%")
	}
	state, err := c.Read(ctx)
	if err != nil {
		return err
	}
	// Positive bri alone wakes a powered-off WLED device.
	if !state.On {
		return errWLEDBrightnessOff
	}
	return c.write(ctx, map[string]any{"bri": max(1, (percent*255+50)/100)})
}

func (c *wledClient) SetCCT(ctx context.Context, level int) error {
	if level < 0 || level > 255 {
		return errors.New("color temperature level must be 0–255")
	}
	_, segs, err := c.read(ctx)
	if err != nil {
		return err
	}
	if len(segs) == 0 {
		return errWLEDCCTUnsupported
	}
	for i := range segs {
		if segs[i].CCT > 255 {
			segs[i].CCT = 1900 + (level*8191+127)/255
		} else {
			segs[i].CCT = level
		}
	}
	return c.write(ctx, map[string]any{"seg": segs})
}
