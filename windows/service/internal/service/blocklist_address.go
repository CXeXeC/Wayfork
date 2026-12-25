package service

import (
	"context"
	"crypto/tls"
	"errors"
	"net"
	"net/http"
	"net/netip"
	"syscall"
	"time"

	"wayfork/service/internal/core"
)

const blockListConnectTimeout = 15 * time.Second

// refusal is a download error in our own words. Everything else may quote the server.
type refusal string

func (r refusal) Error() string { return string(r) }

// fetchAddress downloads a user's own list for the daily update. The address is the one the
// app loaded and the service accepted before; it is checked again here, for every redirect
// and for every connection.
func fetchAddress(ctx context.Context, address string) ([]byte, error) {
	return fetchFrom(ctx, address, core.IsPublicAddress, nil)
}

func fetchFrom(ctx context.Context, address string, allowed func(netip.Addr) bool, trust *tls.Config) ([]byte, error) {
	if err := core.CheckBlockListAddress(address); err != nil {
		return nil, refusal(err.Error())
	}
	dialer := &net.Dialer{
		Timeout: blockListConnectTimeout,
		// After the name was resolved and before anything is sent.
		Control: func(_, target string, _ syscall.RawConn) error {
			if resolved, err := netip.ParseAddrPort(target); err != nil || !allowed(resolved.Addr()) {
				return refusal(core.ErrLocalBlockListAddress.Error())
			}
			return nil
		},
	}
	// No proxy: it would connect in our place, past the check above.
	transport := &http.Transport{
		DialContext: dialer.DialContext, TLSClientConfig: trust,
		TLSHandshakeTimeout: blockListConnectTimeout, ForceAttemptHTTP2: true,
	}
	defer transport.CloseIdleConnections()
	client := &http.Client{Transport: transport, CheckRedirect: func(next *http.Request, via []*http.Request) error {
		if err := httpsOnly(next, via); err != nil {
			return err
		}
		if err := core.CheckBlockListAddress(next.URL.String()); err != nil {
			return refusal(err.Error())
		}
		return nil
	}}
	data, err := download(ctx, client, address)
	return data, withoutAnswer(err)
}

// withoutAnswer reduces an error to its kind. A server the user picked writes redirect
// targets and certificates; none of that belongs in the service's log.
func withoutAnswer(err error) error {
	var (
		refused     refusal
		notFound    *net.DNSError
		certificate *tls.CertificateVerificationError
		network     net.Error
	)
	switch {
	case err == nil:
		return nil
	case errors.As(err, &refused):
		return refused
	case errors.As(err, &notFound):
		return refusal("the server name was not found")
	case errors.As(err, &certificate):
		return refusal("the server has no valid certificate")
	case errors.As(err, &network) && network.Timeout():
		return refusal("timed out")
	default:
		return refusal("the server cannot be reached")
	}
}
