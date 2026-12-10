#!/usr/bin/env bash
# Runs the whole demo: reset db, seed, start pgbench load, run migration phases under load, verify,
# write results/summary.csv and results/swap_lock_held_ms. Raw output: results/raw/demo/<rows>_<ts>/.
#
# Usage: bash demo/run.sh [rows]            (default 100000)
# Env:   LOAD_SECONDS  pgbench duration; must outlast all phases (default 60 + rows/2000)
#        BATCHES       backfill batches per CALL, VACUUM in between (default 20 = 100k ids)
#        BACKFILL_SLEEP seconds between backfill chunks (default 0.5; no replica, so no replay_lag, D10)
set -euo pipefail
export MSYS_NO_PATHCONV=1   # Git Bash: don't rewrite /demo/... and /results/... container paths

ROWS=${1:-100000}
LOAD_SECONDS=${LOAD_SECONDS:-$((60 + ROWS / 2000))}
BATCHES=${BATCHES:-20}
BACKFILL_SLEEP=${BACKFILL_SLEEP:-0.5}
IDLE_PHASE_S=10
MAX_TRIES=10

# pwd -W (Git Bash): D:/... instead of /d/..., because MSYS_NO_PATHCONV=1 stops Git Bash from
# converting /d/... for docker.exe, which would then read it as D:\d\... Plain pwd elsewhere.
ROOT="$(cd "$(dirname "$0")/.." && { pwd -W 2>/dev/null || pwd; })"
RUN_ID="${ROWS}_$(date -u +%Y%m%dT%H%M%SZ)"
RAW="$ROOT/results/raw/demo/$RUN_ID"      # host path
RAW_CT="/results/raw/demo/$RUN_ID"        # same directory inside the container
COMPOSE=(docker compose -f "$ROOT/demo/docker-compose.yml")
EXEC=("${COMPOSE[@]}" exec -T db)
mkdir -p "$RAW"
PHASES="$RAW/phases.csv"
echo "phase,start,end,tries" > "$PHASES"

log()   { echo "[$(date -u +%H:%M:%S)] $*" | tee -a "$RAW/run.log"; }
die()   { log "FAIL: $*"; exit 1; }
psql_q(){ "${EXEC[@]}" psql -U postgres -d demo -X -Atqc "$1" </dev/null; }
# A file under /demo/migration, logged to <name>.log, VERBOSITY verbose so errors carry the SQLSTATE.
psql_f(){ local name=$1; shift
          "${EXEC[@]}" psql -U postgres -d demo -X -v ON_ERROR_STOP=1 -v VERBOSITY=verbose "$@" \
              -f "/demo/migration/$name.sql" </dev/null >>"$RAW/$name.log" 2>&1; }

# Timestamps on the container clock (pgbench's aggregate log uses it), without a docker exec per
# call: measure the host->container offset once, then use the host clock plus the offset.
h1=$(date +%s.%N); c=$("${EXEC[@]}" date +%s.%N </dev/null) || die "db container not running (docker compose up -d)"; h2=$(date +%s.%N)
OFFSET=$(awk -v a="$h1" -v b="$h2" -v c="$c" 'BEGIN { printf "%.3f", c - (a + b) / 2 }')
ts() { awk -v h="$(date +%s.%N)" -v o="$OFFSET" 'BEGIN { printf "%.3f", h + o }'; }

# Runs a migration file, retrying only on lock_timeout (55P03) with jittered exponential backoff:
# 0.2 s * 2^(try-1), capped at 5 s, times a random 0.5-1.0. At most MAX_TRIES attempts in total.
# Sets TRIES for the phase log. Every file is safe to rerun (see each file's header).
run_retry() { local name=$1; shift; local try
  for try in $(seq 1 "$MAX_TRIES"); do
    TRIES=$try
    echo "--- try $try $(date -u +%T)" >>"$RAW/$name.log"
    if psql_f "$name" "$@"; then return 0; fi
    # Only this try's output: the log accumulates across tries. (No `tail | grep -q` under pipefail.)
    local last; last=$(sed -n '/^--- try '"$try"' /,$p' "$RAW/$name.log")
    grep -q 'ERROR:  55P03' <<<"$last" || { tail -n 5 <<<"$last"; return 1; }
    local wait; wait=$(awk -v t="$try" -v r="$RANDOM" 'BEGIN { b = 0.2 * 2^(t-1); if (b > 5) b = 5; printf "%.3f", b * (0.5 + r / 65534) }')
    log "  $name: lock_timeout on try $try, retrying in ${wait}s"
    sleep "$wait"
  done
  return 1
}

