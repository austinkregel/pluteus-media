package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"log"
	"net"
	"os"
	"os/signal"
	"syscall"
	"time"
)

const (
	library = "/library"
	state   = "/state"
	scratch = "/state/sending"
	ffmpeg  = "/ffmpeg"
)

var version = "development"

func main() {
	log.SetFlags(log.LstdFlags | log.LUTC)

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	if err := run(ctx, os.Args[1:]); err != nil && !errors.Is(err, context.Canceled) {
		log.Fatal(err)
	}
}

func run(ctx context.Context, arguments []string) error {
	if len(arguments) == 0 {
		err := serve(ctx)
		return keepingItsStop(state, time.Now(), err)
	}
	if arguments[0] == "announce" {
		return announceWith(ctx, arguments[1:])
	}
	return fmt.Errorf("%q is not a command · announce is", arguments[0])
}

func serve(ctx context.Context) error {
	if err := readAtIdlePriority(); err != nil {
		return err
	}

	secret, err := secretIn(state)
	if err != nil {
		return err
	}
	stopped, err := lastStop(state)
	if err != nil {
		return err
	}
	name, err := serviceName()
	if err != nil {
		return err
	}
	roots, err := served(library)
	if err != nil {
		return err
	}
	if len(roots) == 0 {
		return fmt.Errorf("no folder under %s holds %s", library, sentinel)
	}

	address, err := deployment(ctx)
	if err != nil {
		return err
	}
	log.Printf("%s %s · %v · %s", name, version, roots, address)

	if err := emptied(scratch); err != nil {
		return err
	}

	one := &service{
		name: name, version: version, library: library, scratch: scratch, ffmpeg: ffmpeg,
		stopped: stopped, pluteus: newClient(address, secret), pauses: usualPauses,
	}
	return one.run(ctx)
}

func serviceName() (string, error) {
	if name := os.Getenv("SERVICE_NAME"); name != "" {
		return name, nil
	}
	return os.Hostname()
}

func deployment(ctx context.Context) (string, error) {
	if stated := os.Getenv("PLUTEUS_URL"); stated != "" {
		return addressOf(stated)
	}
	return discover(ctx)
}

func announceWith(ctx context.Context, arguments []string) error {
	flags := flag.NewFlagSet("announce", flag.ContinueOnError)
	through := flags.String("interface", "", "the network interface to answer on")
	if err := flags.Parse(arguments); err != nil {
		return err
	}
	if flags.NArg() != 1 {
		return errors.New("announce takes the deployment's https address")
	}

	address, err := only(flags.Args())
	if err != nil {
		return err
	}
	if *through == "" {
		return announce(ctx, address, nil)
	}

	named, err := net.InterfaceByName(*through)
	if err != nil {
		return err
	}
	return announce(ctx, address, named)
}
