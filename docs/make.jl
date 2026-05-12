using ToscoLine
using Documenter

DocMeta.setdocmeta!(ToscoLine, :DocTestSetup, :(using ToscoLine); recursive=true)

makedocs(;
    modules=[ToscoLine],
    authors="= <pjabardo@ipt.br> and contributors",
    sitename="ToscoLine.jl",
    format=Documenter.HTML(;
        edit_link="main",
        assets=String[],
    ),
    pages=[
        "Home" => "index.md",
    ],
)
