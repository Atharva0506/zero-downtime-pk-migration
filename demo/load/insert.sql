-- pgbench script, weight 50: a new order with 2 items, in one transaction.
-- Uses only legacy columns: the uuid comes from the column default (step 01) and order_uuid from the
-- sync trigger (step 02), so this script works unchanged before, during and after the swap.
\set customer_id random(1, 50000)
\set total_cents random(100, 100100)
\set sku1 random(1, 10000)
\set sku2 random(1, 10000)
\set qty1 random(1, 5)
\set qty2 random(1, 5)
BEGIN;
-- \gset stores the new legacy id in :id for the items below.
INSERT INTO orders (customer_id, status, total_cents)
VALUES (:customer_id, 'new', :total_cents)
RETURNING id \gset
INSERT INTO order_items (order_id, sku, qty, price_cents)
VALUES (:id, 'SKU-' || :sku1, :qty1, :total_cents / 2),
       (:id, 'SKU-' || :sku2, :qty2, :total_cents - :total_cents / 2);
END;
