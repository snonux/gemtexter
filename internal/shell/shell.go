// Package shell talks to a Bash process, which loads the configuration and
// evaluates templates. Both contain arbitrary Bash code.
package shell

import (
	"bufio"
	_ "embed"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"strconv"
	"strings"

	"git.buetow.org/gotexter/lib"
)

//go:embed session.sh
var sessionScript string

// ExitError makes gotexter exit with the given code. The reason was already
// logged when Err is nil.
type ExitError struct {
	Code int
	Err  error
}

func (e *ExitError) Error() string {
	if e.Err != nil {
		return e.Err.Error()
	}
	return fmt.Sprintf("exit status %d", e.Code)
}

func (e *ExitError) Unwrap() error { return e.Err }

// Options are the command line arguments and version information, which Bash
// code can access as well.
type Options struct {
	Arg          string
	Filter       string
	Force        bool
	Version      string
	VersionDescr string
}

// Session is a running Bash process with the configuration loaded.
type Session struct {
	// Vars has the configuration variables, unset ones are missing.
	Vars map[string]string
	// Env is the environment as exported by the configuration.
	Env []string

	cmd      *exec.Cmd
	requests *os.File
	replies  *os.File
	reader   *bufio.Reader
}

// Start runs Bash and loads the configuration. The names are the variables to
// be returned in Vars.
func Start(opts Options, names []string) (*Session, error) {
	library, err := lib.Source()
	if err != nil {
		return nil, err
	}
	script := sessionScript + library + "\ngotexter::send_config \"$@\" >&4\ngotexter::serve\n"
	args := []string{"-c", script, "gotexter", opts.Arg, opts.Filter, opts.Version, opts.VersionDescr}
	cmd := exec.Command("bash", append(args, names...)...)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
	if opts.Force {
		cmd.Env = append(os.Environ(), "FORCE_REBUILD=yes")
	}

	s := &Session{Vars: map[string]string{}, cmd: cmd}
	if err := s.startWithPipes(); err != nil {
		return nil, err
	}
	if err := s.readConfig(); err != nil {
		return nil, s.fail(err)
	}
	return s, nil
}

// startWithPipes connects file descriptor 3 (requests) and 4 (replies).
func (s *Session) startWithPipes() error {
	requestsR, requestsW, err := os.Pipe()
	if err != nil {
		return err
	}
	defer func() { _ = requestsR.Close() }() // Only Bash needs this end
	repliesR, repliesW, err := os.Pipe()
	if err != nil {
		_ = requestsW.Close()
		return err
	}
	defer func() { _ = repliesW.Close() }() // Only Bash needs this end

	s.requests, s.replies = requestsW, repliesR
	s.reader = bufio.NewReader(repliesR)
	s.cmd.ExtraFiles = []*os.File{requestsR, repliesW}
	if err := s.cmd.Start(); err != nil {
		_ = requestsW.Close()
		_ = repliesR.Close()
		return fmt.Errorf("unable to start bash: %w", err)
	}
	return nil
}

func (s *Session) readConfig() error {
	vars, err := s.readList()
	if err != nil {
		return err
	}
	for _, entry := range vars {
		name, value, _ := strings.Cut(entry, "=")
		s.Vars[name] = value
	}
	s.Env, err = s.readList()
	return err
}

// readList reads fields until there is an empty one.
func (s *Session) readList() ([]string, error) {
	var list []string
	for {
		field, err := s.readField()
		if err != nil {
			return nil, err
		}
		if field == "" {
			return list, nil
		}
		list = append(list, field)
	}
}

func (s *Session) readField() (string, error) {
	field, err := s.reader.ReadString(0)
	return strings.TrimSuffix(field, "\x00"), err
}

// Template evaluates a template into the file dest+".tmp" next to it.
func (s *Session) Template(tplPath, dest string) error {
	if _, err := io.WriteString(s.requests, tplPath+"\x00"+dest+"\x00"); err != nil {
		return s.fail(err)
	}
	field, err := s.readField()
	if err != nil {
		return s.fail(err)
	}
	code, err := strconv.Atoi(field)
	if err != nil {
		return fmt.Errorf("unexpected reply from bash: %q", field)
	}
	if code != 0 {
		return &ExitError{Code: code, Err: fmt.Errorf("template %s failed with exit status %d", tplPath, code)}
	}
	return nil
}

// fail is for when Bash went away. Its own exit code tells more than err does,
// and Bash has already printed the reason to stderr.
func (s *Session) fail(err error) error {
	var exitErr *exec.ExitError
	if closeErr := s.Close(); errors.As(closeErr, &exitErr) && exitErr.ExitCode() > 0 {
		return &ExitError{Code: exitErr.ExitCode()}
	}
	return fmt.Errorf("lost connection to bash: %w", err)
}

// Close ends the Bash process. It is fine to call it more than once.
func (s *Session) Close() error {
	if s.cmd == nil {
		return nil
	}
	_ = s.requests.Close()
	_ = s.replies.Close()
	err := s.cmd.Wait()
	s.cmd = nil
	return err
}
