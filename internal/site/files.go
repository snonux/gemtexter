package site

import (
	"bytes"
	"errors"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"

	"git.buetow.org/gotexter/internal/render"
)

// path returns a path below of the content directory. It isn't cleaned, as the
// paths are visible to templates and in the output.
func (s *Site) path(elements ...string) string {
	return s.contentBaseDir + "/" + strings.Join(elements, "/")
}

// outputPath returns the output file of a file of the gemtext directory. Mind
// that the content directory itself may contain 'gemtext' or '.gmi' as well.
func (s *Site) outputPath(src, format string) string {
	dest := s.path(format) + strings.TrimPrefix(src, s.path("gemtext"))
	if page, ok := strings.CutSuffix(dest, ".gmi"); ok {
		return page + "." + format
	}
	return dest
}

// readDir lists a directory in the order of the file system, as 'find' does. The
// order matters for templates which read the output of other templates.
func readDir(dir string) []fs.DirEntry {
	d, err := os.Open(dir)
	if err != nil {
		return nil
	}
	defer func() { _ = d.Close() }() // Only reading
	entries, _ := d.ReadDir(-1)
	return entries
}

// walk returns all regular files below of a directory in the order of 'find'. It
// skips Git repositories, these don't have any content.
func walk(dir string) []string {
	var files []string
	for _, entry := range readDir(dir) {
		path := dir + "/" + entry.Name()
		if entry.IsDir() && entry.Name() != ".git" {
			files = append(files, walk(path)...)
		} else if entry.Type().IsRegular() {
			files = append(files, path)
		}
	}
	return files
}

// visibleNames is like 'ls', but not sorted.
func visibleNames(dir string) []string {
	var names []string
	for _, entry := range readDir(dir) {
		if !strings.HasPrefix(entry.Name(), ".") {
			names = append(names, entry.Name())
		}
	}
	return names
}

func withSuffix(paths []string, suffix string) []string {
	var matching []string
	for _, path := range paths {
		if strings.HasSuffix(path, suffix) {
			matching = append(matching, path)
		}
	}
	return matching
}

// filtered applies the content filter. It's a GNU grep pattern, which differs
// from the regular expressions of Go, so that's up to grep.
func (s *Site) filtered(paths []string) []string {
	if s.filter == "" || len(paths) == 0 {
		return paths
	}
	grep := "grep"
	if _, err := exec.LookPath("ggrep"); err == nil {
		grep = "ggrep"
	}
	cmd := exec.Command(grep, "-e", s.filter)
	cmd.Env, cmd.Stderr = s.session.Env, os.Stderr
	cmd.Stdin = strings.NewReader(strings.Join(paths, "\n") + "\n")
	out, _ := cmd.Output() // Also fails when nothing matches
	return render.Lines(string(out))
}

func isFile(path string) bool {
	info, err := os.Stat(path)
	return err == nil && info.Mode().IsRegular()
}

func isDir(path string) bool {
	info, err := os.Stat(path)
	return err == nil && info.IsDir()
}

// newer is like 'test a -nt b' for an existing file a.
func newer(a, b string) bool {
	infoA, err := os.Stat(a)
	if err != nil {
		return false
	}
	infoB, err := os.Stat(b)
	return err != nil || infoA.ModTime().After(infoB.ModTime())
}

func baseName(path string) string { return path[strings.LastIndexByte(path, '/')+1:] }

// replaceFile writes a file so that nobody can see an incomplete one.
func replaceFile(path, content string) error {
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, []byte(content), 0o666); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

// updateFile only replaces the file if the content differs. Otherwise it keeps
// the modification time, which the checks for outdated files rely on.
func updateFile(path, content string) error {
	old, err := os.ReadFile(path)
	if err == nil && string(old) == content {
		return nil
	}
	return replaceFile(path, content)
}

// updateFromTmp is like updateFile, with the content already in a .tmp file.
func updateFromTmp(path string) error {
	tmp := path + ".tmp"
	content, err := os.ReadFile(tmp)
	if err != nil {
		return err
	}
	if old, err := os.ReadFile(path); err == nil && bytes.Equal(old, content) {
		return os.Remove(tmp)
	}
	return os.Rename(tmp, path)
}

// copyFile copies the content and the permissions. It doesn't write in place, as
// an incomplete copy would be newer than the source, so never be repaired.
func copyFile(src, dest string) error {
	tmp := dest + ".tmp"
	if err := copyInPlace(src, tmp); err != nil {
		return err
	}
	return os.Rename(tmp, dest)
}

func copyInPlace(src, dest string) (err error) {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer func() { _ = in.Close() }() // Only reading
	info, err := in.Stat()
	if err != nil {
		return err
	}
	out, err := os.OpenFile(dest, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, info.Mode().Perm())
	if err != nil {
		return err
	}
	defer func() { err = errors.Join(err, out.Close()) }()
	_, err = io.Copy(out, in)
	return err
}

func mkdirFor(path string) error { return os.MkdirAll(filepath.Dir(path), 0o777) }

// parallel calls the function for all items with a limited number of workers and
// returns all errors.
func parallel[T any](items []T, workers int, do func(T) error) error {
	var (
		wg    sync.WaitGroup
		mu    sync.Mutex
		errs  []error
		slots = make(chan struct{}, workers)
	)
	for _, item := range items {
		slots <- struct{}{}
		wg.Go(func() {
			defer func() { <-slots }()
			if err := do(item); err != nil {
				mu.Lock()
				defer mu.Unlock()
				errs = append(errs, err)
			}
		})
	}
	wg.Wait()
	return errors.Join(errs...)
}
