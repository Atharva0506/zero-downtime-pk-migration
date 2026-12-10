-- Plan step 5, orders.uuid: CHECK NOT VALID -> VALIDATE -> SET NOT NULL (skips the scan) -> drop the
-- check (D5). Rerunnable: skips what's already done. run.sh retries the file on 55P03.
-- https://www.postgresql.org/docs/18/sql-altertable.html#SQL-ALTERTABLE-DESC-SET-DROP-NOT-NULL
\set ON_ERROR_STOP on

-- ACCESS EXCLUSIVE steps: 500ms (D2).
SET lock_timeout = '500ms';

SELECT attnotnull AS done FROM pg_attribute
WHERE attrelid = 'orders'::regclass AND attname = 'uuid' \gset
\if :done
  \echo 05a: orders.uuid is already NOT NULL
\else
  SELECT EXISTS (SELECT 1 FROM pg_constraint
                 WHERE conrelid = 'orders'::regclass AND conname = 'orders_uuid_not_null') AS has_check \gset
  \if :has_check
  \else
    -- NOT VALID: no scan, existing rows not checked; new rows are. ACCESS EXCLUSIVE, brief.
    -- https://www.postgresql.org/docs/18/sql-altertable.html#SQL-ALTERTABLE-DESC-ADD-TABLE-CONSTRAINT
    ALTER TABLE orders ADD CONSTRAINT orders_uuid_not_null CHECK (uuid IS NOT NULL) NOT VALID;
  \endif

  -- D3: lock_timeout 0. VALIDATE scans the table under SHARE UPDATE EXCLUSIVE, so writes continue.
  -- https://www.postgresql.org/docs/18/sql-altertable.html#SQL-ALTERTABLE-DESC-VALIDATE-CONSTRAINT
  SET lock_timeout = 0;
  ALTER TABLE orders VALIDATE CONSTRAINT orders_uuid_not_null;

  -- A valid CHECK proves no NULLs, so SET NOT NULL skips the full scan. ACCESS EXCLUSIVE, brief.
  SET lock_timeout = '500ms';
  ALTER TABLE orders ALTER COLUMN uuid SET NOT NULL;
\endif

-- No longer needed once the column is NOT NULL. ACCESS EXCLUSIVE, brief.
ALTER TABLE orders DROP CONSTRAINT IF EXISTS orders_uuid_not_null;
