package site

import (
	"os"
	"strings"
)

// theme installs the style sheets, fonts and the script of the HTML theme.
func (s *Site) theme() error {
	dir := s.path("html")
	s.log.Info("html::theme", "Installing theme %s", s.themeDir)
	if err := os.MkdirAll(dir, 0o777); err != nil {
		return err
	}
	if err := s.styles(dir); err != nil {
		return err
	}

	s.log.Info("html::theme::webfonts", "Installing theme webfonts")
	heading := s.fontHeading
	if !isFile(heading) {
		heading = s.fontText
	}
	for _, font := range [][2]string{
		{s.fontText, "text.ttf"}, {heading, "heading.ttf"}, {s.fontCode, "code.ttf"},
		{s.fontHandnotes, "handnotes.ttf"}, {s.fontTypewriter, "typewriter.ttf"},
	} {
		if err := copyIfExists(font[0], dir+"/"+font[1]); err != nil {
			return err
		}
	}

	s.log.Info("html::theme::scripts", "Installing theme JavaScript files")
	return copyIfExists(s.script, dir+"/"+baseName(s.script))
}

// styles installs the style sheet and one override per section. The latter is
// empty when the theme doesn't have any for the section.
func (s *Site) styles(dir string) error {
	s.log.Info("html::theme::styles", "Installing theme CSS files")
	if err := copyFile(s.css, dir+"/"+baseName(s.css)); err != nil {
		return err
	}
	for _, entry := range readDir(dir) {
		if !entry.IsDir() || strings.Contains(entry.Name(), ".git") {
			continue
		}
		override := s.themeDir + "/style-" + entry.Name() + "-override.css"
		dest := dir + "/" + entry.Name() + "/style-override.css"
		if isFile(override) {
			if err := copyFile(override, dest); err != nil {
				return err
			}
		} else if err := os.WriteFile(dest, nil, 0o666); err != nil {
			return err
		}
	}
	return nil
}

func copyIfExists(src, dest string) error {
	if !isFile(src) {
		return nil
	}
	return copyFile(src, dest)
}
