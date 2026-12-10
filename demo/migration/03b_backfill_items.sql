-- Plan step 3b: backfill order_items.order_uuid from orders, 5k-id batches, COMMIT per batch.
-- Starts only after 03a has finished: run.sh checks orders has 0 NULL uuids first, and this file
-- refuses to run otherwise. Usage and looping as in 03a.
\set ON_ERROR_STOP on
\if :{?batches}
\else
  \set batches 20
\endif

-- Same as 03a: row-lock waits bounded; on 55P03 run.sh reruns and the job resumes.
SET lock_timeout = '500ms';

-- Guard for plan step 3b: every order must have its uuid before items copy it. Read only.
-- Full scan of orders; fine at demo scale.
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM orders WHERE uuid IS NULL) THEN
        RAISE EXCEPTION '03b: orders still has NULL uuids; finish 03a first';
    END IF;
END
$$;

-- Created by 03a; repeated so this file runs on its own. No lock on order_items.
CREATE TABLE IF NOT EXISTS backfill_progress (
    job     text PRIMARY KEY,
    last_id bigint NOT NULL,
    hi      bigint NOT NULL
);

-- Catalog only. The upper bound is max(order_items.id) when 3b starts, i.e. after 3a has finished:
-- items inserted later get order_uuid from the trigger. A write transaction still open at the end of
-- 3a (R1) is caught by the sweep in 05b.
CREATE OR REPLACE PROCEDURE backfill_items_order_uuid(max_batches int, batch_size int DEFAULT 5000)
LANGUAGE plpgsql AS $$
DECLARE
    p_last bigint;
    p_hi   bigint;
    n      int := 0;
BEGIN
    INSERT INTO backfill_progress (job, last_id, hi)
    SELECT 'order_items', 0, coalesce(max(id), 0) FROM order_items
    ON CONFLICT (job) DO NOTHING;
    COMMIT;

    LOOP
        SELECT last_id, hi INTO p_last, p_hi FROM backfill_progress WHERE job = 'order_items';
        EXIT WHEN p_last >= p_hi OR n >= max_batches;

        -- ROW EXCLUSIVE on order_items, row locks on the batch; reads orders. Doesn't fire the sync
        -- trigger (it fires on UPDATE OF order_id only).
        UPDATE order_items i
        SET order_uuid = o.uuid
        FROM orders o
        WHERE o.id = i.order_id
          AND i.id > p_last AND i.id <= p_last + batch_size
          AND i.order_uuid IS NULL;

        UPDATE backfill_progress SET last_id = least(p_last + batch_size, p_hi) WHERE job = 'order_items';
        COMMIT;
        n := n + 1;
    END LOOP;
END
$$;

-- Outside a transaction block, as in 03a.
CALL backfill_items_order_uuid(:batches);

SELECT last_id, hi, last_id >= hi AS done FROM backfill_progress WHERE job = 'order_items';
