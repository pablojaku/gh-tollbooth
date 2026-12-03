# gh-tollbooth

gh-tollbooth is a small command that AI agents run instead of `gh api` or `curl`, so that every agent on one machine shares one polite, read-only request stream to GitHub.

## Overview

- Agents on one machine use the same GitHub login, so they share every rate limit: one agent in a loop, or five subagents searching at once, can lock every session out until the limit resets.
- gh-tollbooth lets one request through at a time, with a gap between calls, so all the agents’ calls become one stream.
- When GitHub reports a limit on a shared bucket, every agent on the machine waits or stops with a clear exit code.
- It only reads: it never asks GitHub to change anything.

Through gh-tollbooth an agent can only read from GitHub’s API: it can’t write to GitHub, reach another host, slip a local file into a request, see the token, or hide text in what gh-tollbooth prints.

- The promises matter to anyone who lets an agent run gh-tollbooth without asking, for example with a `Bash(gh-tollbooth *)` allow rule in Claude Code.
- It is not a sandbox: an agent that can run `gh` or `curl` directly goes around it.
- It checks the arguments an agent passes, and trusts the environment it runs in.

It ships as an agent skill: [SKILL.md](SKILL.md) teaches the agent when and how to use it.

## Example

**What goes in**

```sh
printf 'cli\ttopic:cli language:go stars:>=500\n' > q.tsv
gh-tollbooth sweep q.tsv > raw.jsonl
gh-tollbooth rank raw.jsonl --top 20 --format md
```

**What comes out**

```
| Stars | Hits | Pushed | Fetched | Repo | Lang | Slices | Description |
|---:|---:|---|---|---|---|---|---|
| 18,400 | 2 | 2026-11-01 | 2026-11-20 | [o/a](https://github.com/o/a) | Python | x,y | about o/a |
```

*The commands come from the README. The table row shows what `rank --format md` prints, taken from the project’s tests, so the repository has a test name (`o/a`).*

## Requirements

