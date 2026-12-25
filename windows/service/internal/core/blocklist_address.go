package core

import (
	"errors"
	"net/netip"
	"net/url"
	"strings"
	"unicode/utf16"
)

// The service updates a user's own list from its address (F18; docs/design/08-windows.md,
// "Own block list"). It runs as LocalSystem, so it is pickier than the app, which loads
// such a list first with the user's rights.

// IsBlockListAddress tells an address from a file path in a list's source.
func IsBlockListAddress(source string) bool { return strings.HasPrefix(source, "https://") }

// localSuffixes end the names that only mean something on this PC or in the local network.
var localSuffixes = []string{".localhost", ".local", ".lan", ".home", ".internal", ".home.arpa"}

// CheckBlockListAddress refuses what the service must not open: anything but https, sign-in
// data, and names of the local network. IP addresses are checked when they are dialled
// (IsPublicAddress), so a name cannot hide one.
func CheckBlockListAddress(address string) error {
	parsed, err := url.Parse(address)
	if err != nil || parsed.Hostname() == "" {
		return errors.New("not a valid address")
	}
	if parsed.Scheme != "https" {
		return errors.New("the address does not start with https://")
	}
	if parsed.User != nil {
		return errors.New("the address contains a user name or password")
	}
	host := strings.TrimSuffix(strings.ToLower(parsed.Hostname()), ".")
	if _, err := netip.ParseAddr(host); err == nil {
		return nil
	}
	if !strings.Contains(host, ".") {
		return ErrLocalBlockListAddress
	}
	for _, suffix := range localSuffixes {
		if strings.HasSuffix(host, suffix) {
			return ErrLocalBlockListAddress
		}
	}
	return nil
}

// ErrLocalBlockListAddress: a list on this PC or in the local network only comes in through
// the app.
var ErrLocalBlockListAddress = errors.New("lists in the local network are only updated with Update now")

var (
	// fakeIPRange is what sing-box answers for names it routes through a tunnel (docs/design/
	// 03-routing.md): the real address is only known at the other end.
	fakeIPRange = netip.MustParsePrefix("198.18.0.0/15")
	// sharedRange is carrier-grade NAT, also used by overlay networks.
	sharedRange = netip.MustParsePrefix("100.64.0.0/10")
)

// IsPublicAddress reports whether address is on the internet: not this PC, the local
// network, link-local or multicast.
func IsPublicAddress(address netip.Addr) bool {
	address = address.Unmap()
	return fakeIPRange.Contains(address) ||
		address.IsGlobalUnicast() && !address.IsPrivate() && !sharedRange.Contains(address)
}

// DecodeBlockListText reads a list as UTF-8, or UTF-16 when it says so, like the app does
// (`BlockListSource.decode`). Anything that is not text is refused.
func DecodeBlockListText(data []byte) (string, error) {
	var text string
	switch {
	case len(data) >= 2 && data[0] == 0xFF && data[1] == 0xFE:
		text = decodeUTF16(data[2:], 0, 1)
	case len(data) >= 2 && data[0] == 0xFE && data[1] == 0xFF:
		text = decodeUTF16(data[2:], 1, 0)
	default:
		text = strings.ToValidUTF8(strings.TrimPrefix(string(data), "\ufeff"), "\ufffd")
	}
	if strings.ContainsRune(text, 0) {
		return "", errors.New("this is not a text file")
	}
	return text, nil
}

func decodeUTF16(data []byte, low, high int) string {
	units := make([]uint16, 0, len(data)/2)
	for at := 0; at+1 < len(data); at += 2 {
		units = append(units, uint16(data[at+low])|uint16(data[at+high])<<8)
	}
	return string(utf16.Decode(units))
}
