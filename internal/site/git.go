package site

import (
	"fmt"
	"os"
	"os/exec"
	"strings"
)

// gitDirs returns the content directories which are Git repositories.
func (s *Site) gitDirs() []string {
	var dirs []string
	for _, entry := range readDir(s.contentBaseDir) {
		if path := s.path(entry.Name()); entry.IsDir() && isDir(path+"/.git") {
			dirs = append(dirs, path)
		}
	}
	return dirs
}

func (s *Site) git(dir, stdin string, args ...string) error {
	cmd := exec.Command("git", args...)
	cmd.Dir, cmd.Env = dir, s.session.Env
	cmd.Stdin, cmd.Stdout, cmd.Stderr = strings.NewReader(stdin), os.Stdout, os.Stderr
	return commandError(cmd.Run())
}

// GitAdd commits all the content, there is one repository per format.
func (s *Site) GitAdd() error {
	message := s.gitCommitMessage
	if message == "" {
		message = "Update content"
	}
	for _, dir := range s.gitDirs() {
		s.log.Info("git::add_all", "Adding content from %s to git", dir)
		if err := s.gitAddFiles(dir); err != nil {
			return err
		}
		if err := s.git(dir, "", "commit", "-a", "-m", message+" for "+baseName(dir)); err != nil {
			s.log.Info("git::_add_all", "Nothing new to be added")
		}
	}
	return nil
}

// gitAddFiles leaves out all files with a path component beginning with '.git'.
func (s *Site) gitAddFiles(dir string) error {
	var files strings.Builder
	for _, path := range walk(dir) {
		name := strings.TrimPrefix(path, dir)
		if !strings.Contains(name, "/.git") {
			files.WriteString("." + name + "\x00")
		}
	}
	if files.Len() == 0 {
		return nil
	}
	return s.git(dir, files.String(), "add", "--pathspec-from-file=-", "--pathspec-file-nul")
}

// GitSync synchronizes all content repositories with their remotes.
func (s *Site) GitSync() error {
	for _, dir := range s.gitDirs() {
		s.log.Info("git::sync_all", "Synchronizing content from %s with remote git", dir)
		for _, action := range []string{"pull", "push", "status"} {
			if err := s.git(dir, "", action); err != nil {
				return fmt.Errorf("git %s in %s: %w", action, dir, err)
			}
		}
	}
	return nil
}
