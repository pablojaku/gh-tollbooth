#import "../typlore/src/typlore.typ": *

#let gate = flow(
  nodes: (
    args: (pos: (0, 0), label: [Agent's\ arguments], kind: "actor"),
    guard: (pos: (1, 0), label: [Read-only\ guard], kind: "decision", src: ("scripts/tollbooth_guard.py", (194, 227))),
    http: (pos: (2, 0), label: [HTTP layer\ check], kind: "decision", src: ("scripts/tollbooth_http.py", (127, 146))),
    github: (pos: (3, 0), label: [GitHub API], kind: "external"),
    refuse: (pos: (1.5, 1), label: [Exit 2,\ nothing sent], kind: "stop"),
  ),
  edges: (
    ("args", "guard"),
    ("guard", "http", [request]),
    ("http", "github"),
    ("guard", "refuse"),
    ("http", "refuse"),
  ),
  spacing: (30mm, 12mm),
)

#wiki-page(
  slug: "read-only-guard",
  title: "How does the call command make sure a request can only read?",
  layer: "L2",
  commit: "b73fd53aa56df7d1d06eed58b9e9b4a74a87fff9",
  summary: "A fail-closed guard turns gh api's arguments into one GET, HEAD or GraphQL query, and the HTTP layer checks again.",
  up: <what-the-guard-promises>,
  down: (<module-map>,),
)[
  #answer(scope: [`gh-tollbooth call`. `sweep` and `repos` build their own GraphQL documents and pass the queries
    and names only as variables.#src("docs/design.md", lines: (142, 144)) #src("docs/design.md", lines: (165, 166))])[
    `call` reads `gh api`'s arguments itself and turns them into one read-only request. Anything not explicitly
    allowed is refused with exit 2, and no `gh` process runs.#src("docs/design.md", lines: (142, 144))

    - REST is GET or HEAD, and fields become query parameters, never a body.#src("docs/design.md", lines: 147)
    - A GraphQL document is parsed: only `query` operations and fragments pass, and a document that doesn't parse
      is refused.#src("docs/design.md", lines: (148, 150))
    - The HTTP layer checks again, whatever it is asked: only `https://api.github.com`, only GET, HEAD or POST to
      `graphql`, and no redirect is followed.#src("scripts/tollbooth_http.py", lines: (3, 5))
  ]

  #panel[Which checks does a request pass?][
    #compare(
      gate,
      caption: [Two checks between an agent's arguments and GitHub],
      cases: (
        (title: [A REST read], route: ("args", "guard", "http", "github"), body: [`api repos/o/r` becomes
          `GET repos/o/r`. Fields from `-f` and `-F` are added as query
          parameters.#src("scripts/tollbooth_guard.py", lines: (149, 154)) #src("scripts/tollbooth_guard.py", lines: (221, 227)) #src("scripts/tollbooth_guard.py", lines: (102, 103)) #src("scripts/tollbooth_guard.py", lines: 214)]),
        (title: [A GraphQL query], route: ("args", "guard", "http", "github"), body: [`api graphql -f query='...'`
          becomes a POST to `graphql`, after the document is checked. Every other field becomes a
          variable.#src("scripts/tollbooth_guard.py", lines: (217, 220)) #src("scripts/tollbooth_guard.py", lines: (230, 248))]),
        (title: [A mutation], route: ("args", "guard", "refuse"), body: [A document that is not only queries and
          fragments, or doesn't parse, is refused with exit 2.#src("scripts/tollbooth_guard.py", lines: (81, 88))]),
        (title: [Past the guard], route: ("guard", "http", "refuse"), body: [Even a request that got past the guard
          is refused by the HTTP layer, before anything is charged, unless it is GET, HEAD or a POST to `graphql` on
          `https://api.github.com`.#src("scripts/tollbooth_http.py", lines: (129, 144)) #src("scripts/tollbooth_http.py", lines: 34) #src("scripts/tollbooth_loop.py", lines: (70, 73))]),
      ),
    )
  ]

  #panel[What does the guard refuse, and why?][
    #table(
      columns: (auto, 1fr),
      table.header[Refused][Why],
      [`gh` commands other than `api`], [`call` makes API requests only; the hint names the API
        form.#src("scripts/tollbooth_guard.py", lines: (207, 209))],
      [A method other than GET or HEAD for REST, and any `-X` for GraphQL], [Only reads are
        sent.#src("scripts/tollbooth_guard.py", lines: (217, 223))],
      [URLs, `%`, and `.` or `..` segments in the path], [Each could turn a checked path into another one on
        GitHub's side, including `graphql`.#src("docs/design.md", lines: (152, 154))],
      [`:owner`, `:repo`, `:branch`, and `{` or `}` in `-F` values], [gh-tollbooth fills no
        placeholders.#src("scripts/tollbooth_guard.py", lines: (155, 156)) #src("scripts/tollbooth_guard.py", lines: (186, 187))],
      [`--paginate` and `--slurp`], [One call is one request, so budgets and spacing stay
        honest.#src("scripts/tollbooth_guard.py", lines: (38, 39))],
      [`--jq`, `--template` and `--cache`], [Gone, each with a hint: pipe to `jq`; nothing is
        cached.#src("scripts/tollbooth_guard.py", lines: (36, 41))],
      [`-F key=@file`], [gh-tollbooth never reads local files into a
        request.#src("scripts/tollbooth_guard.py", lines: (184, 185))],
      [Hidden characters, and arguments that aren't valid UTF-8#src("scripts/tollbooth_guard.py", lines: (201, 206))], [Read more:
        @hidden-characters],
      [A query string on `graphql`], [So the checked document is the one that is
        sent.#src("scripts/tollbooth_guard.py", lines: (158, 159))],
    )
  ]

  #panel[Why parse GraphQL instead of looking for the word "mutation"?][
    The parser tells strings and comments from keywords, so the word "mutation" inside a string is fine, and a
    keyword can't hide in a comment.#src("scripts/tollbooth_guard.py", lines: (8, 10)) #src("docs/design.md", lines: (149, 150))
    The check reads the kind of every top-level definition: an anonymous `{ ... }` counts as a query, and a
    schema definition never does.#src("scripts/tollbooth_guard.py", lines: (65, 78))
    A document passes only if it has a query and nothing but queries and
    fragments.#src("scripts/tollbooth_guard.py", lines: 87)
  ]

  #panel[What does the agent get back?][
    - GitHub's answer, byte for byte. With `-i`, the status line and headers come first, with hidden characters
      shown as `?`.#src("docs/design.md", lines: (160, 161))
    - A non-2xx answer is printed too, then `HTTP 404 Not Found` (or the like) goes to stderr and the exit code is
      1.#src("docs/design.md", lines: (161, 162)) #src("scripts/tollbooth_cli.py", lines: (210, 211))
    - A closed stdout is refused before anything is sent, unless `--silent` is given, because the charged answer
      would be lost.#src("scripts/tollbooth_cli.py", lines: (201, 203))
  ]
]
