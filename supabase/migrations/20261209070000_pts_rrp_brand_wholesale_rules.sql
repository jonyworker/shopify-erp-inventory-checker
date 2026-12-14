begin;

create table pts_private.rrp_brand_wholesale_rules (
  brand text primary key check (btrim(brand) <> ''),
  rates jsonb not null check (jsonb_typeof(rates) = 'array')
);
alter table pts_private.rrp_brand_wholesale_rules enable row level security;

alter table pts_private.rrp_releases
  add column wholesale_rule_changes jsonb not null default '{}'::jsonb;

create function public.pts_rrp_publish_with_rules(p_version bigint, p_rows jsonb, p_rules jsonb)
returns bigint language plpgsql security definer set search_path = ''
as $$
declare
  published bigint;
  rule record;
  previous jsonb;
  changes jsonb := '{}'::jsonb;
begin
  if not coalesce(public.pts_can('rrpMaintenance.edit'), false) then
    raise exception '沒有 RRP 發佈權限' using errcode = '42501';
  end if;
  if p_rules is null or jsonb_typeof(p_rules) <> 'object' then
    raise exception '批發欄位設定格式錯誤';
  end if;
  -- The existing publish function serializes version changes, including rule-only releases.
  published := public.pts_rrp_publish(p_version, p_rows);
  for rule in select key, value from jsonb_each(p_rules)
  loop
    if rule.key <> lower(btrim(rule.key)) or rule.key in ('', 'asp')
      or jsonb_typeof(rule.value) <> 'array'
      or not ('[70,75,80]'::jsonb @> rule.value) then
      raise exception '批發欄位設定無效';
    end if;
    select rates into previous from pts_private.rrp_brand_wholesale_rules where brand = rule.key;
    if previous is distinct from rule.value then
      changes := changes || jsonb_build_object(rule.key, jsonb_build_object('before', previous, 'after', rule.value));
      insert into pts_private.rrp_brand_wholesale_rules(brand, rates) values (rule.key, rule.value)
      on conflict (brand) do update set rates = excluded.rates;
    end if;
  end loop;
  if changes <> '{}'::jsonb then
    if published = p_version then
      insert into pts_private.rrp_releases(published_by, retail_changes, changes, wholesale_rule_changes)
      values (auth.uid(), 0, '[]'::jsonb, changes) returning id into published;
    else
      update pts_private.rrp_releases set wholesale_rule_changes = changes where id = published;
    end if;
  end if;
  return published;
end;
$$;

revoke all on function public.pts_rrp_publish_with_rules(bigint, jsonb, jsonb) from public, anon, authenticated;
grant execute on function public.pts_rrp_publish_with_rules(bigint, jsonb, jsonb) to authenticated;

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
    'wholesaleRules', coalesce((select jsonb_object_agg(brand, rates) from pts_private.rrp_brand_wholesale_rules), '{}'::jsonb),
    'version', coalesce((select max(id) from pts_private.rrp_releases), 0),
    'rows', coalesce((
      select jsonb_agg(to_jsonb(p) order by brand, category, item, sku, id)
      from pts_private.rrp_products p
      where status = 'active' or (not p_for_export and can_edit)
    ), '[]'::jsonb)
  );
end;
$$;

create or replace function public.pts_rrp_latest_changes()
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
    'changes', coalesce(release.changes, '[]'::jsonb),
    'wholesaleRuleChanges', coalesce(release.wholesale_rule_changes, '{}'::jsonb));
end;
$$;

commit;
