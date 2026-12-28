\set ON_ERROR_STOP on
begin;

create schema zuta_0024_test;
create table zuta_0024_test.ids(k text primary key, v uuid not null);
create function zuta_0024_test.id(p_key text) returns uuid language sql stable as $$
  select v from zuta_0024_test.ids where k = p_key
$$;
create function zuta_0024_test.remember(p_key text, p_value uuid) returns void language sql security definer set search_path = '' as $$
  insert into zuta_0024_test.ids(k, v) values(p_key, p_value)
  on conflict(k) do update set v = excluded.v
$$;
create function zuta_0024_test.assert(p_ok boolean, p_label text) returns void language plpgsql as $$
begin
  if p_ok then
    raise notice 'PASS: %', p_label;
  else
    raise exception 'FAIL: %', p_label using errcode = 'P0001';
  end if;
end;
$$;
create function zuta_0024_test.expect_error(p_label text, p_sql text) returns void language plpgsql as $$
begin
  execute p_sql;
  raise exception 'FAIL: % (expected error)', p_label using errcode = 'P0001';
exception when raise_exception then
  if sqlerrm like 'FAIL: %' then
    raise;
  end if;
  raise notice 'PASS: %', p_label;
when others then
  raise notice 'PASS: %', p_label;
end;
$$;
create function zuta_0024_test.storefront_access(p_vendor uuid, p_storefront uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app_private.has_storefront_access(p_vendor, p_storefront)
$$;
grant usage on schema zuta_0024_test to authenticated, anon, service_role;
grant select on zuta_0024_test.ids to authenticated, anon, service_role;
grant execute on function zuta_0024_test.id(text), zuta_0024_test.remember(text, uuid),
  zuta_0024_test.assert(boolean, text), zuta_0024_test.expect_error(text, text),
  zuta_0024_test.storefront_access(uuid, uuid) to authenticated, anon, service_role;

select zuta_0024_test.assert((
  select count(*) = 8
  from pg_attribute
  where attrelid in (
      'public.orders'::regclass,
      'public.order_items'::regclass,
      'public.order_status_history'::regclass,
      'public.order_payments'::regclass,
      'public.order_payment_events'::regclass,
      'public.invoices'::regclass,
      'public.receipts'::regclass,
      'public.vendor_payment_methods'::regclass
    )
    and attname = 'storefront_id'
    and attnotnull
    and not attisdropped
), 'Order, payment, document, and payment-method rows require Storefront ownership');
select zuta_0024_test.assert(
  not exists (
    select 1 from pg_attribute
    where attrelid = 'public.customers'::regclass and attname = 'storefront_id' and not attisdropped
  ),
  'Customers remain Vendor-wide without Storefront ownership'
);
select zuta_0024_test.assert(
  exists (
    select 1 from pg_attribute
    where attrelid = 'public.orders'::regclass and attname = 'order_status'
      and attnotnull and not attisdropped
  )
  and not exists (
    select 1 from pg_attribute
    where attrelid = 'public.orders'::regclass and attname = 'fulfillment_status' and not attisdropped
  ),
  'Orders use required order_status and no longer keep legacy fulfillment_status'
);
select zuta_0024_test.assert(
  exists (
    select 1 from pg_constraint
    where conrelid = 'public.orders'::regclass
      and conname = 'orders_order_status_check'
      and pg_get_constraintdef(oid) like '%on_hold%'
      and pg_get_constraintdef(oid) like '%processing%'
  ),
  'Orders constrain the five approved statuses including on_hold'
);
select zuta_0024_test.assert(
  to_regprocedure('public.create_vendor_order(uuid,text,jsonb,jsonb,uuid,jsonb,text)') is null
  and to_regprocedure('public.create_vendor_order(uuid,text,jsonb,jsonb,uuid,jsonb,text,uuid)') is null
  and to_regprocedure('public.create_vendor_order(uuid,text,jsonb,jsonb,uuid,jsonb,text,uuid,text,text)') is not null
  and to_regprocedure('public.transition_order_fulfillment(uuid,text,text,boolean)') is null
  and to_regprocedure('public.transition_order_status(uuid,uuid,text,text,boolean)') is not null
  and to_regprocedure('public.cancel_order(uuid,text)') is null
  and to_regprocedure('public.cancel_order(uuid,uuid,text)') is not null
  and to_regprocedure('public.confirm_order_payment(uuid,text,text)') is null
  and to_regprocedure('public.confirm_order_payment(uuid,uuid,text,text)') is not null
  and to_regprocedure('public.submit_order_payment_details(text,text,text)') is null
  and to_regprocedure('public.submit_order_payment_details(text,text,text,text)') is not null
  and to_regprocedure('public.manage_order_access_token(uuid,text)') is null
  and to_regprocedure('public.manage_order_access_token(uuid,uuid,text)') is not null
  and to_regprocedure('public.create_public_storefront_order(uuid,jsonb,jsonb,uuid,jsonb,text)') is null
  and to_regprocedure('public.create_public_storefront_order(uuid,jsonb,jsonb,uuid,jsonb,text,text,text)') is not null,
  'Legacy Vendor-only Order overloads are replaced by exact-Storefront signatures'
);
select zuta_0024_test.assert(
  has_function_privilege('authenticated', 'public.create_vendor_order(uuid,text,jsonb,jsonb,uuid,jsonb,text,uuid,text,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.create_vendor_order(uuid,text,jsonb,jsonb,uuid,jsonb,text,uuid,text,text)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.create_vendor_order(uuid,text,jsonb,jsonb,uuid,jsonb,text,uuid,text,text)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.create_public_storefront_order(uuid,jsonb,jsonb,uuid,jsonb,text,text,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.create_public_storefront_order(uuid,jsonb,jsonb,uuid,jsonb,text,text,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.create_public_storefront_order(uuid,jsonb,jsonb,uuid,jsonb,text,text,text)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.submit_order_payment_details(text,text,text,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.submit_order_payment_details(text,text,text,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.submit_order_payment_details(text,text,text,text)', 'EXECUTE'),
  'Public checkout wrapper and payment proof submission use the service-role boundary only'
);
select zuta_0024_test.assert(
  has_function_privilege('authenticated', 'public.transition_order_status(uuid,uuid,text,text,boolean)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.cancel_order(uuid,uuid,text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.confirm_order_payment(uuid,uuid,text,text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.save_vendor_payment_method(uuid,uuid,uuid,text,text,text,jsonb,boolean,boolean)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.restore_returned_order_stock(uuid,uuid,uuid,text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.expire_vendor_order_reservations(uuid,uuid,integer)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.expire_vendor_order_reservations(uuid,uuid,integer)', 'EXECUTE')
  and has_function_privilege('anon', 'public.get_public_order(text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.get_public_invoice(text)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.get_public_receipt(text)', 'EXECUTE'),
  'Exact-Storefront vendor RPCs remain authenticated and public reads remain token RPCs'
);
select zuta_0024_test.assert(
  has_function_privilege('authenticated', 'app_private.has_storefront_access(uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'app_private.has_storefront_access(uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'app_private.guard_order_status_transition()', 'EXECUTE')
  and not has_function_privilege('authenticated', 'app_private.guard_order_financial_scope()', 'EXECUTE')
  and not has_function_privilege('authenticated', 'app_private.enforce_storefront_access()', 'EXECUTE'),
  'Storefront access helper is authenticated-only and internal guard functions stay private'
);
select zuta_0024_test.assert((
  select count(*) = 8
  from pg_class
  where oid in (
      'public.orders'::regclass,
      'public.order_items'::regclass,
      'public.order_status_history'::regclass,
      'public.order_payments'::regclass,
      'public.order_payment_events'::regclass,
      'public.invoices'::regclass,
      'public.receipts'::regclass,
      'public.vendor_payment_methods'::regclass
    )
    and relrowsecurity
), 'RLS remains enabled on all Storefront-owned Order and payment tables');
select zuta_0024_test.assert((
  select count(*) = 8
  from pg_trigger
  where not tgisinternal
    and tgenabled <> 'D'
    and tgname in (
      'orders_storefront_ownership_guard','order_items_storefront_ownership_guard',
      'order_status_history_storefront_ownership_guard','order_payments_storefront_ownership_guard',
      'order_payment_events_storefront_ownership_guard','invoices_storefront_ownership_guard',
      'receipts_storefront_ownership_guard','vendor_payment_methods_storefront_ownership_guard'
    )
), 'Storefront ownership immutability triggers cover every Order child table');
select zuta_0024_test.assert(
  exists (
    select 1 from pg_trigger
    where tgrelid = 'public.orders'::regclass and tgname = 'orders_order_status_guard'
      and not tgisinternal and tgenabled <> 'D'
  )
  and (
    select count(*) = 6
    from pg_trigger
    where not tgisinternal and tgenabled <> 'D'
      and tgname in (
        'orders_order_financial_scope','order_items_order_financial_scope',
        'order_status_history_order_financial_scope','order_payments_order_financial_scope',
        'order_payment_events_order_financial_scope','invoices_order_financial_scope'
      )
  )
  and exists (
    select 1 from pg_trigger
    where tgrelid = 'public.receipts'::regclass and tgname = 'receipts_order_financial_scope'
      and not tgisinternal and tgenabled <> 'D'
  ),
  'Order status and financial-scope guard triggers are enabled'
);
select zuta_0024_test.assert(
  exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'storefront_payment_methods_public' and column_name = 'storefront_id'
  )
  and has_table_privilege('anon', 'public.storefront_payment_methods_public', 'SELECT')
  and has_table_privilege('authenticated', 'public.storefront_payment_methods_public', 'SELECT')
  and not has_table_privilege('anon', 'public.orders', 'SELECT'),
  'Public payment-method view exposes Storefront scope without opening Order tables'
);

do $$
declare
  v_owner uuid := gen_random_uuid();
  v_owner_b uuid := gen_random_uuid();
  v_owner_c uuid := gen_random_uuid();
  v_manager uuid := gen_random_uuid();
  v_limited uuid := gen_random_uuid();
  v_outsider uuid := gen_random_uuid();
  v_vendor uuid := gen_random_uuid();
  v_vendor_b uuid := gen_random_uuid();
  v_vendor_c uuid := gen_random_uuid();
  v_s1 uuid := gen_random_uuid();
  v_s2 uuid := gen_random_uuid();
  v_su uuid := gen_random_uuid();
  v_sb uuid := gen_random_uuid();
  v_p1 uuid := gen_random_uuid();
  v_p2 uuid := gen_random_uuid();
  v_pb uuid := gen_random_uuid();
  v_v1 uuid := gen_random_uuid();
  v_v2 uuid := gen_random_uuid();
  v_vb uuid := gen_random_uuid();
  v_mbank uuid := gen_random_uuid();
  v_mother uuid := gen_random_uuid();
  v_mcod uuid := gen_random_uuid();
  v_mb uuid := gen_random_uuid();
  v_suffix text := substr(gen_random_uuid()::text, 1, 8);
begin
  perform set_config('request.jwt.claims', '{}', true);
  perform set_config('request.jwt.claim.sub', '', true);
  insert into auth.users(instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
  values
    ('00000000-0000-0000-0000-000000000000', v_owner, 'authenticated', 'authenticated', 'm24-owner-' || v_owner || '@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_owner_b, 'authenticated', 'authenticated', 'm24-ownerb-' || v_owner_b || '@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_owner_c, 'authenticated', 'authenticated', 'm24-ownerc-' || v_owner_c || '@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_manager, 'authenticated', 'authenticated', 'm24-manager-' || v_manager || '@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_limited, 'authenticated', 'authenticated', 'm24-limited-' || v_limited || '@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_outsider, 'authenticated', 'authenticated', 'm24-outsider-' || v_outsider || '@example.test', '', now(), '{}', '{}', now(), now());
  insert into public.vendors(id, owner_user_id, business_name, status)
  values
    (v_vendor, v_owner, '0024 Orders Vendor ' || v_suffix, 'active'),
    (v_vendor_b, v_owner_b, '0024 Other Vendor ' || v_suffix, 'active'),
    (v_vendor_c, v_owner_c, '0024 Disabled Vendor ' || v_suffix, 'active');
  insert into public.vendor_members(vendor_id, user_id, role, status, permissions)
  values
    (v_vendor, v_manager, 'manager', 'active',
      '{"orders:manage":true,"payments:confirm":true,"payment_methods:manage":true,"documents:manage":true,"orders:fulfill_unpaid":true}'),
    (v_vendor, v_limited, 'staff', 'active', '{"orders:manage":true}');
  insert into public.storefronts(id, vendor_id, slug, display_name, status, deleted_at)
  values
    (v_s1, v_vendor, 'm24-s1-' || v_suffix, '0024 Main Storefront', 'published', null),
    (v_s2, v_vendor, 'm24-s2-' || v_suffix, '0024 Archived Storefront', 'disabled', now()),
    (v_su, v_vendor_c, 'm24-su-' || v_suffix, '0024 Disabled Storefront', 'disabled', null),
    (v_sb, v_vendor_b, 'm24-sb-' || v_suffix, '0024 Other Vendor Storefront', 'published', null);
  insert into public.storefront_members(vendor_id, storefront_id, user_id, status)
  values
    (v_vendor, v_s1, v_manager, 'active'),
    (v_vendor, v_s1, v_limited, 'active');
  insert into public.storefront_settings(vendor_id, storefront_id, delivery_enabled, pickup_enabled,
    flat_delivery_fee_kobo, free_delivery_threshold_kobo, reservation_expiry_minutes)
  values
    (v_vendor, v_s1, true, true, 1500, null, 60),
    (v_vendor, v_s2, true, true, 1500, null, 60),
    (v_vendor_c, v_su, true, true, 1500, null, 60),
    (v_vendor_b, v_sb, true, true, 0, null, 60);
  insert into public.vendor_settings(vendor_id, delivery_enabled, pickup_enabled,
    flat_delivery_fee_kobo, free_delivery_threshold_kobo, reservation_expiry_minutes)
  values
    (v_vendor, true, true, 1500, null, 60),
    (v_vendor_c, true, true, 1500, null, 60),
    (v_vendor_b, true, true, 0, null, 60);
  insert into public.products(id, vendor_id, storefront_id, name, slug, product_type, status, visibility)
  values
    (v_p1, v_vendor, v_s1, '0024 Lifecycle Product', 'm24-p1-' || v_suffix, 'simple', 'published', 'public'),
    (v_p2, v_vendor, v_s1, '0024 Secondary Product', 'm24-p2-' || v_suffix, 'simple', 'published', 'public'),
    (v_pb, v_vendor_b, v_sb, '0024 Other Vendor Product', 'm24-pb-' || v_suffix, 'simple', 'published', 'public');
  insert into public.product_variants(id, vendor_id, storefront_id, product_id, name, sku, price_kobo, is_default, variant_key, is_active)
  values
    (v_v1, v_vendor, v_s1, v_p1, 'Default', 'M24-V1-' || v_suffix, 2500, true, '__default__', true),
    (v_v2, v_vendor, v_s1, v_p2, 'Default', 'M24-V2-' || v_suffix, 1500, true, '__default__', true),
    (v_vb, v_vendor_b, v_sb, v_pb, 'Default', 'M24-VB-' || v_suffix, 1800, true, '__default__', true);
  update public.inventory_items set quantity_on_hand = 20, quantity_reserved = 0, low_stock_threshold = 2 where variant_id = v_v1;
  update public.inventory_items set quantity_on_hand = 10, quantity_reserved = 0, low_stock_threshold = 2 where variant_id = v_v2;
  update public.inventory_items set quantity_on_hand = 5, quantity_reserved = 0, low_stock_threshold = 2 where variant_id = v_vb;
  insert into public.vendor_payment_methods(id, vendor_id, storefront_id, method_type, label, instructions,
    public_config, is_active, allow_unpaid_fulfillment)
  values
    (v_mbank, v_vendor, v_s1, 'bank_transfer', 'Main Bank Transfer', 'Use the storefront account',
      '{"bank_name":"Main Test Bank","account_name":"Zuta Main Vendor","account_number":"0123456789"}'::jsonb, true, false),
    (v_mother, v_vendor, v_s2, 'bank_transfer', 'Secondary Bank Transfer', 'Use the secondary account',
      '{"bank_name":"Secondary Test Bank","account_name":"Zuta Secondary Vendor","account_number":"0987654321"}'::jsonb, true, false),
    (v_mcod, v_vendor, v_s1, 'cash_on_delivery', 'Cash on delivery', 'Pay cash on delivery',
      '{}'::jsonb, true, true),
    (v_mb, v_vendor_b, v_sb, 'bank_transfer', 'Other Vendor Transfer', 'Use the other vendor account',
      '{"bank_name":"Other Test Bank","account_name":"Other Vendor","account_number":"1112223334"}'::jsonb, true, false);
  insert into zuta_0024_test.ids(k, v) values
    ('owner', v_owner), ('owner_b', v_owner_b), ('owner_c', v_owner_c), ('manager', v_manager),
    ('limited', v_limited), ('outsider', v_outsider),
    ('vendor', v_vendor), ('vendor_b', v_vendor_b), ('vendor_c', v_vendor_c),
    ('s1', v_s1), ('s2', v_s2), ('su', v_su), ('sb', v_sb),
    ('p1', v_p1), ('p2', v_p2), ('pb', v_pb), ('v1', v_v1), ('v2', v_v2), ('vb', v_vb),
    ('mbank', v_mbank), ('mother', v_mother), ('mcod', v_mcod), ('mb', v_mb);
end
$$;

set role authenticated;
select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0024_test.id('manager'), 'role', 'authenticated')::text, true);

do $$
declare
  v_vendor uuid := zuta_0024_test.id('vendor');
  v_s1 uuid := zuta_0024_test.id('s1');
  v_s2 uuid := zuta_0024_test.id('s2');
  v_p1 uuid := zuta_0024_test.id('p1');
  v_p2 uuid := zuta_0024_test.id('p2');
  v_v1 uuid := zuta_0024_test.id('v1');
  v_v2 uuid := zuta_0024_test.id('v2');
  v_mbank uuid := zuta_0024_test.id('mbank');
  v_mother uuid := zuta_0024_test.id('mother');
  v_customer jsonb := '{"name":"Lifecycle Customer","phone":"08030002401"}'::jsonb;
  v_delivery jsonb := '{"method":"pickup"}'::jsonb;
  v_lines jsonb := jsonb_build_array(jsonb_build_object('product_id', v_p1, 'variant_id', v_v1, 'quantity', 2));
  v_lines_s2 jsonb := jsonb_build_array(jsonb_build_object('product_id', v_p2, 'variant_id', v_v2, 'quantity', 1));
  v_result jsonb;
  v_order uuid;
  v_token text;
  v_rotated text;
  v_item uuid;
  v_qty integer;
  v_reserved integer;
begin
  v_result := public.save_vendor_payment_method(v_vendor, v_s1, null, 'bank_transfer', 'Ops Transfer', null,
    '{"bank_name":"Test Bank","account_name":"Ops Account","account_number":"12345-67890"}'::jsonb, false, false);
  perform zuta_0024_test.assert(
    v_result ->> 'storefront_id' = v_s1::text
    and v_result ->> 'is_active' = 'false'
    and v_result #>> '{public_config,account_number}' = '1234567890',
    'authorized manager saves a Storefront-scoped payment method with normalized bank config'
  );
  perform zuta_0024_test.expect_error('non-COD payment method cannot allow unpaid fulfilment', format(
    'select public.save_vendor_payment_method(%L,%L,null,''bank_transfer'',''Invalid Method'',null,%L::jsonb,true,true)',
    v_vendor, v_s1, '{"bank_name":"Test Bank","account_name":"Ops Account","account_number":"0123456789"}'
  ));
  perform zuta_0024_test.expect_error('manager cannot save a payment method for an unassigned Storefront', format(
    'select public.save_vendor_payment_method(%L,%L,null,''custom_instructions'',''Secondary Method'',null,''{}''::jsonb,true,false)',
    v_vendor, v_s2
  ));
  perform zuta_0024_test.expect_error('payment method update cannot target another Storefront row', format(
    'select public.save_vendor_payment_method(%L,%L,%L,''custom_instructions'',''Wrong Scope'',null,''{}''::jsonb,true,false)',
    v_vendor, v_s1, v_mother
  ));

  v_result := public.create_vendor_order(v_s1, 'manual', v_customer, v_delivery, v_mbank, v_lines,
    'm24-life-' || gen_random_uuid()::text, v_vendor);
  v_order := (v_result ->> 'order_id')::uuid;
  v_token := v_result ->> 'order_access_token';
  perform zuta_0024_test.remember('lifecycle_order', v_order);
  perform zuta_0024_test.assert(
    v_result ->> 'order_status' = 'pending'
    and v_result ->> 'payment_status' = 'unpaid'
    and (select vendor_id = v_vendor and storefront_id = v_s1 and order_status = 'pending'
      and payment_status = 'unpaid' and selected_payment_method_id = v_mbank
      from public.orders where id = v_order),
    'manager creates a pending unpaid Order with server-owned Storefront scope'
  );
  perform zuta_0024_test.assert(
    (select count(*) = 1 from public.order_items where order_id = v_order and storefront_id = v_s1)
    and (select count(*) = 2 from public.order_status_history where order_id = v_order and storefront_id = v_s1
      and status_kind in ('order','payment'))
    and (select count(*) = 1 from public.order_payments where order_id = v_order and storefront_id = v_s1
      and status = 'pending' and method_type = 'bank_transfer')
    and (select count(*) = 1 from public.invoices where order_id = v_order and storefront_id = v_s1),
    'created Order and all child financial/document rows inherit the exact Storefront'
  );
  perform zuta_0024_test.expect_error('order creation rejects a payment method from another Storefront', format(
    'select public.create_vendor_order(%L,''manual'',%L::jsonb,%L::jsonb,%L,%L::jsonb,%L,%L)',
    v_s1, v_customer::text, v_delivery::text, v_mother, v_lines::text,
    'm24-cross-method-' || gen_random_uuid()::text, v_vendor
  ));
  perform zuta_0024_test.expect_error('manager cannot create an Order in an unassigned Storefront', format(
    'select public.create_vendor_order(%L,''manual'',%L::jsonb,%L::jsonb,%L,%L::jsonb,%L,%L)',
    v_s2, v_customer::text, v_delivery::text, v_mother, v_lines_s2::text,
    'm24-cross-sf-' || gen_random_uuid()::text, v_vendor
  ));
  perform zuta_0024_test.expect_error('unpaid non-COD Order cannot start processing without override', format(
    'select public.transition_order_status(%L,%L,''start_processing'',null,false)', v_s1, v_order
  ));
  perform zuta_0024_test.expect_error('unpaid override requires a reason', format(
    'select public.transition_order_status(%L,%L,''start_processing'',null,true)', v_s1, v_order
  ));

  v_result := public.transition_order_status(v_s1, v_order, 'start_processing', 'Verified offline transfer', true);
  perform zuta_0024_test.assert(
    v_result ->> 'order_status' = 'processing'
    and v_result ->> 'payment_status' = 'unpaid'
    and v_result ->> 'unpaid_override' = 'true'
    and (select order_status = 'processing' and payment_status = 'unpaid' and confirmed_at is not null
      from public.orders where id = v_order),
    'authorized unpaid override starts processing without marking the Order paid'
  );
  perform zuta_0024_test.expect_error('unpaid non-COD processing Order cannot complete', format(
    'select public.transition_order_status(%L,%L,''complete'',null,false)', v_s1, v_order
  ));
  perform zuta_0024_test.expect_error('putting an Order on hold requires a reason', format(
    'select public.transition_order_status(%L,%L,''put_on_hold'',null,false)', v_s1, v_order
  ));
  v_result := public.transition_order_status(v_s1, v_order, 'put_on_hold', 'Awaiting transfer reconciliation', false);
  select quantity_on_hand, quantity_reserved into v_qty, v_reserved from public.inventory_items where variant_id = v_v1;
  perform zuta_0024_test.assert(
    v_result ->> 'order_status' = 'on_hold' and v_qty = 20 and v_reserved = 2
    and (select reservation_expires_at is null from public.orders where id = v_order),
    'on-hold processing Order retains reserved stock without an expiry deadline'
  );
  v_result := public.transition_order_status(v_s1, v_order, 'resume_processing', null, false);
  perform zuta_0024_test.assert(
    v_result ->> 'order_status' = 'processing'
    and (select payment_status = 'unpaid' from public.orders where id = v_order),
    'on-hold Order resumes processing while payment remains independent'
  );

  perform zuta_0024_test.expect_error('Order RPC rejects a mismatched Storefront id', format(
    'select public.transition_order_status(%L,%L,''complete'',null,false)', v_s2, v_order
  ));
  perform zuta_0024_test.expect_error('payment confirmation rejects a mismatched Storefront id', format(
    'select public.confirm_order_payment(%L,%L,''CROSS-REF'',null)', v_s2, v_order
  ));
  perform zuta_0024_test.expect_error('Order cancellation rejects a mismatched Storefront id', format(
    'select public.cancel_order(%L,%L,''Cross Storefront cancel'')', v_s2, v_order
  ));
  perform zuta_0024_test.expect_error('Order token management rejects a mismatched Storefront id', format(
    'select public.manage_order_access_token(%L,%L,''rotate'')', v_s2, v_order
  ));

  v_result := public.confirm_order_payment(v_s1, v_order, 'TRF-24-LIFE', 'Transfer confirmed');
  select quantity_on_hand, quantity_reserved into v_qty, v_reserved from public.inventory_items where variant_id = v_v1;
  perform zuta_0024_test.assert(
    v_result ->> 'order_status' = 'processing'
    and v_result ->> 'payment_status' = 'paid'
    and v_result ->> 'receipt_access_token' is not null
    and (select order_status = 'processing' and payment_status = 'paid'
      and amount_paid_kobo = total_kobo and paid_at is not null from public.orders where id = v_order),
    'payment confirmation marks the Order paid without changing processing status'
  );
  perform zuta_0024_test.assert(
    v_qty = 18 and v_reserved = 0
    and (select inventory_state = 'deducted' from public.order_items where order_id = v_order and variant_id = v_v1)
    and (select count(*) = 1 from public.receipts where order_id = v_order and storefront_id = v_s1)
    and (select count(*) = 1 from public.order_payments where order_id = v_order and storefront_id = v_s1
      and is_current and status = 'confirmed' and reference = 'TRF-24-LIFE'),
    'payment confirmation deducts reserved stock once and scopes payment and receipt rows'
  );

  v_result := public.transition_order_status(v_s1, v_order, 'complete', null, false);
  perform zuta_0024_test.assert(
    v_result ->> 'order_status' = 'completed'
    and (select order_status = 'completed' and completed_at is not null from public.orders where id = v_order)
    and exists(select 1 from public.order_status_history where order_id = v_order and storefront_id = v_s1
      and status_kind = 'order' and previous_status = 'processing' and new_status = 'completed'),
    'processing Order completes with Storefront-scoped order status history'
  );
  perform zuta_0024_test.expect_error('completed Order is terminal for status transitions', format(
    'select public.transition_order_status(%L,%L,''complete'',null,false)', v_s1, v_order
  ));
  perform zuta_0024_test.expect_error('completed Order cannot be cancelled', format(
    'select public.cancel_order(%L,%L,''Too late'')', v_s1, v_order
  ));

  select id into v_item from public.order_items where order_id = v_order and storefront_id = v_s1;
  perform zuta_0024_test.expect_error('returned-stock restoration rejects a mismatched Storefront', format(
    'select public.restore_returned_order_stock(%L,%L,%L,''Cross scope return'')', v_s2, v_order, v_item
  ));
  v_result := public.restore_returned_order_stock(v_s1, v_order, v_item, 'Customer returned sealed item');
  select quantity_on_hand, quantity_reserved into v_qty, v_reserved from public.inventory_items where variant_id = v_v1;
  perform zuta_0024_test.assert(
    v_result ->> 'restored' = 'true' and v_result ->> 'idempotent' = 'false'
    and v_qty = 20 and v_reserved = 0
    and (select inventory_state = 'restored' from public.order_items where id = v_item),
    'paid completed Order returned stock is restored exactly once'
  );
  v_result := public.restore_returned_order_stock(v_s1, v_order, v_item, 'Duplicate return report');
  perform zuta_0024_test.assert(
    v_result ->> 'idempotent' = 'true'
    and (select count(*) = 1 from public.inventory_movements where order_item_id = v_item and movement_type = 'return_restore'),
    'duplicate returned-stock restoration is idempotent'
  );

  v_result := public.manage_order_access_token(v_s1, v_order, 'rotate');
  v_rotated := v_result ->> 'access_token';
  perform zuta_0024_test.assert(
    public.get_public_order(v_token) is null
    and public.get_public_order(v_rotated) ->> 'order_status' = 'completed'
    and public.get_public_order(v_rotated) ->> 'payment_method_type' = 'bank_transfer'
    and public.get_public_order(v_rotated) ->> 'payment_method_label' = 'Main Bank Transfer'
    and public.get_public_order(v_rotated) #>> '{payment_public_config,account_number}' = '0123456789',
    'token rotation invalidates the prior token and public Order snapshots include payment method type and config'
  );
  perform public.manage_order_access_token(v_s1, v_order, 'revoke');
  perform zuta_0024_test.assert(public.get_public_order(v_rotated) is null, 'revoked Order token is rejected');
end
$$;

select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0024_test.id('owner'), 'role', 'authenticated')::text, true);

