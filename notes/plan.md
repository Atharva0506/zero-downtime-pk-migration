# Migration plan: orders.id bigint → uuid (in-place)

Finding numbers (#N) refer to the plan critique from 2026-12-10. Decisions are in `decisions.md`.
Lock-level reference: https://www.postgresql.org/docs/18/explicit-locking.html

## 0. Prep
- Disk headroom is needed for more than the heap (#3):
  - about one table's worth of dead tuples from the backfill, until plain VACUUM reclaims them (#2);
  - the new indexes: uuid, duplicate id, order_uuid;
  - WAL, including full-page images and WAL held by replication slots. Set `max_slot_wal_keep_size`.
    https://www.postgresql.org/docs/18/runtime-config-replication.html#GUC-MAX-SLOT-WAL-KEEP-SIZE
- Before starting: no long transactions, monitoring and backup in place.
- Lock timeouts (#12):
  - ACCESS EXCLUSIVE steps: `lock_timeout = 500ms` with jittered retries. A waiting ACCESS EXCLUSIVE
    request blocks every lock request queued behind it.
    https://www.postgresql.org/docs/18/runtime-config-client.html#GUC-LOCK-TIMEOUT
  - CREATE INDEX CONCURRENTLY and VALIDATE: their own, longer `lock_timeout`, because their locks
    don't block writes (#12, #9).
- CDC/replicas, run as operations items (#4, #5, #11):
  - apply the DDL on subscribers first, because DDL is not replicated;
  - on subscribers, either `ENABLE ALWAYS` the order_items trigger or publish `order_uuid`;
  - tell CDC consumers about the ~500M UPDATE events from the backfill.
  https://www.postgresql.org/docs/18/logical-replication-restrictions.html

## 1. Add columns
- `ALTER TABLE orders ADD COLUMN uuid uuid`. With no default there is no rewrite. ACCESS EXCLUSIVE, brief.
- `ALTER TABLE orders ALTER COLUMN uuid SET DEFAULT uuidv7()`, as a separate statement. It only
  affects new rows. ACCESS EXCLUSIVE, brief.
- `ALTER TABLE order_items ADD COLUMN order_uuid uuid`. ACCESS EXCLUSIVE, brief.
- Docs: https://www.postgresql.org/docs/18/sql-altertable.html

## 2. Sync trigger
- Add a BEFORE INSERT OR UPDATE OF order_id trigger on order_items that fills `order_uuid` from orders.
- CREATE TRIGGER takes SHARE ROW EXCLUSIVE, see the explicit-locking link above.

## 3. Backfill
- 3a, orders:
  - batches of 5k rows by id, COMMIT per batch, resumable via `uuid IS NULL`;
  - value: `uuidv7(COALESCE(created_at, clock_timestamp()) - clock_timestamp())` (#10). The COALESCE
    keeps a NULL created_at from leaving the loop stuck. The UUID revealing creation time is accepted.
- 3b, order_items.order_uuid: backfill by join, same batching, starting after 3a has finished.
- For both: throttle on replica `replay_lag`, not only a fixed sleep (#11). Run plain VACUUM between
  chunks, never VACUUM FULL (#2). https://www.postgresql.org/docs/18/routine-vacuuming.html

## 4. Indexes, built after the backfill
- `CREATE UNIQUE INDEX CONCURRENTLY` on orders(uuid) (`orders_uuid_uq`) and on orders(id) (`orders_id_uq`).
- `CREATE INDEX CONCURRENTLY` on order_items(order_uuid).
- CIC takes SHARE UPDATE EXCLUSIVE and cannot run inside a transaction block, so no `psql -1`. It uses
  its own longer timeout (#9, #12). If it fails, it leaves an invalid index: drop it and retry.
  https://www.postgresql.org/docs/18/sql-createindex.html#SQL-CREATEINDEX-CONCURRENTLY

## 5. NOT NULL, using the CHECK route (#8, version-safe)
- orders.uuid: CHECK (uuid IS NOT NULL) NOT VALID → VALIDATE → SET NOT NULL (skips the scan) →
  drop the check.
- order_items.order_uuid (#1):
  1. after 3b, ADD CHECK (order_uuid IS NOT NULL) NOT VALID;
  2. run a final `order_uuid IS NULL` sweep;
  3. VALIDATE, then SET NOT NULL, then drop the check.
  - Adding the CHECK takes ACCESS EXCLUSIVE, so it waits for any open writer on order_items. That
    covers a long write transaction that spans the end of 3a: it has committed before the sweep runs.
- Locks: ADD CONSTRAINT NOT VALID and SET NOT NULL take ACCESS EXCLUSIVE, briefly. VALIDATE takes
  SHARE UPDATE EXCLUSIVE. https://www.postgresql.org/docs/18/sql-altertable.html#SQL-ALTERTABLE-DESC-SET-DROP-NOT-NULL

## 6. Swap, in one transaction
- `lock_timeout = 500ms` with jittered retries (#12).
- Statements, in order:
  1. LOCK orders, then order_items (always in this order);
  2. drop the old FK and `orders_pkey`;
  3. `ADD PRIMARY KEY USING INDEX orders_uuid_uq` and `ADD CONSTRAINT orders_id_uq UNIQUE USING INDEX orders_id_uq`
     (**depends on this test:** the FK-to-plain-unique-index item in "To test in experiments". If that
     works, keep `orders_id_uq` as a plain index so rollback can promote it back to PK);
  4. `REPLICA IDENTITY USING INDEX orders_id_uq`, so CDC keys stay on the legacy id during the
     transition (#4). https://www.postgresql.org/docs/18/sql-altertable.html#SQL-ALTERTABLE-REPLICA-IDENTITY
  5. new FKs on order_uuid and order_id, both NOT VALID, copying the old FK's ON DELETE action (#12);
  6. commit.
- After the commit: VALIDATE both FKs with their own longer timeout. VALIDATE takes SHARE UPDATE
  EXCLUSIVE on order_items and ROW SHARE on orders (ALTER TABLE docs).
- Then check in `pg_constraint` that orders.id still has its NOT NULL (#7).

## 7. App
- Expose uuid, and accept either id or uuid during the transition. The legacy id stays unique and indexed.

## 8. Contract, later
- Drop the trigger, then drop order_items.order_id. Keep orders.id as the legacy key.
- Run plain VACUUM afterwards.

## Rollback
- Steps 1–5: drop the new objects.
- Swap: the plan claims it can be reversed via `orders_id_uq`. That is unverified (#6); see the tests below.
- Once uuids have been handed out to other systems (step 7), rollback is one-way.

## To test in experiments
- [ ] #6 Reverse swap: does `ADD PRIMARY KEY USING INDEX` accept an index that already belongs to a constraint?
- [ ] #6 Can the new order_id FK reference `orders_id_uq` as a plain unique index (no constraint)? If yes, step 6.3 skips `ADD CONSTRAINT ... UNIQUE USING INDEX` to keep rollback possible.
- [ ] #7 Is orders.id still NOT NULL after `orders_pkey` is dropped? Check `pg_constraint` (contype `n`) and `\d orders`.
- [ ] #9 Does `lock_timeout` cancel CIC while it waits for older transactions? If so, does it leave an invalid index?
- [ ] #10 What does `uuidv7(NULL::interval)` return: NULL or an error?
- [ ] Does `ADD COLUMN ... DEFAULT uuidv7()` (a volatile default) rewrite the table? Compare relfilenode before and after.
- [ ] ADD PRIMARY KEY USING INDEX: how long is ACCESS EXCLUSIVE held during the swap?
