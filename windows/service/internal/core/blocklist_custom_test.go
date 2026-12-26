package core

import (
	"fmt"
	"slices"
	"strings"
	"testing"
)

func TestParseCustomBlockListFormats(t *testing.T) {
	list, err := ParseCustomBlockList("\ufeff" + strings.Join([]string{
		"[Adblock Plus]",
		"! comment",
		"# comment",
		"127.0.0.1 localhost",
		"::1 ip6-localhost ip6-loopback",
		"0.0.0.0 0.0.0.0",
		"0.0.0.0 host.example # note",
		"192.0.2.1 redirect.example",
		"Plain.example",
		"plain.example.",
		"*.star.example",
		"||rule.example^",
		"||strong.example^$important",
		"@@||good.rule.example^|",
		"@@|exact.rule.example^",
		"||party.example^$third-party",
		"||path.example/ads",
		"||zip^",
		"||192.0.2.7^",
		"example.org##.banner",
		`/ads[0-9]+\./`,
	}, "\r\n"))
	if err != nil {
		t.Fatal(err)
	}
	for name, pair := range map[string][2][]string{
		"entries":       {list.Entries, {"plain.example", "star.example", "rule.example", "strong.example"}},
		"exact":         {list.Exact, {"host.example"}},
		"allowed":       {list.Allowed, {"good.rule.example"}},
		"allowed exact": {list.AllowedExact, {"exact.rule.example"}},
	} {
		if !slices.Equal(pair[0], pair[1]) {
			t.Errorf("%s: got %v, want %v", name, pair[0], pair[1])
		}
	}
	if list.Skipped != 7 {
		t.Errorf("skipped %d", list.Skipped)
	}
}

// A list over the limit is given up as soon as the limit is passed.
func TestParseCustomBlockListStopsAtTheLimit(t *testing.T) {
	var text strings.Builder
	for i := range MaxBlockListEntries + 2 {
		fmt.Fprintf(&text, "%d.example\n", i)
	}
	if list, err := ParseCustomBlockList(text.String()); err == nil || list.Entries != nil {
		t.Errorf("%d entries, %v", len(list.Entries), err)
	}
}

func TestParseCustomBlockListRefuses(t *testing.T) {
	for name, text := range map[string]string{
		"empty":        "",
		"web page":     "\n<!DOCTYPE html>\nexample.com\n",
		"browser only": "##.banner\nexample.com##.ad\n",
		"comments":     "# nothing\n",
	} {
		if _, err := ParseCustomBlockList(text); err == nil {
			t.Errorf("%s: accepted", name)
		}
	}
}
