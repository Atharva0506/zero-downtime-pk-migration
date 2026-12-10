-- Plan step 6, after the commit: validate the two NOT VALID FKs, then check orders.id kept its
-- NOT NULL (#7). Rerunnable: validating an already valid constraint does nothing.
\set ON_ERROR_STOP on

-- D3: lock_timeout 0. VALIDATE takes SHARE UPDATE EXCLUSIVE on order_items and ROW SHARE on orders,
-- so writes continue while it scans.
-- https://www.postgresql.org/docs/18/sql-altertable.html#SQL-ALTERTABLE-DESC-VALIDATE-CONSTRAINT
SET lock_timeout = 0;

-- Scans order_items, probing orders_uuid_pkey. Locks as above.
ALTER TABLE order_items VALIDATE CONSTRAINT order_items_order_uuid_fkey;

-- Scans order_items, probing orders_id_uq. Locks as above.
ALTER TABLE order_items VALIDATE CONSTRAINT order_items_order_id_fkey;

-- #7, D13: orders.id must still have its NOT NULL constraint (contype 'n') after orders_pkey was
-- dropped. Read only.
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint c
                   JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = ANY (c.conkey)
                   WHERE c.conrelid = 'orders'::regclass AND c.contype = 'n' AND a.attname = 'id') THEN
        RAISE EXCEPTION '06b: orders.id has no NOT NULL constraint';
    END IF;
END
$$;

SELECT conname, convalidated FROM pg_constraint
WHERE conrelid = 'order_items'::regclass AND contype = 'f' ORDER BY conname;
