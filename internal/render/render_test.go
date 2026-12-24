package render

import (
	"os/exec"
	"regexp"
	"strings"
	"testing"
)

func newTestRenderer(highlight string) *Renderer {
	return &Renderer{
		Image:       regexp.MustCompile(`\.(jpg|png|gif|webp|svg)$`),
		MastodonURI: "https://fosstodon.org/@snonux",
		Highlighter: NewHighlighter(highlight, "", nil, 2, func(string) {}),
	}
}

// Mostly the same as html::test of the Bash version.
func TestHTML(t *testing.T) {
	tests := map[string][2]string{
		"paragraph":       {"Hello world!", "<span>Hello world!</span><br />"},
		"blank":           {"\n", "<br />"},
		"encode":          {"Foo &<>& Bar's", "<span>Foo &amp;&lt;&gt;&amp; Bar&#39;s</span><br />"},
		"heading 1":       {"# Header 1", "<h1 style='display: inline' id='header-1'>Header 1</h1><br />"},
		"heading 3":       {"### Header 3", "<h3 style='display: inline' id='header-3'>Header 3</h3><br />"},
		"no heading":      {"#### Foo", "<span>#### Foo</span><br />"},
		"heading number":  {"# 123 ex", "<h1 style='display: inline' id='heading-123-ex'>123 ex</h1><br />"},
		"quote":           {"> A quote", "<span class='quote'>A quote</span><br />"},
		"inline code":     {"A `b --c` and `d`, `` too!", "<span>A <span class='inlinecode'>b --c</span> and <span class='inlinecode'>d</span>, `` too!</span><br />"},
		"link":            {"=> https://example.org", "<a class='textlink' href='https://example.org'>https://example.org</a><br />"},
		"link quote":      {"=> https://example.org/foo'bar", "<a class='textlink' href='https://example.org/foo&#39;bar'>https://example.org/foo'bar</a><br />"},
		"link query":      {"=> https://example.org/?a=1&b=2", "<a class='textlink' href='https://example.org/?a=1&amp;b=2'>https://example.org/?a=1&amp;b=2</a><br />"},
		"link page":       {"=> foo.gmi Foo  it's", "<a class='textlink' href='foo.html'>Foo  it&#39;s</a><br />"},
		"link gemini":     {"=> gemini://foo/bar.gmi x", "<a class='textlink' href='gemini://foo/bar.gmi'>x</a><br />"},
		"link mastodon":   {"=> https://fosstodon.org/@snonux Me", "<a class='textlink' href='https://fosstodon.org/@snonux' rel='me'>Me</a><br />"},
		"image":           {"=> ./a&b.png", "<a href='./a&amp;b.png'><img alt='' src='./a&amp;b.png' /></a><br />"},
		"image descr":     {"=> a.png Some image", "<a href='a.png'><img alt='Some image' title='Some image' src='a.png' /></a><br />"},
		"list":            {"* foo\n* bar\n\nbaz", "<ul>\n<li>foo</li>\n<li>bar</li>\n</ul><br />\n<span>baz</span><br />"},
		"line after list": {"* foo\nbar", "<ul>\n<li>foo</li>\n</ul><br />\n<span>bar</span><br />"},
		"bare after list": {"* foo\n```\n* bar\n```", "<ul>\n<li>foo</li>\n</ul><br />\n<pre>\n* bar\n</pre>"},
		"toc":             {"* ⇢ ⇢ 1 foo", "<ul>\n<li>⇢ <a href='#heading-1-foo'>1 foo</a></li>\n</ul><br />"},
		"bare":            {"``` \nthis\n  is <\n```", "<pre>\nthis\n  is &lt;\n</pre>"},
		"bare blank":      {"```\n\n\nfoo\n```", "<pre>\n\n\nfoo\n</pre>"},
		"bare empty":      {"```\n```", "<pre>\n\n</pre>"},
		"bare unclosed":   {"```\nfoo", "<pre>\nfoo\n</pre>"},
		"table":           {"```\n+--+--+\n| a|b |\n```", "<pre class='ascii-table'>\n+--+--+\n| a|b |\n</pre>"},
		"no table":        {"```\n+ added\n| b\n```", "<pre>\n+ added\n| b\n</pre>"},
	}
	r := newTestRenderer("")
	for name, test := range tests {
		t.Run(name, func(t *testing.T) {
			if got := r.HTML(test[0]); got != test[1]+"\n" {
				t.Errorf("got\n%s\nexpected\n%s", got, test[1])
			}
		})
	}
}

func TestHTMLUniqueHeadingIDs(t *testing.T) {
	got := newTestRenderer("").HTML("## Repeat\n## Repeat\n## Repeat-2\n## !!!\n## !!!\n")
	for _, id := range []string{"repeat", "repeat-2", "repeat-2-2", "heading", "heading-2"} {
		if strings.Count(got, "id='"+id+"'") != 1 {
			t.Errorf("expected ID %s once in\n%s", id, got)
		}
	}
}

func TestMarkdown(t *testing.T) {
	tests := map[string][2]string{
		"link":        {"=> https://example.org", "[https://example.org](https://example.org)  "},
		"link page":   {"=> index.gmi", "[index.md](index.md)  "},
		"link descr":  {"=> http://example.org The  link", "[The  link](http://example.org)  "},
		"image":       {"=> a.png", "[![a.png](a.png)](a.png)  "},
		"image descr": {"=> a.png Some image", "[![Some image](a.png \"Some image\")](a.png)  "},
		"toc":         {"* ⇢ ⇢ I can't", "* [⇢ ⇢ I can't](#i-can-t)"},
		"bare block":  {"```\n=> foo.gmi\n* ⇢ bar\n```\n=> foo.gmi", "```\n=> foo.gmi\n* ⇢ bar\n```\n[foo.md](foo.md)  "},
		"other":       {"-n\n# Foo\n* bar", "-n\n# Foo\n* bar"},
	}
	r := newTestRenderer("")
	for name, test := range tests {
		t.Run(name, func(t *testing.T) {
			if got := r.Markdown(test[0]); got != test[1]+"\n" {
				t.Errorf("got\n%s\nexpected\n%s", got, test[1])
			}
		})
	}
}

func TestHighlight(t *testing.T) {
	if _, err := exec.LookPath("source-highlight"); err != nil {
		t.Skip("source-highlight is not installed")
	}
	r := newTestRenderer("source-highlight")
	got := r.HTML("```bash\nif true; then\n    echo $foo\nfi\n```\n")
	if !strings.Contains(got, "GNU source-highlight") || !strings.Contains(got, "<span style=") {
		t.Errorf("not highlighted: %s", got)
	}
	if strings.Contains(got, "<tt>") {
		t.Errorf("<tt> wasn't removed: %s", got)
	}
	got = r.HTML("```nosuchlanguage\nfoo <\n```\n")
	if got != "<pre>\nfoo &lt;\n</pre>\n" {
		t.Errorf("unexpected fallback: %s", got)
	}
}

// Each ToC element must link to its own heading, also when there are several
// lists linking to the headings.
func TestTOCOfRepeatedHeadings(t *testing.T) {
	got := newTestRenderer("").HTML("* ⇢ Foo\n* ⇢ ⇢ Bar\n* ⇢ ⇢ Bar\n\n# Foo\n## Bar\n## Bar\n* ⇢ Bar\n")
	for expected, count := range map[string]int{"href='#foo'": 1, "href='#bar'": 2, "href='#bar-2'": 1, "id='bar-2'": 1} {
		if strings.Count(got, expected) != count {
			t.Errorf("expected %q %d times in\n%s", expected, count, got)
		}
	}
}
