# How it works

Typst packages cannot add operators. So plumbing rewrites the files you hand to
`pipeset`, and the ones they include or import, turning each pipe into an
ordinary call. It then runs the result one statement or paragraph at a time, so
that an error can be reported with its line. Nothing else in your project or in
Typst changes.

## The parser

plumbing reads your source with Typst's own parser,
[`typst-syntax`](https://crates.io/crates/typst-syntax) 0.15.1, compiled to a
small WebAssembly plugin, `src/plumbing.wasm`. Typst runs plugins in a sandbox
with no access to files or the network.

Syntax newer than Typst 0.15.1 is passed through untouched elsewhere in a file,
but right beside a `|>` it may need a newer plumbing.

## Building the plugin

The plugin's source is in [`plugin/`](../plugin). You do not need Rust to use
plumbing, only to rebuild the plugin:

```sh
rustup target add wasm32-unknown-unknown
sh plugin/build.sh
```

With the Rust version in `plugin/rust-version`, the build is the same byte for
byte. A [check on GitHub](https://github.com/112345brian/typst-plumbing/actions/workflows/plugin.yml)
rebuilds the plugin on every push and fails unless it matches the committed
`src/plumbing.wasm`.

## Tests

```sh
sh tests/run.sh
```

The tests need `typst` and Python 3 on your `PATH`.
