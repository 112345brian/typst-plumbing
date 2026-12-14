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

# Review findings, each a whole document that must compile and agree with itself.
# works "<name>" <<'DOC' ... DOC
printf '#import "lib.typ": pipeset\n#pipeset("doc.typ")\n' > "$follow/main.typ"
works() {
  cat > "$follow/doc.typ"
  msg=$(typst compile "$follow/main.typ" "$out/review.pdf" 2>&1) || { echo "fails: $1"; echo "$msg" | grep -m1 '^error'; fail=1; }
}
works 'math bold in a file with pipes' <<'DOC'
`q` |> #upper[]
#assert.eq(repr($bold(x)$.body), repr($std.math.bold(x)$.body))
#assert.eq(repr($bold(upright(y))$.body), repr($std.math.bold(upright(y))$.body))
#assert.eq($"bold(x)"$.body.text, "bold(x)")
#assert.eq(bold[a].func(), strong)
DOC
works 'math bold where you defined your own' <<'DOC'
`q` |> #upper[]
#let bold(x) = [mine]
#assert.eq($bold(x)$.body, [mine])
DOC
works 'step arguments in [..] are code' <<'DOC'
#let f(a, b) = a + b
#let g(a, sep: "") = a + sep
#let u = `x` |> #f[`b` |> upper()]
#let v = `x` |> #f[("b" |> upper())]
#let w = `x` |> #g[sep: "]"]
#assert.eq((u, v, w), ("xB", "xB", "x]"))
`cap` |> #figure[image("parts/square.svg", width: 1cm), caption: .]
DOC
works 'a path joined from pieces' <<'DOC'
#let n = "square"
#image("parts/" + n + ".svg", width: 1cm)
`parts/` |> #upper[]
#assert(read("parts/" + n + ".svg").contains("svg"))
DOC
works 'a restyled loader still finds files' <<'DOC'
#let image = image.with(width: 1cm)
#image("parts/square.svg")
`q` |> #upper[]
DOC
works 'comments inside a chain' <<'DOC'
#let v = `a`
  // why
  |> #upper[] // after
  /* block */ |> #lower[]
#assert.eq(v, "a")
`a`
// note
|> #upper[]
`a` // note
  |> // another
  #upper[]
#{
  let x = "a"
  let z = x // why
    // note
    |> // then
    upper()
  assert.eq(z, "A")
}
DOC
works 'a method chain over lines, then a pipe' <<'DOC'
#{
  let y = (1, 2, 3)
    .map(x => x * 2)
    |> array.sum()
  assert.eq(y, 12)
  let n = (1, 2)

    .len()
    |> str()
  assert.eq(n, "2")
  let v = if false [a]
    else [b]
    |> repr()
  assert.eq(v, "[b]")
}
DOC
works 'in is an operator, not a prefix' <<'DOC'
#{
  let t = 1 in (1, 2) |> repr()
  assert.eq(t, "true")
  for a in (1, 2) |> array.rev() { assert(a > 0) }
}
DOC
works 'an if or for expression as the value' <<'DOC'
#{
  let v = if true { 1 } else { 2 } |> str()
  assert.eq(v, "1")
  let w = for a in (1, 2) { (a,) } |> array.sum()
  assert.eq(w, 3)
}
DOC
printf '#bold[inner] #italics[too]\n' > "$follow/parts/alias.typ"
works 'aliases in an included file with no pipes' <<'DOC'
#include "parts/alias.typ"
`q` |> #upper[]
DOC
works 'a dollar sign in a string does not hide an alias' <<'DOC'
#let price = "$"
#bold[x]
$x$
DOC
works 'aliases in a show rule, no pipes' <<'DOC'
#show bold: set text(red)
*a*
DOC
printf '#let helper = 1\n' > "$follow/parts/star2.typ"
printf '#let deep = 4\n' > "$follow/parts/star3.typ"
cat > "$follow/parts/star.typ" <<'STAR'
#import "star2.typ" as two
#import "star3.typ": *
#import calc: *
#let v = `v` |> upper()
#let (p, q) = (1, 2)
```typ
#let ghost = 1
```
#box[
#let inner = 2
]
#{
let local = 3
}
STAR
works 'import everything from a file with pipes' <<'DOC'
#import "parts/star.typ": *
#assert.eq((v, p, q, two.helper, deep, pow(2, 3)), ("V", 1, 2, 1, 4, 8))
DOC
cat > "$follow/parts/t.tmTheme" <<'THEME'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>settings</key><array><dict><key>settings</key><dict><key>foreground</key><string>#ff0000</string></dict></dict></array></dict></plist>
THEME
works 'a theme file named in a set rule' <<'DOC'
#set raw(theme: "parts/t.tmTheme")
`q` |> #upper[]
DOC
works 'an image inside math' <<'DOC'
`q` |> #upper[]
$ #image("parts/square.svg", width: 1cm) $
DOC
works 'nested block comments' <<'DOC'
/* a /* b */ |> #f[] */
`q` |> #upper[]
DOC
printf '#import "lib.typ": pipeset\n#pipeset("doc.typ", scope: (title: "T"))\n' > "$follow/main.typ"
works 'math bold in a file run only for its variables' <<'DOC'
#title
#assert.eq(repr($bold(x)$.body), repr($std.math.bold(x)$.body))
DOC
printf '#import "lib.typ": pipeset\n#pipeset("doc.typ")\n' > "$follow/main.typ"
printf '#let v = `v` |> upper()\n' > "$follow/parts/named.typ"
follow_error '#import "parts/named.typ" as m: v'         'remove `as m`'
follow_error '`a`\n\n// c\n|> #emph[]'                   'nothing to pipe'

