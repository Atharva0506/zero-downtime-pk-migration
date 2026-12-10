-- Plan step 6: swap the PK to uuid in one transaction. Metadata only (D15): uuid is already NOT NULL
-- (05a) and both new FKs are NOT VALID, so nothing scans the table while ACCESS EXCLUSIVE is held.
-- run.sh retries the whole file on lock_timeout (55P03): any error rolls the transaction back, so a
-- retry starts clean. Rerunning after a successful swap is a no-op.
-- Prints swap_lock_held_ms: clock_timestamp right after LOCK orders vs just before COMMIT (as E3).
\set ON_ERROR_STOP on

-- ACCESS EXCLUSIVE: 500ms per lock request (D2).
SET lock_timeout = '500ms';

SELECT EXISTS (SELECT 1 FROM pg_constraint
               WHERE conrelid = 'orders'::regclass AND contype = 'p' AND conname = 'orders_uuid_pkey') AS done \gset
\if :done
  \echo 06: PK is already orders_uuid_pkey; nothing to do
\else

-- D7: the new FKs below hard-code ON DELETE CASCADE; stop if the old FK says otherwise. Read only.
DO $$
BEGIN
    IF (SELECT confdeltype FROM pg_constraint
        WHERE conrelid = 'order_items'::regclass AND conname = 'order_items_order_id_fkey') IS DISTINCT FROM 'c' THEN
        RAISE EXCEPTION '06: old FK order_items_order_id_fkey is missing or not ON DELETE CASCADE';
    END IF;
END
$$;

BEGIN;

-- Always orders first, then order_items, so two lockers can't deadlock. Each request waits at most
-- 500ms. https://www.postgresql.org/docs/18/sql-lock.html
LOCK TABLE orders IN ACCESS EXCLUSIVE MODE;
-- Hold time starts here: orders is blocked from this point, including any wait for order_items.
SELECT clock_timestamp() AS t_locked \gset
LOCK TABLE order_items IN ACCESS EXCLUSIVE MODE;

-- The old FK depends on orders_pkey's index, so it goes first. Under the ACCESS EXCLUSIVE held above.
ALTER TABLE order_items DROP CONSTRAINT order_items_order_id_fkey;

-- orders.id keeps its own NOT NULL constraint (E3, D13; checked again in 06b). Under ACCESS EXCLUSIVE.
ALTER TABLE orders DROP CONSTRAINT orders_pkey;

-- Promotes the prebuilt unique index (04); renames it to orders_uuid_pkey. uuid is already NOT NULL,
-- so no scan. https://www.postgresql.org/docs/18/sql-altertable.html#SQL-ALTERTABLE-DESC-ADD-TABLE-CONSTRAINT-USING-INDEX
ALTER TABLE orders ADD CONSTRAINT orders_uuid_pkey PRIMARY KEY USING INDEX orders_uuid_uq;

-- D8: CDC keys stay on the legacy id during the transition; DEFAULT would follow the PK to uuid.
-- orders_id_uq stays a plain index (D12). Its own lock level: unsure; we already hold ACCESS EXCLUSIVE.
-- https://www.postgresql.org/docs/18/sql-altertable.html#SQL-ALTERTABLE-REPLICA-IDENTITY
ALTER TABLE orders REPLICA IDENTITY USING INDEX orders_id_uq;

-- New FKs, NOT VALID (no scan now; validated in 06b), ON DELETE CASCADE copied from the old FK (D7).
-- ADD FOREIGN KEY takes SHARE ROW EXCLUSIVE on both tables; we already hold ACCESS EXCLUSIVE.
-- https://www.postgresql.org/docs/18/sql-altertable.html#SQL-ALTERTABLE-DESC-ADD-TABLE-CONSTRAINT
ALTER TABLE order_items ADD CONSTRAINT order_items_order_uuid_fkey
    FOREIGN KEY (order_uuid) REFERENCES orders (uuid) ON DELETE CASCADE NOT VALID;
-- References the plain unique index orders_id_uq: works, but undocumented (E3, D12).
ALTER TABLE order_items ADD CONSTRAINT order_items_order_id_fkey
    FOREIGN KEY (order_id) REFERENCES orders (id) ON DELETE CASCADE NOT VALID;

-- Just before COMMIT, as in E3. Excludes the commit itself (WAL flush); see the second value below.
SELECT round(extract(epoch FROM clock_timestamp() - :'t_locked'::timestamptz) * 1000, 3) AS held_ms \gset
COMMIT;
SELECT round(extract(epoch FROM clock_timestamp() - :'t_locked'::timestamptz) * 1000, 3) AS held_incl_commit_ms \gset

-- run.sh greps these two lines.
\echo swap_lock_held_ms=:held_ms
\echo swap_lock_held_incl_commit_ms=:held_incl_commit_ms

\endif
