-- Plan step 1: add the new columns. Every statement takes ACCESS EXCLUSIVE briefly (catalog only).
-- ALTER TABLE locks: https://www.postgresql.org/docs/18/sql-altertable.html
-- run.sh retries this whole file on lock_timeout (SQLSTATE 55P03); each statement is idempotent.
\set ON_ERROR_STOP on

-- ACCESS EXCLUSIVE steps: 500ms, so a waiting request doesn't stall the traffic queued behind it (D2).
SET lock_timeout = '500ms';

-- No default, so no table rewrite: catalog-only change (E1 showed a volatile default does rewrite).
-- ACCESS EXCLUSIVE, brief. https://www.postgresql.org/docs/18/sql-altertable.html#SQL-ALTERTABLE-NOTES
ALTER TABLE orders ADD COLUMN IF NOT EXISTS uuid uuid;

-- Separate statement: SET DEFAULT affects only rows inserted from now on, existing rows stay NULL
-- until the backfill. ACCESS EXCLUSIVE, brief. https://www.postgresql.org/docs/18/sql-altertable.html#SQL-ALTERTABLE-DESC-SET-DROP-DEFAULT
ALTER TABLE orders ALTER COLUMN uuid SET DEFAULT uuidv7();

-- Filled by the sync trigger (02) for new items and by the backfill (03b) for old ones.
-- No default, no rewrite. ACCESS EXCLUSIVE, brief.
ALTER TABLE order_items ADD COLUMN IF NOT EXISTS order_uuid uuid;
