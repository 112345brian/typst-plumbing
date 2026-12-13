#!/bin/sh
# Runs the tests from the project folder: sh tests/run.sh
cd "$(dirname "$0")/.." || exit 1
out=$(mktemp -d)
typst compile --root . tests/test.typ "$out/test.pdf" || exit 1

fail=0
# A whole document, with an import next to it and the `bold`/`italics` names.
typst compile --root . --format svg tests/fixtures/main.typ "$out/doc.svg" || fail=1
grep -q 'fill="#ff4136"' "$out/doc.svg" || { echo "piped text is not red"; fail=1; }

# `run` does the eval itself, and still finds the document's own files.
typst compile --root . --format svg tests/fixtures/run.typ "$out/run.svg" || fail=1
grep -q 'fill="#ff4136"' "$out/run.svg" || { echo "run: piped text is not red"; fail=1; }

# A plain name, for a main file at the top of the project.
project="$out/project"
mkdir -p "$project"
cp -R lib.typ src tests/fixtures/doc.typ tests/fixtures/helper.typ "$project/"
printf '#import "lib.typ": pipeset\n#pipeset("doc.typ")\n' > "$project/main.typ"
typst compile --format svg "$project/main.typ" "$out/plain.svg" || fail=1
grep -q 'fill="#ff4136"' "$out/plain.svg" || { echo "pipeset: piped text is not red"; fail=1; }

# A list of files, kept in another file and imported.
typst compile --root . --format svg tests/fixtures/book/main.typ "$out/book.svg" || fail=1
grep -q 'fill="#ff4136"' "$out/book.svg" || { echo "list: first file missing"; fail=1; }
grep -q 'fill="#0074d9"' "$out/book.svg" || { echo "list: second file missing"; fail=1; }

# Files the document includes or imports get their pipes applied too.
follow="$out/follow"
mkdir -p "$follow/parts"
cp -R lib.typ src "$follow/"
printf '#import "lib.typ": pipeset\n#pipeset("doc.typ")\n' > "$follow/main.typ"
cat > "$follow/doc.typ" <<'DOC'
#include "parts/a.typ"
#{ include "parts/block.typ" }
#import "parts/defs.typ": word, loud as shouted
#assert.eq(word, "HI")
#assert.eq(shouted("x"), "X")
#import "parts/defs.typ": *
#assert.eq(loud(word), "HI")
#assert.eq(passed-on, "P")
#import "parts/plain.typ"
#assert.eq(plain.n, 1)
DOC
printf '#include "b.typ"\n`a` |> #upper[] |> #text[fill: red]\n' > "$follow/parts/a.typ"
printf '`b` |> #upper[] |> #text[fill: blue]\n' > "$follow/parts/b.typ"
printf '`c` |> #upper[] |> #text[fill: green]\n' > "$follow/parts/block.typ"
printf '#import "more.typ": passed-on\n#let word = `hi` |> upper()\n#let loud(s) = s |> upper()\nNot shown.\n' > "$follow/parts/defs.typ"
printf '#let passed-on = `p` |> upper()\n' > "$follow/parts/more.typ"
printf '#let n = 1\n' > "$follow/parts/plain.typ"
typst compile --format svg "$follow/main.typ" "$out/follow.svg" || fail=1
for colour in ff4136 0074d9 2ecc40; do
  grep -q "fill=\"#$colour\"" "$out/follow.svg" || { echo "follow: nothing in #$colour"; fail=1; }
done

# Comments after a statement, a template in an imported file, and a long file.
printf '#include "parts/b.typ" // note\n#import "parts/defs.typ": word // note\n#import "parts/shown.typ": v /* note */\n#assert.eq(word + v, "HIV")\n' > "$follow/doc.typ"
printf '#let v = `v` |> upper()\n#let t(body) = box(stroke: 1pt, body)\n#show: t\n' > "$follow/parts/shown.typ"
typst compile --format svg "$follow/main.typ" "$out/comments.svg" || fail=1
grep -q 'fill="#0074d9"' "$out/comments.svg" || { echo "include with a comment was not followed"; fail=1; }
python3 -I -c 'print("\n\n".join("Line %d has `a` |> #upper[] in it." % i for i in range(1500)))' > "$follow/doc.typ"
start=$(date +%s)
typst compile "$follow/main.typ" "$out/long.pdf" || { echo "long file failed"; fail=1; }
[ $(($(date +%s) - start)) -le 8 ] || { echo "long file took more than 8 seconds"; fail=1; }

# Speed: a 90,000-character document, with and without pipes.
speed="$out/speed"
mkdir -p "$speed"
cp -R lib.typ src "$speed/"
printf '#import "lib.typ": pipeset\n#pipeset("doc.typ")\n' > "$speed/main.typ"
for step in '#upper[a]' '`a` |> #upper[]'; do
  python3 -I -c 'import sys; print("\n\n".join("Paragraph %d with %s and #text(red)[x] words." % (i, sys.argv[1]) for i in range(1500)))' "$step" > "$speed/doc.typ"
  python3 -I - "$speed/main.typ" "$out/speed.pdf" "$step" <<'PY' || fail=1
