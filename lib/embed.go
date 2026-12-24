// Package lib embeds the Bash library, so that gotexter can evaluate templates
// with exactly the same functions the Bash version of Gemtexter uses.
package lib

import (
	"embed"
	"io/fs"
	"strings"
)

//go:embed *.source.sh
var files embed.FS

// Source returns all Bash library files concatenated into one script. The files
// only define functions, so their order does not matter.
func Source() (string, error) {
	names, err := fs.Glob(files, "*.source.sh")
	if err != nil {
		return "", err
	}
	var sb strings.Builder
	for _, name := range names {
		data, err := files.ReadFile(name)
		if err != nil {
			return "", err
		}
		sb.Write(data)
		sb.WriteByte('\n')
	}
	return sb.String(), nil
}
