// Package logx writes log lines in the format of the Bash version:
// LEVEL|timestamp|pid|callee|message
package logx

import (
	"fmt"
	"os"
	"strings"
	"sync"
	"time"
)

// Logger writes to stderr. The zero value is ready to use.
type Logger struct {
	mu      sync.Mutex
	Verbose bool
}

// Info logs something the user normally wants to see.
func (l *Logger) Info(callee, format string, args ...any) { l.log("INFO", callee, format, args...) }

// Warn logs something odd which doesn't stop the run.
func (l *Logger) Warn(callee, format string, args ...any) { l.log("WARN", callee, format, args...) }

// Error logs a failure. Whether the run stops is up to the caller.
func (l *Logger) Error(callee, format string, args ...any) { l.log("ERROR", callee, format, args...) }

// Debug logs only when LOG_VERBOSE is set.
func (l *Logger) Debug(callee, format string, args ...any) {
	if l.Verbose {
		l.log("VERBOSE", callee, format, args...)
	}
}

func (l *Logger) log(level, callee, format string, args ...any) {
	stamp := time.Now().Format("20060102-150405")
	msg := fmt.Sprintf(format, args...)
	var sb strings.Builder
	for line := range strings.SplitSeq(msg, "\n") {
		fmt.Fprintf(&sb, "%s|%s|%d|%s|%s\n", level, stamp, os.Getpid(), callee, line)
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	fmt.Fprint(os.Stderr, sb.String())
}
