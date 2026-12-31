package main

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base32"
	"encoding/base64"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
)

const secretBytes = 32

func secretIn(state string) ([]byte, error) {
	path := filepath.Join(state, "secret")

	secret, err := os.ReadFile(path)
	if errors.Is(err, fs.ErrNotExist) {
		return newSecret(path)
	}
	if err != nil {
		return nil, err
	}
	if len(secret) != secretBytes {
		return nil, fmt.Errorf("%s holds %d bytes, not %d", path, len(secret), secretBytes)
	}
	return secret, nil
}

func newSecret(path string) ([]byte, error) {
	secret := make([]byte, secretBytes)
	if _, err := rand.Read(secret); err != nil {
		return nil, err
	}
	return secret, replace(path, secret)
}

func replace(path string, content []byte) error {
	partial := path + ".partial"
	if err := os.WriteFile(partial, content, 0o600); err != nil {
		return err
	}
	return os.Rename(partial, path)
}

func keyFor(secret []byte, address string) string {
	mac := hmac.New(sha256.New, secret)
	mac.Write([]byte(address))
	return base64.RawURLEncoding.EncodeToString(mac.Sum(nil))
}

func codeOf(key string) string {
	sum := sha256.Sum256([]byte("code:" + key))
	code := base32.StdEncoding.EncodeToString(sum[:])
	return code[:4] + "-" + code[4:8]
}
