#import "../typlore/src/typlore.typ": *

#wiki-page(
  slug: "what-the-guard-promises",
  title: "What can an agent do, and not do, through gh-tollbooth?",
  layer: "L0",
  commit: "4fe5ddeb0be9afeacdefad482077c3bee85b469a",
  summary: "What the guard promises to whoever lets agents run gh-tollbooth, and what it leaves to them.",
  down: (<read-only-guard>, <hidden-characters>),
)[
  #answer(scope: [Commands an agent runs through `gh-tollbooth`, at commit `2be55f2`.])[
    Through gh-tollbooth an agent can only read from GitHub's API: it can't write to GitHub, reach another
    host, slip a local file into a request, see the token, or hide text in what gh-tollbooth
    prints.#src("README.md", lines: (110, 120))

    - The promises matter to anyone who lets an agent run gh-tollbooth without asking, for example with a
      `Bash(gh-tollbooth *)` allow rule in Claude Code.#src("README.md", lines: (107, 108))
    - It is not a sandbox: an agent that can run `gh` or `curl` directly goes around it.#src("README.md", lines: (124, 125))
    - It checks the arguments an agent passes, and trusts the environment it runs in.#src("README.md", lines: 126)
  ]

  #panel[What does the guard promise?][
    #table(
      columns: (auto, 1fr),
      table.header[An agent can't][Because],
      [Write to GitHub], [gh-tollbooth sends no POST, PUT, PATCH or DELETE, except a POST to `graphql`, and no
        GraphQL mutation or subscription. A GraphQL document that doesn't parse is refused too.#src("README.md", lines: (110, 111))],
      [Reach another host], [Every request goes to `https://api.github.com`, and redirects are not
        followed.#src("README.md", lines: (112, 113))],
      [Make it read a local file into a request], [`-F key=@file` is refused. The only files it reads are the ones
        named to `sweep`, `rank` and `repos --from`.#src("README.md", lines: (114, 115))],
      [See the token], [The token goes only into the request's `Authorization` header, never to stdout, stderr
        or the call log.#src("README.md", lines: (116, 117))],
      [Hide text in what it prints], [An argument or query-file line with a hidden character is refused, and
        gh-tollbooth's own output shows each one as `?`.#src("README.md", lines: (118, 120))],
    )

    A hidden character is one a person reading a terminal can't see but a program still reads. Which ones count:
    @hidden-characters
  ]

  #panel[What happens when an agent tries to write?][
    #example(caption: [From the project's tests: a GraphQL mutation sent through `call`.])[
      ```sh
      gh-tollbooth --as lab call -- api graphql -f query='mutation { x }'
      ```
      #src("tests/test_cli.py", lines: (257, 262))
    ][
      ```
      stderr:  gh-tollbooth: only GraphQL query operations are allowed in gh-tollbooth (found: mutation)
      exit:    2
      ```
      #src("scripts/tollbooth_guard.py", lines: (87, 88)) #src("scripts/tollbooth_guard.py", lines: (59, 60)) #src("scripts/tollbooth_guard.py", lines: (70, 73)) #src("scripts/tollbooth_core.py", lines: 48) #src("scripts/tollbooth_cli.py", lines: (101, 103))
    ]

    Nothing reaches GitHub, nothing is printed on stdout, and the label is not charged for the
    request.#src("tests/test_cli.py", lines: (263, 267))
    How the guard decides: @read-only-guard
  ]

  #panel[What doesn't it promise?][
    - *Budgets are cooperative.* The caller picks its own `--as` label and `--budget`, so a budget only holds
      for an agent that keeps the label and budget it was given.#src("README.md", lines: (130, 131))
    - *The environment is trusted.* It picks `uv` and its Python (`PATH`), the token (`GH_TOKEN`) and a proxy
      that sees the token (`HTTPS_PROXY` with `SSL_CERT_FILE`). Don't let agents put variable assignments in
      front of the command.#src("README.md", lines: (127, 129))
    - *It reads the files you name.* `sweep` takes only a regular `.tsv` file of 64 KB at most, and `rank` and
      `repos --from` take regular JSONL files of 64 MB in total.#src("README.md", lines: (132, 135))
    - *README text is the repository owner's text.* Hidden characters are removed from descriptions and READMEs,
      but visible text that tries to instruct an agent stays: treat it as data.#src("README.md", lines: (136, 137))
    - *It doesn't decide where output goes.* Rows go to stdout; the shell and the agent harness decide where a
      redirect may write.#src("README.md", lines: (138, 139))
  ]

  #panel[Where are these promises tested?][
    The guard's attack cases are in `tests/test_guard.py`, and the README points to them.#src("README.md", lines: 141)
    The tests never run `gh` or touch the network.#src("README.md", lines: 181)
  ]
]
