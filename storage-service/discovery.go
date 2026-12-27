package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net"
	"net/url"
	"os"
	"slices"
	"strings"
	"time"

	"golang.org/x/net/dns/dnsmessage"
)

const (
	serviceType    = "_pluteus._tcp.local."
	instance       = "Pluteus." + serviceType
	answersWithin  = 3 * time.Second
	askAgainAfter  = 30 * time.Second
	legacyTTL      = 10
	multicastTTL   = 120
	largestMessage = 9000
)

var multicast = &net.UDPAddr{IP: net.IPv4(224, 0, 0, 251), Port: 5353}

func discover(ctx context.Context) (string, error) {
	for {
		found, err := asked(answersWithin)
		if err != nil {
			return "", err
		}
		if len(found) > 0 {
			return only(found)
		}

		log.Print("No deployment answered on this network · PLUTEUS_URL states one")
		if err := sleep(ctx, askAgainAfter); err != nil {
			return "", err
		}
	}
}

func only(found []string) (string, error) {
	if len(found) > 1 {
		return "", fmt.Errorf("several addresses answered, and PLUTEUS_URL has to state one: %s", strings.Join(found, ", "))
	}

	address, err := addressOf(found[0])
	if err != nil {
		return "", err
	}
	if !strings.HasPrefix(address, "https://") {
		return "", fmt.Errorf("%s is not https, and only PLUTEUS_URL may state such an address", address)
	}
	return address, nil
}

func asked(within time.Duration) ([]string, error) {
	question, err := question()
	if err != nil {
		return nil, err
	}
	local, err := addresses()
	if err != nil {
		return nil, err
	}

	answers := make(chan []string, len(local))
	for _, ip := range local {
		go func() { answers <- askedFrom(ip, question, within) }()
	}

	found := []string{}
	for range local {
		found = append(found, <-answers...)
	}
	slices.Sort(found)
	return slices.Compact(found), nil
}

func addresses() ([]net.IP, error) {
	interfaces, err := net.Interfaces()
	if err != nil {
		return nil, err
	}

	found := []net.IP{}
	for _, one := range interfaces {
		if one.Flags&net.FlagUp == 0 || one.Flags&net.FlagMulticast == 0 {
			continue
		}
		held, err := one.Addrs()
		if err != nil {
			return nil, err
		}
		for _, address := range held {
			if network, is := address.(*net.IPNet); is && network.IP.To4() != nil {
				found = append(found, network.IP)
			}
		}
	}
	return found, nil
}

func askedFrom(ip net.IP, question []byte, within time.Duration) []string {
	socket, err := net.ListenUDP("udp4", &net.UDPAddr{IP: ip})
	if err != nil {
		log.Printf("Not asked from %s: %v", ip, err)
		return nil
	}
	defer socket.Close()

	if err := socket.SetDeadline(time.Now().Add(within)); err != nil {
		log.Printf("Not asked from %s: %v", ip, err)
		return nil
	}
	if _, err := socket.WriteToUDP(question, multicast); err != nil {
		log.Printf("Not asked from %s: %v", ip, err)
		return nil
	}

	found := []string{}
	message := make([]byte, largestMessage)
	for {
		n, from, err := socket.ReadFromUDP(message)
		if errors.Is(err, os.ErrDeadlineExceeded) {
			return found
		}
		if err != nil {
			log.Printf("No answer read at %s: %v", ip, err)
			return found
		}

		stated, err := stated(message[:n])
		if err != nil {
			log.Printf("An answer from %s is not DNS: %v", from, err)
			continue
		}
		found = append(found, stated...)
	}
}

func question() ([]byte, error) {
	message := dnsmessage.Message{
		Questions: []dnsmessage.Question{{
			Name:  dnsmessage.MustNewName(serviceType),
			Type:  dnsmessage.TypePTR,
			Class: dnsmessage.ClassINET,
		}},
	}
	return message.Pack()
}

func stated(packed []byte) ([]string, error) {
	var message dnsmessage.Message
	if err := message.Unpack(packed); err != nil {
		return nil, err
	}

	found := []string{}
	for _, one := range slices.Concat(message.Answers, message.Additionals) {
		text, is := one.Body.(*dnsmessage.TXTResource)
		if !is || !strings.HasSuffix(strings.ToLower(one.Header.Name.String()), "."+serviceType) {
			continue
		}
		for _, attribute := range text.TXT {
			if address, is := strings.CutPrefix(attribute, "url="); is {
				found = append(found, address)
			}
		}
	}
	return found, nil
}

func announce(ctx context.Context, address string, through *net.Interface) error {
	socket, err := net.ListenMulticastUDP("udp4", through, multicast)
	if err != nil {
		return err
	}
	go func() {
		<-ctx.Done()
		socket.Close()
	}()
	log.Printf("Announcing %s", address)

	message := make([]byte, largestMessage)
	for {
		n, from, err := socket.ReadFromUDP(message)
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if err != nil {
			return err
		}

		legacy := from.Port != multicast.Port
		answer, err := answerTo(message[:n], address, legacy)
		if err != nil {
			return err
		}
		if answer == nil {
			continue
		}

		to := multicast
		if legacy {
			to = from
		}
		if _, err := socket.WriteToUDP(answer, to); err != nil {
			log.Printf("Not answered: %v", err)
		}
	}
}

func answerTo(packed []byte, address string, legacy bool) ([]byte, error) {
	var asked dnsmessage.Message
	if asked.Unpack(packed) != nil || asked.Response {
		return nil, nil
	}

	about := slices.IndexFunc(asked.Questions, func(one dnsmessage.Question) bool {
		return strings.EqualFold(one.Name.String(), serviceType) &&
			(one.Type == dnsmessage.TypePTR || one.Type == dnsmessage.TypeALL)
	})
	if about < 0 {
		return nil, nil
	}

	parsed, err := url.Parse(address)
	if err != nil {
		return nil, err
	}
	host, err := dnsmessage.NewName(strings.TrimRight(parsed.Hostname(), ".") + ".")
	if err != nil {
		return nil, err
	}
	port, err := net.LookupPort("tcp", portOf(parsed))
	if err != nil {
		return nil, err
	}

	ttl := uint32(multicastTTL)
	answer := dnsmessage.Message{Header: dnsmessage.Header{Response: true, Authoritative: true}}
	if legacy {
		ttl = legacyTTL
		answer.ID = asked.ID
		answer.Questions = asked.Questions[about : about+1]
	}

	named := dnsmessage.MustNewName(instance)
	header := func(name dnsmessage.Name) dnsmessage.ResourceHeader {
		return dnsmessage.ResourceHeader{Name: name, Class: dnsmessage.ClassINET, TTL: ttl}
	}
	answer.Answers = []dnsmessage.Resource{
		{Header: header(dnsmessage.MustNewName(serviceType)), Body: &dnsmessage.PTRResource{PTR: named}},
	}
	answer.Additionals = []dnsmessage.Resource{
		{Header: header(named), Body: &dnsmessage.SRVResource{Port: uint16(port), Target: host}},
		{Header: header(named), Body: &dnsmessage.TXTResource{TXT: []string{"url=" + address}}},
	}
	return answer.Pack()
}

func portOf(address *url.URL) string {
	if address.Port() != "" {
		return address.Port()
	}
	return address.Scheme
}
