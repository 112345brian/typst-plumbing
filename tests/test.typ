#import "/src/rewrite.typ": rewrite
#import "/src/files.typ": listing

// `rewrite` turns pipes into ordinary calls.
#let run(source) = eval(rewrite(source), mode: "markup")
#let check(source, want) = assert.eq(rewrite(source), want)

// the value goes first, as in R
#check("`hello` |> #card[]", "#card(\"hello\");")
#check("`hello` |> #card[3pt]", "#card(\"hello\", 3pt);")
#check("`hello` |> #card(3pt)", "#card(\"hello\", 3pt);")
#check("`hello` |> #card", "#card(\"hello\");")
#check("`hello`|>#card[3pt]", "#card(\"hello\", 3pt);")

// `.` says where the value goes instead
#check("`hello` |> #card[., 3pt]", "#card(\"hello\", 3pt);")
#check("`hello` |> #card[3pt, .]", "#card(3pt, \"hello\");")
#check("`hello` |> #card[3pt, title: .]", "#card(3pt, title: \"hello\");")
// only a `.` standing alone as an argument counts
#check("`a` |> #card[\"a, .\", 1.5, x.at(0)]", "#card(\"a\", \"a, .\", 1.5, x.at(0));")

// chains, over one line or several
#check("`a` |> #upper[] |> #card[3pt]", "#card(upper(\"a\"), 3pt);")
#check("`a`\n  |> #upper[]\n  |> #emph[]\nnext", "#emph(upper(\"a\"));\nnext")

// other things on the left
#check("#text[hi] |> #emph[]", "#emph(text[hi]);")
#check("#[two words] |> #emph[]", "#emph([two words]);")
#check("#link(\"https://a.b\")[x] |> #emph[]", "#emph(link(\"https://a.b\")[x]);")
#check("#f(1)(2) |> #emph[]", "#emph(f(1)(2));")

// pipes anywhere in the document
#check("A `b` |> #emph[] c.", "A #emph(\"b\"); c.")
#check("- `b` |> #emph[]", "- #emph(\"b\");")
#check("= `b` |> #emph[]", "= #emph(\"b\");")
#check("#table[`b` |> #emph[]][c]", "#table[#emph(\"b\");][c]")
#check("#box(inset: 1pt, [`b` |> #emph[]])", "#box(inset: 1pt, [#emph(\"b\");])")
#check("#let f(x) = [#x |> #emph[]]", "#let f(x) = [#emph(x);]")
#check("`a` |> #card[[`b` |> #emph[]]]", "#card(\"a\", [#emph(\"b\");]);")

// variables: as arguments, as the value, and to keep a result
#check("#name |> #upper[]", "#upper(name);")
#check("`a` |> #text[fill: c]", "#text(\"a\", fill: c);")
#check("#let y = x |> upper() |> #emph[]\n#y", "#let y = emph(upper(x))\n#y")
#check("#let y = `a` |> #upper[];z", "#let y = upper(\"a\");z")
#check("#let y = x\n  |> upper()\n  |> f(2, .)\nz", "#let y = f(2, upper(x))\nz")
#check("#let f(x, n: 1) = x |> rep(n)", "#let f(x, n: 1) = rep(x, n)")
#check("#let y = a == b |> repr()", "#let y = repr(a == b)")
#check("[#let y = x |> f()]", "[#let y = f(x)]")
#run("#let x = \"a\"\n#let y = x |> upper() |> #emph[]\n#assert.eq(y, emph(\"A\"))")
#run("#let y = `a`\n  |> #upper[]\n\n#assert.eq(y, \"A\")")

