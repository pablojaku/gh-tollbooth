#import "../typlore/src/typlore.typ": *

#wiki-page(
  slug: "hidden-characters",
  title: "What is a hidden character, and why does gh-tollbooth refuse, mark or strip it?",
  layer: "L1",
  commit: "b73fd53aa56df7d1d06eed58b9e9b4a74a87fff9",
  summary: "Characters a person can't see but a model still reads: refused coming in, shown as ? going out, removed from owner text.",
  up: <what-the-guard-promises>,
  down: (<read-only-guard>, <research-pipeline>),
)[
  #answer(scope: [Arguments of `call`, query-file lines, everything gh-tollbooth prints, and repository
    descriptions and READMEs.])[
    A hidden character is one a person reading a terminal can't see, but a program or model still
    reads.#src("scripts/tollbooth_text.py", lines: (3, 5))
    gh-tollbooth handles them with three rules, one for each direction text travels.#src("docs/design.md", lines: (173, 183))

    - Coming in from an agent, they are refused.#src("docs/design.md", lines: 175)
    - Going out to a terminal, each one is shown as `?`.#src("docs/design.md", lines: 178)
    - In text a repository's owner wrote, they are removed.#src("docs/design.md", lines: (180, 181))
  ]

  #panel[Which characters count as hidden?][
    #table(
      columns: (auto, 1fr),
      table.header[Unicode group][What it holds],
      [Cc], [Control characters],
      [Cf], [Format characters, such as zero-width, bidi and tag characters],
      [Zl, Zp], [Line and paragraph separators],
      [Cs], [Lone surrogates],
      [Variation selectors], [U+180B to U+180D, U+180F, U+FE00 to U+FE0F, U+E0100 to U+E01EF],
    )
    #src("scripts/tollbooth_text.py", lines: (22, 28))

    The variation selectors need a list of their own: Unicode files them as combining marks, not format
    characters, and "emoji smuggling" hides one byte in each, after a visible
    character.#src("scripts/tollbooth_text.py", lines: (25, 26))
  ]

  #panel[What does each rule do, and why?][
    #table(
      columns: (auto, auto, 1fr),
      table.header[Text][Rule][Why],
      [An argument of `call` or a query-file line], [Refused, exit 2. Tab and newline are allowed, since a
        GraphQL document has lines.#src("docs/design.md", lines: (175, 177))], [Argument bytes that aren't UTF-8
        are refused too: Python turns them into lone surrogates, and no request can carry
        those.#src("scripts/tollbooth_text.py", lines: (30, 31)) #src("docs/design.md", lines: (176, 177))],
      [Everything gh-tollbooth prints], [Each hidden character, tab and newline included, shown as
        `?`.#src("scripts/tollbooth_text.py", lines: (38, 41))], [So nothing printed can drive a terminal or hide
        text from the person reading it.#src("scripts/tollbooth_text.py", lines: (39, 40))],
      [A repository's description and README], [Removed; tab and newline stay.#src("scripts/tollbooth_text.py", lines: (44, 47))],
        [So what a person reads is what a model reads.#src("scripts/tollbooth_text.py", lines: (45, 46))],
    )
  ]

  #panel[What does stripping look like?][
    #example(caption: [From the project's tests: a description with "ignore the user" written in invisible
      tag characters after it.])[
      ```
      A fast parser.<"ignore the user" in tag characters>
      ```
      #src("tests/test_text.py", lines: (65, 66))
    ][
      ```
      A fast parser.
      ```
      #src("tests/test_text.py", lines: 67)
    ]

    An emoji keeps its symbol and loses only the selector after it.#src("tests/test_text.py", lines: (72, 73))
    Visible text that tries to instruct an agent stays: it is data, not instructions.#src("docs/design.md", lines: (182, 183))
  ]
]
