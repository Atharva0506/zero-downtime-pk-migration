-- Plan step 3a: backfill orders.uuid in 5k-id batches, COMMIT per batch.
-- Usage: psql -v batches=20 -f 03a_backfill_orders.sql. Each run does up to :batches batches and
-- resumes where the last one stopped; run.sh loops it with plain VACUUM in between (VACUUM can't run
-- inside a procedure) until backfill_progress says done and orders has 0 NULL uuids.
\set ON_ERROR_STOP on
\if :{?batches}
\else
  \set batches 20
\endif

-- Row-lock waits on rows the load is updating are bounded too; on 55P03 the current batch rolls back
-- and run.sh reruns this file, which resumes from the last committed batch.
SET lock_timeout = '500ms';

-- Progress per job: last committed id and the upper bound fixed at the first run. After 01 every new
-- row gets a uuid from the default, so only ids up to that bound can be NULL. New table: no lock on
-- orders.
CREATE TABLE IF NOT EXISTS backfill_progress (
    job     text PRIMARY KEY,
    last_id bigint NOT NULL,
    hi      bigint NOT NULL
);

-- Catalog only; no lock on orders.
CREATE OR REPLACE PROCEDURE backfill_orders_uuid(max_batches int, batch_size int DEFAULT 5000)
LANGUAGE plpgsql AS $$
DECLARE
    p_last bigint;
    p_hi   bigint;
    n      int := 0;
BEGIN
    INSERT INTO backfill_progress (job, last_id, hi)
    SELECT 'orders', 0, coalesce(max(id), 0) FROM orders
    ON CONFLICT (job) DO NOTHING;
    COMMIT;

    LOOP
        SELECT last_id, hi INTO p_last, p_hi FROM backfill_progress WHERE job = 'orders';
        EXIT WHEN p_last >= p_hi OR n >= max_batches;

        -- ROW EXCLUSIVE on orders plus row locks on the batch. D6: timestamp from created_at, and a
        -- NULL created_at falls back to now, so uuidv7 (STRICT, E2) never returns NULL.
        UPDATE orders
        SET uuid = uuidv7(coalesce(created_at, clock_timestamp()) - clock_timestamp())
        WHERE id > p_last AND id <= p_last + batch_size AND uuid IS NULL;

        UPDATE backfill_progress SET last_id = least(p_last + batch_size, p_hi) WHERE job = 'orders';
        COMMIT;
        n := n + 1;
    END LOOP;
END
$$;

-- Must run outside a transaction block (no psql -1) so the procedure's COMMITs work:
-- https://www.postgresql.org/docs/18/sql-call.html
CALL backfill_orders_uuid(:batches);

SELECT last_id, hi, last_id >= hi AS done FROM backfill_progress WHERE job = 'orders';
