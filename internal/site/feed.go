package site

import (
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"regexp"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"git.buetow.org/gotexter/internal/render"
	"git.buetow.org/gotexter/internal/shell"
)

// Same as of 'date --iso-8601=seconds'
const isoSeconds = "2006-01-02T15:04:05-07:00"

// Links relative to the post and to the parent directory. Only matches real tags
// (the renderer uses single quotes), so that code samples are left alone.
var (
	postLink   = regexp.MustCompile(`(<a [^>\n]*href='|<img [^>\n]*src=')\./`)
	parentLink = regexp.MustCompile(`(<a [^>\n]*href='|<img [^>\n]*src=')\.\./`)
)

var toHTMLLinks = strings.NewReplacer(
	".gmi ", ".html ", `.gmi"`, `.html"`, ".gmi</id>", ".html</id>", "gemini://", "https://")

// atomFeed generates the atom.xml of the Gemtext posts.
func (s *Site) atomFeed() error {
	const callee = "atomfeed::generate"
	dir := s.path("gemtext", "gemfeed")
	if !isDir(dir) {
		return nil
	}
	if s.filter != "" {
		s.log.Warn(callee, "Not generating Atom feed in filter mode")
		return nil
	}
	feedPath := dir + "/atom.xml"
	s.log.Info(callee, "Generating Atom feed to %s", feedPath)

	posts, err := s.posts()
	if err != nil {
		return err
	}
	entries, err := s.atomEntries(dir, posts[:min(len(posts), max(s.atomMaxEntries, 0))])
	if err != nil {
		return err
	}
	feed := s.atomHeader() + strings.Join(entries, "") + "</feed>\n"
	if err := s.xmlLint(feedPath, feed); err != nil {
		return err
	}
	return s.updateFeed(feedPath, feed)
}

func (s *Site) atomHeader() string {
	return fmt.Sprintf(`<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
    <updated>%s</updated>
    <title>%s feed</title>
    <subtitle>%s</subtitle>
    <link href="gemini://%s/gemfeed/atom.xml" rel="self" />
    <link href="gemini://%s/" />
    <id>gemini://%s/</id>
`, time.Now().Format(isoSeconds), s.domain, render.EncodeText(s.subtitle), s.domain, s.domain, s.domain)
}

// updateFeed only replaces the feed when there is more to update than the third
// line, which is the global timestamp of the feed.
func (s *Site) updateFeed(path, feed string) error {
	const callee = "atomfeed::generate"
	old, _ := os.ReadFile(path) // It's fine if there isn't any feed yet
	oldFeed, newFeed := withoutThirdLine(string(old)), withoutThirdLine(feed)
	if oldFeed == newFeed {
		s.log.Info(callee, "Nothing really new in the feed")
		return nil
	}
	if err := s.printDiff(oldFeed, newFeed); err != nil {
		s.log.Warn(callee, "Unable to show the differences: %v", err)
	}
	s.log.Info(callee, "Feed got something new!")
	return replaceFile(path, feed)
}

func withoutThirdLine(text string) string {
	lines := strings.SplitAfterN(text, "\n", 4)
	if len(lines) < 4 {
		return strings.Join(lines[:min(len(lines), 2)], "")
	}
	return lines[0] + lines[1] + lines[3]
}

// printDiff passes the old version via stdin and the new one via a pipe.
func (s *Site) printDiff(old, new string) error {
	r, w, err := os.Pipe()
	if err != nil {
		return err
	}
	defer func() { _ = r.Close() }()
	go func() {
		// Fails if diff does, which is reported below
		_, _ = io.WriteString(w, new)
		_ = w.Close()
	}()
	cmd := exec.Command("diff", "-u", "-", "/dev/fd/3")
	cmd.Env = s.session.Env
	cmd.Stdin, cmd.Stdout, cmd.Stderr = strings.NewReader(old), os.Stdout, os.Stderr
	cmd.ExtraFiles = []*os.File{r}
	// Exit code 1 only means that there are differences
	if err := cmd.Run(); err != nil && cmd.ProcessState.ExitCode() != 1 {
		return err
	}
	return nil
}

// atomEntries generates the entries concurrently, but returns them in order.
func (s *Site) atomEntries(dir string, posts []string) ([]string, error) {
	cacheInfos, err := s.cacheInfos(dir, posts)
	if err != nil {
		return nil, err
	}
	entries := make([]string, len(posts))
	indices := make([]int, len(posts))
	for i := range indices {
		indices[i] = i
	}
	err = parallel(indices, s.numWorkers, func(i int) (err error) {
		entries[i], err = s.atomEntry(dir, posts[i], cacheInfos[posts[i]])
		return err
	})
	return entries, err
}

