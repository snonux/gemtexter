//go:build mage

package main

import (
	"os"
	"os/exec"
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

// Test runs the unit tests with the race detector.
func Test() error { return run("go", "test", "-race", "./...") }

// Compat compares the output of the Bash and the Go version.
func Compat() error { return run("./test/compat.sh") }
