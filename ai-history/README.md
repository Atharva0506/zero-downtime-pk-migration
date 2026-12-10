# How I used AI

## Setup

- Tool: Claude Code v2.1.337, model Opus 5.5
- Project instructions: [CLAUDE.md](../CLAUDE.md)
- Effort: default in 01, medium in 02–04, medium then high in 05
- Workflow: draft plan (with the planning session) → AI critique → I verify by experiment → plan → build file by file
  → I run and measure → AI review → I fix

## Preparation, before this repo

Before starting, I used Claude Code in my private job-search workspace to plan how to approach the
challenge: which problem to pick, a time plan, the repo layout, a first version of CLAUDE.md, the design
doc's section outline, and the **initial migration plan** that session 01 critiques. I reviewed that plan
before using it; the sessions here show it being challenged, tested by experiment, and built.

I used that planning session throughout sessions 01–05 as well:
- Many prompts I sent in 01–05 were drafted with it.
- I used it to check Claude's answers before replying (a second opinion).
- At my request it ran the rollback timing, the heavier-throttle 1M attempt and the final 100k
  re-verification run (DESIGN.md §9).

That session isn't included because it contains personal job-search data; this is its summary.

## Sessions

| # | File | Purpose | Cost (`/usage`) | API time / wall time | Cache hits |
|---|---|---|---|---|---|
| 1 | [01-critique.txt](01-critique.txt) | Critique of the draft plan | $1.39 | 4m23s / 22m41s | 93% |
| 2 | [02-experiments.txt](02-experiments.txt) | Experiments E1–E5 | $1.58 | 4m52s / 25m11s | 95% |
| 3 | [03-demo.txt](03-demo.txt) | Demo: plan and build | $3.30 | 11m05s / 30m08s | 97% |
| 4 | [04-design.txt](04-design.txt) | Writing DESIGN.md | $2.82 | 7m43s / 25m39s | 95% |
| 5 | [05-review.txt](05-review.txt) | Review and fixes | $3.66 | 10m35s / 14m17s | 96% |
| 6 | [06-finish.txt](06-finish.txt) | README and this file | $0.73 | 1m00s / 3m24s | 93% |
| | | **Total** | **$13.48** | | |

Wall time is about 3× API time because most of it was me reading output and deciding what to send next.
Both READMEs (the repo's and this file) were written by Claude in session 6.

## What I did myself

- Chose the problem, set the assumptions and the rules in CLAUDE.md.
- Reviewed the draft plan from the planning session before using it, and pushed back on the critique.
- Decided every D# and R# in [notes/decisions.md](../notes/decisions.md).
- Reviewed each demo file before approving it (some in batches, see DESIGN.md §11).
- Ran the 100k run and the first 1M run in my own terminal.
- Reviewed DESIGN.md and decided which review findings to accept.

## What the AI did

- Critiqued the draft plan (findings #1–#12).
- Ran the experiments E1–E5 and reported the output.
- Wrote the demo: seed, load scripts, migration files, `run.sh`, `verify.sql`.
- Wrote DESIGN.md from my notes and review comments.
- Reviewed the finished work; fixes from it are in commit 46913e9.

## Where the AI was wrong, or I disagreed

Full rows in [notes/decisions.md](../notes/decisions.md#rejected-or-corrected-r).

| R# | One line |
|---|---|
| R1 | My pushback on #1 was wrong: an open write transaction can insert a NULL `order_uuid` after 3b scans, so the final sweep and NOT NULL (D4) stay. |
| R5 | My E5a scenario was wrong (caught by AI): a running `pg_sleep` holds a snapshot and blocks CIC by itself; reran with `\! sleep`. |
| R6 | AI prediction wrong: the log says `ShareLock on virtual transaction`, not `on transaction`. |
| R7 | AI review finding rejected: 04's CIC is a snapshot barrier between 3a and 05b; I wrote the argument down (DESIGN §7) and added the pre-check (D17). |

## What I'd do differently next time

- Throttle per batch (smaller batches, a pause per batch or a target rows/s) from the start; the
  per-chunk sleep missed the 80% throughput target at 1M.
- Measure WAL volume in the demo instead of only estimating it.
- Write down safety arguments (like R7's snapshot barrier) when the design is made, not after review.
