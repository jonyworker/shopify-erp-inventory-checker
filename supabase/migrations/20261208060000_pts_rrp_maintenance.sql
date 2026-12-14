begin;

insert into public.tool_catalog(tool_key, label, group_key, sort_order)
values ('rrpMaintenance', 'RRP 價格維護', 'price', 29);

insert into public.permission_catalog(tool_id, permission_key, action_key, label)
select id, 'rrpMaintenance.view', 'view', '查閱 RRP'
from public.tool_catalog where tool_key = 'rrpMaintenance';

insert into public.permission_catalog(tool_id, permission_key, action_key, label, requires_permission_id)
select tool_id, 'rrpMaintenance.' || action, action, title, id
from public.permission_catalog
cross join (values ('edit', '編輯並發佈 RRP'), ('export', '匯出 RRP')) as actions(action, title)
where permission_key = 'rrpMaintenance.view';

create table pts_private.rrp_products (
  id uuid primary key,
  brand text not null check (btrim(brand) <> ''),
  category text not null default '',
  item text not null default '',
  sku text not null default '',
  description text not null check (btrim(description) <> ''),
  retail integer not null check (retail > 0),
  clearance integer check (clearance > 0),
  status text not null check (status in ('active', 'hidden', 'archived')),
  check (btrim(item) <> '' or btrim(sku) <> '')
);

-- Only populate Item after confirming it represents the internal item code.
create unique index rrp_products_unique_item on pts_private.rrp_products(lower(btrim(item)))
where btrim(item) <> '';

create table pts_private.rrp_releases (
  id bigint generated always as identity primary key,
  published_at timestamptz not null default now(),
  published_by uuid not null,
  retail_changes integer not null,
  changes jsonb not null
);

create table pts_private.rrp_read_receipts (
  user_id uuid primary key,
  release_id bigint not null references pts_private.rrp_releases(id)
);

alter table pts_private.rrp_products enable row level security;
alter table pts_private.rrp_releases enable row level security;
alter table pts_private.rrp_read_receipts enable row level security;

create function public.pts_rrp_list(p_for_export boolean default false)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
begin
  if not coalesce(public.pts_can('rrpMaintenance.view'), false)
    or (p_for_export and not coalesce(public.pts_can('rrpMaintenance.export'), false)) then
    raise exception '沒有 RRP 查閱或匯出權限' using errcode = '42501';
  end if;

  return jsonb_build_object(
    'version', coalesce((select max(id) from pts_private.rrp_releases), 0),
    'rows', coalesce((
      select jsonb_agg(to_jsonb(p) order by brand, category, item, sku, id)
      from pts_private.rrp_products p
      where status = 'active' or (not p_for_export and public.pts_can('rrpMaintenance.edit'))
    ), '[]'::jsonb)
  );
end;
$$;

create function public.pts_rrp_publish(p_version bigint, p_rows jsonb)
returns bigint language plpgsql security definer set search_path = ''
as $$
declare
  latest_version bigint;
  new_version bigint;
  new_row pts_private.rrp_products;
  changes jsonb;
  retail_changes integer;
begin
  if not coalesce(public.pts_can('rrpMaintenance.edit'), false) then
    raise exception '沒有 RRP 發佈權限' using errcode = '42501';
  end if;
  lock table pts_private.rrp_products in share row exclusive mode;
  select coalesce(max(id), 0) into latest_version from pts_private.rrp_releases;
  if p_version is distinct from latest_version then
    raise exception '已有更新的發佈版本。請保留草稿並重新核對後再發佈。';
  end if;
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' then
    raise exception '價格變更格式錯誤';
  end if;
  if jsonb_array_length(p_rows) = 0 then
    return latest_version;
  end if;
  if exists (select 1 from jsonb_array_elements(p_rows) r group by r->>'id' having count(*) > 1) then
    raise exception '同一筆商品出現在本次變更多次';
  end if;

  with proposed as (
    select * from jsonb_populate_recordset(null::pts_private.rrp_products, p_rows)
  )
  select jsonb_agg(jsonb_build_object('before', to_jsonb(o), 'after', to_jsonb(n))),
    count(*) filter (where n.status = 'active' and
      (o.status is distinct from 'active' or coalesce(n.clearance, n.retail)
        is distinct from coalesce(o.clearance, o.retail)))
  into changes, retail_changes
  from proposed n left join pts_private.rrp_products o on o.id = n.id;

  for new_row in select * from jsonb_populate_recordset(null::pts_private.rrp_products, p_rows)
  loop
    insert into pts_private.rrp_products select new_row.*
    on conflict (id) do update set
      brand = excluded.brand, category = excluded.category, item = excluded.item,
      sku = excluded.sku, description = excluded.description, retail = excluded.retail,
      clearance = excluded.clearance, status = excluded.status;
  end loop;

  insert into pts_private.rrp_releases(published_by, retail_changes, changes)
  values (auth.uid(), retail_changes, changes) returning id into new_version;
  return new_version;
exception when unique_violation then
  raise exception 'Item 已存在。請搜尋原商品，包含已隱藏或封存的品項。';
end;
$$;

create function public.pts_rrp_notices()
returns table(id bigint, published_at timestamptz, retail_changes integer)
language sql stable security definer set search_path = ''
as $$
  select r.id, r.published_at, r.retail_changes
  from pts_private.rrp_releases r
  where coalesce(public.pts_can('rrpMaintenance.view'), false)
    and r.retail_changes > 0
    and r.id > coalesce((select release_id from pts_private.rrp_read_receipts where user_id = auth.uid()), 0)
  order by r.id desc
  limit 20;
$$;

create function public.pts_rrp_mark_read(p_version bigint)
returns void language sql security definer set search_path = ''
as $$
  insert into pts_private.rrp_read_receipts(user_id, release_id)
  select auth.uid(), id from pts_private.rrp_releases
  where id = p_version and coalesce(public.pts_can('rrpMaintenance.view'), false)
  on conflict (user_id) do update
  set release_id = greatest(excluded.release_id, pts_private.rrp_read_receipts.release_id);
$$;

create function public.pts_rrp_latest_changes()
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  release pts_private.rrp_releases;
begin
  if not coalesce(public.pts_can('rrpMaintenance.export'), false)
    or not coalesce(public.pts_can('rrpMaintenance.edit'), false) then
    raise exception '需要 RRP 維護與匯出權限' using errcode = '42501';
  end if;
  select * into release from pts_private.rrp_releases order by id desc limit 1;
  return jsonb_build_object('version', coalesce(release.id, 0), 'publishedAt', release.published_at,
    'changes', coalesce(release.changes, '[]'::jsonb));
end;
$$;

revoke all on function public.pts_rrp_latest_changes() from public, anon, authenticated;
grant execute on function public.pts_rrp_latest_changes() to authenticated;

revoke all on function public.pts_rrp_list(boolean), public.pts_rrp_publish(bigint, jsonb),
  public.pts_rrp_notices(), public.pts_rrp_mark_read(bigint) from public, anon, authenticated;
grant execute on function public.pts_rrp_list(boolean), public.pts_rrp_publish(bigint, jsonb),
  public.pts_rrp_notices(), public.pts_rrp_mark_read(bigint) to authenticated;

commit;
