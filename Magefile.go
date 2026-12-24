//go:build mage

package main

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
)

// Default target to run when none is specified.
var Default = Build

func run(name string, args ...string) error {
	cmd := exec.Command(name, args...)
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
	return cmd.Run()
}

// Build builds the gotexter binary.
func Build() error { return run("go", "build", "-o", "gotexter", "./cmd/gotexter") }

// Install builds the binary and copies it to GOPATH/bin. It still needs to be run
// in the directory of this repository, because of the configuration and themes.
func Install() error {
	if err := Build(); err != nil {
		return err
	}
	gopath := os.Getenv("GOPATH")
	if gopath == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return fmt.Errorf("unable to find the home directory: %w", err)
		}
		gopath = filepath.Join(home, "go")
	}
	bin := filepath.Join(gopath, "bin")
	if err := os.MkdirAll(bin, 0o755); err != nil {
		return err
	}
	return run("cp", "-v", "gotexter", bin)
}

// Test runs the unit tests with the race detector.
func Test() error { return run("go", "test", "-race", "./...") }

// Compat compares the output of the Bash and the Go version.
func Compat() error { return run("./test/compat.sh") }
