#import "../typlore/src/typlore.typ": *

#let verdict = flow(
  nodes: (
    answer: (pos: (0, 1), label: [GitHub's\ answer], kind: "external"),
    classify: (pos: (1, 1), label: [Rate limit?], kind: "decision", src: ("scripts/tollbooth_http.py", (282, 310))),
    plain: (pos: (2, 0), label: [Returned\ as it is], kind: "component"),
    one: (pos: (2, 1), label: [Block one\ bucket], kind: "store"),
    every: (pos: (2, 2), label: [Block every\ bucket], kind: "store"),
    heavy: (pos: (2, 3), label: [Exit 3], kind: "stop"),
  ),
  edges: (
    ("answer", "classify"),
    ("classify", "plain", [no]),
    ("classify", "one", [primary]),
    ("classify", "every", [secondary]),
    ("classify", "heavy", [gave up]),
  ),
  spacing: (40mm, 14mm),
)

#wiki-page(
  slug: "rate-limit-handling",
  title: "How does gh-tollbooth tell a rate limit from an error, and when does it wait or stop?",
  layer: "L2",
  commit: "2be55f2bf4b7eeff9e23c6ed0562c2a9196d9c4b",
  summary: "classify() reads the status code and headers, never error text; short waits are slept, long ones end in exit 75.",
  up: <rate-limit-buckets>,
  down: (<module-map>,),
)[
  #answer(scope: [Requests that take a turn through the throttle. `status` doesn't (last panel).])[
    gh-tollbooth decides from GitHub's HTTP status code and rate-limit headers, never from error text, which can
    echo a query.#src("docs/design.md", lines: (94, 95))

    - It looks at the body in only two narrow cases, and never reads what the errors say.#src("docs/design.md", lines: (95, 97))
    - A primary limit blocks the one bucket GitHub names; a secondary limit blocks every
      bucket.#src("scripts/tollbooth_loop.py", lines: (115, 120))
    - A call sleeps through a wait of up to `TOLLBOOTH_MAX_WAIT`, 60 s by default, with the lock released; a
      longer wait exits 75 at once.#src("docs/design.md", lines: 117) #src("scripts/tollbooth_core.py", lines: 45)
    - A call takes at most 4 rate-limited answers; the fourth exits 75.#src("scripts/tollbooth_throttle.py", lines: 34) #src("scripts/tollbooth_throttle.py", lines: (207, 211))
  ]

  #panel[What does each kind of answer mean?][
    #compare(
      verdict,
      caption: [`classify()` sorts every answer into one of four outcomes],
      layout: "stack",
      cases: (
        (title: [Not a limit], route: ("answer", "classify", "plain"), body: [A permission 403, a 404, or GraphQL
          data next to a NOT_FOUND error is not a limit: it goes back to the command as it
          is.#src("scripts/tollbooth_http.py", lines: 294) #src("scripts/tollbooth_http.py", lines: (303, 304)) #src("scripts/tollbooth_loop.py", lines: (79, 82)) #src("scripts/tollbooth_loop.py", lines: 121) #src("scripts/tollbooth_throttle.py", lines: (203, 204))]),
        (title: [Primary limit], route: ("answer", "classify", "one"), body: [A 403 or 429, or a spent GraphQL 200,
          with `X-RateLimit-Remaining: 0` and a reset time: a primary limit, with a wait until 2 s
          after the reset.#src("scripts/tollbooth_http.py", lines: (303, 307))]),
        (title: [Secondary limit], route: ("answer", "classify", "every"), body: [`Retry-After` on a 403, a 429 or
          a GraphQL 200, or a 429 without the headers, or a 403 that links GitHub's secondary-limit page: every
          bucket waits.#src("scripts/tollbooth_http.py", lines: (300, 302)) #src("scripts/tollbooth_http.py", lines: (308, 309)) #src("scripts/tollbooth_loop.py", lines: (119, 120))]),
        (title: [GitHub gave up], route: ("answer", "classify", "heavy"), body: [A 502 or 504 means GitHub stopped
          working on the request. It is classified once, in the request's `send`, and comes back as a `Stop`: the
          turn raises it at once as exit 3, with advice to make a GraphQL query
          lighter.#src("scripts/tollbooth_http.py", lines: (298, 299)) #src("scripts/tollbooth_loop.py", lines: (80, 81)) #src("scripts/tollbooth_loop.py", lines: (124, 129)) #src("scripts/tollbooth_throttle.py", lines: (205, 206)) #src("scripts/tollbooth_core.py", lines: 48)]),
      ),
    )
  ]

  #panel[How long is the wait?][
    #table(
      columns: (auto, 1fr),
      table.header[GitHub said][gh-tollbooth waits],
      [Primary limit], [Until the reset time plus 2 s, measured from the `Date` header of GitHub's answer (the local
        clock if it has none that parses), and at least 1 s#src("scripts/tollbooth_http.py", lines: (271, 279)) #src("scripts/tollbooth_http.py", lines: 307)],
      [Secondary limit with `Retry-After`], [That many seconds, and at least 1 s#src("scripts/tollbooth_http.py", lines: 302)],
      [Secondary limit without `Retry-After`], [A shared backoff: 60 s, doubled on each such answer to any agent,
        and reset only by a clean answer, one that is neither a limit nor a 502 or 504#src("scripts/tollbooth_state.py", lines: (178, 181)) #src("scripts/tollbooth_state.py", lines: (222, 229)) #src("scripts/tollbooth_state.py", lines: 38) #src("scripts/tollbooth_throttle.py", lines: (257, 258))],
    )

    Every wait is cut to 3,600 s before it is recorded, since GitHub's limits reset
    hourly.#src("scripts/tollbooth_state.py", lines: 191) #src("scripts/tollbooth_state.py", lines: 39)
    So the first secondary limit without `Retry-After` blocks every bucket for 60 s, and the call sleeps and
    tries again if that fits its deadline. The second is 120 s, over `TOLLBOOTH_MAX_WAIT`, so the call exits 75
    at once.#src("docs/design.md", lines: (112, 116))
  ]

  #panel[When does a call stop instead of waiting?][
    + The wait is longer than `TOLLBOOTH_MAX_WAIT`: exit 75.#src("scripts/tollbooth_throttle.py", lines: (117, 118)) #src("scripts/tollbooth_core.py", lines: 48)
    + It is the fourth rate-limited answer: exit 75, whatever the wait.#src("scripts/tollbooth_throttle.py", lines: 34) #src("scripts/tollbooth_throttle.py", lines: (209, 210)) #src("scripts/tollbooth_core.py", lines: 48)
    + The limit is on a counter gh-tollbooth doesn't track: the limit names no tracked bucket,
      and the call stops with exit 75.#src("scripts/tollbooth_loop.py", lines: (115, 118)) #src("scripts/tollbooth_throttle.py", lines: (209, 210)) #src("scripts/tollbooth_throttle.py", lines: (42, 43)) #src("scripts/tollbooth_core.py", lines: 48)
    + After the wait, less than 15 s would be left before the deadline, or half the deadline if that is
      shorter: exit 75 for a rate-limit wait, 76 for any other. Waiting for the lock ends at that same moment,
      with exit 76.#src("scripts/tollbooth_throttle.py", lines: (99, 108)) #src("scripts/tollbooth_throttle.py", lines: (117, 120)) #src("scripts/tollbooth_throttle.py", lines: 30) #src("scripts/tollbooth_throttle.py", lines: 239) #src("scripts/tollbooth_throttle.py", lines: (168, 169)) #src("scripts/tollbooth_core.py", lines: (46, 48)) #src("scripts/tollbooth_throttle.py", lines: (90, 91))
    + GitHub answers 502 or 504: exit 3, with no wait and no block, and the shared backoff keeps its
      count.#src("scripts/tollbooth_throttle.py", lines: (205, 206)) #src("scripts/tollbooth_throttle.py", lines: (256, 258)) #src("scripts/tollbooth_core.py", lines: 48) #src("scripts/tollbooth_loop.py", lines: (80, 81)) #src("scripts/tollbooth_loop.py", lines: (124, 129)) #src("scripts/tollbooth_http.py", lines: (298, 299))

    When a call stops on GitHub's own answer, `call` still prints that answer before it
    exits.#src("scripts/tollbooth_cli.py", lines: (206, 208))
  ]

  #panel[Why read headers and not the error text?][
    Error text is not used to decide about rate limits, because it can echo a query.#src("scripts/tollbooth_http.py", lines: (14, 15))
    The body is read in two narrow cases only:

    - A 403's `documentation_url`, which GitHub sets: a secondary limit can arrive without headers. It counts only
      when it is GitHub's secondary-limit page.#src("scripts/tollbooth_http.py", lines: (15, 17)) #src("scripts/tollbooth_http.py", lines: (242, 254))
    - Whether a GraphQL 200 with nothing left has errors and no data, which is how GitHub reports a spent GraphQL
      limit.#src("scripts/tollbooth_http.py", lines: (17, 18)) #src("scripts/tollbooth_http.py", lines: (257, 268))

    A stop message repeats GitHub's name for the limit only if it is a plain lower-case name, because header text
    could drive the terminal.#src("scripts/tollbooth_loop.py", lines: (111, 113)) #src("scripts/tollbooth_text.py", lines: 20) #src("scripts/tollbooth_loop.py", lines: 117)
  ]

  #panel[Why does `status` skip the throttle?][
    `status` asks GitHub for `GET rate_limit` directly, not through a turn. GitHub doesn't count that request
    against any bucket, and `status` is what you run while buckets are blocked.#src("docs/design.md", lines: (127, 129))
    Through the throttle it would sit behind the very block it is meant to show, and charge a budget for a free
    request.#src("docs/design.md", lines: (129, 131))

    So it takes no turn, makes no charge, keeps no call gap and writes no log line, and it has its own 30 s
    timeout.#src("scripts/tollbooth_loop.py", lines: (90, 95)) #src("scripts/tollbooth_loop.py", lines: 33)
    It then adds what gh-tollbooth knows: the blocks in `state.db` and the recent calls from the
    log.#src("scripts/tollbooth_cli.py", lines: (171, 183)) #src("scripts/tollbooth_state.py", lines: (132, 134)) #src("scripts/tollbooth_state.py", lines: (145, 150)) #src("scripts/tollbooth_state.py", lines: (113, 114)) #src("scripts/tollbooth_state.py", lines: 119)
  ]
]
