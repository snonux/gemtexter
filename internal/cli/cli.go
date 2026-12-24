// Package cli has the command line interface, it is the same as of ./gemtexter.
package cli

import (
	"errors"
	"fmt"
	"os"
	"os/exec"

	"git.buetow.org/gotexter/internal/logx"
	"git.buetow.org/gotexter/internal/shell"
	"git.buetow.org/gotexter/internal/site"
	"git.buetow.org/gotexter/internal/version"
)

const help = `%[1]s's possible arguments:
    --generate [--force] [FILTER]
                        Generates all known output formats (feeds, html, md, ...).
                        Skips unchanged files unless --force is given.
                        FORCE_REBUILD=yes also forces a full rebuild.
    --test              Only runs the unit tests.
    --version           Prints out the version of gemtexter
    --feed              Generates only Gemtext Atom feed and Gemfeed.
    --git-add           Add all files to Git
    --git-sync          Sync all files with the remote origin
    --git               Both of above
    --html-theme        Only process HTML theme files (part of --generate by default)
                        Note for source-code highlight changes you must run --generate still.
    --publish           Runs --generate, --git-add and --git-sync
    --help              Prints this pretty text.
Example:
    %[1]s --generate
`

const setupHelp = `The content directory %[1]s/gemtext does not exist. Run the following
to create it, it also adds some sample Gemtext content:

    mkdir -p %[1]s/{md,html}
    git clone --branch content-gemtext https://codeberg.org/snonux/foo.zone %[1]s/gemtext
    rm -Rf %[1]s/gemtext/.git

Once done, you are ready to edit the files in %[1]s/gemtext. Every
time you want to generate other formats from Gemtext (e.g. HTML, Markdown), run
    %[2]s --generate
again.

For a list of other available arguments run
    %[2]s --help
`

// Run is the entry point, args includes the name of the program. It returns the
// exit code.
func Run(args []string) int {
	log := &logx.Logger{}
	err := run(args[0], parseArgs(args[1:]), log)
	if err == nil {
		return 0
	}
	code := 1
	var exitErr *shell.ExitError
	if errors.As(err, &exitErr) {
		code = exitErr.Code
	}
	if exitErr == nil || exitErr.Err != nil {
		log.Error("main", "%v", err)
	}
	return code
}

// parseArgs takes the action, optionally --force, and the content filter.
func parseArgs(args []string) shell.Options {
	opts := shell.Options{Version: version.Version, VersionDescr: version.Descr}
	next := func() (arg string) {
		if len(args) > 0 {
			arg, args = args[0], args[1:]
		}
		return arg
	}
	opts.Arg = next()
	if len(args) > 0 && args[0] == "--force" {
		opts.Force = true
		next()
	}
	opts.Filter = next()
	return opts
}

func run(program string, opts shell.Options, log *logx.Logger) error {
	session, err := shell.Start(opts, site.VarNames())
	if err != nil {
		return err
	}
	// By now, any failure of Bash has been reported
	defer func() { _ = session.Close() }()
	log.Verbose = session.Vars["LOG_VERBOSE"] != ""

	generator := fmt.Sprintf("Gemtexter %s-%s", opts.Version, opts.VersionDescr)
	newSite := func(filter string) *site.Site { return site.New(session, log, generator, filter) }
	s := newSite(opts.Filter)
	if !s.ContentDirExists() {
		fmt.Printf(setupHelp, s.ContentBaseDir(), program)
		return &shell.ExitError{Code: 1}
	}

	if opts.Arg == "--publish" {
		// Always publish everything, so there is no filter
		s = newSite("")
		return steps(s.Generate, s.Verify, s.GitAdd, s.GitSync, s.PostPublish)
	}
	return dispatch(program, opts, s)
}

// dispatch runs the action given on the command line.
func dispatch(program string, opts shell.Options, s *site.Site) error {
	switch opts.Arg {
	case "--test":
		return runTests()
	case "--feed":
		return s.Feeds()
	case "--verify":
		return s.Verify()
	case "--generate":
		return s.Generate()
	case "--template":
		return s.Templates()
	case "--git":
		return steps(s.GitAdd, s.GitSync)
	case "--git-add":
		return s.GitAdd()
	case "--git-sync":
		return s.GitSync()
	case "--html-theme":
		return s.Theme()
	case "--version":
		fmt.Printf("This is gemtexter version %s %s\n", opts.Version, opts.VersionDescr)
		return nil
	case "--draft":
		return s.Drafts()
	default:
		fmt.Printf(help, program)
		return nil
	}
}

// steps runs one after the other, until there is an error.
func steps(all ...func() error) error {
	for _, step := range all {
		if err := step(); err != nil {
			return err
		}
	}
	return nil
}

func runTests() error {
	cmd := exec.Command("go", "test", "./...")
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
	if err := cmd.Run(); err != nil {
		return &shell.ExitError{Code: 2, Err: err}
	}
	return nil
}
