-- pgbench script, weight 20: read one order and its items by legacy id.
-- Uses orders' id index (orders_pkey, then orders_id_uq after the swap) and order_items_order_id_idx (D16).
\set id random(1, :maxid)
SELECT o.id, o.status, o.total_cents, i.sku, i.qty, i.price_cents
FROM orders o
LEFT JOIN order_items i ON i.order_id = o.id
WHERE o.id = :id;