do $$
declare
  v_vendor uuid := zuta_0024_test.id('vendor');
  v_s1 uuid := zuta_0024_test.id('s1');
  v_p1 uuid := zuta_0024_test.id('p1');
  v_p2 uuid := zuta_0024_test.id('p2');
  v_v1 uuid := zuta_0024_test.id('v1');
  v_v2 uuid := zuta_0024_test.id('v2');
  v_mbank uuid := zuta_0024_test.id('mbank');
  v_mcod uuid := zuta_0024_test.id('mcod');
  v_customer jsonb := '{"name":"Owner Customer","phone":"08030002402"}'::jsonb;
  v_delivery jsonb := '{"method":"pickup"}'::jsonb;
  v_result jsonb;
  v_order_paid uuid;
  v_order_unpaid uuid;
  v_order_exp uuid;
  v_order_cod uuid;
  v_qty integer;
  v_reserved integer;
begin
  v_result := public.create_vendor_order(v_s1, 'manual', v_customer, v_delivery, v_mbank,
    jsonb_build_array(jsonb_build_object('product_id', v_p2, 'variant_id', v_v2, 'quantity', 3)),
    'm24-paid-cancel-' || gen_random_uuid()::text, v_vendor);
  v_order_paid := (v_result ->> 'order_id')::uuid;
  perform zuta_0024_test.remember('paid_cancel_order', v_order_paid);
  perform public.confirm_order_payment(v_s1, v_order_paid, 'TRF-PAID-CANCEL', 'Paid before cancellation');
  select quantity_on_hand, quantity_reserved into v_qty, v_reserved from public.inventory_items where variant_id = v_v2;
  perform zuta_0024_test.assert(v_qty = 7 and v_reserved = 0, 'paid pending Order deducts its Storefront stock');
  v_result := public.cancel_order(v_s1, v_order_paid, 'Customer cancelled after verified payment');
  select quantity_on_hand, quantity_reserved into v_qty, v_reserved from public.inventory_items where variant_id = v_v2;
  perform zuta_0024_test.assert(
    v_result ->> 'order_status' = 'cancelled' and v_result ->> 'payment_status' = 'paid'
    and v_qty = 10 and v_reserved = 0
    and (select count(*) = 1 from public.order_payments where order_id = v_order_paid
      and storefront_id = v_s1 and status = 'confirmed')
    and exists(select 1 from public.order_status_history where order_id = v_order_paid and storefront_id = v_s1
      and status_kind = 'order' and previous_status = 'pending' and new_status = 'cancelled'),
    'paid pending Order cancellation preserves confirmed payment and restores stock once'
  );
  perform zuta_0024_test.expect_error('cancelled Order is terminal for cancellation', format(
    'select public.cancel_order(%L,%L,''Second cancellation'')', v_s1, v_order_paid
  ));

  v_result := public.create_vendor_order(v_s1, 'manual', v_customer, v_delivery, v_mbank,
    jsonb_build_array(jsonb_build_object('product_id', v_p1, 'variant_id', v_v1, 'quantity', 1)),
    'm24-unpaid-cancel-' || gen_random_uuid()::text, v_vendor);
  v_order_unpaid := (v_result ->> 'order_id')::uuid;
  perform zuta_0024_test.remember('unpaid_cancel_order', v_order_unpaid);
  select quantity_reserved into v_reserved from public.inventory_items where variant_id = v_v1;
  perform zuta_0024_test.assert(v_reserved = 1, 'unpaid pending Order reserves matching Storefront stock');
  v_result := public.cancel_order(v_s1, v_order_unpaid, 'Customer no longer needs the item');
  select quantity_on_hand, quantity_reserved into v_qty, v_reserved from public.inventory_items where variant_id = v_v1;
  perform zuta_0024_test.assert(
    v_result ->> 'order_status' = 'cancelled' and v_result ->> 'payment_status' = 'unpaid'
    and v_qty = 20 and v_reserved = 0
    and (select count(*) = 1 from public.order_payments where order_id = v_order_unpaid
      and storefront_id = v_s1 and status = 'cancelled' and not is_current),
    'unpaid Order cancellation releases reservation and cancels only the current pending attempt'
  );

  v_result := public.create_vendor_order(v_s1, 'manual', v_customer, v_delivery, v_mbank,
    jsonb_build_array(jsonb_build_object('product_id', v_p1, 'variant_id', v_v1, 'quantity', 1)),
    'm24-expiry-' || gen_random_uuid()::text, v_vendor);
  v_order_exp := (v_result ->> 'order_id')::uuid;
  perform zuta_0024_test.remember('expiry_order', v_order_exp);
  select quantity_reserved into v_reserved from public.inventory_items where variant_id = v_v1;
  perform zuta_0024_test.assert(v_reserved = 1, 'expiry candidate reserves stock before the deadline');

  v_result := public.create_vendor_order(v_s1, 'whatsapp', v_customer, v_delivery, v_mcod,
    jsonb_build_array(jsonb_build_object('product_id', v_p2, 'variant_id', v_v2, 'quantity', 2)),
    'm24-cod-' || gen_random_uuid()::text, v_vendor);
  v_order_cod := (v_result ->> 'order_id')::uuid;
  perform zuta_0024_test.remember('cod_order', v_order_cod);
  perform zuta_0024_test.assert(
    (select allow_unpaid_fulfillment and payment_method_type_snapshot = 'cash_on_delivery' from public.orders where id = v_order_cod),
    'COD Order snapshots its unpaid-fulfilment permission'
  );
  perform public.transition_order_status(v_s1, v_order_cod, 'start_processing', null, false);
  perform public.transition_order_status(v_s1, v_order_cod, 'complete', null, false);
  select quantity_on_hand, quantity_reserved into v_qty, v_reserved from public.inventory_items where variant_id = v_v2;
  perform zuta_0024_test.assert(
    v_qty = 10 and v_reserved = 2
    and (select order_status = 'completed' and payment_status = 'unpaid' from public.orders where id = v_order_cod),
    'COD Order can complete while unpaid with stock still reserved'
  );
  v_result := public.confirm_order_payment(v_s1, v_order_cod, 'COD-CASH-24', 'Cash collected');
  select quantity_on_hand, quantity_reserved into v_qty, v_reserved from public.inventory_items where variant_id = v_v2;
  perform zuta_0024_test.assert(
    v_qty = 8 and v_reserved = 0
    and (select order_status = 'completed' and payment_status = 'paid' from public.orders where id = v_order_cod),
    'COD payment confirmation deducts stock without altering completed Order status'
  );
