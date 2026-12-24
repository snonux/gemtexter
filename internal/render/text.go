// Package render converts Gemtext to HTML and Markdown. The output must be byte
// by byte the same as the one of html.source.sh and md.source.sh.
package render

import "strings"

// Fence starts and ends a preformatted ("bare") block.
const Fence = "```"

var (
	attrEscaper = strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", "'", "&#39;")
	textEscaper = strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;")
)

// EncodeText escapes text outside of HTML attributes, it keeps quotes.
func EncodeText(s string) string { return textEscaper.Replace(s) }

// encode also escapes the single quote, which is used around attributes.
func encode(s string) string { return attrEscaper.Replace(s) }

// Lines splits text into lines. A missing newline at the end is fine. Bash can't
// store NUL bytes, so these are dropped as well.
func Lines(text string) []string {
	text = strings.ReplaceAll(text, "\x00", "")
	if text == "" {
		return nil
	}
	return strings.Split(strings.TrimSuffix(text, "\n"), "\n")
}

// linkID is the Markdown internal href format, we use it also for HTML. It works
// on bytes, so anything but ASCII is removed.
func linkID(text string) string {
	id := make([]byte, 0, len(text))
	for i := range len(text) {
		c := text[i]
		switch {
		case c >= 'A' && c <= 'Z':
			id = append(id, c+'a'-'A')
		case c == ' ' || c == '\'':
			id = append(id, '-')
		case c >= 'a' && c <= 'z', c >= '0' && c <= '9', c == '-':
			id = append(id, c)
		}
	}
	return string(id)
}

// splitLink splits a Gemtext link line into the link and its description. Blanks
// within and after the description are preserved.
func splitLink(line string) (link, descr string) {
	line = strings.Replace(line, "=> ", "", 1)
	for token := range strings.SplitSeq(line, " ") {
		token = strings.Trim(token, "\t")
		switch {
		case link == "":
			link = token
		case descr == "":
			descr = token
		default:
			descr += " " + token
		}
	}
	return link, descr
}

// localLink adjusts the extension of links to other pages of the site.
func localLink(link, extension string) string {
	if strings.Contains(link, "://") {
		return link
	}
	return strings.Replace(link, ".gmi", extension, 1)
}
