package site

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"git.buetow.org/gotexter/internal/logx"
	"git.buetow.org/gotexter/internal/shell"
)

// newTestSite doesn't have a Bash process, only native templates will do. The
// name of the content directory must not have any effect.
func newTestSite(t *testing.T) *Site {
	t.Helper()
	base := filepath.Join(t.TempDir(), "md.gemtext.github.io")
	if err := os.MkdirAll(base+"/gemtext/gemfeed", 0o777); err != nil {
		t.Fatal(err)
	}
	session := &shell.Session{
		Vars: map[string]string{"CONTENT_BASE_DIR": base, "DOMAIN": "example.org"},
		Env:  append(os.Environ(), "LC_ALL=C"),
	}
	return New(session, &logx.Logger{}, "Gemtexter test", "")
}

func write(t *testing.T, path, content string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(content), 0o666); err != nil {
		t.Fatal(err)
	}
}

func equal(t *testing.T, got, expected string) {
	t.Helper()
	if got != expected {
		t.Errorf("got\n%s\nexpected\n%s", got, expected)
	}
}

func TestOutputPath(t *testing.T) {
	s := newTestSite(t)
	equal(t, s.outputPath(s.path("gemtext/a/gemtext.gmi"), "html"), s.path("html/a/gemtext.html"))
	equal(t, s.outputPath(s.path("gemtext/a.gmi.png"), "md"), s.path("md/a.gmi.png"))
}

func TestUpdateFile(t *testing.T) {
	path := filepath.Join(t.TempDir(), "file")
	past := time.Now().Add(-time.Hour).Truncate(time.Second)
	write(t, path, "same")
	if err := os.Chtimes(path, past, past); err != nil {
		t.Fatal(err)
	}
	if err := updateFile(path, "same"); err != nil {
		t.Fatal(err)
	}
	if mtime(path) != past.Unix() {
		t.Error("modification time changed without any change")
	}
	if err := updateFile(path, "different"); err != nil {
		t.Fatal(err)
	}
	if mtime(path) == past.Unix() {
		t.Error("file wasn't updated")
	}
}

func TestIsNative(t *testing.T) {
	tests := map[string]bool{
		"# Foo\ntext":                         true,
		"<< template::inline::toc  ":          true,
		"<< template::inline::rindex a-b C_1": true,
		"<< template::dynamic\n<< # comment":  true,
		"<< template::inline::index foo.*":    false,
		"<< template::inline::index -v":       false,
		"<< template::inline::index $foo":     false,
		"<< template::inline::toc | tac":      false,
		"<< echo foo":                         false,
		"<<<\necho foo\n>>>":                  false,
		"[[ echo foo\n[[[\n]]]":               true,
	}
	for tpl, expected := range tests {
		if isNative(tpl) != expected {
			t.Errorf("expected %v for %q", expected, tpl)
		}
	}
}

func TestNativeTemplate(t *testing.T) {
	s := newTestSite(t)
	dir := s.path("gemtext/gemfeed")
	write(t, dir+"/2021-01-01-bash-one.gmi", "# Stale title\n")
	write(t, dir+"/2021-01-01-bash-one.gmi.tpl", "# One \"quoted\"\n")
	write(t, dir+"/2022-02-02-BASH-two.gmi", "# Two\n")
	write(t, dir+"/2023-03-03-bash-new.gmi.tpl", "# New\n") // Not generated yet
	write(t, dir+"/DRAFT-bash.gmi", "# Draft\n")
	tpl := `# Two
<< template::inline::rindex bash one
<< template::inline::toc
## Section
#### Deep
[[ foo
]]]
` + "```\n# no section\n[[ bar\n```"
	got, err := s.nativeTemplate(tpl, dir, "2022-02-02-BASH-two.gmi")
	if err != nil {
		t.Fatal(err)
	}
	equal(t, got, `# Two
=> ./2023-03-03-bash-new.gmi 2023-03-03 New
=> ./2022-02-02-BASH-two.gmi 2022-02-02 Two (You are currently reading this)
=> ./2021-01-01-bash-one.gmi 2021-01-01 One 'quoted'
## Table of Contents

* ⇢ Two
* ⇢ ⇢ Section
* ⇢ ⇢ ⇢# Deep
## Section
#### Deep
<< foo
>>>
`+"```\n# no section\n[[ bar\n```\n")
}

func TestSorted(t *testing.T) {
	s := newTestSite(t)
	got, err := s.sorted([]string{"b", "a", "B"}, false)
	if err != nil || !slices.Equal(got, []string{"B", "a", "b"}) {
		t.Errorf("unexpected order in the C locale: %v %v", got, err)
	}
	if !differInDigit("2021-01-01-z", "2021-01-02-a") || differInDigit("2021-a", "2021-B") {
		t.Error("only a differing digit is independent of the locale")
	}
}

func TestPublishingDate(t *testing.T) {
	const date = "2025-07-13T16:44:29+03:00"
	for _, suffix := range []string{"", ", last updated Sun 10 May 2026", "; Updated 2026-01-01"} {
		equal(t, publishingDate("# Foo\n\n> Published at "+date+suffix+"\n"), date)
	}
	equal(t, publishingDate("# Foo\n"+strings.Repeat("\n", 10)+"> Published at "+date), "")
}

func TestSummary(t *testing.T) {
	equal(t, summaryOf("# T\n> Quote\nlower\nThe \"text\"\n", true), "The 'text'")
	equal(t, summaryOf("# T\n>   Quote\n", true), "Quote")
	equal(t, summaryOf("Äh\nOh\n", true), "Äh")
	equal(t, summaryOf("Äh\nOh\n", false), "Oh")
}

func TestInsertDate(t *testing.T) {
	equal(t, insertDate("intro\n# T\n\ntext", "now"), "intro\n# T\n\n> Published at now\n\ntext")
	equal(t, insertDate("# T", "now"), "# T\n> Published at now\n")
}

func TestAbsoluteLinks(t *testing.T) {
	s := newTestSite(t)
	equal(t, s.absoluteLinks("<a href='./a.png'><img alt='' src='./a.png' /></a>"),
		"<a href='https://example.org/gemfeed/a.png'><img alt='' src='https://example.org/gemfeed/a.png' /></a>")
	equal(t, s.absoluteLinks("<a class='textlink' href='../'>x</a>"),
		"<a class='textlink' href='https://example.org/'>x</a>")
	equal(t, s.absoluteLinks("&lt;a href='./foo'&gt;"), "&lt;a href='./foo'&gt;")
}

func TestPlaceholders(t *testing.T) {
	s := newTestSite(t)
	s.css = "theme/style.css"
	expand := s.placeholders(s.path("gemtext/a/b/c.gmi"), "# R&D %%DOMAIN%%\n")
	equal(t, expand("%%TITLE%%,%%DOMAIN%%,%%CURRENT_PAGE%%,%%STYLESHEET%%,%%STYLESHEET_OVERRIDE%%"),
		"R&amp;D %%DOMAIN%%,example.org,/a/b/c,../../style.css,style-override.css")
}
