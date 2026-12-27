package main

import (
	"context"
	"errors"
	"log"
	"sync"
	"time"
)

type leases struct {
	mutex sync.Mutex
	held  map[string]context.CancelFunc
}

func newLeases() *leases { return &leases{held: map[string]context.CancelFunc{}} }

func (l *leases) take(ctx context.Context, lease string) context.Context {
	reading, cancel := context.WithCancel(ctx)
	l.mutex.Lock()
	defer l.mutex.Unlock()
	l.held[lease] = cancel
	return reading
}

func (l *leases) drop(lease string) {
	l.mutex.Lock()
	defer l.mutex.Unlock()
	if cancel, holds := l.held[lease]; holds {
		cancel()
		delete(l.held, lease)
	}
}

func (l *leases) names() []string {
	l.mutex.Lock()
	defer l.mutex.Unlock()
	names := make([]string, 0, len(l.held))
	for name := range l.held {
		names = append(names, name)
	}
	return names
}

func (l *leases) keepExtended(ctx context.Context, pluteus *client, every time.Duration) {
	ticker := time.NewTicker(every)
	defer ticker.Stop()

	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			l.extend(ctx, pluteus)
		}
	}
}

func (l *leases) extend(ctx context.Context, pluteus *client) {
	asked := l.names()
	if len(asked) == 0 {
		return
	}

	still, err := pluteus.extend(ctx, asked)
	if ctx.Err() != nil {
		return
	}

	var refused *refusal
	if err != nil && !errors.As(err, &refused) {
		log.Printf("The leases could not be extended: %v", err)
		return
	}
	if refused != nil {
		log.Printf("The leases are lost: %v", err)
	}

	kept := map[string]bool{}
	for _, lease := range still {
		kept[lease] = true
	}
	for _, lease := range asked {
		if !kept[lease] {
			l.drop(lease)
		}
	}
}
