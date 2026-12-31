package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"syscall"
)

const (
	sampleBytes = 1 << 20
	chunkBytes  = 1 << 20
)

type report struct {
	Outcome string `json:"outcome"`
	Size    int64  `json:"size"`
	Mtime   int64  `json:"mtime"`
	Sample  string `json:"sample,omitempty"`
	Digest  string `json:"digest,omitempty"`
	Error   string `json:"error,omitempty"`
	Sent    int64  `json:"sent,omitempty"`
}

var changed = report{Outcome: "changed"}

func openedAs(folder *os.Root, path string, size, mtime int64) (*os.File, fs.FileInfo, *report) {
	if !filepath.IsLocal(path) {
		return nil, nil, &report{Outcome: "unreadable", Error: "OUTSIDE_FOLDER"}
	}

	found, err := folder.Stat(path)
	if err != nil {
		return nil, nil, notRead(err)
	}
	if !found.Mode().IsRegular() || !described(found, size, mtime) {
		return nil, nil, &changed
	}

	file, err := folder.OpenFile(path, os.O_RDONLY|syscall.O_NONBLOCK, 0)
	if err != nil {
		return nil, nil, notRead(err)
	}

	before, err := file.Stat()
	if err != nil {
		file.Close()
		return nil, nil, notRead(err)
	}
	if !os.SameFile(found, before) || !described(before, size, mtime) {
		file.Close()
		return nil, nil, &changed
	}
	return file, before, nil
}

func movedSince(file *os.File, folder *os.Root, path string, before fs.FileInfo) *report {
	after, err := file.Stat()
	if err != nil {
		return notRead(err)
	}
	still, err := folder.Stat(path)
	if errors.Is(err, fs.ErrNotExist) {
		return &changed
	}
	if err != nil {
		return notRead(err)
	}
	if !unmoved(before, after) || !unmoved(before, still) {
		return &changed
	}
	return nil
}

func digest(ctx context.Context, folder *os.Root, path string, size, mtime int64) (report, error) {
	file, before, refused := openedAs(folder, path, size, mtime)
	if refused != nil {
		return *refused, nil
	}
	defer file.Close()

	whole, count, err := hashed(ctx, file)
	if ctx.Err() != nil {
		return report{}, ctx.Err()
	}
	if err != nil {
		return stopped(err), nil
	}
	if count != size {
		return changed, nil
	}

	sample := whole
	if size > 3*sampleBytes {
		sample, err = sampled(file, size)
		if errors.Is(err, io.EOF) {
			return changed, nil
		}
		if err != nil {
			return stopped(err), nil
		}
	}

	if moved := movedSince(file, folder, path, before); moved != nil {
		return *moved, nil
	}

	return report{Outcome: "read", Size: size, Mtime: mtime, Sample: sample, Digest: whole}, nil
}

func described(info fs.FileInfo, size, mtime int64) bool {
	return info.Size() == size && info.ModTime().Unix() == mtime
}

func unmoved(before, after fs.FileInfo) bool {
	return os.SameFile(before, after) && before.Size() == after.Size() && before.ModTime().Equal(after.ModTime())
}

func hashed(ctx context.Context, file io.Reader) (string, int64, error) {
	hash := sha256.New()
	chunk := make([]byte, chunkBytes)
	var count int64

	for ctx.Err() == nil {
		n, err := file.Read(chunk)
		hash.Write(chunk[:n])
		count += int64(n)

		if err == io.EOF {
			return hex.EncodeToString(hash.Sum(nil)), count, nil
		}
		if err != nil {
			return "", count, err
		}
	}
	return "", count, ctx.Err()
}

func sampled(file io.ReaderAt, size int64) (string, error) {
	hash := sha256.New()
	part := make([]byte, sampleBytes)

	for _, at := range []int64{0, (size - sampleBytes) / 2, size - sampleBytes} {
		if n, err := file.ReadAt(part, at); n < sampleBytes {
			return "", err
		}
		hash.Write(part)
	}
	return hex.EncodeToString(hash.Sum(nil)), nil
}

func notRead(err error) *report {
	said := stopped(err)
	return &said
}

func stopped(err error) report {
	if errors.Is(err, fs.ErrNotExist) || errors.Is(err, syscall.ENOTDIR) {
		return report{Outcome: "missing"}
	}
	return report{Outcome: "unreadable", Error: errorName(err)}
}

var errorNames = map[syscall.Errno]string{
	syscall.EACCES:       "EACCES",
	syscall.EIO:          "EIO",
	syscall.ELOOP:        "ELOOP",
	syscall.EMFILE:       "EMFILE",
	syscall.ENAMETOOLONG: "ENAMETOOLONG",
	syscall.ENFILE:       "ENFILE",
	syscall.ENODEV:       "ENODEV",
	syscall.ENXIO:        "ENXIO",
	syscall.EPERM:        "EPERM",
	syscall.ESTALE:       "ESTALE",
	syscall.ETIMEDOUT:    "ETIMEDOUT",
}

func errorName(err error) string {
	var number syscall.Errno
	if !errors.As(err, &number) {
		return "OUTSIDE_FOLDER"
	}
	if name, known := errorNames[number]; known {
		return name
	}
	return fmt.Sprintf("ERRNO_%d", int(number))
}
