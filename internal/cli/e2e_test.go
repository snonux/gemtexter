package cli

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

// These tests run the whole program on a copy of the fixture site and look at
// the resulting files. test/compat.sh only makes sure that both versions do the
// same, but it can't tell whether that's right.
//
// With GEMTEXTER_TEST_BASH=1 they test the Bash version instead.

const (
	repoDir   = "../.."
	content   = "../md.gemtext.github.io" // Of the fixture's gemtexter.conf
	quirks    = "gemfeed/2022-02-02-gemtext-quirks"
	themePart = "extras/html/themes/focused-mono/header.html.part"
)

// generated changes into a program directory next to an already generated site.
func generated(t *testing.T) {
	t.Helper()
	base := t.TempDir()
	program := filepath.Join(base, "gemtexter")
	copies := map[string]string{
		"test/fixture/gemtext":            filepath.Join(base, "md.gemtext.github.io/gemtext"),
		"lib":                             program + "/lib",
		"extras/html/themes/focused-mono": program + "/extras/html/themes/focused-mono",
	}
	for src, dest := range copies {
		must(t, os.CopyFS(dest, os.DirFS(filepath.Join(repoDir, src))))
	}
	for _, src := range []string{"gemtexter", "test/fixture/gemtexter.conf"} {
		data, err := os.ReadFile(filepath.Join(repoDir, src))
		must(t, err)
		must(t, os.WriteFile(filepath.Join(program, filepath.Base(src)), data, 0o755))
	}
	for _, format := range []string{"html", "md"} {
		must(t, os.MkdirAll(filepath.Join(base, "md.gemtext.github.io", format), 0o777))
	}

	for _, name := range []string{"CONFIG_FILE_PATH", "FORCE_REBUILD", "GIT_COMMIT_MESSAGE", "TEST_THEME"} {
		t.Setenv(name, "")
	}
	t.Setenv("HOME", base) // There may be a ~/.config/gemtexter.conf
	t.Setenv("GIT_CONFIG_NOSYSTEM", "1")
	for _, who := range []string{"AUTHOR", "COMMITTER"} {
		t.Setenv("GIT_"+who+"_NAME", "Test")
		t.Setenv("GIT_"+who+"_EMAIL", "test@example.org")
	}
	t.Chdir(program)
	expectCode(t, 0, "--generate")
}

func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func execute(t *testing.T, args ...string) int {
	t.Helper()
	if os.Getenv("GEMTEXTER_TEST_BASH") == "" {
		return Run(append([]string{"./gotexter"}, args...))
	}
	cmd := exec.Command("./gemtexter", args...)
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
	err := cmd.Run()
	var exitErr *exec.ExitError
	if err != nil && !errors.As(err, &exitErr) {
		t.Fatal(err)
	}
	return cmd.ProcessState.ExitCode()
}

func expectCode(t *testing.T, expected int, args ...string) {
	t.Helper()
	if code := execute(t, args...); code != expected {
		t.Fatalf("expected exit code %d of %v, but got %d", expected, args, code)
	}
}

func expectFailure(t *testing.T, args ...string) {
	t.Helper()
	if execute(t, args...) == 0 {
		t.Errorf("expected %v to fail", args)
	}
}

func read(t *testing.T, name string) string {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(content, name))
	must(t, err)
	return string(data)
}

func expectContains(t *testing.T, name string, expected ...string) {
	t.Helper()
	text := read(t, name)
	for _, s := range expected {
		if !strings.Contains(text, s) {
			t.Errorf("expected %s to contain %q", name, s)
		}
	}
}

func exists(name string) bool {
	_, err := os.Stat(filepath.Join(content, name))
	return err == nil
}

func appendTo(t *testing.T, path, text string) {
	t.Helper()
	f, err := os.OpenFile(path, os.O_APPEND|os.O_WRONLY, 0)
	must(t, err)
	_, err = f.WriteString(text)
	must(t, errors.Join(err, f.Close()))
}

func modTime(t *testing.T, name string) time.Time {
	t.Helper()
	info, err := os.Stat(filepath.Join(content, name))
	must(t, err)
	return info.ModTime()
}

func git(t *testing.T, args ...string) string {
	t.Helper()
	cmd := exec.Command("git", append([]string{"-C", content + "/gemtext"}, args...)...)
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("git %v: %v: %s", args, err, out)
	}
	return string(out)
}

