#set page(width: 9cm, height: auto, margin: 8mm)
#let card(body, gap, fill: luma(235)) = block(fill: fill, inset: gap, radius: 3pt, body)

= Pipes

#let accent = red
#let shout = `quiet words` |> upper()

#shout |> #text[fill: accent] |> #emph[]

#{
  let total = (3, 1, 2)
    |> array.sorted()
    |> array.map(x => x * 10)
    |> array.sum()
  [The total is #total.]
}

`hello` |> #text[fill: red] |> #emph[] |> #box[inset: 4pt, stroke: 1pt]

`hello again`
  |> #card[8pt]

`aqua` |> #eval[] |> #card([Value passed as `fill`], 6pt, fill: .)

- In a list: `item` |> #underline[], mid-sentence.
#table(columns: 2)[`cell` |> #text[fill: blue]][plain]
