#!/usr/bin/env bash
# Counts the lines of tracked text files that `git blame` credits to an author,
# file by file, in three kinds:
#
#   substantive  what the author wrote, and what this counts toward zero
#   idiom        a line someone else in the repository also wrote, word for
#                word, on their own: `var body: some View {`, a `.frame(…)`
#                every view uses. Blame gives such a line to whoever typed it
#                first; it is not anyone's expression.
#   config       YAML, JSON, plists and git's lists: fixed keys and values.
#
# Blank lines, lone brackets, imports, shebangs, lines that are only an HTML
# tag and Markdown's rules, fences and table borders are not counted at all.
# Comments are: they are written like any other line.
#
# Blame looks for copies in every commit (-C -C -C), so a line carried into a
# new file later still counts; it takes a few minutes.
#
#   scripts/notch/lines-by-author.sh <email-regex> [rev]
#
# Exits 1 while any substantive line is left, so it can gate a branch.
set -euo pipefail

pattern=${1:?usage: lines-by-author.sh <email-regex> [rev]}
rev=${2:-HEAD}
cd "$(git rev-parse --show-toplevel)"

# One row per counted line: file, whether the author matches, kind, the line.
git ls-tree -r --name-only "$rev" \
  | grep -vE '\.(png|wav|gif|mp4|jpg|mov|pdf|icns)$|^\.orc/' \
  | while IFS= read -r f; do
      git blame -w -M -C -C -C --line-porcelain "$rev" -- "$f" 2>/dev/null \
        | awk -v f="$f" -v pat="$pattern" '
            /^author-mail / { mail = $2 }
            /^\t/ {
              line = substr($0, 2); gsub(/^[ \t]+|[ \t]+$/, "", line); gsub(/[ \t]+/, " ", line)
              if (line == "" || line ~ /^[][{}(),;]+$/ || line ~ /^[-|:=*` ]+[a-z]*$/ ||
                  line ~ /^import / || line ~ /^@[A-Za-z]+$/ || line ~ /^#!/ || line == "set -euo pipefail" ||
                  line ~ /^<\/?[a-z]+( [a-z-]+="[^"]*")*>$/) next
              config = (f ~ /\.(ya?ml|json|plist|entitlements)$/ || f ~ /(^|\/)\.git(ignore|attributes)$/)
              print f "\t" (mail ~ pat) "\t" (config ? "config" : "code") "\t" line
            }'
    done \
  | awk -F'\t' '
      { file[NR] = $1; theirs[NR] = $2; kind[NR] = $3; text[NR] = $4
        if (!$2) others[$4] = 1 }
      END {
        for (i = 1; i <= NR; i++) {
          if (!theirs[i]) continue
          f = file[i]; all[f]++; total++
          if (kind[i] == "config") { conf[f]++; config++ }
          else if (text[i] in others) { idiom++ }
          else { real[f]++; subst++ }
        }
        for (f in all) if (real[f]) printf "%6d %6d  %s\n", real[f], all[f], f | "sort -rn"
        close("sort -rn")
        for (f in all) if (conf[f]) printf "config %6d  %s\n", conf[f], f | "sort -k2 -rn"
        close("sort -k2 -rn")
        printf "substantive %d, idiom %d, config %d, all %d\n", subst, idiom, config, total
        exit (subst > 0)
      }'
