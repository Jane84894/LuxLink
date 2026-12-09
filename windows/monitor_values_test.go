package main

import "testing"

func TestMonitorPercentLimits(t *testing.T) {
	for _, row := range []struct{ percent, max, expected int }{{0, 80, 0}, {50, 80, 40}, {100, 80, 80}, {50, 255, 128}} {
		got, err := monitorPercentToRaw(row.percent, row.max)
		if got != row.expected || err != nil {
			t.Fatalf("got %d, %v", got, err)
		}
	}
	for _, row := range [][2]int{{-1, 100}, {101, 100}, {50, 0}, {50, 65536}} {
		if _, err := monitorPercentToRaw(row[0], row[1]); err == nil {
			t.Fatalf("accepted invalid %v", row)
		}
	}
}
