package cli

import (
	"os"
	"strings"
	"testing"

	"git.buetow.org/gotexter/internal/version"
)

// The version is part of the generated pages, so it must not differ.
func TestSameVersionAsBash(t *testing.T) {
	script, err := os.ReadFile("../../gemtexter")
	if err != nil {
		t.Fatal(err)
	}
	for _, line := range []string{
		"declare -r VERSION=" + version.Version + "\n",
		"declare -r VERSION_DESCR='" + version.Descr + "'\n",
	} {
		if !strings.Contains(string(script), line) {
			t.Errorf("expected ./gemtexter to contain %q", line)
		}
	}
}

func TestParseArgs(t *testing.T) {
	opts := parseArgs([]string{"--generate", "--force", "foo"})
	if opts.Arg != "--generate" || !opts.Force || opts.Filter != "foo" {
		t.Errorf("unexpected options: %+v", opts)
	}
	opts = parseArgs([]string{"--generate", "foo"})
	if opts.Force || opts.Filter != "foo" {
		t.Errorf("unexpected options: %+v", opts)
	}
	if opts = parseArgs(nil); opts.Arg != "" {
		t.Errorf("unexpected options: %+v", opts)
	}
}
