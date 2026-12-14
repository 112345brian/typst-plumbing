# Troubleshooting

## "file not found" inside the package

When you import plumbing as a package, add the `find` line:

```typ no-run
#let pipeset = pipeset.with(find: p => path(p))
```

A package cannot open your project's files by name. `find` is how plumbing asks
your project for them.

## The output shows `|>` and stray arguments

You compiled or previewed `doc.typ` instead of `main.typ`. `doc.typ` is valid
Typst on its own, so it compiles without plumbing, but the result is wrong. For
example, `` `hello` |> #text[fill: red] `` prints `hello |> fill: red`.

## Reading errors

Typst reports errors from a file that plumbing does not need to run, with no
pipes and no `bold` or `italics`, in the usual way, with its file and line.
Passing `scope:` makes plumbing run every file in the call.

A file with pipes is run with `eval`, and Typst reports an error in `eval` at the
place `eval` was called. So plumbing calls it from a numbered line of its own,
and a note at the end of that line gives your line:

```text
error: unknown variable: uper
  ┌─ @preview/plumbing:0.1.0/src/lines.typ:9:17
  │
9 │   (s, c) => eval(s, mode: "markup", scope: c), // <-- the error is on line 6 of your document
```

- The file and line after `┌─` are inside the package. Read the note instead.
- An error in a statement or list item that runs over several lines is reported
  at its first line. There is no column.
- The file is named in the list of calls under the error. The first entry like
  ``while calling `in-ch-two-typ` `` names it, here `ch/two.typ`.
- A file over 6000 lines gets no line number. After 100 `set` or `show` rules,
  the rest of a file counts as one statement.

## Seeing the rewritten code

```typ no-run
#pipeset("doc.typ", debug: true)
```

This runs nothing. Instead it prints each file that has pipes, with the pipes
turned into ordinary calls.

## Finding slow lines

[`tools/slow.py`](../tools/slow.py) lists the files and lines that take the
longest to run, to show what is worth rewriting. It is not part of the package:
download that one file and run it on your main file. It needs Python 3 and
`typst` on your `PATH`. Options after the file go to `typst compile`, such as
`--root` or `--package-path`.

```sh
python3 slow.py main.typ
```

```text
Slowest places (a statement, or a paragraph):
     0.033 s  sub/chapter.typ:7  #{ let t = 0; for i in range(200000) { t += i } }
     0.002 s  doc.typ:3  #include "sub/chapter.typ"
     0.000 s  doc.typ:1  `a` |> #upper[]
```

It reads Typst's own `--timings` report. It times the running of your code, not
page layout. Time in files that have no pipes counts toward the line that
includes them.

Known problems:

- Time spent inside a function defined in a file with pipes is not given to the
  line that calls it. It shows up as `(a file included at doc.typ:N)`, where `N`
  is the line that calls the function.
- If the document does not compile, `slow.py` prints Typst's error and then a
  summary that does not apply. Fix the error first.
