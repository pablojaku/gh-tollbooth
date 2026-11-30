#import "../typlore/src/typlore.typ": *

#wiki-page(
  slug: "rate-limit-buckets",
  title: "What are GitHub's rate-limit buckets, and why do all agents on a machine share them?",
  layer: "L1",
  commit: "2be55f2bf4b7eeff9e23c6ed0562c2a9196d9c4b",
  summary: "GitHub counts requests per login in separate buckets, so every agent with that login drains the same ones.",
  up: <what-is-gh-tollbooth>,
  down: (<rate-limit-handling>,),
)[
  #answer(scope: [GitHub's limits for a signed-in user, as the skill recorded them in November 2026.#src("SKILL.md", lines: (24, 25))])[
    Every agent on a machine spends from the same GitHub rate-limit buckets, because they all use the same GitHub login.#src("SKILL.md", lines: (13, 14))

    - gh-tollbooth tracks four buckets: `graphql`, `core`, `search` and `code_search`.#src("scripts/tollbooth_throttle.py", lines: (35, 36))
    - Their limits range from 5,000 points an hour for `graphql` to 10 requests a minute for
      `code_search`.#src("SKILL.md", lines: (29, 31))
    - Secondary limits apply to all buckets together, on top of each bucket's own.#src("SKILL.md", lines: (34, 35))
    - So one careless loop, or five subagents each searching GitHub, starves every session on the
      machine.#src("SKILL.md", lines: (14, 15))
  ]

  #panel[Which bucket does each request spend?][
    #table(
      columns: (auto, auto, 1fr, auto),
      table.header[Bucket][GitHub's limit][Spent by][gh-tollbooth spacing],
      [`graphql`], [5,000 points/hr], [`sweep`, `repos`, `call -- api graphql`], [1 s],
      [`search`], [30 requests/min], [`call -- api search/...` (except code)], [2.2 s],
      [`code_search`], [10 requests/min], [`call -- api search/code`], [6.5 s],
      [`core`], [5,000 requests/hr], [`call` with any other REST path], [0.5 s],
    )
    #src("SKILL.md", lines: (27, 32)) #src("scripts/tollbooth_throttle.py", lines: 35)

    gh-tollbooth picks the bucket from the request's path: `graphql`, then any path under `search/code`, then the
    rest of `search/`, and `core` for everything else.#src("scripts/tollbooth_throttle.py", lines: (63, 70))
    The spacing is the shortest gap gh-tollbooth leaves between two calls to the same bucket. Read more:
    @taking-turns

    `gh-tollbooth status` shows the live counts, and GitHub doesn't charge for it.#src("SKILL.md", lines: (24, 25))
  ]

  #panel[How does GitHub say a limit is reached?][
    - *A primary limit*: one bucket's own count is used up. GitHub answers 403 or 429 with
      `X-RateLimit-Remaining: 0`, and the bucket named in `X-RateLimit-Resource` waits until
      `X-RateLimit-Reset`, counted on
      GitHub's own clock (the answer's `Date` header) plus 2 s.#src("docs/design.md", lines: 102) #src("docs/design.md", lines: (110, 111)) #src("scripts/tollbooth_http.py", lines: 307)
    - *A secondary limit*: all buckets together went too fast. GitHub's secondary limits are 100 concurrent
      requests, 2,000 GraphQL points a minute and 900 REST points a minute.#src("SKILL.md", lines: (34, 35))
      A secondary limit blocks every bucket.#src("SKILL.md", lines: (52, 53))
    - *A request that runs too long*: GitHub stops any request after 10 s and answers 502 or 504, and the
      timeout costs extra points.#src("SKILL.md", lines: (35, 36))

    GitHub has more counters than these four, such as `dependency_sbom`. A limit on one of those is not shared:
    only that call stops, with exit 75.#src("SKILL.md", lines: (50, 52))
    How gh-tollbooth reads each answer: @rate-limit-handling
  ]

  #panel[Why can't each agent watch its own limits?][
    Every agent uses the same GitHub login, so all of them share every bucket.#src("SKILL.md", lines: (13, 14)) Running several subagents with raw `gh search` or `gh api`
    in parallel empties the 30-a-minute `search` bucket in seconds and trips secondary limits for every session
    on the machine.#src("SKILL.md", lines: (167, 168))

    gh-tollbooth records each limit GitHub reports in shared state, so every agent on the machine honours
    it.#src("SKILL.md", lines: (262, 265))
    Even GitHub's own count is not exact: two reads in a row disagreed by about 50 points, so the skill keeps a
    500-point reserve.#src("SKILL.md", lines: (54, 55))
  ]
]
