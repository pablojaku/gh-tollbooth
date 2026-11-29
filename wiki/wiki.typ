#import "typlore/src/typlore.typ": *
#let cfg = toml("typlore.toml")
#show: wiki.with(name: cfg.name, repo-url: cfg.at("repo_url", default: none))
#index-page(title: cfg.name + " wiki", intro: [What gh-tollbooth does for agents that research GitHub, the ideas behind it, and how its code works.])
// One #include per page, in layer order:
// #include "pages/<slug>.typ"
#include "pages/what-is-gh-tollbooth.typ"
#include "pages/what-the-guard-promises.typ"
// Reading order: L1 as the L0 pages list them in down:, L2 and L3 in their up: page's order.
#include "pages/rate-limit-buckets.typ"
#include "pages/taking-turns.typ"
#include "pages/budgets.typ"
#include "pages/batched-graphql-search.typ"
#include "pages/exit-codes.typ"
#include "pages/hidden-characters.typ"
#include "pages/rate-limit-handling.typ"
#include "pages/request-path.typ"
#include "pages/shared-state.typ"
#include "pages/research-pipeline.typ"
#include "pages/read-only-guard.typ"
#include "pages/module-map.typ"
#include "pages/settings-and-install.typ"
