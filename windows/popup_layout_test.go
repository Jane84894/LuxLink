package main

import "testing"

func TestPopupPlacement(t *testing.T) {
	for _, tt := range []struct {
		anchor, area popupRect
		x, y         int
	}{
		{popupRect{1680, 1048, 1710, 1080}, popupRect{0, 0, 1920, 1048}, 1540, 792},
		{popupRect{-30, 0, 0, 44}, popupRect{-1600, 44, 0, 900}, -318, 52},
		{popupRect{10, 40, 40, 70}, popupRect{40, 0, 1920, 1080}, 48, 78},
	} {
		x, y := placePopup(tt.anchor, tt.area, 310, 248, 8)
		if x != tt.x || y != tt.y {
			t.Fatalf("got %d,%d; want %d,%d", x, y, tt.x, tt.y)
		}
	}
}
