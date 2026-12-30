package main

import (
	"bytes"
	"context"
	"errors"
	"io"
	"log"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
	"unicode"
)

const (
	partBytes    = 16 << 20
	longestError = 500
	wholeFile    = "file"
)

var errLeaseLost = errors.New("its lease is lost")

func emptied(folder string) error {
	if err := os.RemoveAll(folder); err != nil {
		return err
	}
	return os.Mkdir(folder, 0o700)
}

func (s *service) sound(ctx, reading context.Context, folder *os.Root, one work) (report, error) {
	file, before, refused := openedAs(folder, one.Path, one.Size, one.Mtime)
	if refused != nil {
		return *refused, nil
	}
	defer file.Close()

	source, size := file, one.Size
	if one.Send != wholeFile {
		tracks, failed, err := s.separated(reading, file, one.Send)
		if err != nil {
			return report{}, err
		}
		if failed != nil {
			return *failed, nil
		}
		defer os.Remove(tracks.Name())
		defer tracks.Close()

		found, err := tracks.Stat()
		if err != nil {
			return report{}, err
		}
		source, size = tracks, found.Size()
	}

	failed, err := s.sendParts(ctx, reading, one.Lease, source, size)
	if err != nil {
		return report{}, err
	}
	if failed != nil {
		return *failed, nil
	}
	if moved := movedSince(file, folder, one.Path, before); moved != nil {
		return *moved, nil
	}
	return report{Outcome: "sent", Size: one.Size, Mtime: one.Mtime, Sent: size}, nil
}

func (s *service) separated(reading context.Context, file *os.File, container string) (*os.File, *report, error) {
	target := filepath.Join(s.scratch, "sound")
	command := exec.CommandContext(reading, s.ffmpeg,
		"-nostdin", "-loglevel", "error", "-fflags", "+genpts", "-fd", "3", "-i", "fd:",
		"-map", "0:a", "-c", "copy", "-map_metadata", "-1", "-map_chapters", "-1",
		"-f", container, "-y", target)
	command.ExtraFiles = []*os.File{file}
	command.Env = []string{}
	command.WaitDelay = 5 * time.Second
	var said bytes.Buffer
	command.Stderr = &said

	err := command.Run()
	if reading.Err() != nil {
		return nil, nil, reading.Err()
	}
	if said.Len() > 0 {
		log.Printf("ffmpeg said of %s: %s", file.Name(), strings.TrimSpace(said.String()))
	}

	var exited *exec.ExitError
	if errors.As(err, &exited) {
		os.Remove(target)
		return nil, &report{Outcome: "unsendable", Error: lastLine(said.String(), exited.Error())}, nil
	}
	if err != nil {
		return nil, nil, err
	}

	tracks, err := os.Open(target)
	return tracks, nil, err
}

func (s *service) sendParts(ctx, reading context.Context, lease string, source io.ReaderAt, size int64) (*report, error) {
	part := make([]byte, min(partBytes, size))

	for at := int64(0); at < size; at += partBytes {
		if reading.Err() != nil {
			return nil, reading.Err()
		}

		part = part[:min(partBytes, size-at)]
		if n, err := source.ReadAt(part, at); n < len(part) {
			if errors.Is(err, io.EOF) {
				return &changed, nil
			}
			failed := stopped(err)
			return &failed, nil
		}
		if err := s.sendPart(ctx, reading, lease, at, part); err != nil {
			return nil, err
		}
	}
	return nil, nil
}

func (s *service) sendPart(ctx, reading context.Context, lease string, at int64, part []byte) error {
	for {
		err := s.pluteus.part(reading, lease, at, part)
		if refusedWith(err, http.StatusConflict, http.StatusForbidden) {
			log.Printf("A part was not taken: %v", err)
			return errLeaseLost
		}
		if ctx.Err() == nil && reading.Err() != nil {
			return reading.Err()
		}
		pause, err := s.pauseAfter(ctx, err)
		if err != nil || pause == 0 {
			return err
		}
		if err := sleep(reading, pause); err != nil {
			return err
		}
	}
}

func lastLine(said, otherwise string) string {
	lines := strings.Split(strings.TrimSpace(said), "\n")
	last := strings.Map(func(r rune) rune {
		if unicode.IsPrint(r) {
			return r
		}
		return -1
	}, strings.ToValidUTF8(lines[len(lines)-1], ""))

	if last == "" {
		return otherwise
	}
	if letters := []rune(last); len(letters) > longestError {
		return string(letters[:longestError])
	}
	return last
}