func TestGenerate(t *testing.T) {
	generated(t)
	expectContains(t, "html/index.html",
		"<title>The `Fixture` &amp; &lt;friends&gt;</title>",
		"<link rel=\"stylesheet\" href=\"style.css\" />",
		"<a class='textlink' href='./"+quirks+".html'>2022-02-02 - Gemtext Quirks</a>",
		"<span>directly after the list</span>")
	expectContains(t, "html/about/deep/nested page.html", `href="../../style.css"`)
	expectContains(t, "md/"+quirks+".md", "[Me](https://fosstodon.org/@fixture)  ")
	expectContains(t, "gemtext/gemfeed/2021-05-01-bash-golf-part-10.gmi",
		"* item 3", "bar Some Author & Co 2021-05-01-bash-golf-part-10.gmi 1970",
		"=> ./2021-05-01-bash-golf-part-1.gmi 2021-05-01 Bash Golf Part 1\n")
	expectContains(t, "gemtext/gemfeed/2023-03-03-no-date.gmi", "\n> Published at 2")
	expectContains(t, "html/gemfeed/atom.xml", "https://fixture.example.org/"+quirks+".html")
	expectContains(t, "html/notes/index.html", "beta note")
	for _, name := range []string{"html/about/README.md", "md/about/README.md", "html/gemfeed/img/pic.gif"} {
		if !exists(name) {
			t.Errorf("%s wasn't copied", name)
		}
	}
	if strings.Contains(read(t, "gemtext/index.gmi"), "2020-01-01-old-gone") {
		t.Error("the main index still has the link to a removed post")
	}
}

func TestGenerateOnlyChanges(t *testing.T) {
	generated(t)
	unchanged, edited := "html/notes/alpha.html", "html/"+quirks+".html"
	before, editedBefore := modTime(t, unchanged), modTime(t, edited)
	appendTo(t, content+"/gemtext/"+quirks+".gmi", "\nSome new text\n")
	must(t, os.Remove(content+"/gemtext/gemfeed/2023-04-04-only-quote.gmi"))
	must(t, os.Remove(content+"/gemtext/gemfeed/img/pic.gif"))
	expectCode(t, 0, "--generate")

	expectContains(t, edited, "Some new text")
	if !modTime(t, edited).After(editedBefore) || !modTime(t, unchanged).Equal(before) {
		t.Error("expected only the edited page to be written")
	}
	for _, name := range []string{"html/gemfeed/2023-04-04-only-quote.html", "md/gemfeed/2023-04-04-only-quote.md", "html/gemfeed/img/pic.gif"} {
		if exists(name) {
			t.Errorf("%s is obsolete", name)
		}
	}
	if strings.Contains(read(t, "gemtext/gemfeed/index.gmi"), "only-quote") {
		t.Error("the removed post is still in the index")
	}

	expectCode(t, 0, "--generate", "--force", "alpha")
	if !modTime(t, unchanged).After(before) {
		t.Error("--force didn't write the page")
	}
}

func TestMissingGemtextKeepsOutput(t *testing.T) {
	generated(t)
	must(t, os.Rename(content+"/gemtext", content+"/elsewhere"))
	expectCode(t, 1, "--generate")
	if !exists("html/"+quirks+".html") || !exists("md/"+quirks+".md") {
		t.Error("the generated site was removed")
	}
}

func TestFailureIsReported(t *testing.T) {
	generated(t)
	lastGen := modTime(t, ".gemtexter.lastgen")
	// Writing the page will fail
	must(t, os.Mkdir(content+"/md/notes/alpha.md.tmp", 0o777))
	expectFailure(t, "--generate", "--force")
	if !modTime(t, ".gemtexter.lastgen").Equal(lastGen) {
		t.Error("a failed run must not count as the last generation")
	}
	must(t, os.Remove(content+"/md/notes/alpha.md.tmp"))
	expectCode(t, 0, "--generate")

	must(t, os.WriteFile(content+"/gemtext/gemfeed/2000-01-01-empty.gmi", nil, 0o666))
	expectFailure(t, "--generate")
	if !exists("html/gemfeed/2000-01-01-empty.html") {
		t.Error("a broken feed must not stop the pages from being generated")
	}
}

func TestFilterKeepsPendingRebuild(t *testing.T) {
	generated(t)
	appendTo(t, themePart, "<!-- new header -->\n")
	expectCode(t, 0, "--draft")
	expectContains(t, "html/gemfeed/DRAFT-something.html", "new header")
	expectCode(t, 0, "--generate")
	expectContains(t, "html/"+quirks+".html", "new header")
}