end
$$;

reset role;
select set_config('request.jwt.claims', '{}', true);
update public.orders set reservation_expires_at = now() - interval '1 minute' where id = zuta_0024_test.id('expiry_order');
set role authenticated;
select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0024_test.id('owner'), 'role', 'authenticated')::text, true);

do $$
declare
  v_vendor uuid := zuta_0024_test.id('vendor');
  v_s1 uuid := zuta_0024_test.id('s1');
  v_v1 uuid := zuta_0024_test.id('v1');
  v_order_exp uuid := zuta_0024_test.id('expiry_order');
  v_qty integer;
  v_reserved integer;
begin
  perform zuta_0024_test.assert(
    public.expire_vendor_order_reservations(v_vendor, v_s1, 100) = 1,
    'reservation expiry processes only the expired active Storefront Order'
  );
  select quantity_on_hand, quantity_reserved into v_qty, v_reserved from public.inventory_items where variant_id = v_v1;
  perform zuta_0024_test.assert(
    v_qty = 20 and v_reserved = 0
    and (select order_status = 'cancelled' and payment_status = 'unpaid' from public.orders where id = v_order_exp),
    'expired unpaid Order cancellation releases stock and keeps payment unpaid'
  );
end
$$;

select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0024_test.id('limited'), 'role', 'authenticated')::text, true);

