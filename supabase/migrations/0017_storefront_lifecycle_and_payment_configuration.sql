-- Vendor Storefront lifecycle, safe replacement creation, and structured
-- customer payment configuration. Migrations 0001-0016 remain immutable.

begin;

-- Convert legacy Vendor-facing suspension to temporary disablement. Platform
-- suspension continues to be represented by vendors.status='suspended'.
update public.storefronts set status='disabled' where status='suspended';
alter table public.storefronts drop constraint storefronts_status_check;
alter table public.storefronts add constraint storefronts_status_check
  check (status in ('draft','published','disabled'));

-- Archived Storefronts retain their IDs and historical relationships but do
-- not consume an active Storefront slot. Keep the established invariant name.
alter table public.storefronts drop constraint storefronts_vendor_id_key;
create unique index storefronts_vendor_id_key
  on public.storefronts(vendor_id) where deleted_at is null;

drop policy storefronts_select_public on public.storefronts;
create policy storefronts_select_public on public.storefronts for select to anon
  using (deleted_at is null and app_private.is_storefront_public(vendor_id));
drop policy storefronts_select_accessible on public.storefronts;
create policy storefronts_select_accessible on public.storefronts for select to authenticated
  using (deleted_at is null and app_private.has_vendor_access(vendor_id));

