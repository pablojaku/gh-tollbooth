#import "../typlore/src/typlore.typ": *

#wiki-page(
  slug: "batched-graphql-search",
  title: "Why does gh-tollbooth search for repositories through GraphQL, a few searches per request?",
  layer: "L1",
  commit: "b73fd53aa56df7d1d06eed58b9e9b4a74a87fff9",
  summary: "Several repository searches in one GraphQL request cost about one point and spare the 30-a-minute search bucket.",
  up: <what-is-gh-tollbooth>,
  down: (<research-pipeline>,),
)[
  #answer(scope: [Repository search by `sweep`. Code search has no GraphQL form.#src("SKILL.md", lines: 47) #src("SKILL.md", lines: (40, 42))])[
    Because a GraphQL search doesn't spend the 30-a-minute `search` bucket, and several searches packed into
    one GraphQL request cost little: 5 searches with 20 results each cost 1 point.#src("SKILL.md", lines: (40, 42))

    - The skill measured 5 aliased searches of 20 results each, plus topics, in one request: it cost 1 point
      and took about 5 s.#src("SKILL.md", lines: (41, 42))
    - GitHub stops a request that runs longer than 10 s, so each request is kept to about 100 results.#src("SKILL.md", lines: (35, 36)) #src("SKILL.md", lines: (43, 44))
    - `sweep` does the packing: at most 100 results and at most 6 searches per request.#src("scripts/tollbooth_sweep.py", lines: (35, 36))
  ]

  #panel[How do several searches fit in one request?][
    A GraphQL request can ask for the same kind of field several times, each under its own name, called an
    alias.
    gh-tollbooth names its searches `q0`, `q1`, ... and passes each search text as a variable of its own, so no
    search text is written into the document.#src("scripts/tollbooth_graphql.py", lines: (162, 168)) #src("scripts/tollbooth_graphql.py", lines: (235, 241))

    The number of searches per request depends on how many results each one asks for (`--first`, 20 by
    default): 100 results divided by `--first`, but never more than 6.#src("scripts/tollbooth_sweep.py", lines: 104) #src("scripts/tollbooth_cli.py", lines: (216, 217))

    #table(
      columns: (auto, auto),
      table.header[`--first`][Searches per request],
      [10], [6],
      [17], [5],
      [20 (the default)], [5],
      [100], [1],
    )
    #src("tests/test_sweep.py", lines: (155, 159))

    At the default, 50 searches take about 10 requests, about a minute, and about 10 points.#src("SKILL.md", lines: (87, 88))
  ]

  #panel[What makes a GraphQL request expensive?][
    - Cost is roughly the requests needed for every connection, divided by 100 and rounded, with a minimum of
      1.#src("references/queries.md", lines: 134)
    - A nested connection runs once per parent node: `search(first: 50) { … topics(first: 6) }` counts 50 topic
      requests.#src("references/queries.md", lines: (135, 136))
    - Plain fields and `object(expression:)` lookups are free.#src("references/queries.md", lines: 137)
    - About 20 `repository(owner:, name:)` lookups in one request cost about 1 point. `repos` asks
      for 20 per request, or 5 with READMEs.#src("references/queries.md", lines: (141, 142))
  ]

  #panel[How do you get past 1,000 results?][
    A search returns at most 1,000 results, so a topic is split into narrower queries rather than paged
    deep.#src("SKILL.md", lines: (45, 46))
    A query file can split one topic by star band:

    ```
    wiki	llm wiki stars:>=1000
    wiki	llm wiki stars:200..999
    wiki	llm wiki stars:50..199
    ```
    #src("references/queries.md", lines: (35, 40))

    `sweep` adds ` sort:stars-desc` to a query that names no sort, so each band starts with its most-starred
    repositories.#src("scripts/tollbooth_sweep.py", lines: (69, 70)) #src("scripts/tollbooth_sweep.py", lines: 34)
    How the rows are merged: @research-pipeline
  ]
]
