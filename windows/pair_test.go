package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"
)

func TestPairTLSCompareAndConfirm(t *testing.T) {
	id := strings.Repeat("a", 32)
	token := strings.Repeat("e", 64)
	challenge := strings.Repeat("d", 64)
	var commit, nonce string
	confirmed := false
	approve := make(chan struct{})
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var input map[string]string
		if r.Method != "POST" || json.NewDecoder(r.Body).Decode(&input) != nil {
			http.Error(w, "bad method or body", 400)
			return
		}
		switch r.URL.Path {
		case "/v1/pair/begin":
			commit = input["nonce"]
			fmt.Fprintf(w, `{"id":%q,"challenge":%q}`, id, challenge)
		case "/v1/pair/reveal":
			nonce = input["nonce"]
			b, _ := hex.DecodeString(nonce)
			sum := sha256.Sum256(b)
			if input["id"] != id || commit != hex.EncodeToString(sum[:]) || nonce == commit {
				http.Error(w, "bad proof", 403)
				return
			}
			fmt.Fprint(w, `{"state":"pending"}`)
		case "/v1/pair/confirm":
			if input["id"] != id || input["nonce"] != nonce {
				http.Error(w, "bad proof", 403)
				return
			}
			confirmed = true
			fmt.Fprint(w, `{"state":"pending"}`)
		case "/v1/pair/poll":
			if !confirmed || input["id"] != id || input["nonce"] != nonce {
				http.Error(w, "not confirmed", 403)
				return
			}
			select {
			case <-approve:
				fmt.Fprintf(w, `{"state":"paired","token":%q}`, token)
			default:
				fmt.Fprint(w, `{"state":"pending"}`)
			}
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()
	h, p, _ := net.SplitHostPort(srv.Listener.Addr().String())
	port, _ := strconv.Atoi(p)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	session, err := beginPair(ctx, pairPeer{Host: h, Port: port})
	if err != nil {
		t.Fatal(err)
	}
	expectedPin := sha256.Sum256(srv.Certificate().Raw)
	n, _ := hex.DecodeString(session.nonce)
	c, _ := hex.DecodeString(challenge)
	if session.Code != pairComparisonCode(expectedPin, n, c) {
		t.Fatal("wrong code")
	}
	if _, _, err := session.Poll(ctx); err == nil {
		t.Fatal("client allowed polling without confirmation")
	}
	if err := session.Confirm(ctx); err != nil {
		t.Fatal(err)
	}
	if _, ready, err := session.Poll(ctx); ready || err != nil {
		t.Fatalf("poll before approval: %v, %v", ready, err)
	}
	close(approve)
	result, ready, err := session.Poll(ctx)
	if !ready || err != nil || result.Token != token || result.Fingerprint != hex.EncodeToString(expectedPin[:]) {
		t.Fatalf("bad approved result: %v %v", ready, err)
	}
}