// code blocks and anywhere else Typst reads code
#check("#{ x |> f() }", "#{ f(x) }")
#check("#{\n  let y = x |> f(1)\n  y |> g()\n}", "#{\n  let y = f(x, 1)\n  g(y)\n}")
#check("#{\n  x\n    |> f()\n    |> g(2, .)\n}", "#{\n  g(2, f(x))\n}")
#check("#{\n  x |>\n    f()\n}", "#{\n  f(x)\n}")
#check("#{ a; `b` |> upper() }", "#{ a; upper(\"b\") }")
#check("#{ x // note\n |> f() }", "#{ f(x) }")
#check("#{ return x |> f() }", "#{ return f(x) }")
#check("#{ if x |> f() { 1 } }", "#{ if f(x) { 1 } }")
#check("#{ for a in x |> f() { a |> g() } }", "#{ for a in f(x) { g(a) } }")
#check("#for a in x |> f() [#a]", "#for a in f(x) [#a]")
#check("#f(a, b |> g(), key: c |> h())", "#f(a, g(b), key: h(c))")
#check("#{ x |> f().len() |> g() }", "#{ g(f(x).len()) }")
#check("#{ let s = \"a |> b\"; [a |> b] }", "#{ let s = \"a |> b\"; [a |> b] }")
#run("#{\n  let total = (3, 1, 2)\n    |> array.sorted()\n    |> array.map(x => x * 10)\n    |> array.sum()\n  assert.eq(total, 60)\n  let word = `hi` |> upper()\n  assert.eq(word, \"HI\")\n}")

// file paths in the document are found next to it, wherever it is run from
#let at(source) = rewrite(source, folder: "/d")
#assert.eq(at("#import \"h.typ\": x"), "#import _file(\"/d/h.typ\"): x")
#assert.eq(at("#include \"h.typ\""), "#include _file(\"/d/h.typ\")")
#assert.eq(at("#{ include \"h.typ\" }"), "#{ include _file(\"/d/h.typ\") }")
#assert.eq(at("#image(\"a.png\", width: 1pt)"), "#image(_file(\"/d/a.png\"), width: 1pt)")
#assert.eq(at("#let t = read(\"a.txt\")"), "#let t = read(_file(\"/d/a.txt\"))")
#assert.eq(at("#f(json(\"a.json\"))"), "#f(json(_file(\"/d/a.json\")))")
#assert.eq(at("#\"a.png\" |> #image[]"), "#image(_file(\"/d/a.png\"));")
#assert.eq(at("#import \"/root.typ\": x"), "#import _file(\"/root.typ\"): x")
#assert.eq(at("#import \"parts/h.typ\""), "#import _file(\"/d/parts/h.typ\") as h")
#for same in (
  "#import \"@preview/a:1.0.0\": x", "#f(\"a.png\")",
  "say image(\"a.png\")", "`#image(\"a.png\")`",
) { assert.eq(at(same), same) }

// after `#if`, `#for` and `#context`, markup carries on where the block ends
#check("#if true [a] then `b` |> #upper[] here", "#if true [a] then #upper(\"b\"); here")
#check("#if x [a] else [b] and \"c |> d\n`e` |> #f[]", "#if x [a] else [b] and \"c |> d\n#f(\"e\");")
#check("#if x == [a] { 1 } else if y { 2 } `e` |> #f[]", "#if x == [a] { 1 } else if y { 2 } #f(\"e\");")
#check("#for v in (1, 2) [#v] `d` |> #f[]", "#for v in (1, 2) [#v] #f(\"d\");")
#check("#context text.size is \"big |> `d` |> #f[]", "#context text.size is \"big |> #f(\"d\");")
#check("#context [a] |> #f[]", "#f(context [a]);")

// methods on a step, and on a `#` call
#check("`ab` |> #upper[].len()", "#upper(\"ab\").len();")
#check("#(1, 2).map(x => x |> str()).join()", "#(1, 2).map(x => str(x)).join()")
#check("#a.sorted().map(v => v |> f()) `b` |> #g[]", "#a.sorted().map(v => f(v)) #g(\"b\");")
#run("#assert.eq([#{ `ab` |> upper() }], [AB])\n#let n = [`ab` |> #upper[].len()]\n#assert.eq(n, [#2])")

// your own functions that share a name with a file loader are left alone
#for same in (
  "#let read(s) = s\n#read(\"abc\")", "#import \"@preview/h:1.0.0\": image\n#image(\"abc\")",
  "#x.read(\"a\")", "#{ x.read(\"a\") }", "#d.at(0).json(\"a\")",
) { assert.eq(rewrite(same, folder: "/d"), same) }

