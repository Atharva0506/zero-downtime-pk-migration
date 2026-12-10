-- pgbench script, weight 30: update one existing order's status by legacy id.
-- :maxid is passed with `pgbench -D maxid=<rows>` (the seeded id range); ids above it come from the
-- load itself and are not targeted. The legacy id stays unique and indexed after the swap
-- (orders_id_uq, D12), so this keeps working unchanged.
\set id random(1, :maxid)
\set s random(1, 5)
UPDATE orders
SET status = (ARRAY['new','paid','shipped','delivered','cancelled'])[:s],
    updated_at = now()
WHERE id = :id;
