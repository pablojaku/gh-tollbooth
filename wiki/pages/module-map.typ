#import "../typlore/src/typlore.typ": *

#let modules = flow(
  nodes: (
    cli: (pos: (0, 1), label: [tollbooth_cli], kind: "component", src: ("scripts/tollbooth_cli.py", (1, 3))),
    guard: (pos: (1, 0), label: [tollbooth_guard], kind: "component", src: ("scripts/tollbooth_guard.py", (1, 6))),
    research: (pos: (1, 2), label: [tollbooth_sweep\ tollbooth_repos], kind: "component"),
    rank: (pos: (0, 2), label: [tollbooth_rank], kind: "component", src: ("scripts/tollbooth_rank.py", (1, 8))),
    loop: (pos: (2, 1), label: [tollbooth_loop], kind: "component", src: ("scripts/tollbooth_loop.py", (1, 7))),
    graphql: (pos: (2, 2), label: [tollbooth_graphql], kind: "component", src: ("scripts/tollbooth_graphql.py", (1, 8))),
    throttle: (pos: (3, 0), label: [tollbooth_throttle], kind: "component", src: ("scripts/tollbooth_throttle.py", (1, 9))),
    state: (pos: (4, 0), label: [tollbooth_state], kind: "component", src: ("scripts/tollbooth_state.py", (1, 13))),
    http: (pos: (3, 2), label: [tollbooth_http], kind: "component", src: ("scripts/tollbooth_http.py", (1, 5))),
    github: (pos: (4, 2), label: [GitHub API], kind: "external"),
  ),
  edges: (
    ("cli", "guard", [call]),
    ("cli", "loop"),
    ("cli", "research"),
    ("cli", "rank"),
    ("research", "rank", [shortlist]),
    ("research", "graphql"),
    ("graphql", "loop", [fetch]),
    ("loop", "throttle", [turn]),
    ("throttle", "state"),
    ("loop", "http", [send]),
    ("http", "github"),
  ),
  spacing: (14mm, 10mm),
)

