package main

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
)

func TestTheSecretIsKeptForItsOwnerAlone(t *testing.T) {
	state := t.TempDir()
	first, err := secretIn(state)
	if err != nil {
		t.Fatal(err)
	}
	second, err := secretIn(state)
	if err != nil {
		t.Fatal(err)
	}
	if len(first) != secretBytes || !bytes.Equal(first, second) {
		t.Fatalf("got %x, then %x", first, second)
	}

	info, err := os.Stat(filepath.Join(state, "secret"))
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode().Perm() != 0o600 {
		t.Fatalf("got %v", info.Mode())
	}
}

func TestADamagedSecretIsAnError(t *testing.T) {
	state := t.TempDir()
	if err := os.WriteFile(filepath.Join(state, "secret"), []byte("short"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := secretIn(state); err == nil {
		t.Fatal("no error")
	}
}

func TestSpec11Section4_2EachAddressIsGivenAKeyOfItsOwn(t *testing.T) {
	secret := bytes.Repeat([]byte{7}, secretBytes)
	one, other := keyFor(secret, "https://a.test"), keyFor(secret, "https://b.test")
	if one == other || len(one) != 43 {
		t.Fatalf("got %s and %s", one, other)
	}
	if one != keyFor(secret, "https://a.test") {
		t.Fatal("the key of one address changed")
	}
}

func TestTheCodeOfAKnownKey(t *testing.T) {
	if code := codeOf("AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"); code != "Y26L-ZRKD" {
		t.Fatalf("got %s", code)
	}
}
