`a`
  // |> nothing

#let w = 1
#let v = "c" |> str.replace["$", "$" + "`"]
#v `z` |> #upper[]
