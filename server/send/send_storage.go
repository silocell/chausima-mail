package main

// Send (Chausima / Launchpad): stop taking new files before the server's disk fills up.
// New files are refused when less than SEND_MIN_FREE_GB is free on the disk, or when Send already
// holds SEND_MAX_GB. Opening links still works. Checked at most once a minute.

import (
	"io/fs"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"syscall"
	"time"
)

var (
	sendStorageMu      sync.Mutex
	sendStorageChecked time.Time
	sendStorageIsFull  bool
)

func sendEnvGB(name string, def int64) int64 {
	if v, err := strconv.ParseInt(os.Getenv(name), 10, 64); err == nil && v > 0 {
		return v
	}
	return def
}

func sendStorageFull() bool {
	sendStorageMu.Lock()
	defer sendStorageMu.Unlock()
	if time.Since(sendStorageChecked) < time.Minute {
		return sendStorageIsFull
	}
	sendStorageChecked = time.Now()
	full := false
	var st syscall.Statfs_t
	if err := syscall.Statfs(fileStorageDir, &st); err == nil {
		free := int64(st.Bavail) * int64(st.Bsize)
		if free < sendEnvGB("SEND_MIN_FREE_GB", 12)<<30 {
			full = true
		}
	}
	if !full {
		var used int64
		_ = filepath.WalkDir(fileStorageDir, func(_ string, d fs.DirEntry, err error) error {
			if err == nil && !d.IsDir() {
				if info, e := d.Info(); e == nil {
					used += info.Size()
				}
			}
			return nil
		})
		if used > sendEnvGB("SEND_MAX_GB", 30)<<30 {
			full = true
		}
	}
	sendStorageIsFull = full
	return full
}
