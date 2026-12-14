begin;

create or replace function public.pts_rrp_publish_with_rules(p_version bigint, p_rows jsonb, p_rules jsonb)
returns bigint language plpgsql security definer set search_path = ''
as $$
declare
  published bigint;
  rule record;
  previous jsonb;
  rule_changes jsonb := '{}'::jsonb;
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
    if rule.key <> lower(btrim(rule.key)) or rule.key = ''
      or jsonb_typeof(rule.value) <> 'array'
      or not ('[70,75,80]'::jsonb @> rule.value) then
      raise exception '批發欄位設定無效';
    end if;
    select rates into previous from pts_private.rrp_brand_wholesale_rules where brand = rule.key;
    if previous is distinct from rule.value then
      rule_changes := rule_changes || jsonb_build_object(rule.key, jsonb_build_object('before', previous, 'after', rule.value));
      insert into pts_private.rrp_brand_wholesale_rules(brand, rates) values (rule.key, rule.value)
      on conflict (brand) do update set rates = excluded.rates;
    end if;
  end loop;
  if rule_changes <> '{}'::jsonb then
    if published = p_version then
      insert into pts_private.rrp_releases(published_by, retail_changes, changes, wholesale_rule_changes)
      values (auth.uid(), 0, '[]'::jsonb, rule_changes) returning id into published;
    else
      update pts_private.rrp_releases set wholesale_rule_changes = rule_changes where id = published;
    end if;
  end if;
  return published;
end;
$$;

commit;
