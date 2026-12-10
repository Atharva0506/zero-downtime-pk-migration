-- Plan step 5, order_items.order_uuid (D4, #1): CHECK NOT VALID -> final IS NULL sweep -> VALIDATE
-- -> SET NOT NULL -> drop the check. Rerunnable: skips what's already done. run.sh retries on 55P03.
-- https://www.postgresql.org/docs/18/sql-altertable.html#SQL-ALTERTABLE-DESC-SET-DROP-NOT-NULL
\set ON_ERROR_STOP on

-- ACCESS EXCLUSIVE steps and the sweep's row-lock waits: 500ms (D2).
SET lock_timeout = '500ms';

SELECT attnotnull AS done FROM pg_attribute
WHERE attrelid = 'order_items'::regclass AND attname = 'order_uuid' \gset
\if :done
  \echo 05b: order_items.order_uuid is already NOT NULL
\else
  SELECT EXISTS (SELECT 1 FROM pg_constraint
                 WHERE conrelid = 'order_items'::regclass AND conname = 'order_items_order_uuid_not_null') AS has_check \gset
  \if :has_check
  \else
    -- Pre-check (D17, R7), same as 04, so this step doesn't depend on 04 building an index. The sync
    -- trigger reads the parent's uuid with the transaction's snapshot: a REPEATABLE READ snapshot
    -- older than the end of 3a would read NULL, and the CHECK below would then reject that insert.
    -- Any snapshot under 5 s old postdates 3a. Read only, no table locks.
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
            RAISE EXCEPTION '05b: sessions with old snapshots or idle transactions: %', blockers;
        END IF;
    END
    $$;

    -- ACCESS EXCLUSIVE, so it waits for every open writer on order_items. A write transaction that
    -- spanned the end of 3a (R1) has therefore committed before the sweep below, and from here on no
    -- new NULL can be inserted. NOT VALID: no scan.
    -- https://www.postgresql.org/docs/18/sql-altertable.html#SQL-ALTERTABLE-DESC-ADD-TABLE-CONSTRAINT
    ALTER TABLE order_items ADD CONSTRAINT order_items_order_uuid_not_null
        CHECK (order_uuid IS NOT NULL) NOT VALID;
  \endif

  -- Final sweep: fills any NULL left behind (R1). Uses order_items_order_uuid_idx (04) to find the
  -- NULLs. ROW EXCLUSIVE plus row locks. Expected to update 0 rows.
  UPDATE order_items i
  SET order_uuid = o.uuid
  FROM orders o
  WHERE o.id = i.order_id AND i.order_uuid IS NULL;

  -- D3: lock_timeout 0. SHARE UPDATE EXCLUSIVE scan, writes continue.
  -- https://www.postgresql.org/docs/18/sql-altertable.html#SQL-ALTERTABLE-DESC-VALIDATE-CONSTRAINT
  SET lock_timeout = 0;
  ALTER TABLE order_items VALIDATE CONSTRAINT order_items_order_uuid_not_null;

  -- Skips the scan thanks to the valid CHECK. ACCESS EXCLUSIVE, brief.
  SET lock_timeout = '500ms';
  ALTER TABLE order_items ALTER COLUMN order_uuid SET NOT NULL;
\endif

-- ACCESS EXCLUSIVE, brief.
ALTER TABLE order_items DROP CONSTRAINT IF EXISTS order_items_order_uuid_not_null;