# phase <name> <command...>: runs the command and records start/end on the container clock.
phase() { local name=$1; shift; local s e
  TRIES=1; s=$(ts); log "phase $name"
  "$@" || die "phase $name (see $RAW/$name.log)"
  e=$(ts); echo "$name,$s,$e,$TRIES" >> "$PHASES"
  kill -0 "$LOAD_PID" 2>/dev/null || die "load ended during $name; raise LOAD_SECONDS (now $LOAD_SECONDS)"
}

idle() { sleep "$IDLE_PHASE_S"; }

# 3a/3b: CALL a chunk of batches, plain VACUUM (can't run inside the procedure), repeat until the
# progress row says done. VACUUM takes SHARE UPDATE EXCLUSIVE, which doesn't block writes:
# https://www.postgresql.org/docs/18/sql-vacuum.html
backfill() { local name=$1 job=$2 table=$3 done tries=0
  while :; do
    run_retry "$name" -v batches="$BATCHES" || return 1
    tries=$((tries + TRIES))
    psql_q "VACUUM $table" >/dev/null
    done=$(psql_q "SELECT last_id >= hi FROM backfill_progress WHERE job = '$job'")
    [ "$done" = t ] && break
    sleep "$BACKFILL_SLEEP"
  done
  TRIES=$tries
}

# Plan step 3b starts only when 3a is complete (D4).
backfill_items() {
  local n; n=$(psql_q "SELECT count(*) FROM orders WHERE uuid IS NULL")
  [ "$n" = 0 ] || { log "  orders still has $n NULL uuids"; return 1; }
  backfill 03b_backfill_items order_items order_items
}

swap() {
  run_retry 06_swap || return 1
  local held; held=$(grep -o 'swap_lock_held_ms=[0-9.]*' "$RAW/06_swap.log" | tail -1 | cut -d= -f2)
  [ -n "$held" ] || { log "  no swap_lock_held_ms in 06_swap.log"; return 1; }
  echo "$held" > "$ROOT/results/swap_lock_held_ms"
  cp "$ROOT/results/swap_lock_held_ms" "$RAW/"
  log "  ACCESS EXCLUSIVE held ${held} ms (before COMMIT)"
}

# ---------------------------------------------------------------- setup
log "run $RUN_ID: rows=$ROWS load_seconds=$LOAD_SECONDS batches=$BATCHES backfill_sleep=${BACKFILL_SLEEP}s offset=${OFFSET}s"
psql_q "SELECT 1" >/dev/null 2>&1 || die "db not reachable"
"${EXEC[@]}" psql -U postgres -X -qc "DROP DATABASE IF EXISTS demo WITH (FORCE)" -c "CREATE DATABASE demo" </dev/null >>"$RAW/setup.log" 2>&1
"${EXEC[@]}" psql -U postgres -d demo -X -v ON_ERROR_STOP=1 -v rows="$ROWS" -f /demo/seed.sql </dev/null >>"$RAW/setup.log" 2>&1 \
    || die "seed (see $RAW/setup.log)"
log "seeded: $(psql_q "SELECT (SELECT count(*) FROM orders) || ' orders, ' || (SELECT count(*) FROM order_items) || ' items'")"

# If the script stops early, end the load too: terminating pgbench's sessions makes it exit.
LOAD_PID=
stop_load() {
  if [ -n "$LOAD_PID" ] && kill -0 "$LOAD_PID" 2>/dev/null; then
    psql_q "SELECT count(pg_terminate_backend(pid)) FROM pg_stat_activity WHERE application_name = 'pgbench'" >/dev/null || true
  fi
}
trap stop_load EXIT

