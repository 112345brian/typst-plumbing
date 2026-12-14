# plumbing

R-style pipes for Typst: `x |> #f[a]` calls `f(x, a)`. Works with any function,
built-in or your own, with nothing to define or wrap.

```typ no-run
`hello` |> #text[fill: red] |> #emph[] |> #box[inset: 4pt, stroke: 1pt]
```

Requires Typst 0.15.0 or later.

## Installing

plumbing is not on Typst Universe yet, so `@preview/plumbing` will not download.
Use one of these instead:

- **In your project:** copy this repository into a folder, say `plumbing/`, and
  import it with `#import "plumbing/lib.typ": pipeset`.
- **As a local package:** copy `typst.toml`, `lib.typ`, `src/` and `LICENSE` to
  `{data-dir}/typst/packages/local/plumbing/0.1.0/` (on Linux, `{data-dir}` is
  `~/.local/share`) and import `@local/plumbing:0.1.0`.

## Usage

Write your document as usual in `doc.typ`, with pipes. Then compile a `main.typ`
that hands it to plumbing:

```typ no-run
#import "@local/plumbing:0.1.0": pipeset
#let pipeset = pipeset.with(find: p => path(p))
#pipeset("doc.typ")
```

- **Keep the `find` line when you import plumbing as a package.** A package
  cannot open your files by name, and without it you get "file not found"
  pointing inside the package. Leave it out when you import plumbing by file.
- **Compile and preview `main.typ`, not `doc.typ`.** `doc.typ` on its own is
  still valid Typst, so it compiles without an error but prints the pipes as
  text.
- Files that `doc.typ` includes or imports get their pipes applied too.

## Syntax at a glance

| You write                        | It runs                       |
| -------------------------------- | ----------------------------- |
| `` `hi` \|> #upper[] ``           | `upper("hi")`                 |
| `#x \|> #f[3pt, fill: red]`       | `f(x, 3pt, fill: red)`        |
| `#x \|> #f[[some text]]`          | `f(x, [some text])`           |
| `#x \|> #card[8pt, fill: .]`      | `card(8pt, fill: x)`          |
| `#let y = x \|> upper()`          | `#let y = upper(x)`           |

Arguments in a step are written as code, even in `[...]`. All the rules are in
[Syntax](docs/syntax.md).

## Documentation

- [Syntax](docs/syntax.md): how pipes are written and what they turn into.
- [Projects with several files](docs/files.md): file lists, `exclude`, `scope`,
  paths and imports.
- [Troubleshooting](docs/troubleshooting.md): reading errors, `debug: true`, and
  finding slow lines.
- [How it works](docs/how-it-works.md): the rewriting, the WebAssembly parser,
  and building it from source.

## License

[MIT](LICENSE). The plugin includes `typst-syntax`, under Apache-2.0, and other
Rust crates under their own licenses.
