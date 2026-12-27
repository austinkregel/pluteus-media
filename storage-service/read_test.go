package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

const recordedAt = 1_700_000_000

func aFolder(t *testing.T) (string, *os.Root) {
	t.Helper()
	path := filepath.Join(t.TempDir(), "music")
	write(t, filepath.Join(path, sentinel), nil)
	folder, err := os.OpenRoot(path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { folder.Close() })
	return path, folder
}

func write(t *testing.T, path string, bytes []byte) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, bytes, 0o644); err != nil {
		t.Fatal(err)
	}
	touch(t, path, time.Unix(recordedAt, 0))
}

func touch(t *testing.T, path string, at time.Time) {
	t.Helper()
	if err := os.Chtimes(path, at, at); err != nil {
		t.Fatal(err)
	}
}

func bytesOf(size int) []byte {
	bytes := make([]byte, size)
	for i := range bytes {
		bytes[i] = byte(i % 251)
	}
	return bytes
}

func sha(parts ...[]byte) string {
	hash := sha256.New()
	for _, part := range parts {
		hash.Write(part)
	}
	return hex.EncodeToString(hash.Sum(nil))
}

func read(t *testing.T, ctx context.Context, folder *os.Root, path string, size int) report {
	t.Helper()
	said, err := digest(ctx, folder, path, int64(size), recordedAt)
	if err != nil {
		t.Fatal(err)
	}
	return said
}

func TestALargeFileIsReadWholeAndSampled(t *testing.T) {
	path, folder := aFolder(t)
	bytes := bytesOf(4*sampleBytes + 5)
	write(t, filepath.Join(path, "An Artist/01.flac"), bytes)

	said := read(t, t.Context(), folder, "An Artist/01.flac", len(bytes))

	middle := (len(bytes) - sampleBytes) / 2
	want := report{
		Outcome: "read",
		Size:    int64(len(bytes)),
		Mtime:   recordedAt,
		Digest:  sha(bytes),
		Sample:  sha(bytes[:sampleBytes], bytes[middle:middle+sampleBytes], bytes[len(bytes)-sampleBytes:]),
	}
	if said != want {
		t.Fatalf("got %+v, want %+v", said, want)
	}
}

func TestASmallFilesSampleIsItsDigest(t *testing.T) {
	path, folder := aFolder(t)
	bytes := bytesOf(3 * sampleBytes)
	write(t, filepath.Join(path, "a"), bytes)

	if said := read(t, t.Context(), folder, "a", len(bytes)); said.Sample != sha(bytes) || said.Digest != sha(bytes) {
		t.Fatalf("got %+v", said)
	}
}

func TestSpec11Section5_3AReadingStatesASizeAndATimeOfZero(t *testing.T) {
	path, folder := aFolder(t)
	at := filepath.Join(path, "empty.flac")
	write(t, at, nil)
	touch(t, at, time.Unix(0, 0))

	said, err := digest(context.Background(), folder, "empty.flac", 0, 0)
	if err != nil {
		t.Fatal(err)
	}
	encoded, err := json.Marshal(said)
	if err != nil {
		t.Fatal(err)
	}
	stated := map[string]any{}
	if err := json.Unmarshal(encoded, &stated); err != nil {
		t.Fatal(err)
	}
	if stated["outcome"] != "read" || stated["size"] != 0.0 || stated["mtime"] != 0.0 {
		t.Fatalf("reported %s", encoded)
	}
}

func TestAFileNotAsDescribedIsNotRead(t *testing.T) {
	path, folder := aFolder(t)
	write(t, filepath.Join(path, "a"), bytesOf(10))

	if said := read(t, t.Context(), folder, "a", 11); said != changed {
		t.Fatalf("another size: got %+v", said)
	}

	touch(t, filepath.Join(path, "a"), time.Unix(recordedAt+1, 0))
	if said := read(t, t.Context(), folder, "a", 10); said != changed {
		t.Fatalf("another time: got %+v", said)
	}
}

type during struct {
	context.Context
	once sync.Once
	do   func()
}

func (d *during) Err() error {
	d.once.Do(d.do)
	return d.Context.Err()
}