# ---------------------------------------------------------------- load
# 50/30/20 mix, 8 clients, 2 threads, per-second aggregate log. Default --max-tries (1): nothing is
# retried, so nothing is hidden; --failures-detailed fills the failure columns. Other errors abort
# the client and make pgbench exit non-zero, which is checked below.
"${EXEC[@]}" pgbench -U postgres -n -c 8 -j 2 -T "$LOAD_SECONDS" -D maxid="$ROWS" \
    --log --log-prefix="$RAW_CT/agg" --aggregate-interval=1 --failures-detailed \
    -f /demo/load/insert.sql@50 -f /demo/load/update.sql@30 -f /demo/load/select.sql@20 demo \
    </dev/null >"$RAW/pgbench.txt" 2>&1 &
LOAD_PID=$!
sleep 2   # let all clients connect before the baseline starts

# ---------------------------------------------------------------- phases
phase baseline            idle
phase 01_add_columns      run_retry 01_add_columns
phase 02_sync_trigger     run_retry 02_sync_trigger
phase 03a_backfill_orders backfill 03a_backfill_orders orders orders
phase 03b_backfill_items  backfill_items
phase 04_indexes          run_retry 04_indexes
phase 05a_not_null_orders run_retry 05a_not_null_orders
phase 05b_not_null_items  run_retry 05b_not_null_items
phase 06_swap             swap
phase 06b_validate_fks    run_retry 06b_validate_fks
phase after               idle

log "phases done; waiting for the load to finish (-T $LOAD_SECONDS)"
LOAD_RC=0; wait "$LOAD_PID" || LOAD_RC=$?
{ grep -E '^(number of transactions actually|number of failed|tps)|abort' "$RAW/pgbench.txt" || true; } | tee -a "$RAW/run.log"

# ---------------------------------------------------------------- verify
VERIFY_RC=0
"${EXEC[@]}" psql -U postgres -d demo -X -f /demo/verify.sql </dev/null >"$RAW/verify.log" 2>&1 || VERIFY_RC=$?
{ grep -E '^ *(PASS|FAIL)|verify' "$RAW/verify.log" || true; } | tee -a "$RAW/run.log"

# ---------------------------------------------------------------- summary
# Per second: tx = sum over both threads' logs, max latency = max (µs), failed = serialization +
# deadlock failures (cols 14, 15; PG 18 pgbench docs). A phase covers every second overlapping
# [start, end]; a second with no log line counts as 0 tx (the docs don't say whether pgbench writes
# empty intervals).
cat "$RAW"/agg.* > "$RAW/agg_all.log"
awk -F, -v agg="$RAW/agg_all.log" '
  BEGIN {
    while ((getline line < agg) > 0) {
      split(line, f, " "); t = f[1]
      tx[t] += f[2]; fail[t] += f[14] + f[15]
      if (f[2] > 0 && f[6] > mx[t]) mx[t] = f[6]
    }
    print "phase,start,end,duration_s,max_latency_ms,failed_tx,tx_total,min_tx_per_sec"
  }
  NR > 1 {
    s = $2; e = $3; lo = int(s); hi = int(e); if (hi < e) hi++
    m = 0; fl = 0; tot = 0; mn = -1
    for (t = lo; t < hi; t++) {
      if (mx[t] > m) m = mx[t]
      fl += fail[t]; tot += tx[t]
      if (mn < 0 || tx[t] < mn) mn = tx[t]
    }
    printf "%s,%s,%s,%.3f,%.1f,%d,%d,%d\n", $1, iso(s), iso(e), e - s, m / 1000, fl, tot, mn
  }
  function iso(x) { return strftime("%Y-%m-%dT%H:%M:%S", int(x), 1) sprintf(".%03dZ", (x - int(x)) * 1000) }
' "$PHASES" > "$RAW/summary.csv"
cp "$RAW/summary.csv" "$ROOT/results/summary.csv"
column -s, -t "$RAW/summary.csv" | tee -a "$RAW/run.log"

[ "$LOAD_RC" = 0 ]   || die "pgbench exited $LOAD_RC (client aborted on an error? see $RAW/pgbench.txt)"
[ "$VERIFY_RC" = 0 ] || die "verify failed (see $RAW/verify.log)"
log "OK: results/summary.csv, results/swap_lock_held_ms, raw in results/raw/demo/$RUN_ID"
