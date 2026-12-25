package core

import (
	"fmt"
	"strings"
	"testing"
)

func listText(version string, entries int) string {
	var text strings.Builder
	fmt.Fprintf(&text, "# Version: %s\n# Entries: %d\n\n", version, entries)
	for i := range entries {
		fmt.Fprintf(&text, "ad%d.example.com\n", i)
	}
	return text.String()
}

func TestParseBlockList(t *testing.T) {
	list, err := ParseBlockList([]byte(listText("202612251240", MinBlockListEntries)))
	if err != nil || list.Version != "202612251240" || len(list.Entries) != MinBlockListEntries {
		t.Fatalf("got %q, %d entries, %v", list.Version, len(list.Entries), err)
	}
	good := listText("1", MinBlockListEntries)
	for name, text := range map[string]string{
		"empty":            "",
		"error page":       "<html>Not found</html>\n",
		"cut off":          good[:len(good)-40],
		"too few entries":  listText("1", 10),
		"no version":       strings.Replace(good, "# Version: 1\n", "", 1),
		"top-level domain": strings.Replace(good, "ad0.example.com", "com", 1),
		"url entry":        strings.Replace(good, "ad0.example.com", "http://example.com/", 1),
	} {
		if _, err := ParseBlockList([]byte(text)); err == nil {
			t.Errorf("%s: accepted", name)
		}
	}
}

func TestNewerBlockList(t *testing.T) {
	if !NewerBlockList("202612251240", "202609150000") || !NewerBlockList("1", "") {
		t.Error("newer not recognised")
	}
	if NewerBlockList("202609150000", "202609150000") || NewerBlockList("", "1") {
		t.Error("same or older taken for newer")
	}
}

func TestReplaceRuleSetPath(t *testing.T) {
	config := `{"route":{"rule_set":[{"tag":"block-ads","path":"old"},{"tag":"x","path":"rules.json"}]}}`
	replaced, err := ReplaceRuleSetPath(config, "old", "new")
	if err != nil || !strings.Contains(replaced, `"path":"new"`) || !strings.Contains(replaced, `"path":"rules.json"`) {
		t.Fatalf("got %s, %v", replaced, err)
	}
	if same, err := ReplaceRuleSetPath(config, "absent", "new"); err != nil || same != config {
		t.Fatalf("got %s, %v", same, err)
	}
}
