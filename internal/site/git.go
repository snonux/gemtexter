package site

import (
	"fmt"
	"os"
	"os/exec"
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

func (s *Site) git(dir string, args ...string) error {
	cmd := exec.Command("git", args...)
	cmd.Dir, cmd.Env = dir, s.session.Env
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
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
		if err := s.gitCommit(dir, message+" for "+baseName(dir)); err != nil {
			return err
		}
	}
	return nil
}

func (s *Site) gitCommit(dir, message string) error {
	// Leave out .gitignore, .gitmodules and so on, also in sub-directories
	if err := s.git(dir, "add", ".", ":(exclude,glob)**/.git*", ":(exclude,glob)**/.git*/**"); err != nil {
		return err
	}
	cmd := exec.Command("git", "status", "--porcelain", "--untracked-files=no")
	cmd.Dir, cmd.Env, cmd.Stderr = dir, s.session.Env, os.Stderr
	changes, err := cmd.Output()
	if err != nil {
		return commandError(err)
	}
	if len(changes) == 0 {
		s.log.Info("git::_add_all", "Nothing new to be added")
		return nil
	}
	return s.git(dir, "commit", "-a", "-m", message)
}

// GitSync synchronizes all content repositories with their remotes.
func (s *Site) GitSync() error {
	for _, dir := range s.gitDirs() {
		s.log.Info("git::sync_all", "Synchronizing content from %s with remote git", dir)
		for _, action := range []string{"pull", "push", "status"} {
			if err := s.git(dir, action); err != nil {
				return fmt.Errorf("git %s in %s: %w", action, dir, err)
			}
		}
	}
	return nil
}
