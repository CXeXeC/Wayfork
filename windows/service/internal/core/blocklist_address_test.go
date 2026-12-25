package core

import (
	"errors"
	"net/netip"
	"testing"
	"time"
)

func TestCheckBlockListAddress(t *testing.T) {
	for _, address := range []string{
		"https://lists.example.com/hosts.txt?raw=1", "https://example.com:8443/l", "https://1.1.1.1/l",
	} {
		if err := CheckBlockListAddress(address); err != nil {
			t.Errorf("%s: %v", address, err)
		}
	}
	for _, address := range []string{
		"", "http://example.com/l", "file:///C:/hosts", `\\server\share\hosts`, `C:\hosts`, "https://",
		"https://user:secret@example.com/l", "https://localhost/l", "https://router/l",
		"https://nas.local/l", "https://NAS.LAN./l", "https://a.home.arpa/l", "https://db.internal/l",
	} {
		if CheckBlockListAddress(address) == nil {
			t.Errorf("%q: accepted", address)
		}
	}
	if err := CheckBlockListAddress("https://nas.local/l"); !errors.Is(err, ErrLocalBlockListAddress) {
		t.Error(err)
	}
}

func TestIsPublicAddress(t *testing.T) {
	for address, public := range map[string]bool{
		"185.199.108.133": true, "2606:50c0:8000::154": true,
		// A fake IP: the name is routed through a tunnel.
		"198.18.0.5": true,
		"127.0.0.1":  false, "::1": false, "0.0.0.0": false, "::": false,
		"10.0.0.1": false, "172.16.0.1": false, "192.168.178.1": false, "100.64.0.1": false,
		"169.254.169.254": false, "fe80::1": false, "fd00::1": false,
		"::ffff:192.168.1.1": false, "224.0.0.1": false, "255.255.255.255": false,
	} {
		if got := IsPublicAddress(netip.MustParseAddr(address)); got != public {
			t.Errorf("%s: public = %v", address, got)
		}
	}
}

func TestDecodeBlockListText(t *testing.T) {
	for name, data := range map[string]string{
		"utf-8": "a.example", "utf-8 with BOM": "\xef\xbb\xbfa.example",
		"utf-16 le": "\xff\xfea\x00.\x00e\x00x\x00a\x00m\x00p\x00l\x00e\x00",
		"utf-16 be": "\xfe\xff\x00a\x00.\x00e\x00x\x00a\x00m\x00p\x00l\x00e",
	} {
		if text, err := DecodeBlockListText([]byte(data)); err != nil || text != "a.example" {
			t.Errorf("%s: %q, %v", name, text, err)
		}
	}
	if _, err := DecodeBlockListText([]byte("PK\x03\x04\x00\x00")); err == nil {
		t.Error("an archive was accepted")
	}
}

func TestDueForUpdate(t *testing.T) {
	now := time.Date(2026, 12, 25, 12, 0, 0, 0, time.UTC)
	status := func(source string, checkedAgo time.Duration) BlockListStatus {
		checked := NewTimestamp(now.Add(-checkedAgo))
		return BlockListStatus{Available: true, BlockListSidecar: BlockListSidecar{Source: source, CheckedAt: &checked}}
	}
	const address, day = "https://a.example/l", 24 * time.Hour
	for name, test := range map[string]struct {
		status BlockListStatus
		due    bool
	}{
		"never checked":        {BlockListStatus{Available: true}, true},
		"no list":              {BlockListStatus{}, false},
		"fresh":                {status("", day-time.Minute), false},
		"a day old":            {status("", day), true},
		"clock was set back":   {status("", -48*time.Hour), true},
		"own address, old":     {status(address, day), true},
		"own address, fresh":   {status(address, time.Hour), false},
		"own file":             {status(`C:\Lists\hosts`, 30*day), false},
		"own file on a server": {status(`\\server\share\hosts`, 30*day), false},
		"unencrypted address":  {status("http://a.example/l", 30*day), false},
	} {
		if test.status.DueForUpdate(now) != test.due {
			t.Errorf("%s: due = %v", name, !test.due)
		}
	}
}
