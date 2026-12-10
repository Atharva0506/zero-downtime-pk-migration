-- Rollback of the swap (E4a). NOT run by default; run by hand. Valid only while orders_id_uq is a
-- plain index (E4b, D12) and before uuids were handed to other systems (plan: Rollback).
-- One transaction, metadata only. run.sh-style retry on 55P03 is safe: any error rolls back.
-- Afterwards orders has no uuid unique index; rerun 04 before swapping again.
\set ON_ERROR_STOP on

-- ACCESS EXCLUSIVE: 500ms per lock request (D2).
SET lock_timeout = '500ms';

SELECT EXISTS (SELECT 1 FROM pg_constraint
               WHERE conrelid = 'orders'::regclass AND contype = 'p' AND conname = 'orders_uuid_pkey') AS swapped \gset
\if :swapped

-- E4b: if orders_id_uq already backs a constraint, it can't be promoted to PK. Read only.
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_constraint WHERE conindid = to_regclass('orders_id_uq')
               AND contype IN ('p', 'u', 'x')) THEN
        RAISE EXCEPTION '99: orders_id_uq belongs to a constraint; rollback by USING INDEX is not possible (E4b)';
    END IF;
END
$$;

BEGIN;

-- Same order as 06: orders, then order_items. https://www.postgresql.org/docs/18/sql-lock.html
LOCK TABLE orders IN ACCESS EXCLUSIVE MODE;
SELECT clock_timestamp() AS t_locked \gset
LOCK TABLE order_items IN ACCESS EXCLUSIVE MODE;

-- Depends on the uuid PK's index, so it must go before the PK. Under ACCESS EXCLUSIVE.
-- (Plan: "untested"; this file is the test.)
ALTER TABLE order_items DROP CONSTRAINT order_items_order_uuid_fkey;

-- Drops the PK and its index (the uuid unique index). Under ACCESS EXCLUSIVE.
ALTER TABLE orders DROP CONSTRAINT orders_uuid_pkey;

-- E4a: promote the plain index back to PK; renames it to orders_pkey. The order_id FK keeps
-- depending on it. id is NOT NULL (D13), so no scan.
-- https://www.postgresql.org/docs/18/sql-altertable.html#SQL-ALTERTABLE-DESC-ADD-TABLE-CONSTRAINT-USING-INDEX
ALTER TABLE orders ADD CONSTRAINT orders_pkey PRIMARY KEY USING INDEX orders_id_uq;

-- Back to the pre-migration setting (identity follows the PK, now id again). Lock level: unsure;
-- ACCESS EXCLUSIVE already held. https://www.postgresql.org/docs/18/sql-altertable.html#SQL-ALTERTABLE-REPLICA-IDENTITY
ALTER TABLE orders REPLICA IDENTITY DEFAULT;

SELECT round(extract(epoch FROM clock_timestamp() - :'t_locked'::timestamptz) * 1000, 3) AS held_ms \gset
COMMIT;
\echo rollback_lock_held_ms=:held_ms

\else
  \echo 99: PK is not orders_uuid_pkey; nothing to roll back
\endif
