-- Preflight: run this SELECT separately before applying the transaction.
-- Rows returned indicate existing conflicts; resolve them manually first.
-- select '品名' as field, lower(btrim(name)) as normalized_value, count(*) as duplicate_count,
--        array_agg(id order by id) as product_ids
-- from public.products group by lower(btrim(name)) having count(*) > 1
-- union all
-- select 'SKU', lower(btrim(sku)), count(*), array_agg(id order by id)
-- from public.products where nullif(btrim(sku), '') is not null
-- group by lower(btrim(sku)) having count(*) > 1;

begin;

-- Same name normalization as the existing permit/product matching index.
-- Includes inactive products: deactivation must not free the name or SKU.
create unique index products_unique_normalized_name
  on public.products (lower(btrim(name)));

-- SKU remains optional. Multiple NULL/empty/space-only SKUs are allowed.
create unique index products_unique_normalized_sku
  on public.products (lower(btrim(sku)))
  where nullif(btrim(sku), '') is not null;

commit;
