package render

import (
	"fmt"
	"strings"
)

// Markdown converts Gemtext to Markdown. Both are close enough, so that only
// links need to be converted.
func (r *Renderer) Markdown(gemtext string) string {
	var sb strings.Builder
	isBare := false
	for _, line := range Lines(gemtext) {
		// Bare blocks are Markdown already. Whatever looks like a link in there
		// (e.g. the output of irb) is not one.
		isFence := strings.HasPrefix(line, Fence)
		if isFence {
			isBare = !isBare
		}
		if !isFence && !isBare {
			line = r.markdownLine(line)
		}
		sb.WriteString(line)
		sb.WriteByte('\n')
	}
	return sb.String()
}

func (r *Renderer) markdownLine(line string) string {
	switch {
	case strings.HasPrefix(line, "=> "):
		return r.markdownLink(line)
	case strings.HasPrefix(line, "* "+tocMark):
		// Table of contents element, link to the heading
		descr := strings.TrimPrefix(line, "* ")
		text := strings.ReplaceAll(descr, tocMark+" ", "")
		return fmt.Sprintf("* [%s](#%s)", descr, linkID(text))
	}
	return line
}

func (r *Renderer) markdownLink(line string) string {
	link, descr := splitLink(line)
	if r.Image.MatchString(link) {
		if descr == "" {
			return fmt.Sprintf("[![%s](%s)](%s)  ", link, link, link)
		}
		return fmt.Sprintf("[![%s](%s \"%s\")](%s)  ", descr, link, descr, link)
	}
	link = localLink(link, ".md")
	if descr == "" {
		descr = link
	}
	return fmt.Sprintf("[%s](%s)  ", descr, link)
}
