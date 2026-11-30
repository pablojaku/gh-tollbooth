#import "../typlore/src/typlore.typ": *

#let pipeline = flow(
  nodes: (
    queries: (pos: (0, 0), label: [q.tsv], kind: "store"),
    sweep: (pos: (1, 0), label: [sweep], kind: "component", src: ("scripts/tollbooth_sweep.py", (95, 115))),
    github: (pos: (1, 1), label: [GitHub\ GraphQL], kind: "external"),
    raw: (pos: (2, 0), label: [raw.jsonl], kind: "store"),
    rank: (pos: (3, 0), label: [rank], kind: "component", src: ("scripts/tollbooth_rank.py", (188, 213))),
    table: (pos: (4, 0), label: [Ranked\ table], kind: "note"),
    repos: (pos: (3, 1), label: [repos], kind: "component", src: ("scripts/tollbooth_repos.py", (69, 89))),
    details: (pos: (4, 1), label: [details.jsonl], kind: "store"),
  ),
  edges: (
    ("queries", "sweep"),
    ("sweep", "github", [search]),
    ("sweep", "raw", [rows]),
    ("raw", "rank"),
    ("rank", "table"),
    ("raw", "repos", [`--from`]),
    ("repos", "github", [lookup]),
    ("repos", "details", [rows]),
  ),
  spacing: (18mm, 12mm),
)

