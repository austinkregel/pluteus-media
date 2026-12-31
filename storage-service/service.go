package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net/http"
	"os"
	"time"
)

type pauses struct {
	unreached time.Duration
	waiting   time.Duration
	revoked   time.Duration
}

var usualPauses = pauses{unreached: 15 * time.Second, waiting: 15 * time.Second, revoked: 5 * time.Minute}

type service struct {
	name    string
	version string
	library string
	scratch string
	ffmpeg  string
	stopped *stop
	pluteus *client
	pauses  pauses
}

func (s *service) run(ctx context.Context) error {
	for {
		if err := s.approved(ctx); err != nil {
			return err
		}
		log.Printf("Approved at %s", s.pluteus.address)

		if err := s.work(ctx); err != nil {
			return err
		}
	}
}

func (s *service) approved(ctx context.Context) error {
	said := ""

	for {
		roots, err := served(s.library)
		if err != nil {
			return err
		}

		answer, err := s.pluteus.join(ctx, s.name, s.version, roots, s.stopped)
		pause, err := s.pauseAfter(ctx, err)
		if err != nil {
			return err
		}

		if pause == 0 {
			switch answer.Standing {
			case "approved":
				return nil
			case "waiting":
				if said != answer.Standing {
					log.Printf("Waiting for approval at %s · code %s", s.pluteus.address, codeOf(s.pluteus.key))
				}
				said = answer.Standing
				pause = s.pauses.waiting
			default:
				return fmt.Errorf("%s answered an unknown standing %q", s.pluteus.address, answer.Standing)
			}
		}

		if err := sleep(ctx, pause); err != nil {
			return err
		}
	}
}

func (s *service) work(ctx context.Context) error {
	for {
		roots, err := served(s.library)
		if err != nil {
			return err
		}

		given, err := s.pluteus.claim(ctx, roots)
		if refusedWith(err, http.StatusForbidden) {
			log.Printf("No longer approved: %v", err)
			return nil
		}
		pause, err := s.pauseAfter(ctx, err)
		if err != nil {
			return err
		}

		if pause == 0 && len(given.Work) > 0 {
			if err := s.do(ctx, given); err != nil {
				return err
			}
			continue
		}
		if pause == 0 {
			pause = time.Duration(given.WaitSeconds) * time.Second
		}
		if err := sleep(ctx, pause); err != nil {
			return err
		}
	}
}

func (s *service) do(ctx context.Context, given claims) error {
	ctx, finish := context.WithCancel(ctx)
	defer finish()

	held := newLeases()
	readings := make([]context.Context, len(given.Work))
	for i, one := range given.Work {
		if one.Kind != "digest" && one.Kind != "audio" {
			return fmt.Errorf("%s gave work of an unknown kind %q", s.pluteus.address, one.Kind)
		}
		readings[i] = held.take(ctx, one.Lease)
	}
	go held.keepExtended(ctx, s.pluteus, time.Duration(given.LeaseSeconds)*time.Second/4)

	for i, one := range given.Work {
		if err := s.read(ctx, readings[i], one); err != nil {
			return err
		}
		held.drop(one.Lease)
	}
	return nil
}

func (s *service) read(ctx, reading context.Context, one work) error {
	at := one.Root + "/" + one.Path
	started := time.Now()

	folder, err := openFolder(s.library, one.Root)
	if errors.Is(err, errNotServed) {
		log.Printf("Not read, %v: %s", err, at)
		return nil
	}
	if err != nil {
		return err
	}
	defer folder.Close()

	said, err := s.found(ctx, reading, folder, one)
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if reading.Err() != nil || errors.Is(err, errLeaseLost) {
		log.Printf("Given up, its lease is lost: %s", at)
		return nil
	}
	if err != nil {
		return err
	}

	answer, err := s.deliver(ctx, one.Lease, said)
	if err != nil {
		return err
	}
	logged(at, said, answer, one.Size, time.Since(started))
	return nil
}

func (s *service) found(ctx, reading context.Context, folder *os.Root, one work) (report, error) {
	if one.Kind == "audio" {
		return s.sound(ctx, reading, folder, one)
	}
	return digest(reading, folder, one.Path, one.Size, one.Mtime)
}

func (s *service) deliver(ctx context.Context, lease string, said report) (recorded, error) {
	for {
		answer, err := s.pluteus.report(ctx, lease, said)
		if refusedWith(err, http.StatusConflict, http.StatusForbidden) {
			return recorded{Because: err.Error()}, nil
		}
		pause, err := s.pauseAfter(ctx, err)
		if err != nil {
			return recorded{}, err
		}
		if pause == 0 {
			return answer, nil
		}
		if err := sleep(ctx, pause); err != nil {
			return recorded{}, err
		}
	}
}

func (s *service) pauseAfter(ctx context.Context, err error) (time.Duration, error) {
	if ctx.Err() != nil {
		return 0, ctx.Err()
	}

	var gone *unreached
	switch {
	case err == nil:
		return 0, nil
	case errors.As(err, &gone):
		log.Printf("Not reached: %v", err)
		return s.pauses.unreached, nil
	case refusedWith(err, http.StatusForbidden):
		log.Printf("Not admitted: %v", err)
		return s.pauses.revoked, nil
	case refusedWith(err, http.StatusTooManyRequests):
		log.Printf("Not admitted: %v", err)
		return s.pauses.waiting, nil
	default:
		return 0, err
	}
}

func refusedWith(err error, statuses ...int) bool {
	var refused *refusal
	if !errors.As(err, &refused) {
		return false
	}
	for _, status := range statuses {
		if refused.Status == status {
			return true
		}
	}
	return false
}

func logged(at string, said report, answer recorded, size int64, took time.Duration) {
	what := said.Outcome
	if said.Error != "" {
		what += " " + said.Error
	}
	if said.Sent > 0 {
		what += fmt.Sprintf(" %d bytes", said.Sent)
	}
	if !answer.Recorded {
		what += ", not recorded: " + answer.Because
	}
	log.Printf("%s · %d bytes · %s · %s", at, size, took.Round(time.Millisecond), what)
}

func sleep(ctx context.Context, pause time.Duration) error {
	timer := time.NewTimer(pause)
	defer timer.Stop()

	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-timer.C:
		return nil
	}
}