#assert.eq(at("#import \"/h.typ\": image\n#image(\"abc\")"), "#import _file(\"/h.typ\"): image\n#image(\"abc\")")
#assert.eq(at("#import \"h.typ\" // note"), "#import _file(\"/d/h.typ\") as h // note")
#assert.eq(at("#import \"h.typ\" as k"), "#import _file(\"/d/h.typ\") as k")

#assert.eq(at("#let p = path(\"a.png\")"), "#let p = path(_file(\"/d/a.png\"))")

// the whole first argument of a loader is the path, wherever it comes
#assert.eq(at("#image(\"img/\" + n + \".png\")"), "#image(_file(\"/d/img/\" + n + \".png\"))")
#assert.eq(at("#read(encoding: none, \"a.txt\")"), "#read(encoding: none, _file(\"/d/a.txt\"))")
#assert.eq(at("#context image(\"a.png\")"), "#context image(_file(\"/d/a.png\"))")
// files named by other arguments
#assert.eq(at("#bibliography(\"r.bib\", style: \"my.csl\")"), "#bibliography(_file(\"/d/r.bib\"), style: _file(\"/d/my.csl\"))")
#assert.eq(at("#set cite(style: \"my.csl\")"), "#set cite(style: _file(\"/d/my.csl\"))")
#assert.eq(at("#raw(x, syntaxes: \"a.sublime-syntax\")"), "#raw(x, syntaxes: _file(\"/d/a.sublime-syntax\"))")
// left alone: a built-in style, and methods that share a loader's name
#for same in (
  "#set cite(style: \"apa\")", "#context x.read(\"a\")", "#if y [] else [].json(\"b\")",
) { assert.eq(at(same), same) }
// without a folder, nothing about a path changes
#for same in (
  "#image(\"img/\" + n)", "#set cite(style: \"my.csl\")", "$ #image(\"a.png\") bold(x) $ `#image`",
) { check(same, same) }
#check("#{ if x == [a] |> f() { 1 } }", "#{ if f(x == [a]) { 1 } }")

// what `debug` shows: each file that pipes, as ordinary code
#{
  let files = (
    "/d/doc.typ": "#include \"a/b.typ\"\n#{ include \"plain.typ\" }\n`x` |> #upper[]",
    "/d/a/b.typ": "#bold[#{ `y` |> upper() }]",
    "/d/plain.typ": "#image(\"a.png\")",
  )
  let shown = listing("/d/doc.typ", p => files.at(p), ())
  assert.eq(shown, (
    ("d/doc.typ", "#include \"a/b.typ\"\n#{ include \"plain.typ\" }\n#upper(\"x\");"),
    ("d/a/b.typ", "#let bold = strong\n#let italics = emph\n#bold[#{ upper(\"y\") }]"),
  ))
  // `bold` in math is math's own, so it brings no alias with it
  let math = listing("/d/m.typ", p => "$bold(x)$ `a` |> #f[]", ())
  assert.eq(math, (("d/m.typ", "$bold(x)$ #f(\"a\");"),))
}

// long files: Typst stops a `while` loop after 10,000 turns
#{
  let long = "word " * 6000
  check(long + "`a` |> #f[]", long + "#f(\"a\");")
  for source in (
    "// " + long + "\n", "/* " + long + " */", "```\n" + long + "\n```", "#let s = \"" + long + "\"",
    "$ " + long + " $", "#" + "a" * 12000, "#f(" + long + ")", "x" + " " * 12000 + "y",
  ) { check(source, source) }
  check("#{ x |>" + " " * 12000 + "f() }", "#{ f(x) }")
}

// left exactly as written
#for same in (
  "a |> b", "`a |> #f[]`", "```\n`a` |> #f[]\n```", "// `a` |> #f[]\n", "/* `a` |> #f[] */",
  "$ a |> b $", "`a` \\|> #f[]", "`a` |> b", "#let s = \"`a` |> #f[]\"", "see https://a.b/c",
  "#set text(size: 9pt)\n#show raw: it => it\n#import \"x.typ\": a, b\nit's `code`",
) { check(same, same) }

// and the result really runs
#run("#let card(body, gap) = block(inset: gap, body)\n#let out = [`hi` |> #card[2pt]]\n#assert.eq(out.func(), block)\n#assert.eq(out.inset, 0% + 2pt)\n#assert.eq(out.body, [hi])")
