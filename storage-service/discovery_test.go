package main

import (
	"testing"

	"golang.org/x/net/dns/dnsmessage"
)

func TestAnAnnouncementAnswersTheQuestion(t *testing.T) {
	asked, err := question()
	if err != nil {
		t.Fatal(err)
	}

	for _, legacy := range []bool{true, false} {
		answer, err := answerTo(asked, "https://pluteus.test:8443/media", legacy)
		if err != nil {
			t.Fatal(err)
		}
		found, err := stated(answer)
		if err != nil {
			t.Fatal(err)
		}
		if len(found) != 1 || found[0] != "https://pluteus.test:8443/media" {
			t.Fatalf("got %v", found)
		}
	}
}

func TestAnythingElseIsNotAnswered(t *testing.T) {
	other := dnsmessage.Message{Questions: []dnsmessage.Question{{
		Name: dnsmessage.MustNewName("_ipp._tcp.local."), Type: dnsmessage.TypePTR, Class: dnsmessage.ClassINET,
	}}}
	packed, err := other.Pack()
	if err != nil {
		t.Fatal(err)
	}

	for _, message := range [][]byte{packed, []byte("not DNS"), nil} {
		if answer, err := answerTo(message, "https://pluteus.test", true); answer != nil || err != nil {
			t.Fatalf("got %x, %v", answer, err)
		}
	}
}

func TestAnotherServicesAddressIsNotTaken(t *testing.T) {
	message := dnsmessage.Message{Answers: []dnsmessage.Resource{{
		Header: dnsmessage.ResourceHeader{Name: dnsmessage.MustNewName("A._other._tcp.local."), Class: dnsmessage.ClassINET},
		Body:   &dnsmessage.TXTResource{TXT: []string{"url=https://other.test"}},
	}}}
	packed, err := message.Pack()
	if err != nil {
		t.Fatal(err)
	}
	if found, err := stated(packed); err != nil || len(found) != 0 {
		t.Fatalf("got %v, %v", found, err)
	}
}

func TestSpec11Section4_1OnlyOneHttpsAddressIsUsed(t *testing.T) {
	if address, err := only([]string{"https://pluteus.test/"}); err != nil || address != "https://pluteus.test" {
		t.Fatalf("got %q, %v", address, err)
	}
	for _, found := range [][]string{
		{"http://pluteus.test"},
		{"https://pluteus.test", "https://another.test"},
		{"https://user@pluteus.test"},
		{"pluteus.test"},
	} {
		if address, err := only(found); err == nil {
			t.Errorf("%v: used %q", found, address)
		}
	}
}
