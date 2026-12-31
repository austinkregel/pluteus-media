package main

import (
	"bytes"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func ffmpegHere(t *testing.T) string {
	t.Helper()
	path, err := exec.LookPath("ffmpeg")
	if err != nil {
		t.Fatal(err)
	}
	return path
}

func ffmpegSaid(t *testing.T, arguments ...string) string {
	t.Helper()
	said, err := exec.Command(ffmpegHere(t), append([]string{"-nostdin", "-y"}, arguments...)...).CombinedOutput()
	if err != nil {
		t.Fatalf("%v: %s", err, said)
	}
	return string(said)
}

func aVideo(t *testing.T, library, name string, sound ...string) int64 {
	t.Helper()
	path := filepath.Join(library, "music", name)
	arguments := []string{
		"-f", "lavfi", "-i", "testsrc=duration=2:size=160x120:rate=10",
		"-f", "lavfi", "-i", "sine=frequency=440:duration=2",
		"-f", "lavfi", "-i", "sine=frequency=880:duration=2",
		"-map", "0:v", "-map", "1:a", "-map", "2:a", "-c:v", "mpeg4",
	}
	ffmpegSaid(t, append(append(arguments, sound...), path)...)
	touch(t, path, time.Unix(recordedAt, 0))
	return sizeOf(t, path)
}

func sizeOf(t *testing.T, path string) int64 {
	t.Helper()
	found, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	return found.Size()
}

func audioWork(path, send string, size int64) answered {
	return answered{200, fmt.Sprintf(
		`{"lease_seconds":120,"wait_seconds":0,"work":[{"kind":"audio","lease":"L1","root":"music","path":%q,"size":%d,"mtime":%d,"send":%q}]}`,
		path, size, recordedAt, send)}
}

func decoded(t *testing.T, path string, track int) string {
	t.Helper()
	said := ffmpegSaid(t, "-loglevel", "error", "-i", path, "-map", fmt.Sprintf("0:a:%d", track), "-f", "md5", "-")
	return strings.TrimSpace(said)
}

func TestSpec11Section6_4AVideosTracksAreSentAsTheyAreAndItsPictureIsNot(t *testing.T) {
	for name, one := range map[string]struct {
		file, send string
		sound      []string
	}{
		"ac3 in matroska": {"a.mkv", "matroska", []string{"-c:a", "ac3"}},
		"aac in mp4":      {"a.mp4", "mp4", []string{"-c:a", "aac"}},
		"mp3 in avi":      {"a.avi", "matroska", []string{"-c:a", "mp3"}},
		"mp2 in mpeg":     {"a.mpg", "matroska", []string{"-c:v", "mpeg2video", "-r", "25", "-c:a", "mp2"}},
	} {
		t.Run(name, func(t *testing.T) {
			library := aLibrary(t)
			size := aVideo(t, library, one.file, one.sound...)
			deployment := aDeployment(t, map[string][]answered{
				"PUT ":                   {{200, approvedAnswer}},
				"POST /claims":           {audioWork(one.file, one.send, size), {200, theEnd}},
				"PUT /leases/L1/parts/0": {{200, `{"recorded":true}`}},
				"POST /leases/L1/report": {{200, `{"recorded":true}`}},
			})

			ended(t, runAgainst(t, library, deployment))

			said := deployment.reported("L1")
			sent := deployment.sent("L1")
			if len(said) != 1 || said[0]["outcome"] != "sent" || said[0]["sent"] != float64(len(sent)) {
				t.Fatalf("got %v beside %d bytes", said, len(sent))
			}

			arrived := filepath.Join(t.TempDir(), "arrived")
			write(t, arrived, sent)
			for track := range 2 {
				original := decoded(t, filepath.Join(library, "music", one.file), track)
				if copied := decoded(t, arrived, track); copied != original {
					t.Fatalf("track %d is %s, was %s", track, copied, original)
				}
			}
			if streams := ffmpegSaid(t, "-i", arrived, "-map", "0:a", "-f", "null", "-"); strings.Contains(streams, "Video:") {
				t.Fatalf("a picture was sent: %s", streams)
			}
		})
	}
}

func TestSpec11Section6_4AFileSentWholeArrivesInPartsAndAPartIsRepeated(t *testing.T) {
	library := aLibrary(t)
	whole := bytesOf(partBytes + 5)
	write(t, filepath.Join(library, "music", "b.flac"), whole)
	deployment := aDeployment(t, map[string][]answered{
		"PUT ":                   {{200, approvedAnswer}},
		"POST /claims":           {audioWork("b.flac", wholeFile, int64(len(whole))), {200, theEnd}},
		"PUT /leases/L1/parts/0": {{502, ""}, {200, `{"recorded":true}`}},
		fmt.Sprintf("PUT /leases/L1/parts/%d", partBytes): {{200, `{"recorded":true}`}},
		"POST /leases/L1/report":                          {{200, `{"recorded":true}`}},
	})

	ended(t, runAgainst(t, library, deployment))

	if !bytes.Equal(deployment.sent("L1"), whole) {
		t.Fatal("the parts are not the file")
	}
	if said := deployment.reported("L1"); len(said) != 1 || said[0]["sent"] != float64(len(whole)) {
		t.Fatalf("got %v", said)
	}
}

func TestAFileWithoutSoundIsUnsendable(t *testing.T) {
	deployment := aDeployment(t, map[string][]answered{
		"PUT ":                   {{200, approvedAnswer}},
		"POST /claims":           {audioWork("a", "matroska", 10), {200, theEnd}},
		"POST /leases/L1/report": {{200, `{"recorded":true}`}},
	})

	ended(t, runAgainst(t, aLibrary(t), deployment))

	said := deployment.reported("L1")
	if len(said) != 1 || said[0]["outcome"] != "unsendable" || said[0]["error"] == "" {
		t.Fatalf("got %v", said)
	}
}

func TestSoundIsNotReportedOnceItsLeaseIsLost(t *testing.T) {
	deployment := aDeployment(t, map[string][]answered{
		"PUT ":                   {{200, approvedAnswer}},
		"POST /claims":           {audioWork("a", wholeFile, 10), {200, theEnd}},
		"PUT /leases/L1/parts/0": {{409, `{"title":"lease-not-held"}`}},
	})

	ended(t, runAgainst(t, aLibrary(t), deployment))

	if said := deployment.reported("L1"); said != nil {
		t.Fatalf("got %v", said)
	}
}

func TestAFileThatIsNotAsRecordedIsNotSent(t *testing.T) {
	deployment := aDeployment(t, map[string][]answered{
		"PUT ":                   {{200, approvedAnswer}},
		"POST /claims":           {audioWork("a", wholeFile, 11), {200, theEnd}},
		"POST /leases/L1/report": {{200, `{"recorded":true}`}},
	})

	ended(t, runAgainst(t, aLibrary(t), deployment))

	if said := deployment.reported("L1"); len(said) != 1 || said[0]["outcome"] != "changed" {
		t.Fatalf("got %v", said)
	}
}

func TestWhatAnEarlierRunLeftIsCleared(t *testing.T) {
	folder := filepath.Join(t.TempDir(), "sending")
	write(t, filepath.Join(folder, "sound"), bytesOf(10))

	if err := emptied(folder); err != nil {
		t.Fatal(err)
	}
	if left, err := os.ReadDir(folder); err != nil || len(left) != 0 {
		t.Fatalf("got %v, %v", left, err)
	}
}

func TestWhatFfmpegSaysIsOnePrintableLine(t *testing.T) {
	long := strings.Repeat("é", longestError+1)
	for said, line := range map[string]string{
		"first\nlast\x1b[2J\n": "last[2J",
		"\n":                   "exit status 1",
		long:                   strings.Repeat("é", longestError),
	} {
		if got := lastLine(said, "exit status 1"); got != line {
			t.Fatalf("got %q for %q", got, said)
		}
	}
}