# Differential cases: `x.typ` through `pipeset` must render as `x.expected.typ` does.
printf '#import "lib.typ": pipeset\n#pipeset("doc.typ")\n' > "$follow/main.typ"
cp tests/cases/*.lib.typ "$follow/"
for expected in tests/cases/*.expected.typ; do
  name=$(basename "$expected" .expected.typ)
  cp "tests/cases/$name.typ" "$follow/doc.typ"
  cp "$expected" "$follow/want.typ"
  rm -f "$out/got.svg" "$out/want.svg"
  typst compile --format svg "$follow/want.typ" "$out/want.svg" || fail=1
  msg=$(typst compile --format svg "$follow/main.typ" "$out/got.svg" 2>&1) || { echo "case fails: $name"; echo "$msg" | grep -m1 '^error'; fail=1; continue; }
  cmp -s "$out/got.svg" "$out/want.svg" || { echo "case differs: $name"; fail=1; }
done

works 'comments in step arguments and by the placeholder' <<'DOC'
#let f(x, ..r) = (x, ..r.pos())
#let v = 1 |> f(
  2, // two
)
#let w = 1 |> f(2, /* here */ .)
#assert.eq((v, w), ((1, 2), (2, 1)))
DOC
works 'values reach a returned function, .with and a closure' <<'DOC'
#let mk(a, b) = c => (a, b, c)
#let f(a, b) = a + b
#assert.eq(1 |> mk(2)(3), (1, 2, 3))
#let t = `x` |> #text.with(fill: red)
#assert.eq(repr(t), repr(text(fill: red, "x")))
#let u = `y` |> #f.with(`z` |> upper())
#assert.eq(u, "Zy")
#assert.eq(2 |> (x => x * 3), 6)
DOC
works 'keywords around a pipe' <<'DOC'
#let g() = { return context text.size |> repr() }
#let v = context if text.size |> repr() == "11pt" { "yes" }
#{
  let w = if false { 1 } else if 1 |> str() == "1" { 2 }
  assert.eq(w, 2)
}
#set text(size: 9pt) if "a" |> upper() == "A"
#context assert.eq(text.size, 9pt)
#g() #v
DOC
works 'pipes in code inside math, spreads and raw after a hash' <<'DOC'
#let g(..a) = a.pos()
#assert.eq($ #(1 |> str()) $.body.func(), $ #"1" $.body.func())
#assert.eq(g(..(2, 1) |> array.rev()), (1, 2))
#let h = `a` |> #upper[]
#assert.eq(h, "A")
#`a` |> #upper[]
#assert.eq(<sec:a> |> repr(), "<sec:a>")
DOC
works 'a placeholder inside another argument' <<'DOC'
#let f(a) = a
#assert.eq(1 |> f((., 2)), (1, 2))
#assert.eq(1 |> f((k: .)), (k: 1))
DOC
follow_error '#{\n  let x = "a" |>\n\n  upper\n}'     'line 2'

