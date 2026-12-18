package slug

import "strings"

// Slug makes a lower-case name for a URL from a title.
func Slug(title string) string {
	out := strings.ToLower(strings.TrimSpace(title))
	return strings.ReplaceAll(out, " ", "-")
}