- macOS or Linux (it uses file locks, and its entry point is a bash script)
- [uv](https://docs.astral.sh/uv/). The `gh-tollbooth` script runs the code through uv, which fetches
  Python 3.11 or newer and the libraries on first use (httpx, pydantic, pydantic-settings, filelock,
  tenacity, click, graphql-core). `.python-version` pins 3.14.
- A GitHub token: log in with the GitHub CLI (`gh auth login`), or set `GH_TOKEN` or `GITHUB_TOKEN`.
  gh-tollbooth asks `gh auth token` for the token and never runs `gh` for anything else.

## Install

```sh
git clone https://github.com/pablojaku/gh-tollbooth ~/.claude/skills/gh-tollbooth
ln -s ~/.claude/skills/gh-tollbooth/scripts/gh-tollbooth ~/.local/bin/gh-tollbooth
gh-tollbooth status
```

`~/.claude/skills` is where Claude Code looks for skills. For another agent, clone into its skills
folder (or anywhere) and keep the symlink. `~/.local/bin` must be on your `PATH`. The first run builds
the clone's `.venv`, so it takes a few seconds; after that the script starts at once.

## Use

```sh
gh-tollbooth status                                   # rate-limit buckets and recent calls (no budget charge)

printf 'cli\ttopic:cli language:go stars:>=500\n' > q.tsv
gh-tollbooth sweep q.tsv > raw.jsonl                  # batched repo search
gh-tollbooth rank raw.jsonl --top 20 --format md      # merge and sort, no API calls
gh-tollbooth repos --from raw.jsonl --top 5 --readme > details.jsonl

gh-tollbooth call -- api repos/cli/cli | jq .stargazers_count
gh-tollbooth call -- api graphql -f query='{ viewer { login } }'
```

Each line of `q.tsv` is `slice<TAB>query`: the slice names the part of the topic the query covers.

`gh-tollbooth --help` and `gh-tollbooth <command> --help` show the options. `--as` and `--budget` go
before or after the command. Abbreviated options are refused.

Exit codes: `0` ok, `1` no token, no answer from GitHub, an HTTP error answer, no state folder or a
bug, `2` refused (usage, a request or an input file), `3` GitHub gave up on all or part of a request,
`4` budget used up, `75` GitHub rate limit (stop), `76` busy or out of time (retry once). Every failure
is one `gh-tollbooth: ...` line on stderr, never a traceback; a usage error prints the command's usage
and exits 2.

The full command reference and the agent playbooks are in [SKILL.md](SKILL.md).

## Where state lives

Everything the agents share is in one folder: `~/.cache/gh-tollbooth`, or the absolute path in
`TOLLBOOTH_STATE_DIR`. It holds `state.db` (a SQLite file: budgets, rate-limit blocks, call gaps, the
secondary-limit backoff and the log of the newest 5,000 calls) and `lock`. Delete the folder to reset.

Settings are environment variables. A bad `TOLLBOOTH_DEADLINE`, `TOLLBOOTH_MAX_WAIT` or `TOLLBOOTH_STATE_DIR` is
ignored with one line on stderr and the default is used; a `TOLLBOOTH_AS` that isn't a valid label is a usage
error (exit 2).

| Variable | Meaning | Default |
|---|---|---|
| `TOLLBOOTH_STATE_DIR` | the state folder (absolute path) | `~/.cache/gh-tollbooth` |
| `TOLLBOOTH_DEADLINE` | seconds one call may take, waits included | 100 |
| `TOLLBOOTH_MAX_WAIT` | the longest block or backoff one call sleeps through, in seconds | 60 |
| `TOLLBOOTH_AS` | label used when `--as` is not given | `anon` |

## What the guard promises

If you let an agent run `gh-tollbooth` without asking (for example with a `Bash(gh-tollbooth *)`
allow rule in Claude Code), you are trusting its guard. Through `gh-tollbooth`, an agent:

- **can't write to GitHub**: no POST, PUT, PATCH or DELETE (POST goes only to `graphql`), and no
  GraphQL mutations or subscriptions (a document that doesn't parse is refused);
- **can't reach another host**: every request goes to `https://api.github.com`, and redirects are
  not followed;
- **can't make it read local files** into a request: `-F key=@file` is refused, and the only files it
  reads are the ones you name to `sweep`, `rank` and `repos --from`;
- **can't see the token**: it goes only into the request's `Authorization` header, never to stdout,
  stderr or the call log;
- **can't hide text in what it prints**: an argument or query-file line with a hidden character
  (control, zero-width, bidi or variation selector) is refused, and gh-tollbooth's own output shows
  each one as `?`.

What it does not promise:

- **It is not a sandbox.** An agent that can run `gh` or `curl` directly bypasses it. Budgets and
  turn-taking only bind agents that go through `gh-tollbooth`.
- **Arguments are checked, the environment is trusted.** Python runs in isolated mode, so
  `PYTHONPATH` can't load code into it. But the environment still picks `uv` and its Python (`PATH`),
  the token (`GH_TOKEN`) and a proxy that sees the token (`HTTPS_PROXY` with `SSL_CERT_FILE`). Don't let
  agents put variable assignments in front of the command.
- **Budgets are cooperative.** The caller picks its own `--as` label and `--budget`, so a budget only
  holds for an agent that keeps the label and budget it was given.
- **It reads the files you name.** `sweep` takes only a regular `.tsv` file (no symlink, 64 KB at most)
  of `slice<TAB>query` lines and sends each query to GitHub as a search; the query text also appears in
  the output rows. `rank` and `repos --from` take regular JSONL files, 64 MB in total, and print fields
  from their rows. Errors name a path and line, never text from a file.
- **README text is the repo owner's text.** `repos` and `sweep` remove hidden characters from
  descriptions, homepages, release tags and READMEs, but visible text that tries to instruct an agent
  stays. Treat it as data.
- **It doesn't decide where output goes.** Rows go to stdout; your shell and agent harness decide where
  a redirect may write.

The guard's attack cases are in [tests/test_guard.py](tests/test_guard.py). How the guard and the rest
work, and the known limits: [docs/design.md](docs/design.md).

## Documentation

The gh-tollbooth wiki explains the project at four depths, from what it does to its code. Read it at <https://pablojaku.github.io/gh-tollbooth/>, or as one PDF: [gh-tollbooth-wiki.pdf](https://pablojaku.github.io/gh-tollbooth/gh-tollbooth-wiki.pdf).

### L0 · What

- [What does gh-tollbooth do for agents that research GitHub?](https://pablojaku.github.io/gh-tollbooth/what-is-gh-tollbooth.html): One polite, shared, read-only line to GitHub for every AI agent on a machine.
- [What can an agent do, and not do, through gh-tollbooth?](https://pablojaku.github.io/gh-tollbooth/what-the-guard-promises.html): What the guard promises to whoever lets agents run gh-tollbooth, and what it leaves to them.

### L1 · Concepts

- [What are GitHub's rate-limit buckets, and why do all agents on a machine share them?](https://pablojaku.github.io/gh-tollbooth/rate-limit-buckets.html): GitHub counts requests per login in separate buckets, so every agent with that login drains the same ones.
- [How do agents on one machine take turns calling GitHub?](https://pablojaku.github.io/gh-tollbooth/taking-turns.html): A machine-wide lock lets one request through at a time, and a gap per bucket spaces the requests out.
- [What is a budget, and what can't it stop?](https://pablojaku.github.io/gh-tollbooth/budgets.html): A cooperative cap on the GitHub requests one label makes in about a day.
- [Why does gh-tollbooth search for repositories through GraphQL, a few searches per request?](https://pablojaku.github.io/gh-tollbooth/batched-graphql-search.html): Several repository searches in one GraphQL request cost about one point and spare the 30-a-minute search bucket.
- [What does each exit code tell an agent to do?](https://pablojaku.github.io/gh-tollbooth/exit-codes.html): Seven exit codes, each with one meaning and one next step: 75 means stop, 76 means retry once.
- [What is a hidden character, and why does gh-tollbooth refuse, mark or strip it?](https://pablojaku.github.io/gh-tollbooth/hidden-characters.html): Characters a person can't see but a model still reads: refused coming in, shown as ? going out, removed from owner text.

### L2 · Architecture

- [How does gh-tollbooth tell a rate limit from an error, and when does it wait or stop?](https://pablojaku.github.io/gh-tollbooth/rate-limit-handling.html): classify() reads the status code and headers, never error text; short waits are slept, long ones end in exit 75.
- [What happens to one request, from the command to GitHub and back?](https://pablojaku.github.io/gh-tollbooth/request-path.html): A Caller starts the deadline, takes one turn through the throttle, sends the request and reads the answer.
- [What do agents share on disk, and how does it stay consistent?](https://pablojaku.github.io/gh-tollbooth/shared-state.html): One folder with a lock file and one SQLite file, changed one short transaction at a time; a request is two writes.
- [How do sweep, rank and repos turn queries into a shortlist?](https://pablojaku.github.io/gh-tollbooth/research-pipeline.html): sweep writes one row per hit, rank merges the rows offline, and repos fetches details for the top of the list.
- [How does the call command make sure a request can only read?](https://pablojaku.github.io/gh-tollbooth/read-only-guard.html): A fail-closed guard turns gh api's arguments into one GET, HEAD or GraphQL query, and the HTTP layer checks again.

### L3 · Code

- [Which module does what, and which calls which?](https://pablojaku.github.io/gh-tollbooth/module-map.html): Twelve Python modules in scripts/, each hiding one thing, started by a bash script through uv.
- [How is gh-tollbooth installed, started and configured?](https://pablojaku.github.io/gh-tollbooth/settings-and-install.html): Clone it, link the script onto PATH, and change four TOLLBOOTH\_\* variables if the defaults don't fit.

## Tests

```sh
uv run --locked pytest
```

The tests never run `gh` or touch the network.

## License

[MIT](LICENSE)
