package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"time"
)

type stop struct {
	At      time.Time `json:"at"`
	Because string    `json:"because"`
}

func stopIn(state string) string { return filepath.Join(state, "stopped") }

func lastStop(state string) (*stop, error) {
	path := stopIn(state)
	kept, err := os.ReadFile(path)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}

	var last stop
	if err := json.Unmarshal(kept, &last); err != nil {
		return nil, fmt.Errorf("%s is not a stop: %w", path, err)
	}
	return &last, nil
}

func keepingItsStop(state string, now time.Time, err error) error {
	if err == nil || errors.Is(err, context.Canceled) {
		return err
	}

	kept, failed := json.Marshal(stop{At: now.UTC().Truncate(time.Second), Because: printable(err.Error())})
	if failed != nil {
		return errors.Join(err, failed)
	}
	return errors.Join(err, replace(stopIn(state), kept))
}