do $$
declare
  v_vendor uuid := zuta_0024_test.id('vendor');
  v_s1 uuid := zuta_0024_test.id('s1');
  v_s2 uuid := zuta_0024_test.id('s2');
  v_p2 uuid := zuta_0024_test.id('p2');
  v_v2 uuid := zuta_0024_test.id('v2');
  v_mbank uuid := zuta_0024_test.id('mbank');
  v_result jsonb;
  v_order uuid;
begin
  perform zuta_0024_test.assert(
    not exists(select 1 from public.orders where storefront_id = v_s2)
    and exists(select 1 from public.orders where storefront_id = v_s1),
    'Storefront-only Order RLS hides another Storefront from an assigned staff member'
  );
  v_result := public.create_vendor_order(v_s1, 'manual', '{"name":"Limited Customer","phone":"08030002403"}'::jsonb,
    '{"method":"pickup"}'::jsonb, v_mbank,
    jsonb_build_array(jsonb_build_object('product_id', v_p2, 'variant_id', v_v2, 'quantity', 1)),
    'm24-limited-' || gen_random_uuid()::text, v_vendor);
  v_order := (v_result ->> 'order_id')::uuid;
  perform zuta_0024_test.remember('limited_order', v_order);
  perform zuta_0024_test.expect_error('staff without orders:fulfill_unpaid cannot start unpaid processing', format(
    'select public.transition_order_status(%L,%L,''start_processing'',null,false)', v_s1, v_order
  ));
  perform zuta_0024_test.expect_error('staff without orders:fulfill_unpaid cannot apply an audited unpaid override', format(
    'select public.transition_order_status(%L,%L,''start_processing'',''Attempt override'',true)', v_s1, v_order
  ));
  perform zuta_0024_test.expect_error('staff without payment_methods:manage cannot save payment methods', format(
    'select public.save_vendor_payment_method(%L,%L,null,''custom_instructions'',''Staff Method'',null,''{}''::jsonb,true,false)',
    v_vendor, v_s1
  ));
