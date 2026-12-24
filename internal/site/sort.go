package site

import (
	"os/exec"
	"slices"
	"strings"

	"git.buetow.org/gotexter/internal/render"
)

// sorted sorts lines like the sort command does in the current locale.
func (s *Site) sorted(lines []string, reverse bool) ([]string, error) {
	lines = slices.Clone(lines)
	slices.Sort(lines)
	if s.byteOrderSuffices(lines) {
		if reverse {
			slices.Reverse(lines)
		}
		return lines, nil
	}

	var args []string
	if reverse {
		args = append(args, "-r")
	}
	cmd := exec.Command("sort", args...)
	cmd.Env = s.session.Env
	cmd.Stdin = strings.NewReader(strings.Join(lines, "\n") + "\n")
	out, err := cmd.Output()
	if err != nil {
		return nil, commandError(err)
	}
	return render.Lines(string(out)), nil
}

// byteOrderSuffices tells whether any locale sorts the same way as already done
// by comparing bytes. That saves starting the sort command most of the time, as
// posts begin with a date: Locales agree on the order of digits, so all is fine
// when neighbours are the same up to a differing digit.
func (s *Site) byteOrderSuffices(lines []string) bool {
	if s.isByteLocale() {
		return true
	}
	for i := 1; i < len(lines); i++ {
		if !differInDigit(lines[i-1], lines[i]) {
			return false
		}
	}
	return true
}

func differInDigit(a, b string) bool {
	for i := range min(len(a), len(b)) {
		if a[i] != b[i] {
			return isDigit(a[i]) && isDigit(b[i])
		}
	}
	return len(a) == len(b)
}

func isDigit(c byte) bool { return c >= '0' && c <= '9' }

// isByteLocale looks up the locale for sorting in the order of precedence.
func (s *Site) isByteLocale() bool {
	for _, name := range []string{"LC_ALL", "LC_COLLATE", "LANG"} {
		for _, entry := range s.session.Env {
			value, ok := strings.CutPrefix(entry, name+"=")
			if ok && value != "" {
				return value == "C" || value == "POSIX" || strings.HasPrefix(value, "C.")
			}
		}
	}
	return true
}
