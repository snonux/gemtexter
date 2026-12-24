package render

import (
	"bytes"
	"os/exec"
	"regexp"
	"strings"
	"sync"
)

// The first non-blank line of an ASCII table is a border: +-----+-----+
var tableBorder = regexp.MustCompile(`^[[:space:]]*\+[-=+]+\+[[:space:]]*$`)

// Highlighter runs GNU source-highlight. Results are remembered, as the same
// block is needed for the HTML page as well as for the Atom feed.
type Highlighter struct {
	command string // Empty when not installed
	css     string
	env     []string
	slots   chan struct{} // Limits the number of concurrent processes
	warn    func(string)

	mu      sync.Mutex
	results map[[2]string]func() string
}

// NewHighlighter limits source-highlight to the given number of processes.
func NewHighlighter(command, css string, env []string, limit int, warn func(string)) *Highlighter {
	return &Highlighter{
		command: command, css: css, env: env, warn: warn,
		slots:   make(chan struct{}, limit),
		results: map[[2]string]func() string{},
	}
}

// start highlights in the background, the returned function waits for the result.
func (h *Highlighter) start(code, language string) func() string {
	language = strings.Trim(language, " ")
	if language == "" || h.command == "" {
		return func() string { return barePre(code) }
	}
	if language == "AUTO" {
		h.warn("GNU Source Highlight auto detection not yet supported!")
		return func() string { return barePre(code) }
	}

	key := [2]string{code, language}
	h.mu.Lock()
	result, known := h.results[key]
	if !known {
		result = sync.OnceValue(func() string { return h.run(code, language) })
		h.results[key] = result
	}
	h.mu.Unlock()
	if !known {
		go result()
	}
	return result
}

func (h *Highlighter) run(code, language string) string {
	h.slots <- struct{}{}
	defer func() { <-h.slots }()

	args := []string{"--src-lang=" + language, "--out-format=xhtml"}
	if h.css != "" {
		args = append(args, "--style-css-file="+h.css)
	}
	cmd := exec.Command(h.command, args...)
	cmd.Env = h.env
	cmd.Stdin = strings.NewReader(code + "\n")
	var out bytes.Buffer
	cmd.Stdout = &out
	err := cmd.Run()

	// <tt> is not needed within <pre>
	lines := strings.SplitAfter(out.String(), "\n")
	for i, line := range lines {
		line = strings.Replace(line, "<tt>", "", 1)
		lines[i] = strings.Replace(line, "</tt>", "", 1)
	}
	highlighted := strings.Join(lines, "")
	if err != nil {
		// Most likely, source-highlight doesn't support the language
		return highlighted + barePre(code)
	}
	return highlighted
}

// barePre is a block without highlighting. ASCII tables get a class, so that
// themes can stop them from wrapping, which would garble the alignment.
func barePre(code string) string {
	tag := "<pre>"
	for line := range strings.SplitSeq(code, "\n") {
		if strings.Trim(line, " \t\r\v\f") == "" {
			continue
		}
		if tableBorder.MatchString(line) {
			tag = "<pre class='ascii-table'>"
		}
		break
	}
	return tag + "\n" + encode(code) + "\n</pre>\n"
}
