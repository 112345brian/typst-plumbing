# Projects with several files

## Which files are rewritten

`pipeset` applies pipes to the file you hand it and to every file it includes or
imports, and to the files those include or import. A file with no pipes, no
`bold` or `italics`, and nothing piped among its includes is handed to Typst
unchanged. Such a file costs about the same as plain Typst.

## Several main files

`pipeset` also takes a list, which you can keep in its own file:

```typ no-run
// files.typ
#let files = (path("intro.typ"), path("results.typ"))
```

```typ no-run
// main.typ
#import "@preview/plumbing:0.1.0": pipeset
#import "files.typ": files
#let pipeset = pipeset.with(find: p => path(p))
#pipeset(files)
```

Each file runs on its own, as with `#include`, so a `#let` or `#set` in one file
does not reach the next.

## Paths

- A plain name such as `"doc.typ"` counts from the project folder. If `main.typ`
  is in a subfolder of the project, write `#pipeset(path("doc.typ"))`.
- `path("...")` counts from the file it is written in.
- `pipeset` follows relative paths in `#import`, `#include`, `image`, the data
  loaders (`read`, `csv`, `json` and the others), and in `style:`, `theme:` and
  `syntaxes:` files. A path held in a variable, or in a parameter's default, is
  found too, counted from the file that loads it.
- `style:`, `theme:` and `syntaxes:` paths must be written out in the call.
- A loader under another name, as in `#let img = image.with(width: 2cm)`, is
  found where it is defined and where it is imported by name or with `: *`.
- An include inside a function, an `if` or a loop is opened only if it runs.
- Includes and imports whose path is in a variable or is built while the document
  runs are not followed, so pipes in those files are not applied.

## Leaving files alone

To leave some files to plain Typst, name them in `exclude`:

```typ no-run
#pipeset("doc.typ", exclude: ("notes.typ", "vendor.typ"))
```

An excluded file is not scanned and nothing it includes is followed, so a `|>`
in it is printed as written. Names count from the project folder, as plain
names given to `pipeset` do. A name that matches no file is an error, so a typo
does not go unnoticed.

## Passing variables

`scope` hands variables to the files in the call:

```typ no-run
#pipeset("doc.typ", scope: (title: "Report"))
```

Files that they include or import do not see these variables.

## Importing from a file with pipes

Imports work as usual unless the imported file is one plumbing has to run: it
has pipes or `bold`/`italics`, or it includes or imports a file that does. For
such a file:

- Name what you import: `#import "it.typ": a, b` or `#import "it.typ": *`.
  `#import "it.typ"` without names, and `as`, stop with an error.
- Put the import at the top level, not inside `#{ }`.
- `: *` brings in the names the file defines outside any block.
