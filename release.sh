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
sh tests/run.sh
version=$(sed -n 's/^version = "\(.*\)"/\1/p' typst.toml)
target="dist/preview/plumbing/$version"
rm -rf dist
mkdir -p "$target"
cp -R typst.toml lib.typ src README.md LICENSE "$target/"

try=$(mktemp -d)
printf '`hello` |> #text[fill: red] |> #emph[]\n' > "$try/doc.typ"
printf '#import "@preview/plumbing:%s": pipeset\n#let pipeset = pipeset.with(find: p => path(p))\n#pipeset("doc.typ")\n' "$version" > "$try/main.typ"
typst compile --package-path dist "$try/main.typ" "$try/main.pdf"
rm -rf "$try"
echo "ready: $target"
