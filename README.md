# Zero-downtime PK migration: bigint → UUID

## TL;DR

- Design for changing the primary key of a 500M-row PostgreSQL 18 table (`orders`) from a sequential
  bigint to a UUID, with no dropped writes and no full-table lock: [DESIGN.md](DESIGN.md).
- A scaled-down demo runs every phase under constant write load (pgbench, 8 clients):
  0 failed transactions, swap holds ACCESS EXCLUSIVE for under 4 ms.
- Open problem: at 1M rows the backfill drops throughput to 71% of baseline, below the 80% target.

## Results

From [DESIGN.md §9](DESIGN.md#9-validation) and [results/](results/).

| | 100k | 1M |
|---|---|---|
| Transactions | 782,257 | 3,778,073 |
| Failed | 0 | 0 |
| Swap ACCESS EXCLUSIVE hold | 3.430 ms | 3.762 ms |
| Rollback of the swap (no load) | — | 3.159 ms |
| Worst second vs baseline (target ≥ 80%) | 6,152 / 6,810 = 90.3% ✅ | 4,773 / 6,694 = **71.3% ❌** (heavier throttle: 54.1% ❌) |
| Verify | 10/10 PASS | 10/10 PASS |

A 100k re-verification after the review fixes: 761,125 tx, 0 failed, swap 3.745 ms, worst second 82.6%.

## How to run

Needs Docker and bash (Git Bash on Windows).

```bash
docker compose -f demo/docker-compose.yml up -d
bash demo/run.sh 100000
```

Outputs go to `results/raw/demo/<rows>_<timestamp>/`.

## Repo map

| Path | What |
|---|---|
| [DESIGN.md](DESIGN.md) | Design doc |
| [demo/](demo/) | Docker Compose (postgres:18), seed, pgbench load, `run.sh`, `verify.sql` |
| [demo/migration/](demo/migration/) | One SQL file per phase, run in order; `99_rollback_swap.sql` |
| [notes/](notes/) | Plan, decisions log (D# accepted, R# rejected), experiments |
| [results/](results/) | `summary.csv` and raw outputs of each run |
| [ai-history/](ai-history/) | Exported Claude Code sessions and a summary |

## Reading order

1. [DESIGN.md](DESIGN.md) §1 Summary, §5 Plan, §9 Validation
2. [demo/migration/](demo/migration/), in file order
3. [notes/decisions.md](notes/decisions.md) and [notes/experiments.md](notes/experiments.md)
4. [ai-history/README.md](ai-history/README.md)

## How I used AI

- Claude Code critiqued the draft plan, ran the experiments, wrote the demo and DESIGN.md; I made the
  decisions and reviewed everything. I ran the 100k and first 1M runs; Claude ran the rollback timing,
  the heavier-throttle attempt and the re-verification.
- Where either of us was wrong is logged as R# rows in [notes/decisions.md](notes/decisions.md).
- Sessions, costs and details: [ai-history/README.md](ai-history/README.md).
