# gh-tollbooth wiki log

## [2026-11-28] check | gh-tollbooth at b73fd53
- Empty wiki after init; typlore at 2403eae (worktree at wiki/typlore, detached on main).
- Check: PASS (0 pages, 0 citations, 0 warnings)

## [2026-11-28] promote | 15 drafts
- batched-graphql-search (new)
- budgets (new)
- exit-codes (new)
- hidden-characters (new)
- module-map (new)
- rate-limit-buckets (new)
- rate-limit-handling (new)
- read-only-guard (new)
- request-path (new)
- research-pipeline (new)
- settings-and-install (new)
- shared-state (new)
- taking-turns (new)
- what-is-gh-tollbooth (new)
- what-the-guard-promises (new)

## [2026-11-28] promote | 15 drafts
- batched-graphql-search (changed)
- budgets (changed)
- exit-codes (changed)
- hidden-characters (changed)
- module-map (changed)
- rate-limit-buckets (changed)
- rate-limit-handling (changed)
- read-only-guard (changed)
- request-path (changed)
- research-pipeline (changed)
- settings-and-install (changed)
- shared-state (changed)
- taking-turns (changed)
- what-is-gh-tollbooth (changed)
- what-the-guard-promises (changed)

## [2026-11-28] promote | 4 drafts
- rate-limit-handling (changed)
- request-path (changed)
- research-pipeline (changed)
- what-is-gh-tollbooth (changed)

## [2026-11-28] promote | 2 drafts
- rate-limit-handling (changed)
- what-is-gh-tollbooth (changed)

## [2026-11-28] review | gh-tollbooth at b73fd53
- Review: 343 cited claims: 343 supported, 0 partial, 0 unsupported, 0 pending; by Claude Opus 5.5 subagents, four rounds (52, 5, 2, then 0 partial; no claim was ever unsupported)
- Check: PASS (15 pages, 478 citations, 1 warning: request-path's phase label, a known false positive in typlore's layout check, see typlore ISSUES.md); `build.sh --strict` fails on that warning alone
- Site: built without --strict; 46 local links resolve under /gh-tollbooth/; 421 citation links, all to github.com/pablojaku/gh-tollbooth at the full SHA

## [2026-11-29] promote | 15 drafts
- batched-graphql-search (changed)
- budgets (changed)
- exit-codes (changed)
- hidden-characters (changed)
- module-map (changed)
- rate-limit-buckets (changed)
- rate-limit-handling (changed)
- read-only-guard (changed)
- request-path (changed)
- research-pipeline (changed)
- settings-and-install (changed)
- shared-state (changed)
- taking-turns (changed)
- what-is-gh-tollbooth (changed)
- what-the-guard-promises (changed)

## [2026-11-29] promote | 7 drafts
- budgets (changed)
- exit-codes (changed)
- module-map (changed)
- rate-limit-handling (changed)
- request-path (changed)
- shared-state (changed)
- what-is-gh-tollbooth (changed)

## [2026-11-29] promote | 2 drafts
- budgets (changed)
- request-path (changed)

## [2026-11-29] promote | 1 drafts
- request-path (changed)

## [2026-11-29] promote | 1 drafts
- request-path (changed)

## [2026-11-29] promote | 4 drafts
- settings-and-install (changed)
- shared-state (changed)
- what-is-gh-tollbooth (changed)
- what-the-guard-promises (changed)

## [2026-11-29] update | gh-tollbooth at 2be55f2 and 4fe5dde
- Pages: all 15 moved from b73fd53 after e98d4a4 (the state store: a request is start() and finish()) and 2be55f2 (a 502/504 is a Stop that keeps the backoff; primary waits on GitHub's Date header; the lock wait ends at start_by). Text changed on shared-state (L2), request-path (L2), rate-limit-handling (L2), taking-turns (L1), exit-codes (L1), budgets (L1), rate-limit-buckets (L1), module-map (L3: twelve modules, tollbooth_state); line numbers recopied on the rest
- README: 4fe5dde makes the README's intro typlore's summary of this wiki (scripts/readme.sh). The 4 pages that cite the README (what-is-gh-tollbooth, what-the-guard-promises, settings-and-install, shared-state) are pinned to 4fe5dde; no page cites the README's generated lines (1-16, 20-38, 144-174), and what-is-gh-tollbooth's claims that cited the old intro now cite SKILL.md, docs/design.md and the code. One sentence was narrowed: a limit "on a shared bucket"
- typlore: c596ee1 (README summaries); typlore.toml gains site_url
- Deferred: none
- Check: PASS (15 pages, 587 citations, 1 warning: request-path's phase label, the known false positive)

## [2026-11-29] review | gh-tollbooth at 2be55f2 and 4fe5dde
- Review: 359 cited claims: 359 supported, 0 partial, 0 unsupported, 0 pending; by Claude Opus 5.5 reviewer subagents, none the pages' author. Round 1: 98 changed claims, 78 supported and 20 partial (citations that showed part of a claim); the 20 re-cited: 18, then 1, then the last supported. The 8 re-pointed what-is-gh-tollbooth claims were judged on the drafts, in a scratch copy of the wiki, before promotion: 5, then 2 after more citations, then the narrowed sentence. No claim was ever unsupported
- Check: PASS (15 pages, 587 citations, 1 warning: request-path's phase label)
