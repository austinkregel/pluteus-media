package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

type fake struct {
	mutex   sync.Mutex
	server  *httptest.Server
	answers map[string][]answered
	asked   []string
	bodies  map[string][]map[string]any
	parts   map[string][]byte
	keys    map[string]bool
}

type answered struct {
	status int
	body   string
}

func aDeployment(t *testing.T, answers map[string][]answered) *fake {
	t.Helper()
	one := &fake{answers: answers, bodies: map[string][]map[string]any{}, parts: map[string][]byte{}, keys: map[string]bool{}}
	one.server = httptest.NewServer(http.HandlerFunc(one.serve))
	t.Cleanup(one.server.Close)
	return one
}

func (f *fake) serve(w http.ResponseWriter, r *http.Request) {
	f.mutex.Lock()
	defer f.mutex.Unlock()

	at := r.Method + " " + strings.TrimPrefix(r.URL.Path, "/storage-service")
	f.asked = append(f.asked, at)
	f.keys[r.Header.Get("Authorization")] = true

	if r.Header.Get("Content-Type") == "application/octet-stream" {
		if err := f.keep(at, r); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
	} else {
		var body map[string]any
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		f.bodies[at] = append(f.bodies[at], body)
	}

	waiting := f.answers[at]
	if len(waiting) == 0 {
		http.Error(w, "nothing is answered at "+at, http.StatusTeapot)
		return
	}
	if len(waiting) > 1 {
		f.answers[at] = waiting[1:]
	}
	if waiting[0].status >= 400 && strings.HasPrefix(waiting[0].body, "{") {
		w.Header().Set("Content-Type", "application/problem+json")
	}
	w.WriteHeader(waiting[0].status)
	w.Write([]byte(waiting[0].body))
}

func (f *fake) keep(at string, r *http.Request) error {
	part, err := io.ReadAll(r.Body)
	if err != nil {
		return err
	}
	sum := sha256.Sum256(part)
	if said := r.Header.Get("Content-Digest"); said != "sha-256=:"+base64.StdEncoding.EncodeToString(sum[:])+":" {
		return fmt.Errorf("%s is not the digest of the part", said)
	}
	lease, offset, _ := strings.Cut(strings.TrimPrefix(at, "PUT /leases/"), "/parts/")
	from, err := strconv.Atoi(offset)
	if err != nil || from > len(f.parts[lease]) {
		return fmt.Errorf("a part at %q follows %d bytes", offset, len(f.parts[lease]))
	}
	f.parts[lease] = append(f.parts[lease][:from], part...)
	return nil
}

func (f *fake) sent(lease string) []byte {
	f.mutex.Lock()
	defer f.mutex.Unlock()
	return f.parts[lease]
}

func (f *fake) reported(lease string) []map[string]any {
	f.mutex.Lock()
	defer f.mutex.Unlock()
	return f.bodies["POST /leases/"+lease+"/report"]
}

func aService(t *testing.T, library string, deployment *fake) *service {
	t.Helper()
	brief := pauses{unreached: time.Millisecond, waiting: time.Millisecond, revoked: time.Millisecond}
	return &service{
		name: "nas", version: "1", library: library, scratch: t.TempDir(), ffmpeg: ffmpegHere(t), pauses: brief,
		pluteus: newClient(deployment.server.URL, make([]byte, secretBytes)),
	}
}

func runAgainst(t *testing.T, library string, deployment *fake) error {
	t.Helper()
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()

	return aService(t, library, deployment).run(ctx)
}

func aLibrary(t *testing.T) string {
	t.Helper()
	library := t.TempDir()
	write(t, filepath.Join(library, "music", sentinel), nil)
	write(t, filepath.Join(library, "music", "a"), bytesOf(10))
	return library
}

const (
	approvedAnswer = `{"standing":"approved"}`
	oneFile        = `{"lease_seconds":120,"wait_seconds":0,"work":[{"kind":"digest","lease":"L1","root":"music","path":"a","size":10,"mtime":1700000000}]}`
	theEnd         = `{"lease_seconds":120,"wait_seconds":0,"work":[{"kind":"end","lease":"L9"}]}`
	noRoute        = "404 page not found\n"
)

func ended(t *testing.T, err error) {
	t.Helper()
	if err == nil || !strings.Contains(err.Error(), `unknown kind "end"`) {
		t.Fatalf("got %v", err)
	}
}

func TestAServiceWaitsToBeApprovedThenReadsWhatItIsGiven(t *testing.T) {
	deployment := aDeployment(t, map[string][]answered{
		"PUT ":                   {{200, `{"standing":"waiting"}`}, {200, `{"standing":"waiting"}`}, {200, approvedAnswer}},
		"POST /claims":           {{200, oneFile}, {200, theEnd}},
		"POST /leases/L1/report": {{200, `{"recorded":true}`}},
	})

	ended(t, runAgainst(t, aLibrary(t), deployment))

	if asked := deployment.asked[:4]; strings.Join(asked, ",") != "PUT ,PUT ,PUT ,POST /claims" {
		t.Fatalf("got %v", asked)
	}
	said := deployment.reported("L1")
	if len(said) != 1 || said[0]["digest"] != sha(bytesOf(10)) || said[0]["outcome"] != "read" {
		t.Fatalf("got %v", said)
	}
	if len(deployment.keys) != 1 || deployment.keys["Bearer "] {
		t.Fatalf("got %v", deployment.keys)
	}
}