end
$$;

select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0024_test.id('outsider'), 'role', 'authenticated')::text, true);

do $$
declare
  v_vendor uuid := zuta_0024_test.id('vendor');
  v_s1 uuid := zuta_0024_test.id('s1');
  v_p1 uuid := zuta_0024_test.id('p1');
  v_v1 uuid := zuta_0024_test.id('v1');
  v_mbank uuid := zuta_0024_test.id('mbank');
  v_order uuid := zuta_0024_test.id('limited_order');
begin
  perform zuta_0024_test.assert(
    not zuta_0024_test.storefront_access(v_vendor, v_s1)
    and not exists(select 1 from public.orders where id = v_order),
    'outsider has no Storefront access and cannot read tenant Orders'
  );
  perform zuta_0024_test.expect_error('outsider cannot invoke an Order transition RPC', format(
    'select public.transition_order_status(%L,%L,''start_processing'',null,false)', v_s1, v_order
  ));
  perform zuta_0024_test.expect_error('outsider cannot create a Storefront Order', format(
    'select public.create_vendor_order(%L,''manual'',%L::jsonb,%L::jsonb,%L,%L::jsonb,%L,%L)',
    v_s1, '{"name":"Outsider","phone":"08030002404"}', '{"method":"pickup"}', v_mbank,
    jsonb_build_array(jsonb_build_object('product_id', v_p1, 'variant_id', v_v1, 'quantity', 1))::text,
    'm24-outsider-' || gen_random_uuid()::text, v_vendor
  ));
