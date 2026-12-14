begin;

alter table pts_private.rrp_products
  alter column retail drop not null,
  drop constraint rrp_products_description_check,
  add constraint rrp_products_complete_or_reserved_check check (
    (btrim(description) <> '' and retail is not null)
    or (status <> 'active' and btrim(item) <> '')
  );

commit;
