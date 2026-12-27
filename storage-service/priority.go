package main

import (
	"fmt"
	"runtime"
	"syscall"
)

const (
	ioprioWhoProcess = 1
	ioprioClassIdle  = 3
	ioprioClassShift = 13
)

func readAtIdlePriority() error {
	runtime.LockOSThread()

	_, _, errno := syscall.Syscall(syscall.SYS_IOPRIO_SET, ioprioWhoProcess, 0, ioprioClassIdle<<ioprioClassShift)
	if errno != 0 {
		return fmt.Errorf("the disk priority could not be lowered: %w", errno)
	}
	return nil
}