import subprocess, sys, time
start = time.time()
code = subprocess.run(["typst", "compile", sys.argv[1], sys.argv[2]]).returncode
took = time.time() - start
if code or took > (3 if "|>" in sys.argv[3] else 0.6):
    print("too slow: %.1f s for %s" % (took, sys.argv[3]))
    sys.exit(1)
PY
done

# No pipe of its own, but its image and included file must still be found.
cp tests/fixtures/sub/square.svg "$follow/parts/"
printf '#include "b.typ"\n' > "$follow/parts/nopipe.typ"
printf '#include "parts/nopipe.typ"\n#image("parts/square.svg", width: 1cm)\n' > "$follow/doc.typ"
typst compile --format svg "$follow/main.typ" "$out/nopipe.svg" || fail=1
grep -q 'fill="#0074d9"' "$out/nopipe.svg" || { echo "pipes not followed from a file without any"; fail=1; }

# Excluded files are left to Typst: not scanned, so their `|>` cannot error.
printf 'words |> #emph[]\n' > "$follow/parts/asis.typ"
printf '#let kept = "a |> b"\n#let odd = [words |> #emph[]]\n' > "$follow/parts/asis-defs.typ"
printf '#include "parts/asis.typ"\n#import "parts/asis-defs.typ": kept\n#include "parts/b.typ"\n' > "$follow/doc.typ"
for skip in '("parts/asis.typ", "parts/asis-defs.typ")' '(path("parts/asis.typ"), "/parts/asis-defs.typ")'; do
  printf '#import "lib.typ": pipeset\n#pipeset("doc.typ", exclude: %s)\n' "$skip" > "$follow/main.typ"
  typst compile --format svg "$follow/main.typ" "$out/excluded.svg" || { echo "exclude failed: $skip"; fail=1; }
  grep -q 'fill="#0074d9"' "$out/excluded.svg" || { echo "exclude also dropped other files: $skip"; fail=1; }
done
printf '#include "parts/asis.typ"\n' > "$follow/doc.typ"
printf '#import "lib.typ": pipeset\n#pipeset(("doc.typ",), exclude: "parts/asis.typ")\n' > "$follow/main.typ"
typst compile "$follow/main.typ" "$out/excluded.pdf" || { echo "exclude of a single name failed"; fail=1; }
printf '#import "lib.typ": pipeset\n#pipeset("doc.typ")\n' > "$follow/main.typ"

# Installed as a package, as from Typst Universe: it can only reach the
# project's files through paths the project makes.
pkg="$out/packages/preview/plumbing/0.1.0"
app="$out/app"
mkdir -p "$pkg" "$app/parts"
cp -R typst.toml lib.typ src "$pkg/"
cp tests/fixtures/sub/square.svg "$app/parts/"
printf '#import "/parts/defs.typ": word\n#import "parts/plain.typ"\n#assert.eq((word, plain.n), ("HI", 1))\n#include "parts/a.typ"\n#image("parts/square.svg", width: 1cm)\n#let held = path("parts/square.svg")\n#image(held, width: 1cm)\n`m` |> #upper[] |> #text[fill: red]\n' > "$app/doc.typ"
printf '#let word = `hi` |> upper()\n' > "$app/parts/defs.typ"
printf '#let n = 1\n' > "$app/parts/plain.typ"
printf '`a` |> #upper[] |> #text[fill: blue]\n' > "$app/parts/a.typ"
printf '#import "@preview/plumbing:0.1.0": pipeset\n#let pipeset = pipeset.with(find: p => path(p))\n#pipeset("doc.typ")\n' > "$app/main.typ"
typst compile --package-path "$out/packages" --format svg "$app/main.typ" "$out/installed.svg" || fail=1
for colour in ff4136 0074d9; do
  grep -q "fill=\"#$colour\"" "$out/installed.svg" || { echo "installed: nothing in #$colour"; fail=1; }
done
# A document that refers to no other file needs only its own path.
printf '`solo` |> #upper[]\n' > "$app/solo.typ"
printf '#import "@preview/plumbing:0.1.0": pipeset\n#pipeset(path("solo.typ"))\n' > "$app/main2.typ"
typst compile --package-path "$out/packages" "$app/main2.typ" "$out/solo.pdf" || fail=1

# follow_error "<doc.typ>" "<part of the message>"
follow_error() {
  printf '%b\n' "$1" > "$follow/doc.typ"
  msg=$(typst compile "$follow/main.typ" "$out/error.pdf" 2>&1) && { echo "no error for: $1"; fail=1; return; }
  case $msg in *"$2"*) ;; *) echo "wrong error for: $1"; echo "$msg" | head -5; fail=1 ;; esac
}
printf 'words |> #emph[]\n' > "$follow/parts/broken.typ"
printf '#include "loop.typ"\n`a` |> #emph[]\n' > "$follow/parts/loop.typ"
printf '#let v = `v` |> upper()\n#let t(body) = context body\n#show: t\n' > "$follow/parts/hidden.typ"
follow_error '#import "parts/hidden.typ": v'            'a show rule in it hides'
follow_error '#include "parts/broken.typ"'              'plumbing: parts/broken.typ, line 1'
follow_error '#include "parts/loop.typ"'                'includes itself'
follow_error '#import "parts/defs.typ"'                 'name what you import'
printf '#include "../parts/up.typ"\n`a` |> #emph[]\n' > "$follow/parts/up.typ"
follow_error '#include "parts/up.typ"'                  'plumbing: parts/up.typ includes itself'