end
$$;

select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0024_test.id('owner_b'), 'role', 'authenticated')::text, true);

do $$
declare
  v_vendor uuid := zuta_0024_test.id('vendor');
  v_vendor_b uuid := zuta_0024_test.id('vendor_b');
  v_s1 uuid := zuta_0024_test.id('s1');
  v_sb uuid := zuta_0024_test.id('sb');
  v_pb uuid := zuta_0024_test.id('pb');
  v_vb uuid := zuta_0024_test.id('vb');
  v_mb uuid := zuta_0024_test.id('mb');
  v_mbank uuid := zuta_0024_test.id('mbank');
  v_order uuid := zuta_0024_test.id('limited_order');
  v_result jsonb;
  v_order_b uuid;
begin
  v_result := public.create_vendor_order(v_sb, 'manual', '{"name":"Other Buyer","phone":"08030002406"}'::jsonb,
    '{"method":"pickup"}'::jsonb, v_mb,
    jsonb_build_array(jsonb_build_object('product_id', v_pb, 'variant_id', v_vb, 'quantity', 1)),
    'm24-other-vendor-' || gen_random_uuid()::text, v_vendor_b);
  v_order_b := (v_result ->> 'order_id')::uuid;
  perform zuta_0024_test.remember('sb_order', v_order_b);
  perform zuta_0024_test.assert(
    exists(select 1 from public.orders where id = v_order_b and vendor_id = v_vendor_b and storefront_id = v_sb),
    'other Vendor owner creates an Order in their own Storefront'
  );
  perform zuta_0024_test.expect_error('another Vendor owner cannot transition this Order', format(
    'select public.transition_order_status(%L,%L,''start_processing'',null,false)', v_s1, v_order
  ));
  perform zuta_0024_test.expect_error('another Vendor owner cannot create an Order with this Vendor id', format(
    'select public.create_vendor_order(%L,''manual'',%L::jsonb,%L::jsonb,%L,%L::jsonb,%L,%L)',
    v_s1, '{"name":"Cross Tenant","phone":"08030002405"}', '{"method":"pickup"}', v_mbank,
    jsonb_build_array(jsonb_build_object('product_id', zuta_0024_test.id('p1'), 'variant_id', zuta_0024_test.id('v1'), 'quantity', 1))::text,
    'm24-cross-tenant-' || gen_random_uuid()::text, v_vendor_b
  ));
  perform zuta_0024_test.assert(
    not zuta_0024_test.storefront_access(v_vendor, v_s1)
    and zuta_0024_test.storefront_access(v_vendor_b, v_sb)
    and not zuta_0024_test.storefront_access(v_vendor_b, v_s1),
    'Storefront access is isolated across Vendors'
  );
end
$$;

select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0024_test.id('manager'), 'role', 'authenticated')::text, true);

do $$
declare
  v_sb uuid := zuta_0024_test.id('sb');
begin
  perform zuta_0024_test.assert(
    not exists(select 1 from public.orders where storefront_id = v_sb)
    and exists(select 1 from public.orders where storefront_id = zuta_0024_test.id('s1')),
    'assigned manager Order RLS remains scoped after another Vendor Storefront has Orders'
  );
end
$$;

select set_config('request.jwt.claims', jsonb_build_object('role', 'service_role')::text, true);
select set_config('request.jwt.claim.sub', '', true);
set role service_role;

do $$
declare
  v_vendor uuid := zuta_0024_test.id('vendor');
  v_s1 uuid := zuta_0024_test.id('s1');
  v_s2 uuid := zuta_0024_test.id('s2');
  v_su uuid := zuta_0024_test.id('su');
  v_p1 uuid := zuta_0024_test.id('p1');
  v_p2 uuid := zuta_0024_test.id('p2');
  v_pb uuid := zuta_0024_test.id('pb');
  v_v1 uuid := zuta_0024_test.id('v1');
  v_v2 uuid := zuta_0024_test.id('v2');
  v_vb uuid := zuta_0024_test.id('vb');
  v_mbank uuid := zuta_0024_test.id('mbank');
  v_mother uuid := zuta_0024_test.id('mother');
  v_customer jsonb := '{"name":"Public Buyer","phone":"08030002499"}'::jsonb;
  v_delivery jsonb := '{"method":"pickup"}'::jsonb;
  v_lines_s1 jsonb := jsonb_build_array(jsonb_build_object('product_id', v_p1, 'variant_id', v_v1, 'quantity', 1));
  v_lines_s2 jsonb := jsonb_build_array(jsonb_build_object('product_id', v_pb, 'variant_id', v_vb, 'quantity', 1));
  v_key text := 'm24-public-' || gen_random_uuid()::text;
  v_result jsonb;
  v_repeat jsonb;
  v_proof jsonb;
  v_proof_id uuid;
  v_order uuid;
  v_order_token text;
  v_invoice_token text;
  v_qty integer;
  v_reserved integer;
