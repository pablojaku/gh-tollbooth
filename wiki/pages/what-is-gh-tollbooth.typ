#import "../typlore/src/typlore.typ": *

#wiki-page(
  slug: "what-is-gh-tollbooth",
  title: "What does gh-tollbooth do for agents that research GitHub?",
  layer: "L0",
  commit: "b73fd53aa56df7d1d06eed58b9e9b4a74a87fff9",
  summary: "One polite, shared, read-only line to GitHub for every AI agent on a machine.",
  down: (<rate-limit-buckets>, <taking-turns>, <budgets>, <batched-graphql-search>, <exit-codes>),
)[
  #answer(scope: [gh-tollbooth, on macOS or Linux.#src("README.md", lines: 24)])[
    gh-tollbooth is a small command that AI agents run instead of `gh api` or `curl`, so that every agent on
    one machine shares one polite, read-only request stream to GitHub.#src("README.md", lines: 3) #src("README.md", lines: (7, 9))

    - Agents on one machine use the same GitHub login, so they share every rate limit: one agent in a loop,
      or five subagents searching at once, can lock every session out until the limit resets.#src("README.md", lines: (5, 7))
    - gh-tollbooth lets one request through at a time, with a gap between calls, so all the agents' calls
      become one stream.#src("README.md", lines: (11, 12))
    - When GitHub reports a limit, every agent on the machine waits or stops with a clear exit code.#src("README.md", lines: (13, 14))
    - It only reads: it never asks GitHub to change anything.#src("README.md", lines: 15)
  ]

  #panel[Who talks to whom?][
    #diagram-figure(
      flow(
        nodes: (
          agent: (pos: (0, 0), label: [Agent], kind: "actor"),
          sub: (pos: (0, 1), label: [Subagent], kind: "actor"),
          toll: (pos: (1, 0.5), label: [gh-tollbooth], kind: "component"),
          state: (pos: (1, 1.5), label: [Shared state\ folder], kind: "store"),
          github: (pos: (2, 0.5), label: [GitHub API], kind: "external"),
        ),
        edges: (
          ("agent", "toll", [command]),
          ("sub", "toll", [command]),
          ("toll", "github", [one at a time]),
          (from: "toll", to: "state", marks: "-"),
        ),
        spacing: (24mm, 9mm),
      ),
      caption: [Every agent's GitHub calls pass through one gh-tollbooth stream],
    )

    Each agent runs the `gh-tollbooth` command.#src("scripts/gh-tollbooth", lines: (2, 6))
    What the agents share lives in one folder: the turn-taking lock, the rate-limit blocks, the budgets and a
    log of recent calls.#src("README.md", lines: (72, 74)) #src("docs/design.md", lines: (47, 48))
    gh-tollbooth gets its token from the GitHub CLI's login, or from `GH_TOKEN` or `GITHUB_TOKEN`.#src("README.md", lines: (28, 29))
  ]

  #panel[What goes in, and what comes out?][
    A typical research task searches for repositories, ranks them, and prints a table:

    #example(caption: [The commands come from the README. The table row shows what `rank --format md`
      prints, taken from the project's tests, so the repository has a test name (`o/a`).])[
      ```sh
      printf 'cli\ttopic:cli language:go stars:>=500\n' > q.tsv
      gh-tollbooth sweep q.tsv > raw.jsonl
      gh-tollbooth rank raw.jsonl --top 20 --format md
      ```
      #src("README.md", lines: (48, 50))
    ][
      ```
      | Stars | Hits | Pushed | Fetched | Repo | Lang | Slices | Description |
      |---:|---:|---|---|---|---|---|---|
      | 18,400 | 2 | 2026-11-01 | 2026-11-20 | [o/a](https://github.com/o/a) | Python | x,y | about o/a |
      ```
      #src("tests/test_rank.py", lines: (268, 273))
    ]

    Each line of `q.tsv` is a slice, a tab and a search query; the slice names the part of the topic the query
    covers.#src("README.md", lines: 57)
    `sweep` sends many searches in a few requests, and `rank` merges and sorts the results without asking
    GitHub again.#src("README.md", lines: (16, 17))
    How the batching saves requests: @batched-graphql-search
  ]

  #panel[What does an agent see when GitHub says stop?][
    #example(caption: [From the project's tests: GitHub answers 403 with no requests left in the `core`
      bucket. The real message shows the time the limit ends.])[
      ```sh
      gh-tollbooth call -- api repos/o/r
      ```
      GitHub answers `403` with `X-RateLimit-Remaining: 0` and a reset time.#src("tests/test_cli.py", lines: (291, 294))
    ][
      ```
      stdout:  {"message": "API rate limit exceeded"}
      stderr:  gh-tollbooth: <bucket> is rate-limited until HH:MM:SS. Stop and report; do not retry in a loop.
      exit:    75
      ```
      #src("tests/test_cli.py", lines: (295, 296)) #src("scripts/tollbooth_throttle.py", lines: (115, 119)) #src("scripts/tollbooth_core.py", lines: 48) #src("scripts/tollbooth_cli.py", lines: (101, 103)) #src("scripts/tollbooth_throttle.py", lines: (287, 289))
    ]

    The agent still gets GitHub's own answer, and one line that tells it what to do.
    Every exit code has one meaning and one next step: @exit-codes
  ]

  #panel[What can an agent ask it to do?][
    #table(
      columns: (auto, 1fr, auto),
      table.header[Command][What it does][Asks GitHub?],
      [`status`], [Shows the rate-limit buckets and the recent calls], [Once, and GitHub doesn't count it#src("README.md", lines: 46) #src("scripts/tollbooth_cli.py", lines: (163, 165))],
      [`call`], [Makes one read-only API request, written the way `gh api` takes it], [Once#src("scripts/tollbooth_cli.py", lines: (192, 196))],
      [`sweep`], [Runs many repository searches, a few per request], [One GraphQL request for a few searches#src("scripts/tollbooth_cli.py", lines: 223)],
      [`rank`], [Merges, filters and sorts the rows a sweep wrote], [Never#src("scripts/tollbooth_cli.py", lines: 275)],
      [`repos`], [Fetches details, and READMEs if asked, for a shortlist], [Once per batch#src("scripts/tollbooth_cli.py", lines: 304) #src("README.md", lines: 17) #src("scripts/tollbooth_repos.py", lines: 5) #src("scripts/tollbooth_repos.py", lines: (78, 79))],
    )

    A subagent can be given its own cap: `--as LABEL --budget N` limits the GitHub requests it
    makes.#src("README.md", lines: 18)
    Read more: @budgets
  ]

  #panel[What exists today, and what does it need?][
    - Version 0.1.0 of a Python command, run through uv.#src("pyproject.toml", lines: (1, 5)) #src("README.md", lines: (25, 27))
    - It ships as an agent skill: its `SKILL.md` teaches an agent when and how to use it.#src("README.md", lines: 20)
    - It needs macOS or Linux, uv, and a GitHub token.#src("README.md", lines: (24, 29))
    - Its tests run on Python 3.11 and 3.15, on Ubuntu and macOS, and never touch the network.#src(".github/workflows/test.yml", lines: (16, 18)) #src("README.md", lines: 132)
  ]
]