#wiki-page(
  slug: "module-map",
  title: "Which module does what, and which calls which?",
  layer: "L3",
  commit: "2be55f2bf4b7eeff9e23c6ed0562c2a9196d9c4b",
  summary: "Twelve Python modules in scripts/, each hiding one thing, started by a bash script through uv.",
  up: <request-path>,
)[
  #answer(scope: [The code under `scripts/` at commit `2be55f2`.])[
    gh-tollbooth is twelve Python modules in `scripts/`, started by the bash script `scripts/gh-tollbooth`
    through uv. Each module hides one thing, and the first line of its docstring says
    which.#src("docs/design.md", lines: (7, 10)) #src("docs/design.md", lines: (14, 26))

    - `tollbooth_cli` is the command line: it parses the commands with Click, prints, and maps errors to exit
      codes.#src("docs/design.md", lines: 15)
    - `tollbooth_loop`'s `Caller` is the one seam between a command and GitHub.#src("scripts/tollbooth_loop.py", lines: (15, 16))
    - `tollbooth_http.send()` is the only place that talks to GitHub.#src("docs/design.md", lines: 136)
  ]

  #panel[What does each module hide?][
    #table(
      columns: (auto, 1fr),
      table.header[File][What it hides],
      [`scripts/gh-tollbooth`], [How the command starts: uv, the locked environment, isolated mode#src("docs/design.md", lines: 14)],
      [`tollbooth_cli.py`], [The command line: `status`, `call`, `sweep`, `rank`, `repos`#src("docs/design.md", lines: 15)],
      [`tollbooth_core.py`], [Settings, exit codes, `TollboothError`, the clock seam, reading a file an agent names#src("docs/design.md", lines: 16)],
      [`tollbooth_text.py`], [The hidden-character rules#src("docs/design.md", lines: 17)],
      [`tollbooth_throttle.py`], [The lock and the rules for one turn: spacing, blocks, budgets, deadline#src("docs/design.md", lines: 18)],
      [`tollbooth_state.py`], [`state.db`: call times, blocks, budget charges, the backoff and the call log#src("docs/design.md", lines: 19)],
      [`tollbooth_loop.py`], [`Caller.fetch()`: one request through the throttle, and what GitHub's answer means#src("docs/design.md", lines: 20)],
      [`tollbooth_http.py`], [The token, one HTTPS request to `api.github.com`, and `classify()`#src("docs/design.md", lines: 21)],
      [`tollbooth_guard.py`], [The read-only guard for `call`#src("docs/design.md", lines: 22)],
      [`tollbooth_graphql.py`], [GraphQL documents, batched search and lookup, reading answers#src("docs/design.md", lines: 23)],
      [`tollbooth_sweep.py`], [The query file and `sweep()`#src("docs/design.md", lines: 24)],
      [`tollbooth_rank.py`], [Reading JSONL rows, `rank()` and the tables#src("docs/design.md", lines: 25)],
      [`tollbooth_repos.py`], [The shortlist and `repos()`#src("docs/design.md", lines: 26)],
    )
  ]

  #panel[Which module calls which?][
    #diagram-figure(
      modules,
      caption: [The main calls between modules; every module also uses `tollbooth_core` and `tollbooth_text`],
    )

    - `call` sends its one request through the `Caller` straight from the command line; `sweep` and `repos` go
      through `tollbooth_graphql`.#src("scripts/tollbooth_cli.py", lines: (199, 205)) #src("scripts/tollbooth_graphql.py", lines: 169) #src("scripts/tollbooth_graphql.py", lines: 202) #src("scripts/tollbooth_sweep.py", lines: 133) #src("scripts/tollbooth_repos.py", lines: 103)
    - `repos` builds its shortlist with `rank`'s own reader and order.#src("scripts/tollbooth_repos.py", lines: (54, 56))
    - `tollbooth_throttle` keeps the lock and the turn's rules; `state.db` itself is `tollbooth_state`'s, and the
      throttle reads and writes it through a `State`.#src("scripts/tollbooth_state.py", lines: (1, 13)) #src("scripts/tollbooth_throttle.py", lines: (1, 8)) #src("scripts/tollbooth_throttle.py", lines: 139) #src("scripts/tollbooth_throttle.py", lines: 240) #src("scripts/tollbooth_throttle.py", lines: 248)
    - Settings, exit codes and errors come from `tollbooth_core`; the hidden-character rules from
      `tollbooth_text`.#src("scripts/tollbooth_core.py", lines: 1) #src("scripts/tollbooth_text.py", lines: 1)
  ]

  #panel[How does the command start?][
    ```sh
    root=$(cd "$(dirname "$(realpath "$0")")/.." && pwd) || exit 1
    exec uv run --quiet --locked --project "$root" python -I "$root/scripts/tollbooth_cli.py" "$@"
    ```
    #src("scripts/gh-tollbooth", lines: (5, 6))

    The script finds its checkout through its own real path, so a symlink on `PATH` works. uv runs the CLI with the
    checkout's locked dependencies, building `.venv` on first use.#src("scripts/gh-tollbooth", lines: (2, 3)) #src("scripts/gh-tollbooth", lines: 5)
    Python runs in isolated mode (`-I`), so `PYTHONPATH` and the user's site-packages can't put code into the
    process that reads the token.#src("scripts/gh-tollbooth", lines: (3, 4))
    Isolated mode also leaves the script's own folder off the import path, so the CLI adds it
    back.#src("scripts/tollbooth_cli.py", lines: 22)
  ]

  #panel[Where are the seams for tests?][
    The tests replace only the edges: the HTTP send, the token and the clock. They never touch the
    network.#src("docs/design.md", lines: (28, 29))
    The clock is a seam on purpose: production uses the system clock, and the tests pass a fake that never
    sleeps.#src("scripts/tollbooth_core.py", lines: (5, 6)) #src("scripts/tollbooth_core.py", lines: (98, 99))
  ]
]
