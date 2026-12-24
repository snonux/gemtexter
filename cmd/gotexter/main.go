// gotexter is the Go version of the Gemtexter static site generator. It takes the
// same arguments and configuration, and generates the same output.
package main

import (
	"os"

	"git.buetow.org/gotexter/internal/cli"
)

func main() {
	os.Exit(cli.Run(os.Args))
}