# `exclude` names a file however the document reaches it, listed files too.
printf 'words |> #emph[]\n' > "$follow/parts/asis.typ"
printf '#include "../parts/./asis.typ"\n' > "$follow/parts/roundabout.typ"
printf '#include "parts/roundabout.typ"\n`a` |> #emph[]\n' > "$follow/doc.typ"
for call in 'pipeset("doc.typ", exclude: "./parts/asis.typ")' \
  'pipeset(("doc.typ", "parts/asis.typ"), exclude: "parts/asis.typ")'; do
  printf '#import "lib.typ": pipeset\n#%s\n' "$call" > "$follow/main.typ"
  typst compile "$follow/main.typ" "$out/excluded.pdf" || { echo "not excluded: $call"; fail=1; }
done
printf '#import "lib.typ": pipeset\n#pipeset("doc.typ")\n' > "$follow/main.typ"
follow_error '#{ import "parts/defs.typ": word }'       'top of the file'

# A file with no pipes is left to Typst, so its errors say where they are.
printf '#import "lib.typ": pipeset\n#pipeset("doc.typ")\n' > "$follow/main.typ"
follow_error 'ok\n\n#uper[a]'                            'doc.typ:3:1'
printf 'ok\n\n#uper[a]\n' > "$follow/parts/typo.typ"
follow_error '#include "parts/typo.typ"'                 'typo.typ:3:1'
# It still has what a run file has: the aliases and the variables handed over.
printf '#bold[a] #italics[b]\n#show: bold\n' > "$follow/doc.typ"
typst compile "$follow/main.typ" "$out/plain.pdf" || { echo "no aliases in a plain file"; fail=1; }
printf '#import "lib.typ": pipeset\n#pipeset("doc.typ", scope: (title: "T"))\n' > "$follow/main.typ"
printf '#title\n' > "$follow/doc.typ"
typst compile "$follow/main.typ" "$out/plain.pdf" || { echo "no scope in a plain file"; fail=1; }

# `debug` shows the rewritten files and runs nothing.
printf '#include "parts/typo-pipe.typ"\n`a` |> #uper[]\n' > "$follow/doc.typ"
printf '#{ `b` |> nope() }\n' > "$follow/parts/typo-pipe.typ"
printf '#import "lib.typ": pipeset\n#pipeset("doc.typ", debug: true)\n' > "$follow/main.typ"
typst compile "$follow/main.typ" "$out/debug.pdf" || { echo "debug ran the document"; fail=1; }

# expect_error "<document>" "<part of the message>"
expect_error() {
  printf '#import "/lib.typ": rewrite\n#eval(rewrite("%s"), mode: "markup")\n' "$1" > tests/.error.typ
  msg=$(typst compile --root . tests/.error.typ "$out/error.pdf" 2>&1) && { echo "no error for: $1"; fail=1; return; }
  case $msg in *"$2"*) ;; *) echo "wrong error for: $1"; echo "$msg"; fail=1 ;; esac
}
expect_error '\"quoted\" |> #emph[]'       'nothing to pipe'
expect_error '|> #emph[]'                 'line 1: nothing to pipe'
expect_error 'x\n\nwords |> #emph[]'      'line 3: nothing to pipe'
expect_error '`a`\n\n|> #emph[]'          'nothing to pipe'
expect_error '#let y = |> upper()'          'line 1: nothing to pipe'
expect_error '#let y = x |> 3'              'must be a function'
expect_error '#{ |> upper() }'                'nothing to pipe'
expect_error '`a` |> #set text(red)'      'cannot be a step'
rm -f tests/.error.typ

# Through `pipeset`, the error names the file.
printf 'ok\n\nwords |> #emph[]\n' > "$project/bad.typ"
printf '`a`\n#{ |> upper() }\n' > "$project/bad-code.typ"
for case in "bad.typ, line 3:bad.typ" "bad-code.typ, line 2:bad-code.typ"; do
  printf '#import "lib.typ": pipeset\n#pipeset(("doc.typ", "%s"))\n' "${case##*:}" > "$project/main.typ"
  msg=$(typst compile "$project/main.typ" "$out/error.pdf" 2>&1)
  case $msg in *"plumbing: ${case%:*}: nothing to pipe"*) ;; *) echo "no file name for ${case##*:}"; fail=1 ;; esac
done
rm -rf "$out"
[ $fail = 0 ] && echo "all tests passed"
exit $fail
