package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"sort"
	"strconv"
	"strings"
	"time"
)

const pairPort = 47381

type pairPeer struct {
	Host string
	Port int
	Name string
}

type pairResult struct {
	Host        string
	Port        int
	Fingerprint string
	Token       string
}

type pairSession struct {
	Peer      pairPeer
	Code      string
	client    *http.Client
	id        string
	nonce     string
	pin       [32]byte
	confirmed bool
}

func randHex(n int) (string, error) {
	b := make([]byte, n)
	_, err := rand.Read(b)
	return hex.EncodeToString(b), err
}

func discoverPairPeers(ctx context.Context) ([]pairPeer, error) {
	nonce, err := randHex(16)
	if err != nil {
		return nil, err
	}
	ifaces, err := net.Interfaces()
	if err != nil {
		return nil, err
	}
	type link struct{ ip, cast net.IP }
	var links []link
	for _, i := range ifaces {
		if i.Flags&net.FlagUp == 0 || i.Flags&(net.FlagLoopback|net.FlagPointToPoint) != 0 {
			continue
		}
		addrs, _ := i.Addrs()
		for _, a := range addrs {
			n, ok := a.(*net.IPNet)
			if !ok || n.IP.To4() == nil || len(n.Mask) != 4 || !isPairedIPv4(n.IP.String()) {
				continue
			}
			ip := n.IP.To4()
			b := make(net.IP, 4)
			for k := range b {
				b[k] = ip[k] | ^n.Mask[k]
			}
			if !ip.Equal(b) {
				links = append(links, link{ip, b})
			}
		}
	}
	if len(links) == 0 {
		return nil, errors.New("没有可用的局域网 IPv4 接口")
	}
	found := make(chan pairPeer, 32)
	done := make(chan struct{}, len(links))
	for _, l := range links {
		go func(l link) {
			defer func() { done <- struct{}{} }()
			s, err := net.ListenUDP("udp4", &net.UDPAddr{IP: l.ip})
			if err != nil {
				return
			}
			defer s.Close()
			stop := context.AfterFunc(ctx, func() { s.Close() })
			defer stop()
			s.SetDeadline(time.Now().Add(2 * time.Second))
			packet := []byte("LUXLINK-PAIR-1 " + nonce)
			s.WriteToUDP(packet, &net.UDPAddr{IP: l.cast, Port: pairPort})
			s.WriteToUDP(packet, &net.UDPAddr{IP: net.IPv4bcast, Port: pairPort})
			prefix := "LUXLINK-MAC-1 " + nonce + " "
			buf := make([]byte, 256)
			for {
				n, peer, err := s.ReadFromUDP(buf)
				if err != nil {
					return
				}
				raw := string(buf[:n])
				host := peer.IP.String()
				if strings.HasPrefix(raw, prefix) && isPairedIPv4(host) {
					name := strings.Map(func(c rune) rune {
						if c < 32 || c == 127 {
							return -1
						}
						return c
					}, strings.TrimPrefix(raw, prefix))
					select {
					case found <- pairPeer{host, pairPort, name}:
					case <-ctx.Done():
						return
					default:
					}
				}
			}
		}(l)
	}
	peers := make(map[string]pairPeer)
	for n := 0; n < len(links); {
		select {
		case p := <-found:
			peers[p.Host] = p
		case <-done:
			n++
		case <-ctx.Done():
			n = len(links)
		}
	}
	for {
		select {
		case p := <-found:
			peers[p.Host] = p
		default:
			goto finish
		}
	}
finish:
	out := make([]pairPeer, 0, len(peers))
	for _, p := range peers {
		out = append(out, p)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Host < out[j].Host })
	return out, nil
}

