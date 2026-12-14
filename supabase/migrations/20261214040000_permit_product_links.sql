begin;

alter table public.permit_items
  add column product_id uuid references public.products(id) on delete set null,
  add column product_link_manual boolean not null default false;
create index permit_items_product_id_idx on public.permit_items(product_id);
create index permit_items_unlinked_name_idx on public.permit_items(lower(btrim(goods_name)))
  where product_id is null and not product_link_manual;
create index products_link_name_idx on public.products(lower(btrim(name)));

-- Include inactive duplicates in the ambiguity check. Never overwrite an existing link.
create function public.pts_match_permit_product() returns trigger
language plpgsql security definer set search_path = '' as $$
declare k text;
begin
  if tg_table_name = 'permit_items' then
    new.product_link_manual := false;
    select (array_agg(p.id))[1] into new.product_id
    from public.products p
    where lower(btrim(p.name)) = lower(btrim(new.goods_name)) and btrim(p.name) <> ''
    having count(*) = 1 and bool_and(p.is_active);
    return new;
  end if;
  k := lower(btrim(new.name));
  if new.is_active and k <> '' and
     (select count(*) from public.products where lower(btrim(name)) = k) = 1 then
    update public.permit_items set product_id = new.id
    where product_id is null and not product_link_manual and lower(btrim(goods_name)) = k;
  end if;
  return new;
end $$;
revoke all on function public.pts_match_permit_product() from public, anon, authenticated;
create trigger pts_link_import before insert on public.permit_items
for each row execute function public.pts_match_permit_product();
create trigger pts_link_product after insert or update of name, is_active on public.products
for each row execute function public.pts_match_permit_product();

-- Backfill only unambiguous names, leaving original document fields untouched.
with matches as (
  select lower(btrim(name)) as k, (array_agg(id))[1] as id
  from public.products where btrim(name) <> ''
  group by lower(btrim(name)) having count(*) = 1 and bool_and(is_active)
)
update public.permit_items i set product_id = m.id
from matches m where lower(btrim(i.goods_name)) = m.k and i.product_id is null;

-- Compare the original link before changing it. Manual removal survives future edits.
create function public.pts_set_permit_product(p_item uuid, p_expected uuid, p_product uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if public.pts_can('permitSearch.view') is not true or
     public.pts_can('applicationBuilder.view') is not true then
    raise exception '無權修改產品關聯';
  end if;
  if p_product is not null and not exists
    (select from public.products where id = p_product and is_active) then
    raise exception '產品已停用或不存在';
  end if;
  update public.permit_items set product_id = p_product, product_link_manual = true
  where id = p_item and product_id is not distinct from p_expected;
  if not found then raise exception '明細已變更，請重新開啟'; end if;
end $$;
revoke all on function public.pts_set_permit_product(uuid,uuid,uuid) from public, anon;
grant execute on function public.pts_set_permit_product(uuid,uuid,uuid) to authenticated;
commit;
