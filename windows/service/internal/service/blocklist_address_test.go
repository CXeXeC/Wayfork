package service

import (
	"context"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"sync/atomic"
	"testing"

	"wayfork/service/internal/core"
)

// The daily update runs as LocalSystem: only a server on the internet is asked, and what it
// says stays out of the error.
func TestFetchAddressRefusals(t *testing.T) {
	var asked atomic.Int32
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		asked.Add(1)
		switch r.URL.Path {
		case "/list":
			w.Write([]byte("ads.example"))
		case "/moved":
			http.Redirect(w, r, "/list", http.StatusFound)
		case "/plain":
			http.Redirect(w, r, "http://secret.example/", http.StatusFound)
		case "/local":
			http.Redirect(w, r, "https://secret.local/", http.StatusFound)
		case "/loop":
			http.Redirect(w, r, "/loop", http.StatusFound)
		default:
			http.Error(w, "secret", http.StatusTeapot)
		}
	}))
	defer server.Close()
	trust := server.Client().Transport.(*http.Transport).TLSClientConfig
	anywhere := func(netip.Addr) bool { return true }
	fetch := func(path string) (string, error) {
		data, err := fetchFrom(context.Background(), server.URL+path, anywhere, trust)
		return string(data), err
	}

	for _, path := range []string{"/list", "/moved"} {
		if data, err := fetch(path); err != nil || data != "ads.example" {
			t.Errorf("%s: %q, %v", path, data, err)
		}
	}
	for path, want := range map[string]string{
		"/plain": "the server redirected away from https",
		"/local": core.ErrLocalBlockListAddress.Error(),
		"/loop":  "too many redirects",
		"/other": "the server answered 418",
	} {
		if _, err := fetch(path); err == nil || err.Error() != want {
			t.Errorf("%s: %v", path, err)
		}
	}

	// This test server sits on this PC, which the service itself never asks.
	before := asked.Load()
	if _, err := fetchAddress(context.Background(), server.URL+"/list"); err == nil ||
		err.Error() != core.ErrLocalBlockListAddress.Error() || asked.Load() != before {
		t.Errorf("a server on this PC: %v, asked %d times", err, asked.Load()-before)
	}
	// Without trust in its certificate nothing is read either.
	_, err := fetchFrom(context.Background(), server.URL+"/list", anywhere, nil)
	if err == nil || err.Error() != "the server has no valid certificate" || asked.Load() != before {
		t.Errorf("untrusted certificate: %v", err)
	}
}

func TestFetchAddressChecksARedirectWhenDialled(t *testing.T) {
	target := httptest.NewTLSServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {
		t.Error("the address in the local network was asked")
	}))
	defer target.Close()
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, target.URL, http.StatusFound)
	}))
	defer server.Close()
	first := true
	onlyTheFirst := func(netip.Addr) bool { defer func() { first = false }(); return first }

	trust := server.Client().Transport.(*http.Transport).TLSClientConfig
	_, err := fetchFrom(context.Background(), server.URL, onlyTheFirst, trust)
	if err == nil || !strings.Contains(err.Error(), "local network") {
		t.Error(err)
	}
}
