package site

import (
	"fmt"
	"os"
	"regexp"
	"strings"
	"unicode"

	"git.buetow.org/gotexter/internal/render"
)

var (
	postName = regexp.MustCompile(`^[0-9]{4}-[0-9]{2}-[0-9]{2}-.*\.gmi$`)
	// Links to posts in the main index
	mainIndexPost = regexp.MustCompile(`^=> ./gemfeed/[0-9].* - `)
)

// posts returns all published posts, the most recent ones first.
func (s *Site) posts() ([]string, error) {
	var names []string
	for _, name := range visibleNames(s.path("gemtext", "gemfeed")) {
		if postName.MatchString(name) && !strings.Contains(name, "DRAFT-") {
			names = append(names, name)
		}
	}
	return s.sorted(names, true)
}

// gemfeed generates the index of all posts, and adds them to the main index.
func (s *Site) gemfeed() error {
	const callee = "gemfeed::generate"
	dir := s.path("gemtext", "gemfeed")
	if !isDir(dir) {
		s.log.Info(callee, "Capsule without Gemfeed")
		return nil
	}
	s.log.Info(callee, "Generating Gemfeed index for %s", dir)
	posts, err := s.posts()
	if err != nil {
		return err
	}

	var links strings.Builder
	for _, name := range posts {
		data, err := os.ReadFile(dir + "/" + name)
		if err != nil {
			return err
		}
		title := titleOf(string(data))
		fmt.Printf("%04d words long: %s\n", wordCount(string(data)), title)
		fmt.Fprintf(&links, "=> ./%s %s - %s\n", name, fileDate(name), title)
	}
	header := fmt.Sprintf("# Gemfeed of %s\n\n## %s\n\n", s.domain, s.subtitle)
	if err := updateFile(dir+"/index.gmi", header+links.String()); err != nil {
		return err
	}
	return s.updateMainIndex(links.String())
}

// wordCount doesn't count code blocks.
func wordCount(gemtext string) int {
	count := 0
	outsideFences(gemtext, func(line string) string {
		// Same as wc, which separates words by non-breaking spaces, too
		count += len(strings.FieldsFunc(line, func(r rune) bool {
			return unicode.IsSpace(r) || r == '\u2060'
		}))
		return line
	})
	return count
}

// updateMainIndex replaces the links to the posts by the current ones.
func (s *Site) updateMainIndex(links string) error {
	path := s.path("gemtext", "index.gmi")
	s.log.Debug("gemfeed::updatemainindex", "Updating %s with posts", path)
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	var sb strings.Builder
	for line := range strings.SplitAfterSeq(string(data), "\n") {
		if !mainIndexPost.MatchString(line) {
			sb.WriteString(line)
		}
	}
	for _, line := range render.Lines(links) {
		sb.WriteString(strings.Replace(line, " ./", " ./gemfeed/", 1) + "\n")
	}
	return updateFile(path, sb.String())
}

// notes generates the index of all notes.
func (s *Site) notes() error {
	const callee = "notes::generate"
	dir := s.path("gemtext", "notes")
	if !isDir(dir) {
		s.log.Info(callee, "Capsule without Notes section")
		return nil
	}
	s.log.Info(callee, "Generating Notes index for %s", dir)
	var names []string
	for _, name := range visibleNames(dir) {
		if strings.HasSuffix(name, ".gmi") && name != "index.gmi" {
			names = append(names, name)
		}
	}
	names, err := s.sorted(names, true)
	if err != nil {
		return err
	}

	var sb strings.Builder
	fmt.Fprintf(&sb, "# Notes on %s\n\n## %s\n\n", s.domain, s.subtitle)
	for _, name := range names {
		fmt.Fprintf(&sb, "=> ./%s %s\n", name, title(dir+"/"+name))
	}
	sb.WriteString("\nThat were all notes. Hope they were useful!\n\n=> ../ Go back to main site\n")
	return updateFile(dir+"/index.gmi", sb.String())
}
