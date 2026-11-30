#import "../typlore/src/typlore.typ": *

#let turn-flow = flow(
  nodes: (
    caller: (pos: (0, 0), label: [Caller], kind: "component", src: ("scripts/tollbooth_loop.py", (59, 88))),
    check: (pos: (1, 0), label: [Budget and\ block check], kind: "decision",
      src: ("scripts/tollbooth_throttle.py", (216, 223))),
    stop: (pos: (1, -1), label: [Exit 4\ or 75], kind: "stop"),
    wait: (pos: (2, 0), label: [Wait without\ the lock], kind: "component",
      src: ("scripts/tollbooth_throttle.py", (225, 229))),
    attempt: (pos: (3, 0), label: [Start, send\ and finish], kind: "component",
      src: ("scripts/tollbooth_throttle.py", (231, 259))),
    github: (pos: (4, 0), label: [GitHub API], kind: "external"),
    classify: (pos: (3, 1), label: [Rate limit?], kind: "decision",
      src: ("scripts/tollbooth_http.py", (282, 310))),
    heavy: (pos: (4, 1), label: [Exit 3], kind: "stop"),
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
    ("classify", "heavy", [502/504]),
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
  commit: "2be55f2bf4b7eeff9e23c6ed0562c2a9196d9c4b",
  summary: "A Caller starts the deadline, takes one turn through the throttle, sends the request and reads the answer.",
  up: <taking-turns>,
  down: (<module-map>,),
)[
  #answer(scope: [`call`, `sweep` and `repos`. `status` takes another path: @rate-limit-handling])[
    Every request goes through `Caller.fetch()`, which starts the call's deadline, takes one turn through the
    shared throttle, sends the request, and reads GitHub's answer.#src("docs/design.md", lines: (33, 34)) #src("scripts/tollbooth_loop.py", lines: (3, 7))

    - The turn's order lives in one method, and its writes are two calls on the state, `start()` before the send
      and `finish()` after it.#src("scripts/tollbooth_throttle.py", lines: (6, 8)) #src("scripts/tollbooth_state.py", lines: (154, 157)) #src("scripts/tollbooth_state.py", lines: (173, 176)) #src("scripts/tollbooth_throttle.py", lines: (248, 258))
    - A request the HTTP layer would refuse is refused before anything is charged.#src("scripts/tollbooth_loop.py", lines: (70, 73))
    - Every failure comes out as a `TollboothError` with its exit code, so a command catches one
      kind.#src("scripts/tollbooth_loop.py", lines: (15, 16))
  ]

  #panel[Which steps does one request take?][
    #walkthrough(
      turn-flow,
      caption: [One request through `Caller.fetch()` and `Throttle.turn()`],
      steps: (
        (node: "caller", title: [Caller], body: [The Caller starts the call's deadline first, so the time
          `gh auth token` takes counts too. Then it gets the token, once per command, and refuses a request the
          HTTP layer would refuse (exit 2).#src("scripts/tollbooth_loop.py", lines: (44, 52)) #src("scripts/tollbooth_loop.py", lines: (67, 73)) #src("scripts/tollbooth_core.py", lines: 48)]),
        (route: ("check", "stop"), title: [Budget and block check], body: [The turn stops at once if the label's
          budget is used up (exit 4) or the bucket is blocked for longer than `TOLLBOOTH_MAX_WAIT`
          (exit 75).#src("scripts/tollbooth_throttle.py", lines: (216, 223))]),
        (node: "wait", title: [Wait without the lock], body: [It sleeps through a block on the bucket, then
          the bucket's call gap, without holding the lock.#src("scripts/tollbooth_throttle.py", lines: (225, 229)) #src("scripts/tollbooth_throttle.py", lines: (197, 199)) #src("scripts/tollbooth_throttle.py", lines: 239)]),
        (node: "attempt", title: [Start, send and finish], body: [Under the lock it checks the block, the budget
          and the gap again. It sleeps a new gap of up to 2.5 s; a longer one sends the turn round again. Then
          `start()` charges the label, marks the call time and logs the call, in one write, and the request is sent
          with the time left, but at least 1 s.#src("scripts/tollbooth_throttle.py", lines: (239, 251)) #src("scripts/tollbooth_throttle.py", lines: (31, 32)) #src("scripts/tollbooth_throttle.py", lines: (199, 201)) #src("scripts/tollbooth_throttle.py", lines: (110, 124)) #src("scripts/tollbooth_throttle.py", lines: (102, 104)) #src("scripts/tollbooth_state.py", lines: (231, 245)) #src("scripts/tollbooth_state.py", lines: (154, 157)) #src("scripts/tollbooth_state.py", lines: (160, 171))]),
        (node: "github", title: [GitHub API], body: [The HTTP layer sends one HTTPS request. It may
          take up to 90 s, and never more than the time left.#src("scripts/tollbooth_loop.py", lines: (77, 78)) #src("scripts/tollbooth_loop.py", lines: 32)]),
        (route: ("classify", "wait"), title: [Rate limit?], body: [`classify()` reads the status and the
          rate-limit headers once, inside the request's `send`. When the answer is in, `finish()` records a limit as a
          block for every agent, and the turn waits it out and goes round
          again.#src("scripts/tollbooth_loop.py", lines: (79, 82)) #src("scripts/tollbooth_throttle.py", lines: (256, 259)) #src("scripts/tollbooth_throttle.py", lines: (207, 213)) #src("scripts/tollbooth_state.py", lines: (175, 176)) #src("scripts/tollbooth_throttle.py", lines: (196, 199))]),
        (route: ("classify", "heavy"), title: [Exit 3], body: [A 502 or 504 is classified in the same place and
          comes back as a `Stop`. The turn writes it down, records no block and doesn't reset the backoff, then
          raises it with exit 3.#src("scripts/tollbooth_loop.py", lines: (80, 81)) #src("scripts/tollbooth_throttle.py", lines: (205, 206)) #src("scripts/tollbooth_throttle.py", lines: (256, 258)) #src("scripts/tollbooth_core.py", lines: 48) #src("scripts/tollbooth_http.py", lines: (298, 299)) #src("scripts/tollbooth_loop.py", lines: (124, 129))]),
        (node: "result", title: [Answer for the command], body: [Any answer that isn't a rate limit
          goes back as it is, 404 and 403 included.#src("scripts/tollbooth_loop.py", lines: (79, 82)) #src("scripts/tollbooth_throttle.py", lines: (203, 204)) #src("scripts/tollbooth_loop.py", lines: 62)]),
      ),
    )
  ]

  #panel[What does each turn leave behind?][
    - The bucket's last call time, set when the request starts and again when the answer is in, which spaces the
      next call.#src("scripts/tollbooth_state.py", lines: (217, 219)) #src("scripts/tollbooth_state.py", lines: 166) #src("scripts/tollbooth_state.py", lines: 185)
    - A block for every agent, when GitHub reported a limit.#src("scripts/tollbooth_state.py", lines: (189, 196)) #src("scripts/tollbooth_throttle.py", lines: 256) #src("scripts/tollbooth_state.py", lines: (175, 176))
    - One line in the call log, with the label, bucket, HTTP status and seconds. It is written with status 0 when
      the request starts and filled in when the answer is in.#src("scripts/tollbooth_state.py", lines: (167, 168)) #src("scripts/tollbooth_state.py", lines: 186) #src("docs/design.md", lines: (75, 77))
    - A charge to the label, made before the request was sent, so a killed process pays.#src("scripts/tollbooth_state.py", lines: (163, 165)) #src("scripts/tollbooth_throttle.py", lines: (248, 251))
    - After a 502 or 504, no block, and the shared backoff keeps its count: only a clean answer
      resets it.#src("scripts/tollbooth_throttle.py", lines: (256, 258)) #src("scripts/tollbooth_state.py", lines: (187, 188)) #src("scripts/tollbooth_loop.py", lines: (80, 81)) #src("scripts/tollbooth_http.py", lines: (298, 299))

    If GitHub doesn't answer at all, the call is still spaced and logged, with status 0, and the command exits 1
    with "no answer from GitHub". A process killed while GitHub has its request (Ctrl-C, `kill`) is left the same
    way.#src("scripts/tollbooth_throttle.py", lines: (252, 255)) #src("scripts/tollbooth_loop.py", lines: (87, 88)) #src("scripts/tollbooth_loop.py", lines: (104, 105)) #src("scripts/tollbooth_core.py", lines: 48) #src("docs/design.md", lines: (79, 82))
  ]

  #panel[What if another agent gets in first?][
    The turn checks again once it holds the lock. If another agent recorded a block meanwhile, or used the
    bucket so recently that the gap is over 2.5 s, the turn lets go and goes round
    again.#src("scripts/tollbooth_throttle.py", lines: (240, 246)) #src("scripts/tollbooth_throttle.py", lines: 32) #src("scripts/tollbooth_throttle.py", lines: (200, 201))
    After 60 rounds it gives up with exit 76, but a deadline normally ends the waiting
    sooner.#src("scripts/tollbooth_throttle.py", lines: 33) #src("scripts/tollbooth_throttle.py", lines: 214) #src("scripts/tollbooth_core.py", lines: 48)
    The wait for the lock itself ends at the last moment a request could still start, with exit
    76.#src("scripts/tollbooth_throttle.py", lines: 239) #src("scripts/tollbooth_throttle.py", lines: (168, 169)) #src("scripts/tollbooth_core.py", lines: 48)
  ]
]
