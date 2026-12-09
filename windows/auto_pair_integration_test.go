package main

import (
	"context"
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"testing"
	"time"
)

func TestAutoPairAgainstMacMock(t *testing.T) {
	root, address := os.Getenv("LUXLINK_TEST_PAIR_DIR"), os.Getenv("LUXLINK_TEST_PAIR_ADDRESS")
	if root == "" || address == "" {
		t.Skip("no paired mock server")
	}
	h, p, err := net.SplitHostPort(address)
	if err != nil {
		t.Fatal(err)
	}
	if h != "127.0.0.1" {
		t.Fatal("this test is loopback-only")
	}
	port, err := strconv.Atoi(p)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	session, err := beginPair(ctx, pairPeer{Host: h, Port: port, Name: "Mock Mac"})
	if err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(root, "pending.json"))
	if err != nil {
		t.Fatal(err)
	}
	var pending struct{ ID, Code, Window string }
	if err := json.Unmarshal(data, &pending); err != nil {
		t.Fatal(err)
	}
	if session.Code != pending.Code || len(session.Code) != 6 {
		t.Fatal("comparison codes differ")
	}
	if _, ok, err := session.Poll(ctx); err == nil || ok {
		t.Fatal("unconfirmed Windows received credentials")
	}
	if err := session.Confirm(ctx); err != nil {
		t.Fatal(err)
	}
	if _, ok, err := session.Poll(ctx); err != nil || ok {
		t.Fatalf("unconfirmed Mac: paired=%v err=%v", ok, err)
	}
	b, _ := json.Marshal(map[string]string{"window": pending.Window, "id": pending.ID})
	if err := os.WriteFile(filepath.Join(root, "approval.tmp"), b, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(filepath.Join(root, "approval.tmp"), filepath.Join(root, "approve.json")); err != nil {
		t.Fatal(err)
	}
	result, ok, err := session.Poll(ctx)
	if err != nil || !ok {
		t.Fatalf("confirmed pairing: paired=%v err=%v", ok, err)
	}
	config := Config{Address: address, CertificateSHA256: result.Fingerprint, Token: result.Token, MonitorDescription: "Mock display"}
	if err := requestRestore(ctx, config); err != nil {
		t.Fatal(err)
	}
}
