package render

import (
	"fmt"
	"regexp"
	"strings"
)

// tocMark (one or several) prefixes the elements of a table of contents.
const tocMark = "⇢"

var inlineCode = regexp.MustCompile("`([^`]+)`")

// Renderer has everything the output depends on, besides of the Gemtext.
type Renderer struct {
	Image       *regexp.Regexp // Links matching this are images
	MastodonURI string         // This link gets rel='me' for verification
	Highlighter *Highlighter
}

// htmlPage collects the output. Code blocks are highlighted concurrently, so the
// output is a list of functions returning the actual text.
type htmlPage struct {
	*Renderer
	parts      []func() string
	text       strings.Builder
	headingIDs map[string]bool
	// Same, but of the headings linked by the current list. A table of contents
	// has all headings in the same order, so that results into the same IDs.
	tocIDs map[string]bool
}

// HTML converts Gemtext to XHTML.
func (r *Renderer) HTML(gemtext string) string {
	p := &htmlPage{Renderer: r, headingIDs: map[string]bool{}}
	var (
		isList, isBare bool
		bare           []string
		language       string
	)

	for _, line := range Lines(gemtext) {
		if isList && !strings.HasPrefix(line, "* ") {
			isList = false
			p.write("</ul><br />")
			// The blank line ending a list is covered by the line break above
			if line == "" {
				continue
			}
		}
		isFence := strings.HasPrefix(line, Fence)
		switch {
		case isBare && isFence:
			p.code(bare, language)
			isBare, bare = false, nil
		case isBare:
			bare = append(bare, line)
		case isFence:
			isBare = true
			language = strings.Trim(line[len(Fence):], " \t\r\v\f")
		case strings.HasPrefix(line, "* "):
			if !isList {
				isList = true
				p.tocIDs = map[string]bool{}
				p.write("<ul>")
			}
			p.write(inline("<li>" + p.listItem(line[2:]) + "</li>"))
		default:
			p.write(inline(p.line(line)))
		}
	}

	// Close whatever is still open at the end of the file
	if isList {
		p.write("</ul><br />")
	} else if isBare {
		p.code(bare, language)
	}
	return p.String()
}

func (p *htmlPage) write(line string) {
	p.text.WriteString(line)
	p.text.WriteByte('\n')
}

func (p *htmlPage) flush() {
	text := p.text.String()
	p.text.Reset()
	p.parts = append(p.parts, func() string { return text })
}

func (p *htmlPage) code(lines []string, language string) {
	p.flush()
	p.parts = append(p.parts, p.Highlighter.start(strings.Join(lines, "\n"), language))
}

func (p *htmlPage) String() string {
	p.flush()
	var sb strings.Builder
	for _, part := range p.parts {
		sb.WriteString(part())
	}
	return sb.String()
}

// line converts everything which only takes a single line.
func (p *htmlPage) line(line string) string {
	switch {
	case strings.HasPrefix(line, "# "), strings.HasPrefix(line, "## "), strings.HasPrefix(line, "### "):
		return p.heading(line)
	case strings.HasPrefix(line, "> "):
		return "<span class='quote'>" + encode(line[2:]) + "</span><br />"
	case strings.HasPrefix(line, "=> "):
		return p.link(line)
	case line == "":
		return "<br />"
	}
	return "<span>" + encode(line) + "</span><br />"
}

// uniqueID returns the ID for a heading, which gets a suffix if it repeats.
func uniqueID(known map[string]bool, text string) string {
	base := htmlLinkID(text)
	id := base
	for n := 2; known[id]; n++ {
		id = fmt.Sprintf("%s-%d", base, n)
	}
	known[id] = true
	return id
}

func (p *htmlPage) heading(line string) string {
	marks, text, _ := strings.Cut(line, " ")
	id := uniqueID(p.headingIDs, text)
	level := len(marks)
	return fmt.Sprintf("<h%d style='display: inline' id='%s'>%s</h%d><br />", level, id, encode(text), level)
}

func (r *Renderer) link(line string) string {
	link, descr := splitLink(line)
	if r.Image.MatchString(link) {
		link, descr = encode(link), encode(descr)
		attrs := "alt=''"
		if descr != "" {
			attrs = fmt.Sprintf("alt='%s' title='%s'", descr, descr)
		}
		return fmt.Sprintf("<a href='%s'><img %s src='%s' /></a><br />", link, attrs, link)
	}

	link = localLink(link, ".html")
	if descr == "" {
		descr = EncodeText(link)
	} else {
		descr = encode(descr)
	}
	verify := ""
	if link == r.MastodonURI {
		verify = " rel='me'"
	}
	return fmt.Sprintf("<a class='textlink' href='%s'%s>%s</a><br />", encode(link), verify, descr)
}

// listItem links to the heading when it is an element of a table of contents.
func (p *htmlPage) listItem(text string) string {
	mark := tocMark + " "
	if !strings.HasPrefix(text, mark) {
		return encode(text)
	}
	indent := -1 // The first mark isn't displayed
	for strings.HasPrefix(text, mark) {
		text = text[len(mark):]
		indent++
	}
	return fmt.Sprintf("%s<a href='#%s'>%s</a>", strings.Repeat(mark, indent), uniqueID(p.tocIDs, text), encode(text))
}

// htmlLinkID differs from linkID as XHTML IDs must begin with a letter.
func htmlLinkID(text string) string {
	id := linkID(text)
	switch {
	case id == "":
		return "heading"
	case id[0] < 'a' || id[0] > 'z':
		return "heading-" + id
	}
	return id
}

func inline(html string) string {
	if !strings.Contains(html, "`") {
		return html
	}
	return inlineCode.ReplaceAllString(html, "<span class='inlinecode'>$1</span>")
}
