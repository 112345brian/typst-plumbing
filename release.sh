#!/bin/sh
# Build the folder to copy into a fork of typst/packages, and try it as an
# installed package. Run from the project folder: sh release.sh
set -e
if grep -q 'YOUR NAME' typst.toml LICENSE; then
  echo "put your name in typst.toml and LICENSE first" >&2
  exit 1
fi
# The plugin in src/ must be the one that plugin/ builds.
sh plugin/build.sh
# Every crate built into the plugin must be named in THIRD-PARTY-LICENSES.
(cd plugin && cargo tree --locked --target wasm32-unknown-unknown \
  -e normal,no-proc-macro --prefix none -f '{p}') |
  awk '$1 != "plumbing" && !/proc-macro/ && NF { sub(/^v/, "", $2); print "  " $1 " " $2 "  (" }' |
  sort -u | while IFS= read -r crate; do
    grep -qF "$crate" THIRD-PARTY-LICENSES || {
      echo "not in THIRD-PARTY-LICENSES:$crate" >&2
      exit 1
    }
  done
sh tests/run.sh
version=$(sed -n 's/^version = "\(.*\)"/\1/p' typst.toml)
target="dist/preview/plumbing/$version"
rm -rf dist
mkdir -p "$target"
cp -R typst.toml lib.typ src LICENSE THIRD-PARTY-LICENSES "$target/"
# Typst Universe shows only the README, so its links to other files in this
# repository must point at GitHub, at the commit being released.
[ -z "$(git status --porcelain -- README.md docs)" ] || { echo "commit README.md and docs/ first" >&2; exit 1; }
commit=$(git rev-parse HEAD)
sed -E "s#\]\((docs/[^)]*|LICENSE|THIRD-PARTY-LICENSES)\)#](https://github.com/112345brian/typst-plumbing/blob/$commit/\1)#g" \
  README.md > "$target/README.md"

try=$(mktemp -d)
printf '`hello` |> #text[fill: red] |> #emph[]\n' > "$try/doc.typ"
printf '#import "@preview/plumbing:%s": pipeset\n#let pipeset = pipeset.with(find: p => path(p))\n#pipeset("doc.typ")\n' "$version" > "$try/main.typ"
typst compile --package-path dist "$try/main.typ" "$try/main.pdf"
rm -rf "$try"
echo "ready: $target"