#wiki-page(
  slug: "research-pipeline",
  title: "How do sweep, rank and repos turn queries into a shortlist?",
  layer: "L2",
  commit: "2be55f2bf4b7eeff9e23c6ed0562c2a9196d9c4b",
  summary: "sweep writes one row per hit, rank merges the rows offline, and repos fetches details for the top of the list.",
  up: <batched-graphql-search>,
  down: (<module-map>,),
)[
  #answer(scope: [The single-agent research playbook, at commit `2be55f2`.])[
    `sweep` runs a file of searches and writes one JSON row per hit; `rank` merges those rows into one line per
    repository without calling GitHub; `repos` fetches details and READMEs for the top of that
    list.#src("SKILL.md", lines: (87, 96)) #src("scripts/tollbooth_sweep.py", lines: (157, 160))

    - The files in between are the record: re-ranking makes no API calls, so the raw rows are worth
      keeping.#src("SKILL.md", lines: 96)
    - `sweep` and `repos` flush their rows after every batch, so a failed or killed run keeps what it
      fetched.#src("docs/design.md", lines: (242, 243))
    - Text from a file travels to GitHub only as GraphQL variables, never inside the
      document.#src("docs/design.md", lines: (172, 173))
  ]

  #panel[How does data move through the three commands?][
    #walkthrough(
      pipeline,
      caption: [From a query file to a ranked table and repository details],
      steps: (
        (node: "queries", title: [q.tsv], body: [One `slice<TAB>query` per line. A query that names no sort gets
          ` sort:stars-desc`.#src("scripts/tollbooth_sweep.py", lines: (47, 51)) #src("scripts/tollbooth_sweep.py", lines: (69, 70))
          The file must be a regular `.tsv` file of at most 64 KB, and a slice is 1 to 40 letters, digits, `.`,
          `_` or `-`.#src("docs/design.md", lines: (194, 196))]),
        (route: ("sweep", "github"), title: [sweep], body: [It checks the budget and blocks first, so a refusal
          costs nothing, then sends the queries in batches, one GraphQL request
          each.#src("scripts/tollbooth_sweep.py", lines: (103, 109)) #src("scripts/tollbooth_graphql.py", lines: 169))]),
        (node: "raw", title: [raw.jsonl], body: [One row per hit: the repository's fields plus
          `slice`, `query`, `rank`, `total` and `fetched`.#src("scripts/tollbooth_sweep.py", lines: (80, 87))
          Descriptions lose their hidden characters.#src("scripts/tollbooth_graphql.py", lines: (87, 88))]),
        (route: ("rank", "table"), title: [rank], body: [One entry per repository, whatever the case
          of its name: the newest row by `fetched` wins, then the one with more stars. Its hits are the distinct
          queries that found it.#src("scripts/tollbooth_rank.py", lines: (188, 208)) #src("scripts/tollbooth_rank.py", lines: (136, 138))]),
        (route: ("repos", "github"), title: [repos], body: [Names on the command line come first, then the
          `--from` rows in rank's order, cut to `--top`. It asks for 20 repositories per request, or 5 with
          `--readme`.#src("scripts/tollbooth_repos.py", lines: (43, 56)) #src("scripts/tollbooth_repos.py", lines: (33, 34))]),
        (node: "details", title: [details.jsonl], body: [Each row adds the homepage, latest release,
          open issues and last commit; with `--readme`, the first of 7 README names at HEAD that has visible text,
          cut to `--readme-chars`.#src("SKILL.md", lines: (249, 253))]),
      ),
    )
  ]

  #panel[What happens when GitHub gives up on a batch?][
    #table(
      columns: (auto, 1fr, 1fr),
      table.header[Case][`sweep`][`repos`],
      [A batch is too heavy (502 or 504)], [Split in half#src("scripts/tollbooth_sweep.py", lines: (137, 142))],
        [Split in half#src("scripts/tollbooth_repos.py", lines: (107, 111))],
      [One item is still too heavy], [Tried once more with `first: 10`#src("scripts/tollbooth_sweep.py", lines: (143, 146)) #src("scripts/tollbooth_sweep.py", lines: 37)],
        [With `--readme`, tried once more without the README, marked `"incomplete": "too heavy"`#src("scripts/tollbooth_repos.py", lines: (112, 114)) #src("scripts/tollbooth_repos.py", lines: (130, 132))],
      [It is too heavy even then], [The sweep ends at once with exit 3; later batches are not sent#src("scripts/tollbooth_sweep.py", lines: 147) #src("docs/design.md", lines: (201, 202))],
        [An `"error": "too heavy"` row, and the run goes on#src("scripts/tollbooth_repos.py", lines: (115, 117))],
      [Part of an answer is missing], [The query's slice is counted as missing; after every row, exit 3 naming
        those slices#src("scripts/tollbooth_sweep.py", lines: (155, 156)) #src("scripts/tollbooth_sweep.py", lines: (110, 113)) #src("scripts/tollbooth_core.py", lines: 48)],
        [`"error": "not found"` for a NOT_FOUND, which doesn't fail the run; any other gap gives an error row or
        an `incomplete` field, and exit 3 after every row#src("scripts/tollbooth_repos.py", lines: (126, 138)) #src("scripts/tollbooth_repos.py", lines: (85, 87)) #src("scripts/tollbooth_core.py", lines: 48)],
    )

    #callout(kind: "warning", title: [Known limits])[
      `sweep` stops at once when a single query is still too heavy at `first: 10`, without naming the slices
      already missing. A query that only worked at `first: 10` returns at most 10 rows, and is not counted as
      partial.#src("docs/design.md", lines: (281, 283))
    ]
  ]

  #panel[How does rank decide what to print?][
    - *Filters.* `--min-stars`, `--pushed-since` and `--slice` drop entries; archived repositories and forks are
      left out unless asked for.#src("scripts/tollbooth_rank.py", lines: (224, 235))
    - *Order.* By stars, or with `--by hits` by hits then stars; ties go by name. `--top` keeps the
      first N.#src("scripts/tollbooth_rank.py", lines: (209, 213))
    - *Strict input.* A field of the wrong type stops the read with exit 2, naming the path, line and field,
      never a value from the file.#src("scripts/tollbooth_rank.py", lines: (160, 163)) #src("scripts/tollbooth_rank.py", lines: (166, 185)) #src("scripts/tollbooth_core.py", lines: 48)
    - *Clean cells.* Every text cell loses hidden characters, tabs, line breaks and `|`, and is cut to 100
      characters for a description, 80 for slices and 40 for the rest.#src("scripts/tollbooth_rank.py", lines: (276, 280)) #src("scripts/tollbooth_rank.py", lines: (35, 37))
    - *Safe Markdown.* In `md`, `[` and `]` become parentheses, `<`, `>` and backticks become spaces, and each
      link is built from the repository's name, never from its `url`.#src("scripts/tollbooth_rank.py", lines: (283, 287)) #src("scripts/tollbooth_rank.py", lines: (264, 266))

    `rank` makes no request: it needs no token, no state folder and no lock.#src("docs/design.md", lines: 209)
  ]
]