func (s *Site) atomEntry(dir, name, cacheInfo string) (string, error) {
	const callee = "atomfeed::_entry"
	s.log.Info(callee, "Generating Atom feed entry for %s", name)
	path := dir + "/" + name
	data, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	gemtext := string(data)

	content, err := s.atomContent(path, gemtext, cacheInfo)
	if err != nil {
		return "", err
	}
	content = strings.TrimRight(content, "\n")
	title, summary := titleOf(gemtext), summaryOf(gemtext, !s.isByteLocale())
	// Check these first, so that a post which isn't ready yet is left alone
	for _, field := range [][2]string{{"content", content}, {"title", title}, {"summary", summary}} {
		if field[1] == "" {
			return "", &shell.ExitError{Code: 2, Err: fmt.Errorf("expected '%s' of %s not to be empty", field[0], name)}
		}
	}
	date, err := s.entryDate(path, gemtext)
	if err != nil {
		return "", err
	}
	return s.formatEntry(name, title, date, summary, content), nil
}

// entryDate returns the publishing date, it adds one to the post if missing.
func (s *Site) entryDate(path, gemtext string) (string, error) {
	const callee = "atomfeed::_entry"
	if date := publishingDate(gemtext); date != "" {
		s.log.Info(callee, "Publishing date is %s", date)
		return date, nil
	}
	date, err := s.insertMissingDate(path)
	if err == nil {
		s.log.Warn(callee, "No publishing date specified for %s, assuming %s", baseName(path), date)
	}
	return date, err
}

func (s *Site) formatEntry(name, title, date, summary, content string) string {
	return fmt.Sprintf(`    <entry>
        <title>%s</title>
        <link href="gemini://%s/gemfeed/%s" />
        <id>gemini://%s/gemfeed/%s</id>
        <updated>%s</updated>
        <author>
            <name>%s</name>
            <email>%s</email>
        </author>
        <summary>%s</summary>
        <content type="xhtml">
            <div xmlns="http://www.w3.org/1999/xhtml">
                %s
            </div>
        </content>
    </entry>
`, render.EncodeText(title), s.domain, name, s.domain, name, date,
		render.EncodeText(s.author), s.email, render.EncodeText(summary), content)
}

// summaryOf returns the first paragraph, or the first quote if there is none.
// A paragraph begins with [A-Z], which includes accented letters in most locales.
func summaryOf(gemtext string, accented bool) string {
	lines := render.Lines(gemtext)
	for _, line := range lines {
		first, _ := utf8.DecodeRuneInString(line)
		if first >= 'A' && first <= 'Z' ||
			accented && unicode.IsUpper(first) && unicode.Is(unicode.Latin, first) {
			return strings.ReplaceAll(line, `"`, "'")
		}
	}
	for _, line := range lines {
		if strings.HasPrefix(line, ">") {
			return strings.ReplaceAll(strings.TrimLeft(line[1:], " "), `"`, "'")
		}
	}
	return ""
}

// publishingDate only looks at the beginning of a post, and skips any 'last
// updated' information following the date.
func publishingDate(gemtext string) string {
	const mark = "Published at "
	lines := render.Lines(gemtext)
	var dates []string
	for _, line := range lines[:min(len(lines), 10)] {
		if strings.HasPrefix(line, "> "+mark) {
			date := line[strings.LastIndex(line, mark)+len(mark):]
			date, _, _ = strings.Cut(date, ";")
			date, _, _ = strings.Cut(date, ",")
			dates = append(dates, date)
		}
	}
	return strings.Join(dates, "\n")
}

// insertMissingDate adds the modification time of the post as its publishing
// date. If there is one, the template needs the date as well.
func (s *Site) insertMissingDate(path string) (string, error) {
	info, err := os.Stat(path)
	if err != nil {
		return "", err
	}
	date := info.ModTime().Format(isoSeconds)
	for _, file := range []string{path, path + ".tpl"} {
		if file != path && !isFile(file) {
			break
		}
		data, err := os.ReadFile(file)
		if err != nil {
			return "", err
		}
		if err := replaceFile(file, insertDate(string(data), date)); err != nil {
			return "", err
		}
	}
	return date, nil
}

// insertDate inserts the date below of the first heading.
func insertDate(gemtext, date string) string {
	published := "\n> Published at " + date + "\n"
	pos := 0
	for line := range strings.SplitAfterSeq(gemtext, "\n") {
		pos += len(line)
		if strings.HasPrefix(line, "#") {
			return gemtext[:pos] + published + gemtext[pos:]
		}
	}
	return gemtext + published
}

// atomContent returns the XHTML of a post, from the cache if the information
// stored along with it is still the same. It's shared with the Bash version.
func (s *Site) atomContent(path, gemtext, info string) (string, error) {
	cachePath := s.path("cache") + strings.TrimPrefix(path, s.path("gemtext")) + ".atomcache"
	if cachedInfo, err := os.ReadFile(cachePath + ".info"); err == nil && string(cachedInfo) == info {
		if content, err := os.ReadFile(cachePath); err == nil {
			return string(content), nil
		}
	}

	var sb strings.Builder
	for line := range strings.SplitAfterSeq(gemtext, "\n") {
		if !strings.Contains(line, "Go back to the main site") {
			sb.WriteString(line)
		}
	}
	content := s.absoluteLinks(s.renderer.HTML(sb.String()))
	if err := mkdirFor(cachePath); err != nil {
		return "", err
	}
	if err := replaceFile(cachePath, content); err != nil {
		return "", err
	}
	return content, replaceFile(cachePath+".info", info)
}

