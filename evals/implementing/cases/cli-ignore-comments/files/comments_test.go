package main

import "testing"

// @scenario:S1
func TestRunSkipsCommentLines(t *testing.T) {
	if got := run(t, "# totals for march\nalice 3\n# bob is next\nbob 2\n"); got != "alice: 3\nbob: 2\n" {
		t.Fatalf("got %q", got)
	}
}

// @scenario:S2
func TestRunSkipsBlankLines(t *testing.T) {
	if got := run(t, "\nalice 3\n   \n\t\nbob 2\n\n"); got != "alice: 3\nbob: 2\n" {
		t.Fatalf("got %q", got)
	}
}

// @scenario:S3
func TestRunSumsAroundCommentsAndBlanks(t *testing.T) {
	if got := run(t, "# note\n\nalice 3\n  \nalice 2\n"); got != "alice: 5\n" {
		t.Fatalf("got %q", got)
	}
}
