# Zero-downtime PK migration: bigint → UUID

## Goal
- `DESIGN.md`: design doc for changing a 500M-row PostgreSQL table's primary key from a sequential
  bigint to a UUID, with zero dropped writes and no full-table lock.
- `demo/`: a scaled-down, runnable proof (Docker, PostgreSQL 18) with measured results in `results/`.
- Hard deadline today, 18:30 IST. Simple and working beats complete.

## Assumptions (change only if I agree)
- PostgreSQL 18, one primary. No replica in the demo; replicas and CDC are covered in the doc.
- `orders(id bigint PK, customer_id, status, total_cents, created_at, updated_at)`
- `order_items(id bigint PK, order_id bigint FK -> orders.id, sku, qty, price_cents)`
- Writes never stop: inserts, updates, reads by id. Other systems store the legacy integer ids.
- Demo scale: 100k orders for quick runs, 1M for the measured run.

## How to work with me
- Plan first. Don't create or change files until I approve the plan.
- Build one file at a time, then stop so I can review it.
- Every claim about lock levels, table rewrites or full scans needs a link to the PostgreSQL 18 docs.
  If you're not sure, say "unsure". Don't guess.
- Every DDL statement in `demo/migration/` sets `lock_timeout`.
- Quick checks on the 100k dataset are fine; trim output (`| tail -20`). Ask before anything that
  takes over a minute. I run the full demo myself in my own terminal.
- Don't rewrite `DESIGN.md` or `notes/` prose. Point out problems; I fix them.
- Keep answers short: bullets and tables. Don't repeat files back to me.

## Environment
- Windows 11, Git Bash, Docker Desktop. Scripts are bash with LF line endings (see `.gitattributes`).
- psql and pgbench run inside the container: `docker compose -f demo/docker-compose.yml exec db ...`
- postgres:18 image: the data volume mounts at `/var/lib/postgresql`, not `.../data` (layout changed in 18; verify).

## Repo map
- `notes/`: decisions log (D# accepted, R# rejected AI suggestions), experiments
- `demo/migration/NN_name.sql`: one file per phase, run in order
- `results/`: outputs and `summary.csv` from my runs
- `ai-history/`: exported sessions and a summary

## Conventions
- Conventional Commits (`feat`, `fix`, `docs`, `test`, `chore`), small, one topic each.
- In SQL files, a comment above each statement says why it's there and which lock it takes.

## Compact instructions
Keep: the current phase, decisions D#/R#, open problems, file names. Drop: old command output.