# Typst's own errors name the line, through the numbered `eval` calls.
printf '#import "lib.typ": pipeset\n#pipeset("doc.typ")\n' > "$follow/main.typ"
line_error() {
  printf '%b\n' "$1" > "$follow/doc.typ"
  msg=$(typst compile "$follow/main.typ" "$out/error.pdf" 2>&1) && { echo "no error for: $1"; fail=1; return; }
  case $msg in *"line $2 of your document"*) ;; *) echo "not line $2 for: $1"; echo "$msg" | head -6; fail=1 ;; esac
}
line_error '`a` |> #upper[]\n\n#uper[a]'                                   3
line_error '#let v = `a`\n  |> #upper[]\n  |> #lower[]\nfine\n#uper[a]'     5
line_error '`a`\n|> #upper[]\n\ntext\n#vv'                                  5
line_error '#set text(red)\n#show "a": [b]\n= Title\n`a` |> #upper[]\n\n#(1, 2).at(5)' 6
line_error '#let f(x) = {\n  x.at(9)\n}\n`a` |> #upper[]\n#f((1,))'        1
line_error '`a` |> #upper[]\nsome words\nand #uper[a] here'                 3
line_error '`a` |> #upper[]\n\n#{\n  let x = 1 |> nope()\n}'               3
line_error '`a` |> #upper[]\n#f[\n  b\n'                                    2

# Running a file in pieces changes nothing about what it does.
works 'names, changes and rules carry from one piece to the next' <<'DOC'
#let n = 0
#let seen = ()
#{ n += 1 }
#seen.push("a")

#let twice(x) = x + x

#assert.eq((n, seen, twice(`a` |> upper())), (1, ("a",), "AA"))
#import calc: *
#assert.eq(pow(2, 3), 8)
#set heading(numbering: "1.")
= First
<one>
See @one.
#show heading: set text(red)
#context assert.eq(counter(heading).get(), (1,))
#let image = image.with(width: 1cm)
#image("parts/square.svg")
DOC
{ echo '`a` |> #upper[]'; i=0; while [ $i -lt 300 ]; do i=$((i+1)); echo "#let v$i = $i"; echo "#set text(size: 10pt)"; done; echo '#assert.eq(v1 + v300, 301)'; } > "$out/deep.typ"
works 'hundreds of definitions and rules' < "$out/deep.typ"
works 'a variable local to a block stays there' <<'DOC'
`a` |> #upper[]

#{ let t = 0; for i in range(3) { t += i }; [#t] }

#{ let list = (); list.push(1); [#list.len()] }

#let n = 1
#{ let n = 5; n += 1 }
#assert.eq(n, 1)
DOC

# tools/slow.py names the slow line, in an included file too.
if command -v python3 >/dev/null; then
  printf '`a` |> #upper[]\n\n#include "slow-part.typ"\n' > "$follow/doc.typ"
  printf '== Part\n\n`b` |> #upper[]\n\n#{ let t = 0; for i in range(200000) { t += i } }\n' > "$follow/slow-part.typ"
  report=$(python3 -I tools/slow.py "$follow/main.typ" 2>&1)
  case $report in *"slow-part.typ:5  #{ let t"*) ;; *) echo "slow.py did not find the slow line:"; echo "$report"; fail=1 ;; esac
  # Time inside a function defined earlier in the file goes to the line that
  # calls it, also after a rule, whose pieces run nested inside it.
  for rule in '' '#set text(size: 10pt)'; do
    printf '#let slow(n) = { let t = 0; for i in range(n) { t += i }; t }\n%s\n`a` |> #upper[]\n\n#slow(200000)\n' "$rule" > "$follow/doc.typ"
    report=$(python3 -I tools/slow.py "$follow/main.typ" 2>&1)
    slowest=$(printf '%s\n' "$report" | sed -n '/^Slowest places/{n;p;}')
    case $slowest in *"doc.typ:5  #slow(200000)") ;; *) echo "slow.py did not give a function's time to its caller (rule: '$rule'):"; echo "$report"; fail=1 ;; esac
  done
  # A document that does not compile gives Typst's error and fails.
  printf '`a` |> #upper[]\n\n#nope\n' > "$follow/doc.typ"
  if report=$(python3 -I tools/slow.py "$follow/main.typ" 2>&1); then
    echo "slow.py succeeded on a document that does not compile:"; echo "$report"; fail=1
  fi
  case $report in *"unknown variable: nope"*) ;; *) echo "slow.py did not show Typst's error:"; echo "$report"; fail=1 ;; esac
  case $report in *"No line of the document"*) echo "slow.py printed a report for a failed compile:"; echo "$report"; fail=1 ;; esac
