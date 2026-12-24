package site

import (
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"

	"git.buetow.org/gotexter/internal/render"
)

// nativeDirective matches the template lines which don't need Bash: the inline
// functions with plain words as arguments, and comments. All else is evaluated by
// Bash, e.g. words with characters special to Bash or grep.
var nativeDirective = regexp.MustCompile(
	`^(?:#.*|template::(dynamic|inline::toc|inline::r?index)((?: +[A-Za-z0-9_][A-Za-z0-9_-]*)*) *)$`)

// templates generates .gmi files from .gmi.tpl files. This happens one by one, in
// the order of 'find', as templates may read the results of others.
func (s *Site) templates() error {
	const callee = "template::generate"
	s.log.Info(callee, "Generating files from templates")
	paths := s.filtered(withSuffix(walk(s.path("gemtext")), ".gmi.tpl"))
	for _, path := range paths {
		if err := s.template(path); err != nil {
			return err
		}
	}
	s.log.Info(callee, "Converted %d template files", len(paths))
	return nil
}

func (s *Site) template(path string) error {
	const callee = "template::_generate_file"
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	tpl := string(data)
	dir := filepath.Dir(path)
	name := strings.Replace(baseName(path), ".tpl", "", 1)
	dest := dir + "/" + name

	// Dynamic templates are always regenerated, e.g. as they fetch external data
	if !strings.Contains(tpl, "template::dynamic") && !s.forceRebuild && s.isTemplateFresh(dest, dir) {
		s.log.Debug(callee, "Skipping unchanged template %s", path)
		return nil
	}

	s.log.Info(callee, "Generating %s -> %s", path, name)
	if !isNative(tpl) {
		if err := s.session.Template(path, name); err != nil {
			return err
		}
		// Bash code can do anything, so forget about what's known
		clear(s.dirMTimes)
		return updateFromTmp(dest)
	}

	output, err := s.nativeTemplate(tpl, dir, name)
	if err != nil {
		return err
	}
	if err := updateFile(dest, output); err != nil {
		return err
	}
	if known, ok := s.dirMTimes[dir]; ok && name != "index.gmi" {
		s.dirMTimes[dir] = max(known, mtime(dest))
	}
	return nil
}

// isTemplateFresh checks whether the output is newer than all what a template
// may depend on, which are all templates and Gemtext files in the directory.
func (s *Site) isTemplateFresh(dest, dir string) bool {
	if !isFile(dest) {
		return false
	}
	newest, known := s.dirMTimes[dir]
	if !known {
		for _, entry := range readDir(dir) {
			name := entry.Name()
			isRelevant := strings.HasSuffix(name, ".gmi.tpl") || strings.HasSuffix(name, ".gmi")
			if isRelevant && name != "index.gmi" && entry.Type().IsRegular() {
				newest = max(newest, mtime(dir+"/"+name))
			}
		}
		s.dirMTimes[dir] = newest
	}
	return mtime(dest) >= newest
}

// mtime has a resolution of one second, as in the Bash version.
func mtime(path string) int64 {
	info, err := os.Lstat(path)
	if err != nil {
		return 0
	}
	return info.ModTime().Unix()
}

// isNative tells whether a template can be processed without Bash.
func isNative(tpl string) bool {
	for _, line := range render.Lines(tpl) {
		if strings.HasPrefix(line, "<<<") {
			return false
		}
		directive, ok := strings.CutPrefix(line, "<< ")
		if ok && !nativeDirective.MatchString(directive) {
			return false
		}
	}
	return true
}

func (s *Site) nativeTemplate(tpl, dir, name string) (string, error) {
	var sb strings.Builder
	for _, line := range render.Lines(tpl) {
		directive, ok := strings.CutPrefix(line, "<< ")
		if !ok {
			sb.WriteString(line)
			sb.WriteByte('\n')
			continue
		}
		match := nativeDirective.FindStringSubmatch(directive)
		switch match[1] {
		case "inline::toc":
			sb.WriteString(tableOfContents(tpl))
		case "inline::index", "inline::rindex":
			index, err := s.topicIndex(dir, name, strings.Fields(match[2]), match[1] == "inline::rindex")
			if err != nil {
				return "", err
			}
			sb.WriteString(index)
		}
	}
	return unescapeTemplate(sb.String()), nil
}

