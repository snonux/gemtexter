package site

import (
	"fmt"
	"strconv"

	"git.buetow.org/gotexter/internal/shell"
)

// config has the variables of gemtexter.conf and theme.conf.
type config struct {
	domain, subtitle, author, email string
	markdownBaseURI, mastodonURI    string
	imagePattern                    string
	atomMaxEntries                  int
	contentBaseDir                  string
	preGenerateHook                 string
	postPublishHook                 string
	gitCommitMessage                string
	forceRebuild                    bool

	themeDir, header, footer, css, script string
	highlightCSS                          string
	fontText, fontHeading, fontCode       string
	fontHandnotes, fontTypewriter         string
	activeConfigFile                      string

	xmllint, sourceHighlight string // Empty when not installed
}

// required variables must be set for generating anything.
var required = []string{
	"DOMAIN", "SUBTITLE", "AUTHOR", "EMAIL", "IMAGE_PATTERN", "ATOM_MAX_ENTRIES",
	"HTML_HEADER", "HTML_FOOTER", "HTML_CSS_STYLE",
}

var optional = []string{
	"CONTENT_BASE_DIR", "MARKDOWN_BASE_URI", "MASTODON_URI", "PRE_GENERATE_HOOK",
	"POST_PUBLISH_HOOK", "GIT_COMMIT_MESSAGE", "FORCE_REBUILD", "HTML_THEME_DIR",
	"HTML_JS_SCRIPT", "SOURCE_HIGHLIGHT_CSS", "HTML_WEBFONT_TEXT",
	"HTML_WEBFONT_HEADING", "HTML_WEBFONT_CODE", "HTML_WEBFONT_HANDNOTES",
	"HTML_WEBFONT_TYPEWRITER", "ACTIVE_CONFIG_FILE", "LOG_VERBOSE", "XMLLINT",
	"SOURCE_HIGHLIGHT",
}

// VarNames returns the names of all the variables gotexter has to know.
func VarNames() []string {
	return append(append([]string{}, required...), optional...)
}

func newConfig(vars map[string]string) config {
	// Checked by checkConfig, as not all actions need it
	atomMaxEntries, _ := strconv.Atoi(vars["ATOM_MAX_ENTRIES"])
	return config{
		domain: vars["DOMAIN"], subtitle: vars["SUBTITLE"],
		author: vars["AUTHOR"], email: vars["EMAIL"],
		markdownBaseURI: vars["MARKDOWN_BASE_URI"], mastodonURI: vars["MASTODON_URI"],
		imagePattern: vars["IMAGE_PATTERN"], atomMaxEntries: atomMaxEntries,
		contentBaseDir:   vars["CONTENT_BASE_DIR"],
		preGenerateHook:  vars["PRE_GENERATE_HOOK"],
		postPublishHook:  vars["POST_PUBLISH_HOOK"],
		gitCommitMessage: vars["GIT_COMMIT_MESSAGE"],
		forceRebuild:     vars["FORCE_REBUILD"] == "yes",
		themeDir:         vars["HTML_THEME_DIR"], header: vars["HTML_HEADER"],
		footer: vars["HTML_FOOTER"], css: vars["HTML_CSS_STYLE"],
		script: vars["HTML_JS_SCRIPT"], highlightCSS: vars["SOURCE_HIGHLIGHT_CSS"],
		fontText: vars["HTML_WEBFONT_TEXT"], fontHeading: vars["HTML_WEBFONT_HEADING"],
		fontCode: vars["HTML_WEBFONT_CODE"], fontHandnotes: vars["HTML_WEBFONT_HANDNOTES"],
		fontTypewriter:   vars["HTML_WEBFONT_TYPEWRITER"],
		activeConfigFile: vars["ACTIVE_CONFIG_FILE"],
		xmllint:          vars["XMLLINT"], sourceHighlight: vars["SOURCE_HIGHLIGHT"],
	}
}

// checkConfig complains about the variables 'set -u' complains about in Bash.
func checkConfig(vars map[string]string) error {
	for _, name := range required {
		if _, ok := vars[name]; !ok {
			return &shell.ExitError{Code: 1, Err: fmt.Errorf("%s is not configured", name)}
		}
	}
	if _, err := strconv.Atoi(vars["ATOM_MAX_ENTRIES"]); err != nil {
		return &shell.ExitError{Code: 1, Err: fmt.Errorf("ATOM_MAX_ENTRIES: %w", err)}
	}
	return nil
}