fi

# Found by the second round of stress tests.
works 'pipes and dots in awkward places' <<'DOC'
#let f(x, ..r) = (x, ..r.pos())
#let mk(a) = b => (a, b)
#let d = (g: (a, b) => (a, b))
#assert.eq(`a |> b` |> upper(), "A |> B")
#assert.eq(1 |> f[2 |> f[3]], (1, (2, 3)))
#assert.eq(1 |> mk(2)(.), (2, 1))
#assert.eq(1 |> (d.g)(2, .), (2, 1))
#assert.eq(1 |> f.with(2)(3, .), (2, 3, 1))
#assert.eq(1 |> f(. |> str()), ("1",))
#assert.eq(`x` |> f["$"] |> f("#") |> f["//"] |> f(sep: "`") |> repr() |> upper() |> type(), str)
DOC
printf '#let bold(x) = [MINE #x]\n' > "$follow/own-bold.typ"
printf '#let v = `v` |> upper()\n' > "$follow/one.typ"
printf '#import calc as inner\n#let q = `q` |> upper()\n' > "$follow/nested.typ"
printf '== Part\n' > "$follow/part.typ"
python3 -I -c 'print("\n".join("#let g%d(x) = x |> upper()" % i for i in range(400)))' > "$follow/many.typ"
works 'imports of every shape' <<'DOC'
`p` |> #upper[]
#import "own-bold.typ": *
#assert.eq(bold[x], [MINE #[x]])
#[
  #import "one.typ": v
  #assert.eq(v, "V")
]
#import("one.typ"): v as w
#import ("own-bold.typ"): bold as mine
#include("part.typ")
#include ("part.typ")
#import "nested.typ": inner.pow as y
#assert.eq((w, y(2, 3)), ("V", 8))
#let n = "par"
#include n + "t.typ"
#import "many.typ": g0, g399
#assert.eq(g0("a") + g399("b"), "AB")
DOC
works 'every name of a long helper file' <<'DOC'
`p` |> #upper[]
#import "many.typ": *
#assert.eq(g399("b"), "B")
DOC
printf '\357\273\277= Title\n#context assert.eq(query(heading).len(), 1)\n' > "$follow/doc.typ"
printf '#import "lib.typ": pipeset\n#pipeset("doc.typ", scope: (n: 1))\n' > "$follow/bom.typ"
typst compile "$follow/bom.typ" "$out/bom.pdf" || { echo "a byte order mark with scope: fails"; fail=1; }
# Layers of files that each import both files below.
i=0
while [ $i -lt 18 ]; do
  for side in a b; do
    if [ $i -eq 17 ]; then echo '#let x = `x` |> upper()' > "$follow/l$i$side.typ"
    else printf '#import "l%da.typ": x\n#import "l%db.typ": x\n' $((i + 1)) $((i + 1)) > "$follow/l$i$side.typ"; fi
  done
  i=$((i + 1))
done
start=$(date +%s)
works 'layers of shared imports' <<'DOC'
#import "l0a.typ": x
#assert.eq(x, "X")
DOC
[ $(($(date +%s) - start)) -le 4 ] || { echo "layered imports took more than 4 seconds"; fail=1; }

# An expression too deep for the plugin is refused by name, not crashed on.
python3 -I -c 'print("`a` |> #upper[]\n\n#let v = " + " + ".join(["1"] * 3000))' > "$follow/doc.typ"
msg=$(typst compile "$follow/main.typ" "$out/error.pdf" 2>&1)
case $msg in *"doc.typ, line 3: this expression is too long"*) ;; *) echo "no error for a very long expression"; echo "$msg" | head -3; fail=1 ;; esac

# The rarer problems from the stress reports.
works 'the placeholder inside an expression' <<'DOC'
#let f(..x) = x.pos()
#assert.eq(`ab` |> f(.len()), (2,))
#assert.eq(3 |> f(. + 1, . * 2), (4, 6))
#assert.eq(1 + 2 |> f(10 * .), (30,))
#assert.eq(false |> f(not .), (true,))
#assert.eq((1, 2) |> f(.at(0), ..(.)), (1, 1, 2))
DOC
works 'steps that start a line' <<'DOC'
#let y = `x`
  |> upper()
  |> str.rev()