create or replace function public.publish_storefront(p_vendor_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_store public.storefronts%rowtype; v_vendor_status text; v_now timestamptz:=now();
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode='42501'; end if;
  select * into v_store from public.storefronts where vendor_id=p_vendor_id and deleted_at is null for update;
  if not found or not app_private.has_storefront_permission(p_vendor_id,v_store.id,'storefront:manage') then
    raise exception 'You do not have permission to manage this Storefront' using errcode='42501';
  end if;
  if v_store.status='published' then return pg_catalog.jsonb_build_object('vendor_id',p_vendor_id,'storefront_id',v_store.id,'status','published','published_at',v_store.published_at); end if;
  if v_store.status<>'draft' then raise exception 'Enable this Storefront before publishing' using errcode='55000'; end if;
  if v_store.display_name is null or pg_catalog.btrim(v_store.display_name)='' then raise exception 'Storefront name is required before publishing' using errcode='22023'; end if;
  select status into v_vendor_status from public.vendors where id=p_vendor_id;
  if v_vendor_status is distinct from 'active' then raise exception 'Vendor is not active' using errcode='22023'; end if;
  update public.storefronts set status='published',published_at=v_now where id=v_store.id;
  return pg_catalog.jsonb_build_object('vendor_id',p_vendor_id,'storefront_id',v_store.id,'status','published','published_at',v_now);
end;
$$;
revoke all on function public.publish_storefront(uuid) from public,anon,authenticated,service_role;
grant execute on function public.publish_storefront(uuid) to authenticated;

create or replace function public.set_storefront_status(p_vendor_id uuid,p_status text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_store public.storefronts%rowtype;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode='42501'; end if;
  if p_status not in ('draft','disabled') then raise exception 'Use publish_storefront to publish this Storefront' using errcode='22023'; end if;
  select * into v_store from public.storefronts where vendor_id=p_vendor_id and deleted_at is null for update;
  if not found or not app_private.has_storefront_permission(p_vendor_id,v_store.id,'storefront:manage') then
    raise exception 'You do not have permission to manage this Storefront' using errcode='42501';
  end if;
  update public.storefronts set status=p_status,published_at=case when p_status='draft' then null else published_at end where id=v_store.id;
  return pg_catalog.jsonb_build_object('vendor_id',p_vendor_id,'storefront_id',v_store.id,'status',p_status);
end;
$$;
revoke all on function public.set_storefront_status(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.set_storefront_status(uuid,text) to authenticated;

create or replace function public.unpublish_storefront(p_vendor_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  return public.set_storefront_status(p_vendor_id,'draft');
end;
$$;
revoke all on function public.unpublish_storefront(uuid) from public,anon,authenticated,service_role;
grant execute on function public.unpublish_storefront(uuid) to authenticated;

create or replace function app_private.assert_vendor_storefront_capacity(p_vendor_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_ent jsonb; v_text text; v_limit integer; v_used bigint;
begin
  if auth.uid() is null or not app_private.has_vendor_permission(p_vendor_id,'storefront:manage') then
    raise exception 'Storefront management permission required' using errcode='42501';
  end if;
  perform 1 from public.vendors where id=p_vendor_id for update;
  if not found then raise exception 'Vendor not found' using errcode='23503'; end if;
  v_ent:=public.get_effective_vendor_entitlements(p_vendor_id); v_text:=v_ent#>>'{limits,storefronts}';
  if v_text is null or v_text !~ '^[0-9]+$' then raise exception 'Storefront entitlement policy is not configured' using errcode='55000'; end if;
  v_limit:=v_text::integer;
  if v_limit<1 then raise exception 'Storefront entitlement limit is invalid' using errcode='23514'; end if;
  select count(*) into v_used from public.storefronts where vendor_id=p_vendor_id and deleted_at is null;
  if v_used>=v_limit then raise exception 'Storefront subscription limit reached' using errcode='23514'; end if;
end;
$$;
revoke all on function app_private.assert_vendor_storefront_capacity(uuid) from public,anon,authenticated,service_role;
grant execute on function app_private.assert_vendor_storefront_capacity(uuid) to authenticated;

create or replace function public.create_storefront(p_vendor_id uuid,p_display_name text,p_slug text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_actor uuid:=auth.uid(); v_name text; v_slug text; v_id uuid;
begin
  if v_actor is null or not app_private.has_vendor_permission(p_vendor_id,'storefront:manage') then
    raise exception 'Storefront management permission required' using errcode='42501';
  end if;
  -- Locks the Vendor row before entitlement counting, serializing creation.
  perform app_private.assert_vendor_storefront_capacity(p_vendor_id);
  v_name:=pg_catalog.btrim(coalesce(p_display_name,''));
  v_slug:=pg_catalog.lower(pg_catalog.btrim(coalesce(p_slug,'')));
  if pg_catalog.char_length(v_name) not between 2 and 80 then raise exception 'Storefront name must be 2 to 80 characters' using errcode='22023'; end if;
  if pg_catalog.char_length(v_slug) not between 3 and 48 or v_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' then
    raise exception 'Use 3 to 48 lowercase letters, numbers, and hyphens only' using errcode='22023';
  end if;
  if exists(select 1 from public.reserved_slugs where slug=v_slug) then raise exception 'This address is reserved' using errcode='23514'; end if;
  insert into public.storefronts(vendor_id,slug,display_name,status)
    values(p_vendor_id,v_slug,v_name,'draft') returning id into v_id;
  insert into public.storefront_settings(vendor_id,storefront_id) values(p_vendor_id,v_id);
  return pg_catalog.jsonb_build_object('vendor_id',p_vendor_id,'storefront_id',v_id,'slug',v_slug,'status','draft');
exception when unique_violation then
  raise exception 'This address is already taken or this Vendor already has an active Storefront' using errcode='23505';
end;
$$;
revoke all on function public.create_storefront(uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.create_storefront(uuid,text,text) to authenticated;

create or replace function public.delete_storefront(p_vendor_id uuid,p_storefront_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_store public.storefronts%rowtype;
  v_has_history boolean;
  v_archived boolean:=false;
  v_progress boolean;
  v_pass integer:=0;
  v_child record;
  v_rows bigint;
  v_assets text[];
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode='42501'; end if;
  select * into v_store from public.storefronts where vendor_id=p_vendor_id and id=p_storefront_id for update;
  if not found or not app_private.has_storefront_permission(p_vendor_id,p_storefront_id,'storefront:manage') then
    raise exception 'You do not have permission to manage this Storefront' using errcode='42501';
  end if;
  if v_store.deleted_at is not null then
    return pg_catalog.jsonb_build_object('deleted',true,'archived',true,'already_archived',true,'storefront_id',v_store.id);
  end if;

  -- Orders, financial documents/payments, and inventory ledger rows are
  -- protected. Unknown remaining FK dependencies also force archival below.
  select exists(select 1 from public.orders where storefront_id=v_store.id)
      or exists(select 1 from public.order_items where storefront_id=v_store.id)
      or exists(select 1 from public.order_status_history where storefront_id=v_store.id)
      or exists(select 1 from public.order_payments where storefront_id=v_store.id)
      or exists(select 1 from public.order_payment_events where storefront_id=v_store.id)
      or exists(select 1 from public.invoices where storefront_id=v_store.id)
      or exists(select 1 from public.receipts where storefront_id=v_store.id)
      or exists(select 1 from public.inventory_movements where storefront_id=v_store.id)
    into v_has_history;

  if not v_has_history then
    -- A subtransaction makes child cleanup atomic. Repeated leaf-first passes
    -- handle dependency ordering; an unknown FK rolls everything back and
    -- preserves the original Storefront through archival.
    begin
      loop
        v_pass:=v_pass+1;
        if v_pass>64 then raise foreign_key_violation using message='Unresolved Storefront dependency'; end if;
        v_progress:=false;
        for v_child in
          select distinct ns.nspname as schema_name,cl.relname as table_name
          from pg_catalog.pg_constraint c
          join pg_catalog.pg_class cl on cl.oid=c.conrelid
          join pg_catalog.pg_namespace ns on ns.oid=cl.relnamespace
          where c.contype='f' and c.confrelid='public.storefronts'::pg_catalog.regclass
            and ns.nspname='public' and cl.relname<>'storefronts'
            and exists(select 1 from pg_catalog.pg_attribute a where a.attrelid=cl.oid and a.attname='storefront_id' and not a.attisdropped)
        loop
          begin
            execute pg_catalog.format('delete from %I.%I where storefront_id=$1',v_child.schema_name,v_child.table_name) using v_store.id;
            get diagnostics v_rows=row_count;
            if v_rows>0 then v_progress:=true; end if;
          exception when foreign_key_violation then null;
          end;
        end loop;
        exit when not v_progress;
      end loop;

      for v_child in
        select distinct ns.nspname as schema_name,cl.relname as table_name
        from pg_catalog.pg_constraint c
        join pg_catalog.pg_class cl on cl.oid=c.conrelid
        join pg_catalog.pg_namespace ns on ns.oid=cl.relnamespace
        where c.contype='f' and c.confrelid='public.storefronts'::pg_catalog.regclass
          and ns.nspname='public' and cl.relname<>'storefronts'
          and exists(select 1 from pg_catalog.pg_attribute a where a.attrelid=cl.oid and a.attname='storefront_id' and not a.attisdropped)
      loop
        execute pg_catalog.format('select exists(select 1 from %I.%I where storefront_id=$1)',v_child.schema_name,v_child.table_name)
          into v_progress using v_store.id;
        if v_progress then raise foreign_key_violation using message='Protected Storefront dependency remains'; end if;
      end loop;

      select pg_catalog.array_agg(asset_key) into v_assets from (
        select v_store.logo_storage_key as asset_key where v_store.logo_storage_key is not null
        union select v_store.banner_storage_key where v_store.banner_storage_key is not null
        union select pi.r2_key from public.product_images pi where pi.storefront_id=v_store.id and pi.r2_key is not null
      ) keys;
      insert into public.reserved_slugs(slug,reason,previous_vendor_id)
        values(v_store.slug,'previous_storefront',p_vendor_id) on conflict(slug) do nothing;
      delete from public.storefronts where id=v_store.id;
    exception when foreign_key_violation then
      v_archived:=true;
    end;
  else
    v_archived:=true;
  end if;

  if v_archived then
    update public.storefronts set status='disabled',deleted_at=now() where id=v_store.id;
    return pg_catalog.jsonb_build_object('deleted',true,'archived',true,'storefront_id',v_store.id,
      'message','Historical or protected records were retained. This Storefront is archived and no longer public or editable.');
  end if;
  return pg_catalog.jsonb_build_object('deleted',true,'archived',false,'storefront_id',v_store.id,
    'unreferenced_storage_keys',coalesce(to_jsonb(v_assets),'[]'::jsonb),
    'message','Storefront and safe dependent records were permanently deleted.');
end;
$$;
revoke all on function public.delete_storefront(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.delete_storefront(uuid,uuid) to authenticated;

create or replace function public.soft_delete_storefront(p_vendor_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  select id into v_id from public.storefronts where vendor_id=p_vendor_id and deleted_at is null;
  if v_id is null then raise exception 'Storefront not found' using errcode='P0002'; end if;
  return public.delete_storefront(p_vendor_id,v_id);
end;
$$;
revoke all on function public.soft_delete_storefront(uuid) from public,anon,authenticated,service_role;
grant execute on function public.soft_delete_storefront(uuid) to authenticated;

create or replace function public.save_vendor_payment_method(
  p_vendor_id uuid,p_method_id uuid,p_method_type text,p_label text,p_instructions text,
  p_public_config jsonb,p_is_active boolean,p_allow_unpaid boolean
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.vendor_payment_methods%rowtype; v_label text; v_instructions text; v_config jsonb:='{}'::jsonb;
  v_bank text; v_account text; v_number text;
begin
  if auth.uid() is null or not app_private.has_vendor_permission(p_vendor_id,'payment_methods:manage') then
    raise exception 'Payment method permission denied' using errcode='42501';
  end if;
  if p_method_type not in ('bank_transfer','cash_on_delivery','custom_instructions') then raise exception 'Invalid payment method type' using errcode='22023'; end if;
  v_label:=nullif(pg_catalog.btrim(coalesce(p_label,'')),'');
  if v_label is null then v_label:=case p_method_type when 'bank_transfer' then 'Bank transfer' when 'cash_on_delivery' then 'Cash on delivery' else 'Other payment method' end; end if;
  if pg_catalog.char_length(v_label)>80 then raise exception 'Payment method label must be 80 characters or fewer' using errcode='22023'; end if;
  if p_allow_unpaid and p_method_type<>'cash_on_delivery' then raise exception 'Only Cash on delivery can allow unpaid fulfilment' using errcode='22023'; end if;
  v_instructions:=nullif(pg_catalog.btrim(coalesce(p_instructions,'')),'');
  if p_method_type='cash_on_delivery' and v_instructions is null then v_instructions:='Pay in cash when your order is delivered.'; end if;
  if p_method_type='custom_instructions' and v_instructions is null then v_instructions:='Follow the payment instructions provided by the Vendor.'; end if;
  if pg_catalog.char_length(coalesce(v_instructions,''))>2000 then raise exception 'Payment instructions must be 2000 characters or fewer' using errcode='22023'; end if;
  if p_method_type='bank_transfer' then
    if pg_catalog.jsonb_typeof(coalesce(p_public_config,'{}'::jsonb)) is distinct from 'object' then raise exception 'Bank details are required' using errcode='22023'; end if;
    v_bank:=pg_catalog.btrim(coalesce(p_public_config->>'bank_name',''));
    v_account:=pg_catalog.btrim(coalesce(p_public_config->>'account_name',''));
    v_number:=pg_catalog.regexp_replace(coalesce(p_public_config->>'account_number',''),'[ -]','','g');
    if pg_catalog.char_length(v_bank) not between 2 and 100 or pg_catalog.char_length(v_account) not between 2 and 100 or v_number !~ '^[0-9]{10}$' then
      raise exception 'Enter a bank name, account name, and valid 10-digit account number' using errcode='22023';
    end if;
    v_config:=pg_catalog.jsonb_build_object('bank_name',v_bank,'account_name',v_account,'account_number',v_number);
  end if;
  if p_method_id is null then
    insert into public.vendor_payment_methods(vendor_id,method_type,label,instructions,public_config,is_active,allow_unpaid_fulfillment)
    values(p_vendor_id,p_method_type,v_label,v_instructions,v_config,p_is_active,coalesce(p_allow_unpaid,false)) returning * into v_row;
  else
    update public.vendor_payment_methods set method_type=p_method_type,label=v_label,instructions=v_instructions,
      public_config=v_config,is_active=p_is_active,allow_unpaid_fulfillment=coalesce(p_allow_unpaid,false),updated_at=now()
    where id=p_method_id and vendor_id=p_vendor_id returning * into v_row;
  end if;
  if v_row.id is null then raise exception 'Payment method not found' using errcode='P0002'; end if;
  return pg_catalog.jsonb_build_object('id',v_row.id,'vendor_id',v_row.vendor_id,'method_type',v_row.method_type,
    'label',v_row.label,'instructions',v_row.instructions,'public_config',v_row.public_config,
    'is_active',v_row.is_active,'allow_unpaid_fulfillment',v_row.allow_unpaid_fulfillment);
end;
$$;
revoke all on function public.save_vendor_payment_method(uuid,uuid,text,text,text,jsonb,boolean,boolean) from public,anon,authenticated,service_role;
grant execute on function public.save_vendor_payment_method(uuid,uuid,text,text,text,jsonb,boolean,boolean) to authenticated;

create or replace view public.storefront_payment_methods_public as
select pm.id,pm.vendor_id,pm.method_type,pm.label,pm.instructions,
  case when pm.method_type='bank_transfer' then pg_catalog.jsonb_build_object(
    'bank_name',pm.public_config->>'bank_name','account_name',pm.public_config->>'account_name',
    'account_number',pm.public_config->>'account_number') else '{}'::jsonb end as public_config
from public.vendor_payment_methods pm
join public.storefronts s on s.vendor_id=pm.vendor_id and s.id=pm.storefront_id
join public.vendors v on v.id=pm.vendor_id and v.status='active'
where pm.is_active and s.status='published' and s.deleted_at is null;
grant select on public.storefront_payment_methods_public to anon,authenticated;

commit;
