package site

import (
	"os"
	"regexp"
	"strings"
	"time"

	"git.buetow.org/gotexter/internal/render"
)

var formats = []string{"html", "md"}

// Both work on the path relative to the content.
var (
	// Files of the gemtext directory which aren't copied to the output formats
	notCopied = regexp.MustCompile(`(\.git.*|\.gmi|\.gmi\.tpl|atom.xml|\.tmp)$`)
	// Files which don't come from the gemtext directory, so never remove them.
	// _config.yml and CNAME are for GitHub pages.
	notRemoved = regexp.MustCompile(`(\.git.*|_config.yml|CNAME|.domains|robots.txt|static|\.tmp)$`)
)

// formats generates HTML and Markdown from Gemtext.
func (s *Site) formats() error {
	const callee = "generate::fromgmi"
	s.log.Info(callee, "Generating %s from Gemtext", strings.Join(formats, " "))
	start := time.Now() // So that changes made while generating aren't missed
	s.force = s.forceRebuild || s.globalDepsChanged()
	if err := s.htmlFeed(); err != nil {
		return err
	}
	files := walk(s.path("gemtext"))
	if err := s.pages(s.filtered(withSuffix(files, ".gmi"))); err != nil {
		return err
	}

	s.noteFailure(s.copyDocs(files))
	s.noteFailure(s.removeObsolete())
	s.noteFailure(s.theme())
	for _, format := range formats {
		s.log.Info(callee, "%s can be found in %s now", format, s.path(format))
	}
	s.log.Info(callee, "You may want to commit all changes to version control!")
	// Changes of global dependencies are still pending for the pages which were
	// filtered out or failed.
	if s.filter != "" || s.failed {
		return nil
	}
	return touch(s.path(".gemtexter.lastgen"), start)
}

// globalDepsChanged checks for changes of files which affect all the pages.
func (s *Site) globalDepsChanged() bool {
	lastGen := s.path(".gemtexter.lastgen")
	if !isFile(lastGen) {
		return true
	}
	for _, dep := range []string{
		s.header, s.footer, s.css, s.script, s.highlightCSS,
		s.themeDir + "/theme.conf", s.activeConfigFile,
	} {
		if isFile(dep) && newer(dep, lastGen) {
			s.log.Info("generate::_check_global_deps", "Global dependency %s changed, forcing full rebuild", dep)
			return true
		}
	}
	return false
}

func (s *Site) pages(sources []string) error {
	const callee = "generate::fromgmi"
	header, err := os.ReadFile(s.header)
	if err != nil {
		return err
	}
	footer, err := os.ReadFile(s.footer)
	if err != nil {
		return err
	}

	var outdated []string
	for _, src := range sources {
		if !s.force && s.isFresh(src) {
			s.log.Debug(callee, "Skipping unchanged %s", src)
			continue
		}
		outdated = append(outdated, src)
	}
	// Twice the workers, as these mostly wait for source-highlight
	err = parallel(outdated, 2*s.numWorkers, func(src string) error {
		s.log.Info(callee, "Generating output formats from %s", src)
		return s.page(src, string(header), string(footer))
	})
	s.noteFailure(err)
	s.log.Info(callee, "Converted %d Gemtext files (skipped %d unchanged)",
		len(outdated), len(sources)-len(outdated))
	return nil
}

// isFresh checks whether all outputs exist and aren't older than the source.
func (s *Site) isFresh(src string) bool {
	for _, format := range formats {
		dest := s.outputPath(src, format)
		if !isFile(dest) || newer(src, dest) {
			return false
		}
	}
	return true
}

func (s *Site) page(src, header, footer string) error {
	data, err := os.ReadFile(src)
	if err != nil {
		return err
	}
	gemtext := string(data)
	placeholders := s.placeholders(src, gemtext)
	outputs := map[string]string{
		"html": placeholders(header) + s.renderer.HTML(gemtext) + placeholders(footer),
		"md":   s.renderer.Markdown(gemtext),
	}
	for format, output := range outputs {
		dest := s.outputPath(src, format)
		if err := mkdirFor(dest); err != nil {
			return err
		}
		if err := replaceFile(dest, output); err != nil {
			return err
		}
	}
	return nil
}

// placeholders returns the function to expand the placeholders of the header and
// the footer. The title comes last, as it may contain anything.
func (s *Site) placeholders(src, gemtext string) func(string) string {
	title := titleOf(gemtext)
	if title == "" {
		title = s.subtitle
	}
	page := strings.TrimSuffix(strings.TrimPrefix(src, s.path("gemtext")), ".gmi")
	// One ../ per sub-directory
	base := strings.Repeat("../", strings.Count(page, "/")-1)
	stylesheet := baseName(s.css)
	script := ""
	if isFile(s.script) {
		script = base + baseName(s.script)
	}
	values := [][2]string{
		{"DOMAIN", s.domain},
		{"GEMTEXTER", s.version},
		{"MARKDOWN_BASE_URI", s.markdownBaseURI},
		{"CURRENT_PAGE", page},
		{"STYLESHEET", base + stylesheet},
		// An override is per directory
		{"STYLESHEET_OVERRIDE", strings.Replace(stylesheet, ".css", "-override.css", 1)},
		{"SCRIPT", script},
		{"TITLE", render.EncodeText(title)},
	}
	return func(text string) string {
		for _, value := range values {
			text = strings.ReplaceAll(text, "%%"+value[0]+"%%", value[1])
		}
		return text
	}
}

// copyDocs copies all other files, such as images, to the output formats.
func (s *Site) copyDocs(files []string) error {
	var docs []string
	for _, src := range files {
		if !notCopied.MatchString(strings.TrimPrefix(src, s.path("gemtext")+"/")) {
			docs = append(docs, src)
		}
	}
	err := parallel(docs, s.numWorkers, func(src string) error {
		for _, format := range formats {
			dest := s.outputPath(src, format)
			if isFile(dest) && newer(dest, src) {
				continue
			}
			if err := mkdirFor(dest); err != nil {
				return err
			}
			if err := copyFile(src, dest); err != nil {
				return err
			}
		}
		return nil
	})
	s.log.Info("generate::fromgmi", "Added %d other documents to each of %s", len(docs), strings.Join(formats, " "))
	return err
}

// removeObsolete removes output files without any source. The source is either a
// .gmi file, or the very same file.
func (s *Site) removeObsolete() error {
	for _, format := range formats {
		for _, path := range walk(s.path(format)) {
			name := strings.TrimPrefix(path, s.path(format)+"/")
			if notRemoved.MatchString(name) || isFile(s.path("gemtext", name)) {
				continue
			}
			page, isPage := strings.CutSuffix(name, "."+format)
			if isPage && isFile(s.path("gemtext", page+".gmi")) {
				continue
			}
			if err := os.Remove(path); err != nil {
				return err
			}
		}
	}
	return nil
}

func touch(path string, mtime time.Time) error {
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE, 0o666)
	if err != nil {
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	return os.Chtimes(path, mtime, mtime)
}
