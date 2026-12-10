-- Plan step 4: unique indexes for the swap and an index on order_items.order_uuid, built after the
-- backfill. CREATE INDEX CONCURRENTLY takes SHARE UPDATE EXCLUSIVE (doesn't block writes) and can't
-- run in a transaction block, so no psql -1.
-- https://www.postgresql.org/docs/18/sql-createindex.html#SQL-CREATEINDEX-CONCURRENTLY
-- Rerunnable: an INVALID index left by a failed build is dropped and rebuilt; a valid one is skipped.
\set ON_ERROR_STOP on

-- D3: lock_timeout = 0. CIC waits don't block writes, and a lock_timeout cancel always leaves an
-- INVALID index (E5b, E5c).
SET lock_timeout = 0;

-- Pre-check (D3, D17): stop if another client session in this database has been in a transaction
-- for over 5 s and either holds a snapshot (backend_xmin set; blocks CIC's last wait, E5b) or is idle
-- in transaction (backend_xmin can be NULL, but an open writer blocks CIC's first wait, E5c).
-- Autovacuum workers and other databases are skipped. Short pgbench transactions stay under 5 s;
-- CIC just waits them out. Read only, no table locks. The same check runs in 05b.
DO $$
DECLARE
    blockers text;
BEGIN
    SELECT string_agg(format('pid %s (%s, in transaction for %s): %s', pid, state,
                             date_trunc('second', now() - xact_start), left(query, 60)), '; ')
    INTO blockers
    FROM pg_stat_activity
    WHERE backend_type = 'client backend'
      AND datname = current_database()
      AND pid <> pg_backend_pid()
      AND now() - xact_start > interval '5 seconds'
      AND (backend_xmin IS NOT NULL
           OR state IN ('idle in transaction', 'idle in transaction (aborted)'));
    IF blockers IS NOT NULL THEN
        RAISE EXCEPTION '04: sessions that would block CIC: %', blockers;
    END IF;
END
$$;

-- orders_uuid_uq: becomes the new PK in 06 via ADD PRIMARY KEY USING INDEX.
SELECT EXISTS (SELECT 1 FROM pg_index WHERE indexrelid = to_regclass('orders_uuid_uq') AND NOT indisvalid) AS invalid \gset
\if :invalid
-- Leftover INVALID index from a failed build. SHARE UPDATE EXCLUSIVE, doesn't block writes:
-- https://www.postgresql.org/docs/18/sql-dropindex.html
DROP INDEX CONCURRENTLY orders_uuid_uq;
\endif
-- SHARE UPDATE EXCLUSIVE; two table scans, writes continue.
CREATE UNIQUE INDEX CONCURRENTLY IF NOT EXISTS orders_uuid_uq ON orders (uuid);

-- orders_id_uq: keeps the legacy id unique once orders_pkey is dropped. Stays a PLAIN index (D12):
-- the order_id FK and REPLICA IDENTITY use it, and rollback can promote it back to PK (E4a).
SELECT EXISTS (SELECT 1 FROM pg_index WHERE indexrelid = to_regclass('orders_id_uq') AND NOT indisvalid) AS invalid \gset
\if :invalid
-- SHARE UPDATE EXCLUSIVE, as above.
DROP INDEX CONCURRENTLY orders_id_uq;
\endif
-- SHARE UPDATE EXCLUSIVE, as above.
CREATE UNIQUE INDEX CONCURRENTLY IF NOT EXISTS orders_id_uq ON orders (id);

-- order_items_order_uuid_idx: for the new FK (cascades, checks) and for the 05b IS NULL sweep
-- (btree indexes NULLs, so the sweep doesn't scan the table).
SELECT EXISTS (SELECT 1 FROM pg_index WHERE indexrelid = to_regclass('order_items_order_uuid_idx') AND NOT indisvalid) AS invalid \gset
\if :invalid
-- SHARE UPDATE EXCLUSIVE, as above.
DROP INDEX CONCURRENTLY order_items_order_uuid_idx;
\endif
-- SHARE UPDATE EXCLUSIVE on order_items.
CREATE INDEX CONCURRENTLY IF NOT EXISTS order_items_order_uuid_idx ON order_items (order_uuid);

SELECT c.relname AS index, i.indisvalid AS valid
FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
WHERE c.relname IN ('orders_uuid_uq', 'orders_id_uq', 'order_items_order_uuid_idx');