begin
  perform zuta_0024_test.expect_error('public checkout rejects another Storefront payment method', format(
    'select public.create_public_storefront_order(%L,%L::jsonb,%L::jsonb,%L,%L::jsonb,%L)',
    v_s1, v_customer::text, v_delivery::text, v_mother, v_lines_s1::text, 'm24-pub-bad-method-' || gen_random_uuid()::text
  ));
  perform zuta_0024_test.expect_error('public checkout rejects a product variation from another Storefront', format(
    'select public.create_public_storefront_order(%L,%L::jsonb,%L::jsonb,%L,%L::jsonb,%L)',
    v_s1, v_customer::text, v_delivery::text, v_mbank, v_lines_s2::text, 'm24-pub-bad-variant-' || gen_random_uuid()::text
  ));
  perform zuta_0024_test.expect_error('public checkout rejects a disabled Storefront', format(
    'select public.create_public_storefront_order(%L,%L::jsonb,%L::jsonb,%L,%L::jsonb,%L)',
    v_su, v_customer::text, v_delivery::text, v_mbank, v_lines_s1::text, 'm24-pub-disabled-' || gen_random_uuid()::text
  ));

  v_result := public.create_public_storefront_order(v_s1, v_customer, v_delivery, v_mbank, v_lines_s1, v_key);
  v_order := (v_result ->> 'order_id')::uuid;
  v_order_token := v_result ->> 'order_access_token';
  v_invoice_token := v_result ->> 'invoice_access_token';
  perform zuta_0024_test.remember('public_order', v_order);
  perform zuta_0024_test.assert(
    v_result ->> 'already_created' is null
    and (select channel = 'storefront' and created_by_user_id is null and vendor_id = v_vendor
      and storefront_id = v_s1 and order_status = 'pending' and payment_status = 'unpaid'
      from public.orders where id = v_order),
    'service-role public checkout creates an anonymous pending Order in the published Storefront'
  );
  v_repeat := public.create_public_storefront_order(v_s1, v_customer, v_delivery, v_mbank, v_lines_s1, v_key);
  perform zuta_0024_test.assert(
    (v_repeat ->> 'already_created')::boolean
    and (v_repeat ->> 'order_id')::uuid = v_order
    and (select count(*) = 1 from public.orders where vendor_id = v_vendor and idempotency_key = v_key),
    'public checkout idempotency replays the same Order without duplicating stock or rows'
  );
  perform zuta_0024_test.assert(
    public.get_public_order(v_order_token) ->> 'order_status' = 'pending'
    and public.get_public_order(v_order_token) ->> 'payment_method_type' = 'bank_transfer'
    and public.get_public_order(v_order_token) #>> '{payment_public_config,bank_name}' = 'Main Test Bank'
    and public.get_public_invoice(v_invoice_token) ->> 'invoice_number' is not null,
    'public Order and invoice tokens return snapshot-scoped data including payment method type'
  );

  perform zuta_0024_test.expect_error('bank transfer cannot bypass proof upload through text payment details', format(
    'select public.submit_order_payment_details(%L,%L,%L,%L)',
    v_order_token, 'TRF-PUBLIC-24', 'Transfer sent from mobile', ''
  ));
  v_proof := public.reserve_order_payment_proof(v_order_token, '', 'receipt.png', 'image/png', 2048);
  v_proof_id := (v_proof ->> 'proof_id')::uuid;
  perform zuta_0024_test.assert(
    (v_proof ->> 'object_key') like 'payment-proofs/%'
    and (select status = 'pending' and order_payment_id = (
        select id from public.order_payments where order_id = v_order and is_current)
      from public.order_payment_proofs where id = v_proof_id)
    and (select order_status = 'pending' and payment_status = 'unpaid' from public.orders where id = v_order),
    'bank transfer proof reservation stays private and does not mark the Order paid or submitted'
  );
  v_result := public.finalize_order_payment_proof(v_proof_id, v_order_token, 'TRF-PUBLIC-24', 'Transfer sent from mobile');
  perform zuta_0024_test.assert(
    (v_result ->> 'submitted')::boolean
    and (v_result ->> 'already_uploaded')::boolean is false
    and (select order_status = 'pending' and payment_status = 'pending_confirmation' from public.orders where id = v_order)
    and (select status = 'awaiting_confirmation' and reference = 'TRF-PUBLIC-24' and storefront_id = v_s1
      from public.order_payments where order_id = v_order and is_current)
    and (select status = 'uploaded' from public.order_payment_proofs where id = v_proof_id),
    'payment proof submission accepts an empty client IP and enters pending_confirmation without changing Order status'
  );
  v_result := public.finalize_order_payment_proof(v_proof_id, v_order_token, 'TRF-PUBLIC-24', 'Transfer sent again');
  perform zuta_0024_test.assert(
    (v_result ->> 'already_uploaded')::boolean
    and (select payment_status = 'pending_confirmation' and order_status = 'pending' from public.orders where id = v_order)
    and (select count(*) = 1 from public.order_payment_proofs where id = v_proof_id and status = 'uploaded'),
    'repeat payment proof submission remains idempotent while awaiting vendor confirmation'
  );
  perform zuta_0024_test.assert(
    public.get_public_order(v_order_token) ->> 'payment_status' = 'pending_confirmation'
    and public.get_public_order(v_order_token) ->> 'order_status' = 'pending'
    and public.get_public_order(v_order_token) ->> 'payment_proof_status' = 'uploaded',
    'public Order snapshot exposes independent payment and Order statuses'
  );

  v_result := public.cancel_order(v_s1, v_order, 'Public buyer cancelled pending transfer');
  select quantity_on_hand, quantity_reserved into v_qty, v_reserved from public.inventory_items where variant_id = v_v1;
  perform zuta_0024_test.assert(
    v_result ->> 'order_status' = 'cancelled' and v_result ->> 'payment_status' = 'unpaid'
    and v_qty = 20 and v_reserved = 0
    and (select count(*) = 0 from public.order_payments where order_id = v_order and is_current)
    and (select count(*) = 1 from public.order_payments where order_id = v_order
      and storefront_id = v_s1 and status = 'cancelled' and not is_current),
    'cancelling pending_confirmation resets payment to unpaid, cancels the current attempt, and releases stock'
  );
end
$$;

select set_config('request.jwt.claims', jsonb_build_object('role', 'anon')::text, true);
select set_config('request.jwt.claim.sub', '', true);
set role anon;

do $$
declare
  v_vendor uuid := zuta_0024_test.id('vendor');
  v_s1 uuid := zuta_0024_test.id('s1');
  v_p1 uuid := zuta_0024_test.id('p1');
  v_v1 uuid := zuta_0024_test.id('v1');
  v_mbank uuid := zuta_0024_test.id('mbank');
begin
  perform zuta_0024_test.expect_error('anon cannot execute the service-role public checkout RPC', format(
    'select public.create_public_storefront_order(%L,%L::jsonb,%L::jsonb,%L,%L::jsonb,%L)',
    v_s1, '{"name":"Anon Buyer","phone":"08030002498"}', '{"method":"pickup"}', v_mbank,
    jsonb_build_array(jsonb_build_object('product_id', v_p1, 'variant_id', v_v1, 'quantity', 1))::text,
    'm24-anon-' || gen_random_uuid()::text
  ));
  perform zuta_0024_test.expect_error('anon cannot execute payment proof submission directly',
    'select public.submit_order_payment_details(''aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'',''ANON'',null,null)');
  perform zuta_0024_test.assert(
    (select count(*) = 2 from public.storefront_payment_methods_public
      where vendor_id = v_vendor and storefront_id = v_s1)
    and not exists(select 1 from public.storefront_payment_methods_public where storefront_id = zuta_0024_test.id('su')),
    'anon sees only active public payment methods for published Storefronts'
  );
end
$$;

reset role;
select set_config('request.jwt.claims', '{}', true);
select set_config('request.jwt.claim.sub', '', true);

do $$
declare
  v_vendor uuid := zuta_0024_test.id('vendor');
  v_s1 uuid := zuta_0024_test.id('s1');
  v_s2 uuid := zuta_0024_test.id('s2');
  v_mbank uuid := zuta_0024_test.id('mbank');
  v_lifecycle uuid := zuta_0024_test.id('lifecycle_order');
  v_sb_order uuid := zuta_0024_test.id('sb_order');
  v_limited uuid := zuta_0024_test.id('limited_order');
  v_payment_lifecycle uuid;
  v_payment_other uuid;
  v_event uuid;
  v_quantity integer;
begin
  perform zuta_0024_test.expect_error('pending Order cannot jump directly to completed', format(
    'update public.orders set order_status = ''completed'', completed_at = now() where id = %L', v_sb_order
  ));
  perform zuta_0024_test.expect_error('Order status changes cannot alter payment state in the same statement', format(
    'update public.orders set order_status = ''processing'', confirmed_at = now(), payment_status = ''paid'', paid_at = now() where id = %L',
    v_sb_order
  ));
  perform zuta_0024_test.expect_error('completed Order status cannot change', format(
    'update public.orders set order_status = ''processing'' where id = %L', v_lifecycle
  ));
  perform zuta_0024_test.expect_error('Order Storefront ownership cannot be reassigned', format(
    'update public.orders set storefront_id = %L where id = %L', v_s2, v_limited
  ));
  perform zuta_0024_test.assert(
    (select storefront_id = v_s1 from public.orders where id = v_limited),
    'failed ownership reassignment leaves Order Storefront unchanged'
  );
  perform zuta_0024_test.expect_error('payment method Storefront ownership cannot be reassigned', format(
    'update public.vendor_payment_methods set storefront_id = %L where id = %L', v_s2, v_mbank
  ));
  perform zuta_0024_test.assert(
    (select storefront_id = v_s1 from public.vendor_payment_methods where id = v_mbank),
    'failed payment-method ownership reassignment leaves Storefront unchanged'
  );
  perform zuta_0024_test.expect_error('Order child rows cannot be inserted under another Storefront', format(
    'insert into public.order_payments(vendor_id,storefront_id,order_id,method_type,method_label_snapshot,amount_kobo,is_current)
     values(%L,%L,%L,''bank_transfer'',''Cross Scope'',100,false)', v_vendor, v_s2, v_lifecycle
  ));
  perform zuta_0024_test.expect_error('Order item Storefront ownership cannot be reassigned', format(
    'update public.order_items set storefront_id = %L where order_id = %L', v_s2, v_lifecycle
  ));
  select id into v_payment_lifecycle from public.order_payments where order_id = v_lifecycle and storefront_id = v_s1 limit 1;
  select id into v_payment_other from public.order_payments where order_id = zuta_0024_test.id('paid_cancel_order')
    and storefront_id = v_s1 and status = 'confirmed' limit 1;
  perform zuta_0024_test.expect_error('payment event cannot reference a payment attempt from another Order', format(
    'insert into public.order_payment_events(vendor_id,storefront_id,order_id,order_payment_id,previous_status,new_status,actor_type)
     values(%L,%L,%L,%L,''pending'',''awaiting_confirmation'',''customer'')', v_vendor, v_s1, v_lifecycle, v_payment_other
  ));
  select id into v_event from public.order_payment_events
    where order_id = v_lifecycle and storefront_id = v_s1 order by created_at, id limit 1;
  update public.order_payment_events set note = 'Reconciled by 0024 regression test' where id = v_event;
  perform zuta_0024_test.assert(
    exists(select 1 from public.order_payment_events where id = v_event
      and note = 'Reconciled by 0024 regression test' and order_payment_id = v_payment_lifecycle),
    'valid payment event updates pass the corrected financial scope guard'
  );
  select quantity_on_hand into v_quantity from public.inventory_items where variant_id = zuta_0024_test.id('v2');
  perform zuta_0024_test.assert(v_quantity = 8, 'final Storefront stock reflects completed, confirmed, and cancelled Orders');
  perform zuta_0024_test.assert(
    (select count(*) = 1 from public.orders where id = v_limited and order_status = 'pending' and payment_status = 'unpaid'),
    'limited staff Order remains unpaid after denied override attempts'
  );
