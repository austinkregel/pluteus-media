package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"
)

const (
	protocol       = 2
	requestTimeout = time.Minute
	largestAnswer  = 4 << 20
)

type client struct {
	address string
	key     string
	http    *http.Client
}

type standing struct {
	Standing string `json:"standing"`
}

type work struct {
	Kind  string `json:"kind"`
	Lease string `json:"lease"`
	Root  string `json:"root"`
	Path  string `json:"path"`
	Size  int64  `json:"size"`
	Mtime int64  `json:"mtime"`
	Send  string `json:"send"`
}

type claims struct {
	LeaseSeconds int    `json:"lease_seconds"`
	WaitSeconds  int    `json:"wait_seconds"`
	Work         []work `json:"work"`
}

type held struct {
	Held []string `json:"held"`
}

type recorded struct {
	Recorded bool   `json:"recorded"`
	Because  string `json:"because"`
}

type refusal struct {
	Status int
	Title  string `json:"title"`
	Detail string `json:"detail"`
}

func (r *refusal) Error() string {
	return fmt.Sprintf("refused with %d %s: %s", r.Status, r.Title, r.Detail)
}

type unreached struct{ cause error }

func (u *unreached) Error() string { return u.cause.Error() }
func (u *unreached) Unwrap() error { return u.cause }

func addressOf(stated string) (string, error) {
	parsed, err := url.Parse(stated)
	if err != nil {
		return "", err
	}
	if (parsed.Scheme != "https" && parsed.Scheme != "http") || parsed.Host == "" {
		return "", fmt.Errorf("%q is not an http or https address", stated)
	}
	if parsed.User != nil || parsed.RawQuery != "" || parsed.Fragment != "" {
		return "", fmt.Errorf("%q holds more than a scheme, a host and a path", stated)
	}
	return strings.TrimRight(parsed.String(), "/"), nil
}

func newClient(address string, secret []byte) *client {
	return &client{
		address: address,
		key:     keyFor(secret, address),
		http: &http.Client{
			Timeout: requestTimeout,
			CheckRedirect: func(*http.Request, []*http.Request) error {
				return http.ErrUseLastResponse
			},
		},
	}
}

func (c *client) join(ctx context.Context, name, version string, roots []string, stopped *stop) (standing, error) {
	said := map[string]any{"name": name, "version": version, "protocol": protocol, "roots": roots}
	if stopped != nil {
		said["stopped"] = stopped
	}
	var answer standing
	err := c.send(ctx, http.MethodPut, "", said, &answer)
	return answer, err
}

func (c *client) claim(ctx context.Context, roots []string) (claims, error) {
	var answer claims
	err := c.send(ctx, http.MethodPost, "/claims", map[string]any{"protocol": protocol, "roots": roots}, &answer)
	return answer, err
}

func (c *client) extend(ctx context.Context, leases []string) ([]string, error) {
	var answer held
	err := c.send(ctx, http.MethodPost, "/leases", map[string]any{"leases": leases}, &answer)
	return answer.Held, err
}

func (c *client) report(ctx context.Context, lease string, said report) (recorded, error) {
	var answer recorded
	err := c.send(ctx, http.MethodPost, "/leases/"+url.PathEscape(lease)+"/report", said, &answer)
	return answer, err
}

func (c *client) send(ctx context.Context, method, path string, body, answer any) error {
	encoded, err := json.Marshal(body)
	if err != nil {
		return err
	}
	return c.exchange(ctx, method, path, encoded, http.Header{"Content-Type": {"application/json"}}, answer)
}

func (c *client) part(ctx context.Context, lease string, at int64, part []byte) error {
	sum := sha256.Sum256(part)
	var answer recorded
	return c.exchange(ctx, http.MethodPut, fmt.Sprintf("/leases/%s/parts/%d", url.PathEscape(lease), at), part, http.Header{
		"Content-Type":   {"application/octet-stream"},
		"Content-Digest": {"sha-256=:" + base64.StdEncoding.EncodeToString(sum[:]) + ":"},
	}, &answer)
}

func (c *client) exchange(ctx context.Context, method, path string, body []byte, headers http.Header, answer any) error {
	request, err := http.NewRequestWithContext(ctx, method, c.address+"/storage-service"+path, bytes.NewReader(body))
	if err != nil {
		return err
	}
	request.Header = headers
	request.Header.Set("Authorization", "Bearer "+c.key)
	request.Header.Set("Accept", "application/json")

	response, err := c.http.Do(request)
	if err != nil {
		return &unreached{err}
	}
	defer response.Body.Close()

	read, err := io.ReadAll(io.LimitReader(response.Body, largestAnswer))
	if err != nil {
		return &unreached{err}
	}
	if response.StatusCode >= 500 {
		return &unreached{fmt.Errorf("%s %s answered %s", method, request.URL, response.Status)}
	}
	if redirected := response.Header.Get("Location"); redirected != "" {
		return fmt.Errorf("%s %s redirects to %s, which is not followed", method, request.URL, redirected)
	}
	itsOwn := strings.HasPrefix(response.Header.Get("Content-Type"), "application/problem+json")
	if response.StatusCode == http.StatusNotFound && !itsOwn {
		return &unreached{fmt.Errorf("%s %s answered %s, which is not Pluteus's", method, request.URL, response.Status)}
	}
	if response.StatusCode != http.StatusOK {
		refused := &refusal{Status: response.StatusCode}
		if !itsOwn {
			refused.Detail = string(read)
			return refused
		}
		if err := json.Unmarshal(read, refused); err != nil {
			return fmt.Errorf("%s %s refused with a body that is not JSON: %w", method, request.URL, err)
		}
		return refused
	}
	if err := json.Unmarshal(read, answer); err != nil {
		return fmt.Errorf("%s %s answered with a body that is not JSON: %w", method, request.URL, err)
	}
	return nil
}
