#import "../helper.typ": shout
#set page(width: 8cm, height: auto)
#image("square.svg", width: 1cm)

`hello` |> #shout[] |> #text[fill: red]
