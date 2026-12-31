package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"strings"
	"testing"
	"time"
)

var stoppedAt = time.Date(2026, 12, 30, 20, 56, 2, 500, time.UTC)

func TestAStopIsKeptWithItsMomentAndItsReason(t *testing.T) {
	state := t.TempDir()
	first, second := errors.New("refused with 400 invalid-request:\n\tthe protocol\x1b[2J"), errors.New("no space left on device")

	if err := keepingItsStop(state, stoppedAt, first); !errors.Is(err, first) {
		t.Fatalf("got %v", err)
	}
	last, err := lastStop(state)
	if err != nil {
		t.Fatal(err)
	}
	if want := (stop{At: stoppedAt.Truncate(time.Second), Because: "refused with 400 invalid-request:  the protocol[2J"}); *last != want {
		t.Fatalf("got %v", last)
	}

	keepingItsStop(state, stoppedAt.Add(time.Hour), second)
	if last, err = lastStop(state); err != nil || last.Because != second.Error() {
		t.Fatalf("got %v, %v", last, err)
	}
}

func TestAServiceToldToStopKeepsNoStop(t *testing.T) {
	state := t.TempDir()
	for _, err := range []error{nil, context.Canceled, fmt.Errorf("asking: %w", context.Canceled)} {
		if got := keepingItsStop(state, stoppedAt, err); got != err {
			t.Fatalf("got %v for %v", got, err)
		}
	}
	if last, err := lastStop(state); last != nil || err != nil {
		t.Fatalf("got %v, %v", last, err)
	}
}

func TestAStopThatCannotBeKeptIsAnErrorBesideItsReason(t *testing.T) {
	because := errors.New("why it stopped")
	err := keepingItsStop(stopIn(t.TempDir()), stoppedAt, because)
	if !errors.Is(err, because) || !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("got %v", err)
	}
}

func TestADamagedStopIsAnErrorAndIsReplacedByIt(t *testing.T) {
	state := t.TempDir()
	write(t, stopIn(state), []byte("{"))

	_, damaged := lastStop(state)
	if damaged == nil {
		t.Fatal("no error")
	}
	keepingItsStop(state, stoppedAt, damaged)
	if last, err := lastStop(state); err != nil || !strings.Contains(last.Because, "is not a stop") {
		t.Fatalf("got %v, %v", last, err)
	}
}

func TestSpec11Section5_5AServiceSaysWhyItLastStopped(t *testing.T) {
	deployment := aDeployment(t, map[string][]answered{
		"PUT ":         {{200, approvedAnswer}},
		"POST /claims": {{200, theEnd}},
	})
	one := aService(t, aLibrary(t), deployment)

	ended(t, one.run(t.Context()))
	one.stopped = &stop{At: stoppedAt.Truncate(time.Second), Because: "why it stopped"}
	ended(t, one.run(t.Context()))

	joined := deployment.bodies["PUT "]
	if _, says := joined[0]["stopped"]; says {
		t.Fatalf("got %v", joined[0])
	}
	said, _ := joined[1]["stopped"].(map[string]any)
	if said["at"] != "2026-12-30T20:56:02Z" || said["because"] != "why it stopped" {
		t.Fatalf("got %v", joined[1])
	}
}
