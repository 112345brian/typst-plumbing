# Syntax

`x |> #f[a]` calls `f(x, a)`. The rules below say what can go on each side of
`|>` and what the result is.

## The value

- On the left of the first `|>`: `` `text` `` for a string, a variable such as
  `#name`, or any `#call`, such as `#text[hello]`. Plain words are an error, so
  you never pipe more or less than you meant.
- In code, such as a `#{ ... }` block or after `#let y =`, the value is the whole
  expression before `|>`: `a + b |> f()` is `f(a + b)`.

## Steps

- The value becomes the first argument: `` `a` |> #f[3pt] `` is `f("a", 3pt)`.
- `.` puts it somewhere else instead: `#card[8pt, .]`, `fill: .`, `. + 1`,
  `.len()`. It can be deep inside an argument: `f(g(.))` is `f(g(x))`, not
  `f(x, g(x))`.
- Arguments go in `[...]` or `(...)` and are written as code:
  `#f[3pt, fill: red]`. To pass content, give it its own brackets:
  `#f[[some text]]`.
- Brackets right after others add to them, still as code. In a step,
  `#f(a)[b]` is `f(x, a, b)` with `b` a variable, not the content `[b]` it would
  be in plain Typst.
- In code, and after `#let y =`, the `#` before a step is optional:
  `#let y = x |> upper()`.

## Chains

- A chain can run over several lines, with comments between steps. A blank line
  ends it.
- In text, every step needs its `#`. A `|>` that no `#` follows is printed as
  written.
- After a statement, a line that starts with `|>` continues it only if a `#` or a
  call follows, as in `|> upper()`.
- Pipes in raw text, math and comments are printed as written.

## `bold` and `italics`

`bold` and `italics` are other names for `strong` and `emph` in every file
plumbing reads, whether it has pipes or not, unless you define them yourself. In
math, `bold` and `italic` keep their usual meaning. A file that uses either name
is run by plumbing, so its errors are reported as described in
[Troubleshooting](troubleshooting.md#reading-errors).

## Limits

- A function kept in a dictionary cannot be a step: `x |> d.f()` fails.
- A very long single expression, of some hundreds of `+`, method calls or
  `else if`s, is refused with its line. Split it with `#let`.
- Your editor's checks run on `doc.typ` as plain Typst, so they may mark some
  steps, such as `#card[8pt]`, as mistakes.
