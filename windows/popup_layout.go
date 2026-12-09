package main

type popupRect struct{ left, top, right, bottom int }

func placePopup(anchor, area popupRect, w, h, gap int) (x, y int) {
	x = (anchor.left + anchor.right - w) / 2
	y = anchor.top - h - gap
	if y < area.top+gap {
		y = anchor.bottom + gap
	}
	x = max(area.left+gap, min(x, area.right-w-gap))
	y = max(area.top+gap, min(y, area.bottom-h-gap))
	return
}
