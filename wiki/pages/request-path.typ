#import "../typlore/src/typlore.typ": *

#let turn-flow = flow(
  nodes: (
    caller: (pos: (0, 0), label: [Caller], kind: "component", src: ("scripts/tollbooth_loop.py", (59, 88))),
    check: (pos: (1, 0), label: [Budget and\ block check], kind: "decision",
      src: ("scripts/tollbooth_throttle.py", (282, 289))),
    stop: (pos: (1, -1), label: [Exit 4\ or 75], kind: "stop"),
    wait: (pos: (2, 0), label: [Wait without\ the lock], kind: "component",
      src: ("scripts/tollbooth_throttle.py", (291, 295))),
    attempt: (pos: (3, 0), label: [Charge\ and send], kind: "component",
      src: ("scripts/tollbooth_throttle.py", (297, 329))),
    github: (pos: (4, 0), label: [GitHub API], kind: "external"),
    classify: (pos: (3, 1), label: [Rate limit?], kind: "decision",
      src: ("scripts/tollbooth_http.py", (269, 295))),
    result: (pos: (0, 1), label: [Answer for\ the command], kind: "note"),
  ),
  edges: (
    ("caller", "check"),
    ("check", "stop"),
    ("check", "wait"),
    ("wait", "attempt"),
    ("attempt", "github"),
    ("github", "classify"),
    (from: "classify", to: "wait", dashed: true),
    ("classify", "result", [no limit]),
  ),
  phases: (
    (label: [Before the lock], nodes: ("check", "wait"), at: "bottom"),
    (label: [Under the lock], nodes: ("attempt", "classify"), at: "bottom"),
  ),
  spacing: (30mm, 14mm),
)

#wiki-page(
  slug: "request-path",
  title: "What happens to one request, from the command to GitHub and back?",
  layer: "L2",
  commit: "b73fd53aa56df7d1d06eed58b9e9b4a74a87fff9",
  summary: "A Caller starts the deadline, takes one turn through the throttle, sends the request and reads the answer.",
  up: <taking-turns>,
  down: (<module-map>,),
)[
  #answer(scope: [`call`, `sweep` and `repos`. `status` takes another path: @rate-limit-handling])[
    Every request goes through `Caller.fetch()`, which starts the call's deadline, takes one turn through the
    shared throttle, sends the request, and reads GitHub's answer.#src("docs/design.md", lines: (32, 33)) #src("scripts/tollbooth_loop.py", lines: (3, 7))

    - The turn's order lives in one method, and its charging, marking and logging are private, so no caller can
      get the order wrong.#src("scripts/tollbooth_throttle.py", lines: (7, 9))
    - A request the HTTP layer would refuse is refused before anything is charged.#src("scripts/tollbooth_loop.py", lines: (70, 73))
    - Every failure comes out as a `TollboothError` with its exit code, so a command catches one
      kind.#src("scripts/tollbooth_loop.py", lines: (14, 16))
  ]

  #panel[Which steps does one request take?][
    #walkthrough(
      turn-flow,
      caption: [One request through `Caller.fetch()` and `Throttle.turn()`],
      steps: (
        (node: "caller", title: [Caller], body: [The Caller starts the call's deadline first, so the time
          `gh auth token` takes counts too. Then it gets the token, once per command, and refuses a request the
          HTTP layer would refuse (exit 2).#src("scripts/tollbooth_loop.py", lines: (37, 38)) #src("scripts/tollbooth_loop.py", lines: (44, 52)) #src("scripts/tollbooth_loop.py", lines: (67, 73)) #src("scripts/tollbooth_core.py", lines: 48)]),
        (route: ("check", "stop"), title: [Budget and block check], body: [The turn stops at once if the label's
          budget is used up (exit 4) or the bucket is blocked for longer than `TOLLBOOTH_MAX_WAIT`
          (exit 75).#src("scripts/tollbooth_throttle.py", lines: (282, 289))]),
        (node: "wait", title: [Wait without the lock], body: [It sleeps through a short block on the bucket, then
          the bucket's call gap, without holding the lock.#src("scripts/tollbooth_throttle.py", lines: (291, 295))]),
        (node: "attempt", title: [Charge and send], body: [Under the lock it checks the block and the budget
          again, sleeps any new gap, charges the label, and sends with the time left, but at least
          1 s.#src("scripts/tollbooth_throttle.py", lines: (304, 316)) #src("scripts/tollbooth_throttle.py", lines: 42)]),
        (node: "github", title: [GitHub API], body: [The HTTP layer sends one HTTPS request. It may
          take up to 90 s, and never more than the time left.#src("scripts/tollbooth_loop.py", lines: (76, 78)) #src("scripts/tollbooth_loop.py", lines: 32)]),
        (route: ("classify", "wait"), title: [Rate limit?], body: [`classify()` reads the status and the
          rate-limit headers. A limit is recorded as a block for every agent, and the turn waits it out and goes
          round again.#src("scripts/tollbooth_loop.py", lines: 79) #src("scripts/tollbooth_throttle.py", lines: (324, 327)) #src("scripts/tollbooth_throttle.py", lines: (273, 277))]),
        (node: "result", title: [Answer for the command], body: [Any answer that isn't a rate limit
          goes back as it is, 404 and 403 included. A 502 or 504 stops the call with
          exit 3.#src("scripts/tollbooth_loop.py", lines: (86, 88)) #src("scripts/tollbooth_loop.py", lines: 62) #src("scripts/tollbooth_core.py", lines: 48)]),
      ),
    )
  ]

  #panel[What does each turn leave behind?][
    - The bucket's last call time, which spaces the next call.#src("scripts/tollbooth_throttle.py", lines: (397, 399))
    - A block for every agent, when GitHub reported a limit.#src("scripts/tollbooth_throttle.py", lines: (324, 327))
    - One line in the call log, with the label, bucket, HTTP status and seconds.#src("scripts/tollbooth_throttle.py", lines: 328) #src("scripts/tollbooth_throttle.py", lines: (443, 446))
    - A charge to the label, made before the request was sent, so a killed process pays.#src("scripts/tollbooth_throttle.py", lines: 313) #src("scripts/tollbooth_throttle.py", lines: 260)

    If GitHub doesn't answer at all, the call is still spaced and logged, with status 0, and the command exits 1
    with "no answer from GitHub".#src("scripts/tollbooth_throttle.py", lines: (317, 320)) #src("scripts/tollbooth_loop.py", lines: (84, 85)) #src("scripts/tollbooth_loop.py", lines: (104, 105)) #src("scripts/tollbooth_core.py", lines: 48)
  ]

  #panel[What if another agent gets in first?][
    The turn checks again once it holds the lock. If another agent recorded a block meanwhile, or used the
    bucket so recently that the gap is over 2.5 s, the turn lets go and goes round
    again.#src("scripts/tollbooth_throttle.py", lines: (305, 311)) #src("scripts/tollbooth_throttle.py", lines: 43) #src("scripts/tollbooth_throttle.py", lines: (268, 269))
    After 60 rounds it gives up with exit 76, but a deadline normally ends the waiting
    sooner.#src("scripts/tollbooth_throttle.py", lines: 44) #src("scripts/tollbooth_throttle.py", lines: 280) #src("scripts/tollbooth_core.py", lines: 48)
  ]
]