func TestAReportIsKeptWhileTheDeploymentIsAway(t *testing.T) {
	deployment := aDeployment(t, map[string][]answered{
		"PUT ":                   {{200, approvedAnswer}},
		"POST /claims":           {{503, ""}, {200, oneFile}, {200, theEnd}},
		"POST /leases/L1/report": {{502, ""}, {500, ""}, {200, `{"recorded":true}`}},
	})

	ended(t, runAgainst(t, aLibrary(t), deployment))

	if said := deployment.reported("L1"); len(said) != 3 || said[2]["digest"] != sha(bytesOf(10)) {
		t.Fatalf("got %v", said)
	}
}

func TestSpec11Section5_5AProxyWithoutARouteToTheDeploymentIsAskedAgain(t *testing.T) {
	deployment := aDeployment(t, map[string][]answered{
		"PUT ":                   {{404, noRoute}, {200, approvedAnswer}},
		"POST /claims":           {{404, noRoute}, {200, oneFile}, {404, noRoute}, audioWork("a", wholeFile, 10), {200, theEnd}},
		"PUT /leases/L1/parts/0": {{404, noRoute}, {200, `{"recorded":true}`}},
		"POST /leases/L1/report": {{404, noRoute}, {200, `{"recorded":true}`}},
	})

	ended(t, runAgainst(t, aLibrary(t), deployment))

	if said := deployment.reported("L1"); len(said) != 3 || said[1]["digest"] != sha(bytesOf(10)) || said[2]["outcome"] != "sent" {
		t.Fatalf("got %v", said)
	}
	if !bytes.Equal(deployment.sent("L1"), bytesOf(10)) {
		t.Fatalf("got %v", deployment.sent("L1"))
	}
}

func TestAReportOnALostLeaseIsNotSentAgain(t *testing.T) {
	deployment := aDeployment(t, map[string][]answered{
		"PUT ":                   {{200, approvedAnswer}},
		"POST /claims":           {{200, oneFile}, {200, theEnd}},
		"POST /leases/L1/report": {{409, `{"title":"lease-not-held"}`}},
	})

	ended(t, runAgainst(t, aLibrary(t), deployment))

	if said := deployment.reported("L1"); len(said) != 1 {
		t.Fatalf("got %v", said)
	}
}

func TestARevokedServiceAsksForItsStandingAgain(t *testing.T) {
	deployment := aDeployment(t, map[string][]answered{
		"PUT ":         {{200, approvedAnswer}, {403, `{"title":"revoked"}`}, {200, approvedAnswer}},
		"POST /claims": {{403, `{"title":"revoked"}`}, {200, theEnd}},
	})

	ended(t, runAgainst(t, aLibrary(t), deployment))

	if asked := strings.Join(deployment.asked, ","); asked != "PUT ,POST /claims,PUT ,PUT ,POST /claims" {
		t.Fatalf("got %s", asked)
	}
}

func TestAFolderNoLongerMountedIsNotReportedMissing(t *testing.T) {
	elsewhere := strings.Replace(oneFile, `"music"`, `"shows"`, 1)
	deployment := aDeployment(t, map[string][]answered{
		"PUT ":         {{200, approvedAnswer}},
		"POST /claims": {{200, elsewhere}, {200, theEnd}},
	})

	ended(t, runAgainst(t, aLibrary(t), deployment))

	if said := deployment.reported("L1"); said != nil {
		t.Fatalf("got %v", said)
	}
}

func TestWhatTheServiceDoesNotUnderstandStopsIt(t *testing.T) {
	for name, answer := range map[string]answered{
		"a refusal of the request": {400, `{"title":"invalid-request"}`},
		"Pluteus finds nothing":    {404, `{"title":"not-found"}`},
		"another standing":         {200, `{"standing":"perhaps"}`},
		"a page":                   {200, `<html>`},
	} {
		t.Run(name, func(t *testing.T) {
			deployment := aDeployment(t, map[string][]answered{"PUT ": {answer}})
			if err := runAgainst(t, aLibrary(t), deployment); err == nil || errors.Is(err, context.DeadlineExceeded) {
				t.Fatalf("got %v", err)
			}
		})
	}
}

func TestSpec11Section4_2ARedirectIsNotFollowed(t *testing.T) {
	followed := false
	other := httptest.NewServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) { followed = true }))
	defer other.Close()
	server := httptest.NewServer(http.RedirectHandler(other.URL, http.StatusTemporaryRedirect))
	defer server.Close()

	err := runAgainst(t, aLibrary(t), &fake{server: server})
	if err == nil || !strings.Contains(err.Error(), "redirects to") || followed {
		t.Fatalf("got %v, followed %v", err, followed)
	}
}

func TestAnUnverifiedCertificateIsNotAccepted(t *testing.T) {
	reached := false
	server := httptest.NewTLSServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) { reached = true }))
	defer server.Close()

	_, err := newClient(server.URL, make([]byte, secretBytes)).claim(t.Context(), nil)
	var gone *unreached
	if !errors.As(err, &gone) || reached {
		t.Fatalf("got %v, reached %v", err, reached)
	}
}

func TestOnlyTheLeasesNoLongerHeldAreGivenUp(t *testing.T) {
	deployment := aDeployment(t, map[string][]answered{
		"POST /leases": {{503, ""}, {404, noRoute}, {200, `{"held":["kept"]}`}},
	})
	pluteus := newClient(deployment.server.URL, make([]byte, secretBytes))
	held := newLeases()
	kept, lost := held.take(t.Context(), "kept"), held.take(t.Context(), "lost")

	for range 2 {
		held.extend(t.Context(), pluteus)
		if kept.Err() != nil || lost.Err() != nil {
			t.Fatal("a lease was given up while the deployment was away")
		}
	}

	held.extend(t.Context(), pluteus)
	if kept.Err() != nil || lost.Err() == nil {
		t.Fatalf("kept %v, lost %v", kept.Err(), lost.Err())
	}
}
