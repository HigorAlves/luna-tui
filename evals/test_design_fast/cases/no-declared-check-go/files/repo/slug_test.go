package slug

import "testing"

func TestSlugSimple(t *testing.T) {
	if got := Slug("Hello World"); got != "hello-world" {
		t.Fatalf("got %q", got)
	}
}
