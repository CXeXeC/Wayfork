package core

import (
	"errors"
	"fmt"
	"net/netip"
	"regexp"
	"strings"
)

// adblockRule matches the AdBlock rules that name a whole host: `||host^`, `|host^`,
// their `^|` endings and the `@@` exceptions. Any modifier except `$important` narrows
// the rule to something only a browser sees, so such rules do not match.
var adblockRule = regexp.MustCompile(`^(@@)?(\|\|?)([^/^|$*:]+)\^\|?(\$important)?$`)

// ParseCustomBlockList reads a list of the user's choice (F18; docs/design/08-windows.md,
// "Own block list"). The format is recognised line by line: plain domains (`example.com`, `*.example.com`), hosts files
// (`0.0.0.0 example.com`) and AdBlock rules for whole hosts (`||example.com^`). Everything
// else is counted as skipped.
func ParseCustomBlockList(text string) (ParsedBlockList, error) {
	var list ParsedBlockList
	if len(text) > MaxBlockListBytes {
		return list, errors.New("the list is larger than 32 MB")
	}
	text = strings.TrimSpace(strings.TrimPrefix(text, "\ufeff"))
	if strings.HasPrefix(text, "<") {
		return list, errors.New("the address opens a web page, not a list")
	}
	seen := map[string]struct{}{}
	add := func(target *[]string, kind, name string) {
		name = strings.TrimSuffix(strings.ToLower(name), ".")
		if !blocksOneHost(name) {
			list.Skipped++
			return
		}
		if _, ok := seen[kind+name]; !ok {
			seen[kind+name] = struct{}{}
			*target = append(*target, name)
		}
	}
	for line := range strings.Lines(text) {
		// Checked per line, so a list far over the limit is refused before all of it is in
		// memory.
		if len(seen) > MaxBlockListEntries {
			return ParsedBlockList{}, tooManyEntries()
		}
		line = strings.TrimSpace(line)
		if line == "" || strings.ContainsRune("#!;[", rune(line[0])) {
			continue
		}
		if match := adblockRule.FindStringSubmatch(line); match != nil {
			exact := match[2] == "|"
			switch {
			case match[1] != "" && exact:
				add(&list.AllowedExact, "allow=", match[3])
			case match[1] != "":
				add(&list.Allowed, "allow.", match[3])
			case exact:
				add(&list.Exact, "block=", match[3])
			default:
				add(&list.Entries, "block.", match[3])
			}
			continue
		}
		if comment := strings.IndexAny(line, "#"); comment > 0 && strings.ContainsRune(" \t", rune(line[comment-1])) {
			line = line[:comment]
		}
		fields := strings.Fields(line)
		if address, err := netip.ParseAddr(fields[0]); err == nil && len(fields) > 1 {
			// Only the addresses that lead nowhere block; others are redirects.
			if !address.IsUnspecified() && !address.IsLoopback() {
				list.Skipped++
				continue
			}
			for _, name := range fields[1:] {
				if !isLocalName(name) {
					add(&list.Exact, "block=", name)
				}
			}
			continue
		}
		if len(fields) != 1 {
			list.Skipped++
			continue
		}
		add(&list.Entries, "block.", strings.TrimPrefix(fields[0], "*."))
	}
	switch {
	case list.Count() == 0:
		return list, errors.New("no usable entries — domain lists, hosts files and AdBlock lists work")
	case len(seen) > MaxBlockListEntries:
		return list, tooManyEntries()
	}
	return list, nil
}

func tooManyEntries() error {
	return fmt.Errorf("the list has more than %d entries", MaxBlockListEntries)
}

// blocksOneHost accepts host names with at least two labels: a single one would block a
// whole top-level domain. An IP address is not a name either.
func blocksOneHost(name string) bool {
	if len(name) > 253 || !blockListEntry.MatchString(name) {
		return false
	}
	_, err := netip.ParseAddr(name)
	return err != nil
}

// isLocalName: the entries every hosts file starts with.
func isLocalName(name string) bool {
	return !strings.Contains(name, ".") || name == "localhost.localdomain" || name == "0.0.0.0"
}