func TestLastGenIsStartTime(t *testing.T) {
	generated(t)
	hook := "#!/bin/sh\nsleep 0.1\necho '<!-- new header -->' >> " + themePart + "\n"
	must(t, os.WriteFile("pre_hook.sh", []byte(hook), 0o755))
	start := time.Now()
	expectCode(t, 0, "--generate")
	must(t, os.Remove("pre_hook.sh"))
	if modTime(t, ".gemtexter.lastgen").After(modTime(t, "html/style.css")) {
		t.Error("changes made while generating would be missed")
	}
	if modTime(t, ".gemtexter.lastgen").Before(start) {
		t.Error("the time of the last generation wasn't updated")
	}
}

func TestCopyIsAtomic(t *testing.T) {
	generated(t)
	const image = "html/gemfeed/img/pic.gif"
	appendTo(t, content+"/gemtext/gemfeed/img/pic.gif", "changed")
	// Copying fails half way, as there is no space for the temporary file
	must(t, os.Mkdir(filepath.Join(content, image+".tmp"), 0o777))
	before := read(t, image)
	expectFailure(t, "--generate")
	if read(t, image) != before {
		t.Error("the image was overwritten in place")
	}
	must(t, os.RemoveAll(filepath.Join(content, image+".tmp")))
	expectCode(t, 0, "--generate")
	expectContains(t, image, "changed")
}

func TestFeedNoticesEveryEdit(t *testing.T) {
	generated(t)
	path := content + "/gemtext/" + quirks + ".gmi"
	before := modTime(t, "gemtext/"+quirks+".gmi")
	text := strings.Replace(read(t, "gemtext/"+quirks+".gmi"), "leading blanks", "LEADING BLANKS", 1)
	must(t, os.WriteFile(path, []byte(text), 0o666))
	// Not even a changed modification time should be needed
	must(t, os.Chtimes(path, before, before))
	expectCode(t, 0, "--feed")
	expectContains(t, "gemtext/gemfeed/atom.xml", "LEADING BLANKS")
}

func TestGitAddSkipsIgnored(t *testing.T) {
	generated(t)
	git(t, "init", "-q")
	must(t, os.WriteFile(content+"/gemtext/.gitignore", []byte("*.txt\n"), 0o666))
	expectCode(t, 0, "--git-add")
	files := strings.Fields(git(t, "ls-files"))
	if !slices.Contains(files, quirks+".gmi") || slices.Contains(files, "about/words.txt") || slices.Contains(files, ".gitignore") {
		t.Errorf("unexpected files in git: %v", files)
	}
	must(t, os.Remove(content+"/gemtext/notes/alpha.gmi"))
	expectCode(t, 0, "--git-add")
	if strings.Contains(git(t, "ls-files"), "alpha") {
		t.Error("the removed file is still in git")
	}
	expectCode(t, 0, "--git-add") // Nothing to commit is fine
}

func TestGitCommitFailure(t *testing.T) {
	generated(t)
	git(t, "init", "-q")
	must(t, os.MkdirAll(content+"/gemtext/.git/hooks", 0o777))
	must(t, os.WriteFile(content+"/gemtext/.git/hooks/pre-commit", []byte("#!/bin/sh\nexit 1\n"), 0o755))
	expectFailure(t, "--git-add")
}

func TestOtherArguments(t *testing.T) {
	generated(t)
	appendTo(t, content+"/gemtext/notes/alpha.gmi", "new text\n")
	expectCode(t, 0, "--template")
	expectCode(t, 0, "--verify")
	expectCode(t, 0, "--version")
	expectCode(t, 0)
	if strings.Contains(read(t, "html/notes/alpha.html"), "new text") {
		t.Error("only --generate may update pages")
	}

	must(t, os.WriteFile(content+"/html/gemfeed/style-override.css", []byte("old"), 0o666))
	appendTo(t, "extras/html/themes/focused-mono/style.css", "/* new */")
	expectCode(t, 0, "--html-theme")
	expectContains(t, "html/style.css", "/* new */")
	if read(t, "html/gemfeed/style-override.css") != "" {
		t.Error("the override of the previous theme is still there")
	}

	must(t, os.WriteFile(content+"/gemtext/gemfeed/atom.xml", []byte("<broken"), 0o666))
	expectCode(t, 2, "--verify")
}
