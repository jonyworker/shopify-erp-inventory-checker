begin;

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
      select jsonb_agg(to_jsonb(p) order by brand, category, item, sku, id)
      from pts_private.rrp_products p
      where status = 'active' or (not p_for_export and can_edit)
    ), '[]'::jsonb)
  );
end;
$$;

commit;
