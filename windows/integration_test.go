package main

import (
	"context"
	"encoding/json"
	"os"
	"testing"
)

// Use only against a dry-run server. Secret stays in the JSON file, not the
// process command line or test output.
func TestDryRunIntegration(t *testing.T) {
	path := os.Getenv("LUXLINK_DRY_RUN_CLIENT_CONFIG")
	if path == "" {
		t.Skip("no dry-run config supplied")
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var c Config
	if err := json.Unmarshal(data, &c); err != nil {
		t.Fatal(err)
	}
	writes := 0
	err = runSwitch(context.Background(), func(ctx context.Context) error { return requestRestore(ctx, c) }, func() error { writes++; return nil })
	if err != nil || writes != 1 {
		t.Fatalf("dry-run writes=%d, error=%v", writes, err)
	}
}
