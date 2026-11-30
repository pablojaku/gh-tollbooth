#import "../typlore/src/typlore.typ": *

#wiki-page(
  slug: "settings-and-install",
  title: "How is gh-tollbooth installed, started and configured?",
  layer: "L3",
  commit: "4fe5ddeb0be9afeacdefad482077c3bee85b469a",
  summary: "Clone it, link the script onto PATH, and change four TOLLBOOTH_* variables if the defaults don't fit.",
  up: <shared-state>,
)[
  #answer(scope: [macOS or Linux, with uv and a GitHub token.#src("README.md", lines: (42, 47))])[
    Clone the repository into an agent's skills folder, link `scripts/gh-tollbooth` onto `PATH`, and set any of
    four `TOLLBOOTH_*` environment variables to change a default.#src("README.md", lines: (51, 55)) #src("README.md", lines: (98, 103))

    - The first run builds the clone's `.venv`, so it takes a few seconds; after that the script starts at
      once.#src("README.md", lines: (58, 59))
    - A bad `TOLLBOOTH_DEADLINE`, `TOLLBOOTH_MAX_WAIT` or `TOLLBOOTH_STATE_DIR` is ignored with one line on stderr,
      and the default is used.#src("README.md", lines: (94, 95))
    - A `TOLLBOOTH_AS` that isn't a valid label is a usage error, exit 2.#src("README.md", lines: (95, 96))
  ]

  #panel[How is it installed?][
    ```sh
    git clone https://github.com/pablojaku/gh-tollbooth ~/.claude/skills/gh-tollbooth
    ln -s ~/.claude/skills/gh-tollbooth/scripts/gh-tollbooth ~/.local/bin/gh-tollbooth
    gh-tollbooth status
    ```
    #src("README.md", lines: (51, 55))

    `~/.claude/skills` is where Claude Code looks for skills; another agent can clone it into its own skills
    folder and keep the symlink. `~/.local/bin` must be on `PATH`.#src("README.md", lines: (57, 59))
    uv fetches Python 3.11 or newer and the libraries on first use, and `.python-version` pins
    3.14.#src("README.md", lines: (43, 45)) #src("pyproject.toml", lines: 5) #src(".python-version", lines: 1)
  ]

  #panel[Which settings are there?][
    #table(
      columns: (auto, 1fr, auto),
      table.header[Variable][Meaning][Default],
      [`TOLLBOOTH_STATE_DIR`], [The state folder, an absolute path, so every agent finds the same
        one#src("scripts/tollbooth_core.py", lines: (172, 175))], [`~/.cache/gh-tollbooth`#src("scripts/tollbooth_core.py", lines: (129, 130))],
      [`TOLLBOOTH_DEADLINE`], [Seconds one call may take, waits included; 1 to
        999,999#src("scripts/tollbooth_core.py", lines: (164, 167))], [100#src("scripts/tollbooth_core.py", lines: 44)],
      [`TOLLBOOTH_MAX_WAIT`], [The longest block or backoff one call sleeps through, in seconds; 1 to
        999,999#src("scripts/tollbooth_core.py", lines: (168, 171))], [60#src("scripts/tollbooth_core.py", lines: 45)],
      [`TOLLBOOTH_AS`], [The label used when `--as` is not given#src("scripts/tollbooth_cli.py", lines: (137, 138))],
        [`anon`#src("scripts/tollbooth_cli.py", lines: 83)],
    )
  ]

  #panel[How are the settings read?][
    - pydantic-settings reads every variable with the `TOLLBOOTH_` prefix, and an empty one counts as
      unset.#src("scripts/tollbooth_core.py", lines: (159, 162))
    - Seconds must be whole digits: `" 45"`, `"4_5"` and `"45.0"` are refused, though pydantic alone would take
      them.#src("scripts/tollbooth_core.py", lines: (133, 137))
    - A bad value logs one line, with the value cut short, and the default is used
      instead.#src("scripts/tollbooth_core.py", lines: (147, 156))
    - The reason: a typo in one agent's environment must not stop its calls.#src("scripts/tollbooth_core.py", lines: (3, 4))

    A test runs the CLI with `TOLLBOOTH_DEADLINE=150.5` and checks that it still exits 0, with one stderr line
    that names the variable.#src("tests/test_cli.py", lines: (479, 484))
  ]

  #panel[How does it find the GitHub token?][
    + `GH_TOKEN`, then `GITHUB_TOKEN`, in the GitHub CLI's own order.#src("scripts/tollbooth_http.py", lines: (106, 111))
    + Otherwise `gh auth token --hostname github.com`, with a 15 s limit.#src("scripts/tollbooth_http.py", lines: (112, 114)) #src("scripts/tollbooth_http.py", lines: 60)
      It runs with a stripped-down environment: no agent secrets and no `GH_HOST`.#src("scripts/tollbooth_http.py", lines: (53, 59))
    + A token must be 1 to 1,024 printable ASCII characters, so no space or line break can reach the
      header.#src("scripts/tollbooth_http.py", lines: 44) #src("scripts/tollbooth_http.py", lines: (100, 103))

    The token is asked for once per command, then kept.#src("scripts/tollbooth_loop.py", lines: (44, 52)) #src("scripts/tollbooth_loop.py", lines: (37, 38))
    gh-tollbooth never runs `gh` for anything else.#src("README.md", lines: 47)
  ]
]