#assert.eq(y, "X")
#let z = `q`
|> str.len()
#assert.eq(z, 1)
DOC
mkdir -p "$follow/sub"
printf '<svg xmlns="http://www.w3.org/2000/svg" width="4" height="4"/>\n' > "$follow/sub/s.svg"
printf '#let pic(logo: "s.svg") = image(logo)\n#let img = image.with(width: 2pt)\n#let both() = { img("s.svg"); pic() }\n`a` |> #upper[]\n#both()\n#let n = "s.svg"\n#image(n)\n' > "$follow/sub/paths.typ"
works 'paths in variables, defaults and renamed loaders' <<'DOC'
`p` |> #upper[]
#include "sub/paths.typ"
DOC
printf '#let v = `v` |> upper()\n' > "$follow/later.typ"
works 'an include that never runs' <<'DOC'
`p` |> #upper[]
#let appendix() = include "not-written-yet.typ"
#if false { include "nope.typ" }
#let used() = include "later.typ"
#used()
DOC
printf '#import "@preview/nothing-such:0.0.1"\n' > /dev/null
printf '#import calc as maths\n#import maths: *\n#let a = `a` |> upper()\n' > "$follow/reexport.typ"
works 're-exporting a renamed module' <<'DOC'
#import calc as m
`p` |> #upper[]
#import m: *
#assert.eq(pow(2, 3), 8)
#import "reexport.typ": *
#assert.eq((a, pow(2, 2)), ("A", 4))
DOC
printf '#let img = image.with(width: 2pt)\n' > "$follow/sub/style.typ"
printf '#import "style.typ": *\n' > "$follow/sub/styles.typ"
works 'a loader renamed in another file' <<'DOC'
`p` |> #upper[]
#import "sub/style.typ": img
#import "sub/style.typ": img as picture
#img("sub/s.svg") #picture("sub/s.svg")
DOC
works 'a loader renamed in a file it re-exports' <<'DOC'
`p` |> #upper[]
#import "sub/styles.typ": *
#img("sub/s.svg")
DOC

# An excluded file's `|>` stays writing, however its names are looked up.
printf '#let kept = 1\n#let note() = [a |> #b]\n' > "$follow/sub/asis.typ"
printf '#import "lib.typ": pipeset\n#pipeset("doc.typ", exclude: "sub/asis.typ")\n' > "$follow/excl-star.typ"
printf '`p` |> #upper[]\n#import "sub/asis.typ": *\n#assert.eq(kept, 1)\n' > "$follow/doc.typ"
typst compile "$follow/excl-star.typ" "$out/error.pdf" || { echo "an excluded file was rewritten"; fail=1; }

# Messages: <name> <document> <what it must say>
says() {
  printf '%b\n' "$2" > "$follow/doc.typ"
  msg=$(typst compile "$follow/main.typ" "$out/error.pdf" 2>&1) && { echo "no error: $1"; fail=1; return; }
  case $msg in *"$3"*) ;; *) echo "wrong message: $1"; echo "$msg" | head -12; fail=1 ;; esac
}
says 'a step without # in a text chain' '#context text.size |> repr() |> #upper[]' 'every step in text needs a `#`'
printf '`b` |> #upper[]\n\n#uper[x]\n' > "$follow/wrong.typ"
says 'the file of an error' '#include "wrong.typ"' 'while calling `in-wrong-typ`'
says 'importing a name that is not there' '`p` |> #upper[]\n#import "later.typ": nope' 'later.typ has no `nope`'
printf '#import "lib.typ": pipeset\n#pipeset("doc.typ", exclude: "typo.typ")\n' > "$follow/excl.typ"
printf 'x\n' > "$follow/doc.typ"
typst compile "$follow/excl.typ" "$out/error.pdf" 2>/dev/null && { echo "a mistyped exclude is accepted"; fail=1; }

# `debug` says what `scope:` would have defined.
printf '`a` |> #upper[]\n#title\n' > "$follow/doc.typ"
printf '#import "lib.typ": pipeset\n#pipeset("doc.typ", debug: true, scope: (title: 1))\n' > "$follow/debug.typ"
typst compile "$follow/debug.typ" "$out/debug.pdf" && { ! command -v pdftotext >/dev/null || pdftotext "$out/debug.pdf" - | grep -q 'Defined by scope: title'; } || { echo "debug does not name the scope"; fail=1; }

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