func beginPair(ctx context.Context, peer pairPeer) (*pairSession, error) {
	if !isPairedIPv4(peer.Host) || peer.Port < 1 || peer.Port > 65535 {
		return nil, errors.New("无效的 Mac 局域网地址")
	}
	nonce, err := randHex(32)
	if err != nil {
		return nil, err
	}
	// Capture the real leaf fingerprint before sending the client nonce.
	// Prior trust comes from the user's subsequent comparison on both screens.
	tlsConfig := &tls.Config{MinVersion: tls.VersionTLS12, InsecureSkipVerify: true}
	address := net.JoinHostPort(peer.Host, strconv.Itoa(peer.Port))
	conn, err := (&tls.Dialer{NetDialer: &net.Dialer{Timeout: 3 * time.Second}, Config: tlsConfig}).DialContext(ctx, "tcp", address)
	if err != nil {
		return nil, err
	}
	cs := conn.(*tls.Conn).ConnectionState()
	conn.Close()
	if len(cs.PeerCertificates) == 0 {
		return nil, errors.New("Mac 未提供证书")
	}
	leaf := cs.PeerCertificates[0]
	now := time.Now()
	if now.Before(leaf.NotBefore) || now.After(leaf.NotAfter) || leaf.VerifyHostname(peer.Host) != nil {
		return nil, errors.New("Mac 配对证书不适用于此地址")
	}
	s := &pairSession{Peer: peer, nonce: nonce, pin: sha256.Sum256(leaf.Raw)}
	tlsConfig.VerifyConnection = func(cs tls.ConnectionState) error {
		if len(cs.PeerCertificates) != 0 {
			got := sha256.Sum256(cs.PeerCertificates[0].Raw)
			if subtle.ConstantTimeCompare(got[:], s.pin[:]) == 1 {
				return nil
			}
		}
		return errors.New("配对期间 Mac 证书发生变化")
	}
	t := &http.Transport{DialContext: (&net.Dialer{Timeout: 3 * time.Second}).DialContext, Proxy: nil, DisableKeepAlives: true,
		TLSClientConfig: tlsConfig, TLSHandshakeTimeout: 3 * time.Second}
	s.client = &http.Client{Transport: t, Timeout: 4 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	var result struct {
		ID        string
		Challenge string
	}
	if err := s.post(ctx, "begin", &result); err != nil {
		return nil, err
	}
	challenge, e := hex.DecodeString(result.Challenge)
	if !pairGoodHex(result.ID, 16) || e != nil || len(challenge) != 32 {
		return nil, errors.New("Mac 配对质询无效")
	}
	s.id = result.ID
	n, _ := hex.DecodeString(nonce)
	var revealed struct{ State string }
	if err := s.post(ctx, "reveal", &revealed); err != nil {
		return nil, err
	}
	if revealed.State != "pending" {
		return nil, errors.New("Mac 未显示配对验证码")
	}
	s.Code = pairComparisonCode(s.pin, n, challenge)
	return s, nil
}

func pairComparisonCode(pin [32]byte, nonce, challenge []byte) string {
	h := sha256.New()
	h.Write([]byte("LuxLink Pair 1\x00"))
	h.Write(pin[:])
	h.Write(nonce)
	h.Write(challenge)
	sum := h.Sum(nil)
	return fmt.Sprintf("%06d", binary.BigEndian.Uint32(sum[:4])%1000000)
}

func pairGoodHex(v string, n int) bool {
	b, e := hex.DecodeString(v)
	return e == nil && len(b) == n && strings.ToLower(v) == v
}

func (s *pairSession) post(ctx context.Context, action string, out any) error {
	proof := s.nonce
	if action == "begin" {
		n, _ := hex.DecodeString(s.nonce)
		sum := sha256.Sum256(n)
		proof = hex.EncodeToString(sum[:])
	}
	b, _ := json.Marshal(map[string]string{"id": s.id, "nonce": proof})
	u := "https://" + net.JoinHostPort(s.Peer.Host, strconv.Itoa(s.Peer.Port)) + "/v1/pair/" + action
	r, err := http.NewRequestWithContext(ctx, "POST", u, bytes.NewReader(b))
	if err != nil {
		return err
	}
	r.Header.Set("Content-Type", "application/json")
	resp, err := s.client.Do(r)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return fmt.Errorf("Mac 未接受配对（HTTP %d）", resp.StatusCode)
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, 1025))
	if err != nil || len(data) > 1024 {
		return errors.New("Mac 配对响应无效")
	}
	return json.Unmarshal(data, out)
}

func (s *pairSession) Confirm(ctx context.Context) error {
	var r struct{ State string }
	if err := s.post(ctx, "confirm", &r); err != nil {
		return err
	}
	if r.State != "pending" {
		return errors.New("Mac 未确认配对过程")
	}
	s.confirmed = true
	return nil
}

func (s *pairSession) Poll(ctx context.Context) (pairResult, bool, error) {
	if !s.confirmed {
		return pairResult{}, false, errors.New("请先比较并确认两边的六位数字一致")
	}
	var r struct {
		State string
		Token string
	}
	if err := s.post(ctx, "poll", &r); err != nil {
		return pairResult{}, false, err
	}
	if r.State == "pending" && r.Token == "" {
		return pairResult{}, false, nil
	}
	if r.State != "paired" || !pairGoodHex(r.Token, 32) {
		return pairResult{}, false, errors.New("Mac 未提供有效的配对凭证")
	}
	return pairResult{s.Peer.Host, s.Peer.Port, hex.EncodeToString(s.pin[:]), r.Token}, true, nil
}