func TestSpec11Section5_2AFileChangedWhileItIsReadHasNoDigest(t *testing.T) {
	changes := map[string]func(*testing.T, string){
		"rewritten in place": func(t *testing.T, path string) {
			file, err := os.OpenFile(path, os.O_WRONLY, 0)
			if err != nil {
				t.Fatal(err)
			}
			defer file.Close()
			if _, err := file.WriteAt([]byte("x"), 0); err != nil {
				t.Fatal(err)
			}
		},
		"longer": func(t *testing.T, path string) {
			if err := os.WriteFile(path, bytesOf(5*sampleBytes), 0o644); err != nil {
				t.Fatal(err)
			}
			touch(t, path, time.Unix(recordedAt, 0))
		},
		"shorter": func(t *testing.T, path string) {
			if err := os.Truncate(path, 10); err != nil {
				t.Fatal(err)
			}
			touch(t, path, time.Unix(recordedAt, 0))
		},
		"replaced by a file of the same size and time": func(t *testing.T, path string) {
			write(t, path+".new", bytesOf(4*sampleBytes))
			if err := os.Rename(path+".new", path); err != nil {
				t.Fatal(err)
			}
		},
		"removed": func(t *testing.T, path string) {
			if err := os.Remove(path); err != nil {
				t.Fatal(err)
			}
		},
	}

	for name, change := range changes {
		t.Run(name, func(t *testing.T) {
			path, folder := aFolder(t)
			at := filepath.Join(path, "a")
			write(t, at, bytesOf(4*sampleBytes))

			ctx := &during{Context: t.Context(), do: func() { change(t, at) }}
			if said := read(t, ctx, folder, "a", 4*sampleBytes); said != changed {
				t.Fatalf("got %+v", said)
			}
		})
	}
}

func TestAReadingWhoseLeaseIsLostStops(t *testing.T) {
	path, folder := aFolder(t)
	write(t, filepath.Join(path, "a"), bytesOf(10))
	ctx, cancel := context.WithCancel(t.Context())
	cancel()

	if _, err := digest(ctx, folder, "a", 10, recordedAt); !errors.Is(err, context.Canceled) {
		t.Fatalf("got %v", err)
	}
}

func TestSpec11Section5_2NothingOutsideTheFolderIsOpened(t *testing.T) {
	path, folder := aFolder(t)
	outside := filepath.Join(filepath.Dir(path), "outside")
	write(t, outside, bytesOf(10))
	for name, target := range map[string]string{"absolute": outside, "relative": "../outside"} {
		if err := os.Symlink(target, filepath.Join(path, name)); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Symlink("..", filepath.Join(path, "up")); err != nil {
		t.Fatal(err)
	}

	for _, at := range []string{"../outside", outside, "a/../../outside", "absolute", "relative", "up/outside", ""} {
		said := read(t, t.Context(), folder, at, 10)
		if said != (report{Outcome: "unreadable", Error: "OUTSIDE_FOLDER"}) {
			t.Errorf("%q: got %+v", at, said)
		}
	}
}

func TestWhatCannotBeReadSaysWhy(t *testing.T) {
	path, folder := aFolder(t)
	write(t, filepath.Join(path, "a"), bytesOf(10))
	if err := os.Mkdir(filepath.Join(path, "directory"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("loop", filepath.Join(path, "loop")); err != nil {
		t.Fatal(err)
	}

	for at, want := range map[string]report{
		"nothing":   {Outcome: "missing"},
		"a/nothing": {Outcome: "missing"},
		"directory": changed,
	} {
		if said := read(t, t.Context(), folder, at, 10); said != want {
			t.Errorf("%q: got %+v, want %+v", at, said, want)
		}
	}
	if said := read(t, t.Context(), folder, "loop", 10); said.Outcome != "unreadable" {
		t.Errorf("loop: got %+v", said)
	}
}

func TestAFolderIsServedOnlyWithItsSentinel(t *testing.T) {
	library := t.TempDir()
	write(t, filepath.Join(library, "music", sentinel), nil)
	write(t, filepath.Join(library, "shows", "a"), nil)
	write(t, filepath.Join(library, "file"), nil)

	names, err := served(library)
	if err != nil {
		t.Fatal(err)
	}
	if len(names) != 1 || names[0] != "music" {
		t.Fatalf("got %v", names)
	}

	for _, name := range []string{"shows", "nothing", "..", ".", "", "music/..", "../" + filepath.Base(library) + "/music"} {
		if folder, err := openFolder(library, name); !errors.Is(err, errNotServed) {
			t.Errorf("%q: got %v, %v", name, folder, err)
		}
	}
}