end
$$;

-- Exercise same-Vendor Storefront isolation with two simultaneously active
-- Storefronts. The production uniqueness index is removed only inside this
-- rollback-only regression transaction and is restored by the final ROLLBACK.
select zuta_0024_test.assert(
  exists(select 1 from pg_indexes where schemaname = 'public'
    and indexname = 'storefronts_vendor_id_key'),
  'production one-non-deleted-Storefront-per-Vendor index remains installed'
);
drop index public.storefronts_vendor_id_key;

do $$
declare
  v_vendor uuid := zuta_0024_test.id('vendor');
  v_s2 uuid := zuta_0024_test.id('s2');
  v_product uuid := gen_random_uuid();
  v_variant uuid := gen_random_uuid();
  v_suffix text := substr(gen_random_uuid()::text, 1, 8);
begin
  update public.storefronts
  set status = 'published', deleted_at = null, published_at = now()
  where id = v_s2 and vendor_id = v_vendor;
  insert into public.products(id, vendor_id, storefront_id, name, slug, product_type, status, visibility)
  values(v_product, v_vendor, v_s2, 'Second Storefront Product', 'm24-second-' || v_suffix,
    'simple', 'published', 'public');
  insert into public.product_variants(id, vendor_id, storefront_id, product_id, name, sku,
    price_kobo, is_default, variant_key, is_active)
  values(v_variant, v_vendor, v_s2, v_product, 'Default', 'M24-SECOND-' || v_suffix,
    3200, true, '__default__', true);
  update public.inventory_items
  set quantity_on_hand = 5, quantity_reserved = 0
  where vendor_id = v_vendor and storefront_id = v_s2 and variant_id = v_variant;
  insert into zuta_0024_test.ids(k, v) values
    ('same_vendor_product', v_product), ('same_vendor_variant', v_variant);
  perform zuta_0024_test.assert(
    (select count(*) = 2 from public.storefronts
      where vendor_id = v_vendor and deleted_at is null and status = 'published'),
    'rollback fixture models two concurrently published Storefronts for one Vendor'
  );
end
$$;

set role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select set_config('request.jwt.claim.sub', '', true);
do $$
declare
  v_s2 uuid := zuta_0024_test.id('s2');
  v_variant uuid := zuta_0024_test.id('same_vendor_variant');
  v_mother uuid := zuta_0024_test.id('mother');
  v_result jsonb;
  v_order uuid;
begin
  v_result := public.create_public_storefront_order(
    v_s2,
    '{"name":"Second Storefront Buyer","phone":"08030002488"}'::jsonb,
    '{"method":"pickup"}'::jsonb,
    v_mother,
    jsonb_build_array(jsonb_build_object(
      'product_id', zuta_0024_test.id('same_vendor_product'),
      'variant_id', v_variant,
      'quantity', 1
    )),
    'm24-same-vendor-' || gen_random_uuid()::text
  );
  v_order := (v_result ->> 'order_id')::uuid;
  perform zuta_0024_test.remember('same_vendor_order', v_order);
  perform zuta_0024_test.assert(
    exists(select 1 from public.orders where id = v_order and storefront_id = v_s2)
    and exists(select 1 from public.order_items where order_id = v_order and storefront_id = v_s2)
    and exists(select 1 from public.order_payments where order_id = v_order and storefront_id = v_s2)
    and exists(select 1 from public.order_status_history where order_id = v_order and storefront_id = v_s2)
    and exists(select 1 from public.invoices where order_id = v_order and storefront_id = v_s2),
    'second Storefront checkout creates only Storefront-owned Order, status history, and financial records'
  );
end
$$;

set role authenticated;
select set_config('request.jwt.claims', jsonb_build_object(
  'sub', zuta_0024_test.id('owner'), 'role', 'authenticated')::text, true);
do $$
declare
  v_s2 uuid := zuta_0024_test.id('s2');
  v_order uuid := zuta_0024_test.id('same_vendor_order');
  v_result jsonb;
begin
  v_result := public.confirm_order_payment(v_s2, v_order, 'M24-SAME-SF', 'Rollback-only confirmation');
  perform zuta_0024_test.assert(v_result ->> 'payment_status' = 'paid',
    'second Storefront payment confirmation succeeds');
  perform zuta_0024_test.assert(
    exists(select 1 from public.order_payment_events where order_id = v_order and storefront_id = v_s2),
    'second Storefront payment history belongs to that Storefront');
  perform zuta_0024_test.assert(
    exists(select 1 from public.receipts where order_id = v_order and storefront_id = v_s2),
    'second Storefront receipt belongs to that Storefront');
end
$$;

select set_config('request.jwt.claims', jsonb_build_object(
  'sub', zuta_0024_test.id('limited'), 'role', 'authenticated')::text, true);
do $$
declare
  v_vendor uuid := zuta_0024_test.id('vendor');
  v_s1 uuid := zuta_0024_test.id('s1');
  v_s2 uuid := zuta_0024_test.id('s2');
  v_product uuid := zuta_0024_test.id('same_vendor_product');
  v_variant uuid := zuta_0024_test.id('same_vendor_variant');
  v_order uuid := zuta_0024_test.id('same_vendor_order');
  v_customer_id uuid;
begin
  perform zuta_0024_test.assert(
    exists(select 1 from public.products where id = zuta_0024_test.id('p1') and storefront_id = v_s1)
    and not exists(select 1 from public.products where id = v_product),
    'catalogue RLS exposes the assigned Storefront product and hides same-Vendor Storefront products'
  );
  perform zuta_0024_test.assert(
    exists(select 1 from public.inventory_items where variant_id = zuta_0024_test.id('v1') and storefront_id = v_s1)
    and not exists(select 1 from public.inventory_items where variant_id = v_variant)
    and not exists(select 1 from public.inventory_movements where storefront_id = v_s2),
    'inventory item and movement RLS hide another same-Vendor Storefront'
  );
  perform zuta_0024_test.assert(
    exists(select 1 from public.orders where storefront_id = v_s1)
    and not exists(select 1 from public.orders where id = v_order),
    'Order RLS exposes assigned Storefront Orders and hides the second Storefront Order'
  );
  perform zuta_0024_test.assert(
    not exists(select 1 from public.order_items where order_id = v_order)
    and not exists(select 1 from public.order_status_history where order_id = v_order)
    and not exists(select 1 from public.order_payments where order_id = v_order)
    and not exists(select 1 from public.order_payment_events where order_id = v_order)
    and not exists(select 1 from public.invoices where order_id = v_order)
    and not exists(select 1 from public.receipts where order_id = v_order)
    and not exists(select 1 from public.vendor_payment_methods where id = zuta_0024_test.id('mother')),
    'Order children, payment history, invoices, receipts, and payment methods stay Storefront-isolated'
  );
  select id into v_customer_id from public.customers
  where vendor_id = v_vendor and phone = '08030002488';
  perform zuta_0024_test.assert(
    v_customer_id is not null
    and exists(select 1 from public.customers where id = v_customer_id and vendor_id = v_vendor),
    'same-Vendor customer remains visible according to the approved Vendor-wide customer model'
  );
  perform zuta_0024_test.expect_error('Storefront-scoped Order RPC rejects the unassigned same-Vendor Storefront', format(
    'select public.cancel_order(%L,%L,''Cross-Storefront access attempt'')', v_s2, v_order
  ));
end
$$;

rollback;
