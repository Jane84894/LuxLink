package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"strconv"
	"strings"
	"time"
)

type Config struct {
	Address            string `json:"address"`
	CertificateSHA256  string `json:"certificate_sha256"`
	Token              string `json:"token"`
	MonitorDescription string `json:"monitor_description"`
}

func (c Config) validate() ([]byte, error) {
	host, port, err := net.SplitHostPort(c.Address)
	if err != nil || !isPairedIPv4(host) {
		return nil, errors.New("address 需要是 Mac 的私网 IPv4 和端口，例如 192.168.1.10:47381")
	}
	portNum, err := strconv.Atoi(port)
	if err != nil || portNum < 1 || portNum > 65535 || strconv.Itoa(portNum) != port {
		return nil, errors.New("address 的端口无效")
	}
	if t, err := hex.DecodeString(c.Token); err != nil || len(t) != 32 {
		return nil, errors.New("token 需要是 64 位十六进制字符")
	}
	if strings.TrimSpace(c.MonitorDescription) == "" {
		return nil, errors.New("请先填入「列出显示器」给出的完整 monitor_description")
	}
	pin, err := hex.DecodeString(c.CertificateSHA256)
	if err != nil || len(pin) != 32 {
		return nil, errors.New("certificate_sha256 需要是 Mac 给出的 64 位证书指纹")
	}
	return pin, nil
}

func isPairedIPv4(host string) bool {
	ip := net.ParseIP(host)
	if ip == nil || ip.To4() == nil || strings.Contains(host, ":") {
		return false
	}
	v := ip.To4()
	return v[0] == 127 || v[0] == 10 || v[0] == 172 && v[1] >= 16 && v[1] <= 31 ||
		v[0] == 192 && v[1] == 168 || v[0] == 100 && v[1] >= 64 && v[1] <= 127
}

func requestRestore(ctx context.Context, c Config) error {
	pin, err := c.validate()
	if err != nil {
		return err
	}
	host, _, _ := net.SplitHostPort(c.Address)
	transport := &http.Transport{
		DialContext:         (&net.Dialer{Timeout: 3 * time.Second}).DialContext,
		Proxy:               nil,
		DisableKeepAlives:   true,
		TLSHandshakeTimeout: 4 * time.Second,
		TLSClientConfig: &tls.Config{
			MinVersion: tls.VersionTLS12,
			// The complete DER fingerprint is the trust root. No network peer
			// can substitute a certificate unless it owns the corresponding key.
			InsecureSkipVerify: true,
			VerifyConnection: func(cs tls.ConnectionState) error {
				if len(cs.PeerCertificates) == 0 {
					return errors.New("Mac 没有提供证书")
				}
				certificate := cs.PeerCertificates[0]
				now := time.Now()
				if now.Before(certificate.NotBefore) || now.After(certificate.NotAfter) {
					return errors.New("Mac 配对证书不在有效期内，请重新配对")
				}
				if err := certificate.VerifyHostname(host); err != nil {
					return errors.New("Mac 地址与配对证书不符，请重新配对")
				}
				got := sha256.Sum256(cs.PeerCertificates[0].Raw)
				if subtle.ConstantTimeCompare(pin, got[:]) != 1 {
					return errors.New("Mac 证书指纹不符，已取消切源")
				}
				return nil
			},
		},
	}
	defer transport.CloseIdleConnections()
	client := &http.Client{Transport: transport, Timeout: 14 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error {
		return http.ErrUseLastResponse
	}}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, "https://"+c.Address+"/v1/restore", nil)
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+c.Token)
	req.Header.Set("Accept", "application/json")
	response, err := client.Do(req)
	if err != nil {
		return fmt.Errorf("没收到 Mac 的恢复确认：%w", err)
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return fmt.Errorf("Mac 没确认外屏已恢复（HTTP %d）", response.StatusCode)
	}
	raw, err := io.ReadAll(io.LimitReader(response.Body, 513))
	if err != nil || len(raw) > 512 {
		return errors.New("Mac 的恢复确认无效")
	}
	decoder := json.NewDecoder(bytes.NewReader(raw))
	delimiter, err := decoder.Token()
	if err != nil || delimiter != json.Delim('{') {
		return errors.New("Mac 的恢复确认格式无效")
	}
	key, err := decoder.Token()
	if err != nil || key != "state" {
		return errors.New("Mac 没确认外屏已恢复")
	}
	var state string
	if decoder.Decode(&state) != nil || state != "active" {
		return errors.New("Mac 没确认外屏已恢复")
	}
	delimiter, err = decoder.Token()
	if err != nil || delimiter != json.Delim('}') {
		return errors.New("Mac 的恢复确认格式无效")
	}
	if _, err := decoder.Token(); err != io.EOF {
		return errors.New("Mac 的恢复确认格式无效")
	}
	return nil
}

func runSwitch(ctx context.Context, restore func(context.Context) error, setInput func() error) error {
	if err := restore(ctx); err != nil {
		return err
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	return setInput()
}
