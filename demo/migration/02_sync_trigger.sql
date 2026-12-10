-- Plan step 2: keep order_items.order_uuid in sync for rows written from now on.
-- run.sh retries this whole file on lock_timeout (SQLSTATE 55P03); each statement is idempotent.
\set ON_ERROR_STOP on

-- The trigger takes SHARE ROW EXCLUSIVE, which blocks writes on order_items while waiting: 500ms (D2).
SET lock_timeout = '500ms';

-- Looks up the parent's uuid. Orders not yet backfilled give NULL here; 03b and the 05b sweep
-- cover those. Function creation takes no lock on either table.
CREATE OR REPLACE FUNCTION order_items_sync_order_uuid() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    NEW.order_uuid := (SELECT o.uuid FROM orders o WHERE o.id = NEW.order_id);
    RETURN NEW;
END
$$;

-- Fires only on INSERT and on changes to order_id, so the backfill's UPDATE of order_uuid (03b)
-- doesn't fire it. CREATE TRIGGER takes SHARE ROW EXCLUSIVE on order_items:
-- https://www.postgresql.org/docs/18/explicit-locking.html#LOCKING-TABLES
-- OR REPLACE (for retries): unsure whether replacing an existing trigger takes the same lock; the
-- docs list only CREATE TRIGGER.
CREATE OR REPLACE TRIGGER order_items_sync_order_uuid
    BEFORE INSERT OR UPDATE OF order_id ON order_items
    FOR EACH ROW EXECUTE FUNCTION order_items_sync_order_uuid();
