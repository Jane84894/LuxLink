package main

import "errors"

func monitorPercentToRaw(percent, max int) (int, error) {
	if percent < 0 || percent > 100 || max < 1 || max > 65535 {
		return 0, errors.New("显示器数值或范围无效")
	}
	return (percent*max + 50) / 100, nil
}
