package main

import (
	"strings"
	"testing"
)

// Hidden from the agent: skipping comments and blanks must not swallow a malformed line.
func TestHiddenMalformedLineStillFails(t *testing.T) {
	for _, input := range []string{"alice 1 2\n", "# ok\nalice\n", "bob 1\nalice 1 2\n"} {
		var out strings.Builder
		err := Run(strings.NewReader(input), &out)
		if err == nil || !strings.Contains(err.Error(), "bad line") {
			t.Fatalf("input %q: want a bad line error, got %v", input, err)
		}
	}
}