// outsideFences calls the function for all lines which don't belong to a bare
// block, and returns the text with these lines replaced.
func outsideFences(text string, do func(line string) string) string {
	var sb strings.Builder
	isBare := false
	for line := range strings.SplitAfterSeq(text, "\n") {
		isFence := strings.HasPrefix(line, render.Fence)
		if isFence {
			isBare = !isBare
		}
		if !isFence && !isBare {
			line = do(line)
		}
		sb.WriteString(line)
	}
	return sb.String()
}

// unescapeTemplate allows to have template syntax in the output, using square
// brackets at the beginning of a line.
func unescapeTemplate(text string) string {
	return outsideFences(text, func(line string) string {
		for _, escape := range [][2]string{{"[[[", "<<<"}, {"]]]", ">>>"}, {"[[", "<<"}, {"]", ">"}} {
			if rest, ok := strings.CutPrefix(line, escape[0]); ok {
				return escape[1] + rest
			}
		}
		return line
	})
}

func tableOfContents(tpl string) string {
	var sb strings.Builder
	sb.WriteString("## Table of Contents\n\n")
	outsideFences(tpl, func(line string) string {
		if level := headingLevel(line); level > 0 {
			level = min(level, 3)
			sb.WriteString("*" + strings.Repeat(" ⇢", level) + line[level:])
		}
		return line
	})
	return sb.String()
}

// headingLevel returns 0 if the line isn't a heading.
func headingLevel(line string) int {
	rest := strings.TrimLeft(line, "#")
	if !strings.HasPrefix(rest, " ") {
		return 0
	}
	return len(line) - len(rest)
}

// topicIndex links to all posts of the directory matching any of the topics.
func (s *Site) topicIndex(dir, current string, topics []string, reverse bool) (string, error) {
	var lines []string
	names := visibleNames(dir)
	for i, name := range names {
		// There may be only the template of a new post yet. The duplicates of all
		// other posts are removed below.
		if post, ok := strings.CutSuffix(name, ".gmi.tpl"); ok {
			names[i] = post + ".gmi"
		}
	}
	for _, topic := range topics {
		pattern, err := regexp.Compile("(?i)" + regexp.QuoteMeta(topic) + `.*\.gmi$`)
		if err != nil {
			return "", err
		}
		for _, name := range names {
			if !pattern.MatchString(name) || strings.Contains(name, "DRAFT") {
				continue
			}
			lines = append(lines, indexLine(dir, name, name == current))
		}
	}
	lines, err := s.sorted(lines, reverse)
	if err != nil {
		return "", err
	}
	var sb strings.Builder
	for _, line := range slices.Compact(lines) {
		sb.WriteString(line + "\n")
	}
	return sb.String(), nil
}

func indexLine(dir, name string, isCurrent bool) string {
	// Prefer the title of the template, as the .gmi may not be regenerated yet
	titleFile := dir + "/" + name
	if isFile(titleFile + ".tpl") {
		titleFile += ".tpl"
	}
	suffix := ""
	if isCurrent {
		suffix = " (You are currently reading this)"
	}
	return fmt.Sprintf("=> ./%s %s %s%s", name, fileDate(name), title(titleFile), suffix)
}

// fileDate returns the date a file name begins with.
func fileDate(name string) string {
	fields := strings.Split(name, "-")
	return strings.Join(fields[:min(len(fields), 3)], "-")
}

// title returns the first heading of a Gemtext file.
func title(path string) string {
	data, err := os.ReadFile(path)
	if err != nil {
		return ""
	}
	return titleOf(string(data))
}

// titleOf replaces double quotes, as titles are used for HTML attributes.
func titleOf(gemtext string) string {
	for _, line := range render.Lines(gemtext) {
		if text, ok := strings.CutPrefix(line, "# "); ok {
			return strings.ReplaceAll(text, `"`, "'")
		}
	}
	return ""
}

// suggestTOC suggests a table of contents when there are many sections.
func (s *Site) suggestTOC() {
	for _, path := range withSuffix(walk(s.path("gemtext")), ".gmi") {
		if tpl, err := os.ReadFile(path + ".tpl"); err == nil &&
			strings.Contains(string(tpl), "<< template::inline::toc") {
			continue
		}
		data, err := os.ReadFile(path)
		if err != nil {
			continue
		}
		sections := 0
		outsideFences(string(data), func(line string) string {
			if headingLevel(line) > 0 {
				sections++
			}
			return line
		})
		if sections >= 7 {
			fmt.Printf("%s with %d sections and no ToC - consider adding template::inline::toc!\n", path, sections)
		}
	}
}
