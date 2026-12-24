// Package site generates all output formats from the Gemtext content. It does the
// same as the Bash version of Gemtexter, just with far fewer processes.
package site

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"regexp"
	"runtime"
	"strings"

	"git.buetow.org/gotexter/internal/logx"
	"git.buetow.org/gotexter/internal/render"
	"git.buetow.org/gotexter/internal/shell"
)

// Site is one content directory along with its configuration.
type Site struct {
	config
	log      *logx.Logger
	session  *shell.Session
	version  string // E.g. "Gemtexter 3.0.1-develop"
	renderer *render.Renderer
	filter   string // Only process files matching this, unless empty

	force      bool            // Regenerate files which aren't outdated as well
	failed     bool            // There was a failure which didn't stop the run
	lintedXML  map[string]bool // Known to be valid, there is no need to check twice
	dirMTimes  map[string]int64
	numWorkers int
}

// New prepares generating the site. The session has the configuration.
func New(session *shell.Session, log *logx.Logger, version, filter string) *Site {
	return &Site{
		config: newConfig(session.Vars), session: session, log: log,
		version: version, filter: filter,
		lintedXML: map[string]bool{}, dirMTimes: map[string]int64{},
		numWorkers: runtime.NumCPU(),
	}
}

// ContentDirExists tells whether there is any content yet. Without the Gemtext
// directory all the output would look obsolete and get removed.
func (s *Site) ContentDirExists() bool { return isDir(s.path("gemtext")) }

// ContentBaseDir is where all the content is.
func (s *Site) ContentBaseDir() string { return s.contentBaseDir }

// prepare sets up what's required to generate anything.
func (s *Site) prepare() error {
	if s.renderer != nil {
		return nil
	}
	if err := checkConfig(s.session.Vars); err != nil {
		return err
	}
	image, err := regexp.Compile(s.imagePattern)
	if err != nil {
		return &shell.ExitError{Code: 1, Err: fmt.Errorf("IMAGE_PATTERN: %w", err)}
	}
	if s.xmllint == "" {
		s.log.Warn("check_dependencies", `WARN, "xmllint" command is not installed, but it's recommended!`)
	}
	if s.sourceHighlight == "" {
		s.log.Warn("check_dependencies", `WARN, GNU "source-highlight" command is not installed, but it's recommended!`)
	}
	warn := func(msg string) { s.log.Warn("html::source_highlight", "%s", msg) }
	s.renderer = &render.Renderer{
		Image: image, MastodonURI: s.mastodonURI,
		Highlighter: render.NewHighlighter(s.sourceHighlight, s.highlightCSS, s.session.Env, s.numWorkers, warn),
	}
	return nil
}

// Generate generates everything.
func (s *Site) Generate() error {
	if err := s.runHook(s.preGenerateHook); err != nil {
		return err
	}
	if err := s.prepare(); err != nil {
		return err
	}
	if err := s.Verify(); err != nil {
		return err
	}
	if err := s.templates(); err != nil {
		return err
	}
	s.log.Info("main", "Generating feeds")
	// The pages are still generated when a feed is broken. The previous version of
	// the feed stays in place.
	for _, generate := range []func() error{s.gemfeed, s.atomFeed, s.notes} {
		s.noteFailure(generate())
	}
	if err := s.formats(); err != nil {
		return err
	}
	s.suggestTOC()
	return s.result()
}

// Templates only processes the templates.
func (s *Site) Templates() error {
	if err := s.prepare(); err != nil {
		return err
	}
	if err := s.templates(); err != nil {
		return err
	}
	s.suggestTOC()
	return nil
}

// Feeds only generates the Gemfeed index and the Gemtext Atom feed.
func (s *Site) Feeds() error {
	if err := s.prepare(); err != nil {
		return err
	}
	if err := s.gemfeed(); err != nil {
		return err
	}
	return s.atomFeed()
}

// Theme only installs the HTML theme.
func (s *Site) Theme() error {
	if err := checkConfig(s.session.Vars); err != nil {
		return err
	}
	return s.theme()
}

// Drafts only processes draft posts.
func (s *Site) Drafts() error {
	if err := s.prepare(); err != nil {
		return err
	}
	s.filter = "DRAFT-"
	if err := s.templates(); err != nil {
		return err
	}
	if err := s.formats(); err != nil {
		return err
	}
	s.log.Info("generate::draft", "For HTML preview, open in your browser:")
	for _, path := range walk(s.path("html")) {
		name := baseName(path)
		if strings.HasPrefix(name, "DRAFT-") && strings.HasSuffix(name, ".html") {
			fmt.Println(path)
		}
	}
	return s.result()
}

// PostPublish runs the hook for after publishing.
func (s *Site) PostPublish() error { return s.runHook(s.postPublishHook) }

func (s *Site) runHook(path string) error {
	info, err := os.Stat(path)
	if err != nil || info.IsDir() || info.Mode()&0o111 == 0 {
		return nil // There is no hook
	}
	if !strings.Contains(path, "/") {
		path = "./" + path
	}
	cmd := exec.Command(path)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
	cmd.Env = s.session.Env
	return commandError(cmd.Run())
}

// noteFailure is for failures which don't stop the run right away.
func (s *Site) noteFailure(err error) {
	if err != nil {
		s.failed = true
		s.log.Error("main", "%v", err)
	}
}

// result is to be called at the very end, so that e.g. --publish doesn't go on
// when there was a failure.
func (s *Site) result() error {
	if s.failed {
		return &shell.ExitError{Code: 2, Err: errors.New("not everything could be generated, see above")}
	}
	return nil
}

// commandError makes gotexter exit with the same code as a failed command.
func commandError(err error) error {
	var exitErr *exec.ExitError
	if errors.As(err, &exitErr) && exitErr.ExitCode() > 0 {
		return &shell.ExitError{Code: exitErr.ExitCode(), Err: err}
	}
	return err
}
