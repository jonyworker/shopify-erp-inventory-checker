begin;

alter table pts_private.rrp_products
  add column wholesale integer check (wholesale > 0);

create or replace function public.pts_rrp_list(p_for_export boolean default false)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  can_edit boolean := coalesce(public.pts_can('rrpMaintenance.edit'), false);
begin
  if not coalesce(public.pts_can('rrpMaintenance.view'), false)
    or (p_for_export and not coalesce(public.pts_can('rrpMaintenance.export'), false)) then
    raise exception '沒有 RRP 查閱或匯出權限' using errcode = '42501';
  end if;

  return jsonb_build_object(
    'version', coalesce((select max(id) from pts_private.rrp_releases), 0),
    'rows', coalesce((
      select jsonb_agg(case when can_edit then to_jsonb(p) else to_jsonb(p) - 'wholesale' end
        order by brand, category, item, sku, id)
      from pts_private.rrp_products p
      where status = 'active' or (not p_for_export and can_edit)
    ), '[]'::jsonb)
  );
end;
$$;

create or replace function public.pts_rrp_publish(p_version bigint, p_rows jsonb)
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
    select updated.*
    from jsonb_array_elements(p_rows) as incoming(payload)
    left join pts_private.rrp_products existing on existing.id = (payload->>'id')::uuid
    cross join lateral jsonb_populate_record(
      null::pts_private.rrp_products,
      jsonb_build_object('wholesale', existing.wholesale) || payload
    ) updated
  )
  select jsonb_agg(jsonb_build_object('before', to_jsonb(o), 'after', to_jsonb(n))),
    count(*) filter (where n.status = 'active' and
      (o.status is distinct from 'active' or coalesce(n.clearance, n.retail)
        is distinct from coalesce(o.clearance, o.retail)))
  into changes, retail_changes
  from proposed n left join pts_private.rrp_products o on o.id = n.id;

  for new_row in
    select updated.*
    from jsonb_array_elements(changes) entry
    cross join lateral jsonb_populate_record(null::pts_private.rrp_products, entry->'after') updated
  loop
    insert into pts_private.rrp_products select new_row.*
    on conflict (id) do update set
      brand = excluded.brand, category = excluded.category, item = excluded.item,
      sku = excluded.sku, description = excluded.description, retail = excluded.retail,
      clearance = excluded.clearance, wholesale = excluded.wholesale, status = excluded.status;
  end loop;

  insert into pts_private.rrp_releases(published_by, retail_changes, changes)
  values (auth.uid(), retail_changes, changes) returning id into new_version;
  return new_version;
exception when unique_violation then
  raise exception 'Item 已存在。請搜尋原商品，包含已隱藏或封存的品項。';
end;
$$;

commit;