// cacheInfos returns what the cached content of each post depends on. It must be
// the same as the output of atomfeed::_cache_info.
func (s *Site) cacheInfos(dir string, posts []string) (map[string]string, error) {
	infos := map[string]string{}
	if len(posts) == 0 {
		return infos, nil
	}
	hasCSS := isFile(s.highlightCSS)
	var paths []string
	for _, name := range posts {
		paths = append(paths, dir+"/"+name)
	}
	if hasCSS {
		paths = append(paths, s.highlightCSS)
	}
	sums, err := checksums(paths)
	if err != nil {
		return nil, err
	}

	cssSum := "none"
	if hasCSS {
		cssSum = sums[len(posts)]
	}
	for i, name := range posts {
		infos[name] = fmt.Sprintf("%s\nrenderer=3 domain=%s mastodon=%s highlight=%s css=%s\n",
			sums[i], s.domain, s.mastodonURI, s.sourceHighlight, cssSum)
	}
	return infos, nil
}

// checksums returns the checksum and size of the files, as printed by cksum. A
// single process is sufficient for all of them.
func checksums(paths []string) ([]string, error) {
	cmd := exec.Command("cksum", append([]string{"--"}, paths...)...)
	cmd.Stderr = os.Stderr
	out, err := cmd.Output()
	if err != nil {
		return nil, commandError(err)
	}
	lines := render.Lines(string(out))
	if len(lines) != len(paths) {
		return nil, fmt.Errorf("unexpected output of cksum: %s", out)
	}
	for i, line := range lines {
		fields := strings.SplitN(line, " ", 3)
		if len(fields) != 3 {
			return nil, fmt.Errorf("unexpected output of cksum: %s", line)
		}
		lines[i] = fields[0] + " " + fields[1]
	}
	return lines, nil
}

// absoluteLinks is as relative URLs seem to be a mess across Atom clients.
func (s *Site) absoluteLinks(html string) string {
	base := "https://" + s.domain + "/"
	html = postLink.ReplaceAllStringFunc(html, func(match string) string {
		return strings.TrimSuffix(match, "./") + base + "gemfeed/"
	})
	return parentLink.ReplaceAllStringFunc(html, func(match string) string {
		return strings.TrimSuffix(match, "../") + base
	})
}

// htmlFeed converts the Gemtext Atom feed to the one of the HTML site.
func (s *Site) htmlFeed() error {
	data, err := os.ReadFile(s.path("gemtext", "gemfeed", "atom.xml"))
	if errors.Is(err, fs.ErrNotExist) {
		return nil // There is no Gemfeed
	}
	if err != nil {
		return err
	}
	s.log.Info("atomfeed::convert_to_html", "Converting Gemtext Atom feed to HTML Atom feed")
	path := s.path("html", "gemfeed", "atom.xml")
	if err := mkdirFor(path); err != nil {
		return err
	}
	feed := toHTMLLinks.Replace(string(data))
	if err := s.xmlLint(path, feed); err != nil {
		return err
	}
	return replaceFile(path, feed)
}

// Verify removes incomplete Atom feeds and checks the existing ones.
func (s *Site) Verify() error {
	const callee = "atomfeed::verify"
	files := walk(s.contentBaseDir)
	if incomplete := withSuffix(files, ".xml.tmp"); len(incomplete) > 0 {
		fmt.Println(strings.Join(incomplete, "\n"))
		s.log.Warn(callee, "Found incomplete Atom feed files with the suffix .xml.tmp from a previous run, removing them")
		for _, path := range incomplete {
			if err := os.Remove(path); err != nil {
				return err
			}
		}
	}
	for _, path := range withSuffix(files, "/atom.xml") {
		feed, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		if err := s.xmlLint(path, string(feed)); err != nil {
			return err
		}
	}
	s.log.Info(callee, "Atom feed/s seem fine")
	return nil
}

// xmlLint checks a feed, unless the very same content was fine already.
func (s *Site) xmlLint(path, feed string) error {
	const callee = "atomfeed::xmllint"
	if s.xmllint == "" {
		s.log.Warn(callee, `Skipping XMLLinting Atom feed as "xmllint" command is no installed!`)
		return nil
	}
	if s.lintedXML[feed] {
		return nil
	}
	s.log.Info(callee, "XMLLinting Atom feed %s", path)
	cmd := exec.Command(s.xmllint, "--noout", "-")
	cmd.Env, cmd.Stdin, cmd.Stderr = s.session.Env, strings.NewReader(feed), os.Stderr
	if err := cmd.Run(); err != nil {
		return &shell.ExitError{Code: 2, Err: fmt.Errorf("the Atom feed %s isn't valid XML, please re-try", path)}
	}
	s.lintedXML[feed] = true
	s.log.Info(callee, "Atom feed is OK")
	return nil
}
