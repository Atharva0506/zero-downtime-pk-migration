-- Post-migration checks. Prints PASS/FAIL per check, then errors out (psql exit 3) if any failed.
-- Read only, apart from a temp table. Full scans of both tables; run.sh runs it after the load stops.
\set ON_ERROR_STOP on

CREATE TEMP TABLE checks (name text, ok boolean, detail text);

-- 3a + 05a: every order has a uuid.
INSERT INTO checks
SELECT 'orders.uuid has no NULLs', count(*) = 0, count(*) || ' NULL' FROM orders WHERE uuid IS NULL;

-- 3b + 05b sweep: every item has its order's uuid (D4).
INSERT INTO checks
SELECT 'order_items.order_uuid has no NULLs', count(*) = 0, count(*) || ' NULL'
FROM order_items WHERE order_uuid IS NULL;

-- Trigger and backfill copied the right value.
INSERT INTO checks
SELECT 'order_uuid matches orders.uuid', count(*) = 0, count(*) || ' mismatched'
FROM order_items i JOIN orders o ON o.id = i.order_id WHERE i.order_uuid IS DISTINCT FROM o.uuid;

-- 05a/05b: both new columns are NOT NULL.
INSERT INTO checks
SELECT 'uuid columns NOT NULL', bool_and(attnotnull), string_agg(attname || '=' || attnotnull, ', ')
FROM pg_attribute
WHERE (attrelid, attname) IN (('orders'::regclass, 'uuid'), ('order_items'::regclass, 'order_uuid'));

-- 06: the PK is on uuid.
INSERT INTO checks
SELECT 'PK on orders(uuid)', coalesce(bool_or(pg_get_constraintdef(oid) = 'PRIMARY KEY (uuid)'), false),
       coalesce(string_agg(conname || ': ' || pg_get_constraintdef(oid), '; '), 'no PK')
FROM pg_constraint WHERE conrelid = 'orders'::regclass AND contype = 'p';

-- 06b: both FKs exist and are validated.
INSERT INTO checks
SELECT 'both FKs validated', count(*) = 2 AND bool_and(convalidated),
       string_agg(conname || '=' || convalidated, ', ' ORDER BY conname)
FROM pg_constraint
WHERE conrelid = 'order_items'::regclass AND contype = 'f'
  AND conname IN ('order_items_order_uuid_fkey', 'order_items_order_id_fkey');

-- 04 (D3): no INVALID index left behind by a cancelled CIC.
INSERT INTO checks
SELECT 'no INVALID indexes', count(*) = 0, coalesce(string_agg(indexrelid::regclass::text, ', '), 'none')
FROM pg_index i JOIN pg_class c ON c.oid = i.indrelid
WHERE c.relnamespace = 'public'::regnamespace AND NOT i.indisvalid;

-- #7, D13: orders.id keeps its NOT NULL constraint after orders_pkey was dropped.
INSERT INTO checks
SELECT 'orders.id NOT NULL constraint', count(*) = 1, coalesce(string_agg(c.conname, ', '), 'missing')
FROM pg_constraint c JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = ANY (c.conkey)
WHERE c.conrelid = 'orders'::regclass AND c.contype = 'n' AND a.attname = 'id';

-- D8: CDC keys stay on the legacy id.
INSERT INTO checks
SELECT 'replica identity = orders_id_uq', coalesce(bool_and(indexrelid = to_regclass('orders_id_uq')), false),
       coalesce(string_agg(indexrelid::regclass::text, ', '), 'none')
FROM pg_index WHERE indrelid = 'orders'::regclass AND indisreplident;

-- D12: orders_id_uq is still a plain index (no constraint), so rollback (99) stays possible.
INSERT INTO checks
SELECT 'orders_id_uq is a plain index', to_regclass('orders_id_uq') IS NOT NULL AND count(*) = 0,
       coalesce(string_agg(conname, ', '), 'no constraint')
FROM pg_constraint WHERE conindid = to_regclass('orders_id_uq') AND contype IN ('p', 'u', 'x');

SELECT CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, name, detail FROM checks;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM checks WHERE ok IS NOT TRUE) THEN
        RAISE EXCEPTION 'verify: % check(s) failed', (SELECT count(*) FROM checks WHERE ok IS NOT TRUE);
    END IF;
END
$$;
\echo verify: all checks passed
