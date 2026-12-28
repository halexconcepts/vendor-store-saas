\set ON_ERROR_STOP on
begin;

create schema zuta_0036_test;
create table zuta_0036_test.ids(k text primary key, v uuid not null);
create table zuta_0036_test.texts(k text primary key, v text not null);
create function zuta_0036_test.id(p_key text) returns uuid language sql stable as $$
  select v from zuta_0036_test.ids where k = p_key
$$;
create function zuta_0036_test.txt(p_key text) returns text language sql stable as $$
  select v from zuta_0036_test.texts where k = p_key
$$;
create function zuta_0036_test.remember(p_key text, p_value uuid) returns void language sql security definer set search_path = '' as $$
  insert into zuta_0036_test.ids(k, v) values(p_key, p_value)
  on conflict(k) do update set v = excluded.v
$$;
create function zuta_0036_test.remember_text(p_key text, p_value text) returns void language sql security definer set search_path = '' as $$
  insert into zuta_0036_test.texts(k, v) values(p_key, p_value)
  on conflict(k) do update set v = excluded.v
$$;
create function zuta_0036_test.assert(p_ok boolean, p_label text) returns void language plpgsql as $$
begin
  if p_ok then
    raise notice 'PASS: %', p_label;
  else
    raise exception 'FAIL: %', p_label using errcode = 'P0001';
  end if;
end;
$$;
create function zuta_0036_test.expect_error(p_label text, p_sql text) returns void language plpgsql as $$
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
grant usage on schema zuta_0036_test to authenticated, anon, service_role;
grant select on zuta_0036_test.ids, zuta_0036_test.texts to authenticated, anon, service_role;
grant execute on function zuta_0036_test.id(text), zuta_0036_test.txt(text),
  zuta_0036_test.remember(text, uuid), zuta_0036_test.remember_text(text, text),
  zuta_0036_test.assert(boolean, text), zuta_0036_test.expect_error(text, text)
  to authenticated, anon, service_role;

select zuta_0036_test.assert(
  (select relrowsecurity from pg_class where oid = 'public.order_payment_proofs'::regclass)
  and exists (
    select 1 from pg_policy
    where polrelid = 'public.order_payment_proofs'::regclass and polname = 'order_payment_proofs_select_vendor'
      and polcmd = 'r' and 'authenticated'::regrole = any(polroles)
  )
  and not exists (
    select 1 from pg_policy
    where polrelid = 'public.order_payment_proofs'::regclass and polcmd <> 'r'
  ),
  'payment proof metadata has RLS with vendor-only read policy'
);
select zuta_0036_test.assert(
  has_table_privilege('authenticated', 'public.order_payment_proofs', 'SELECT')
  and not has_table_privilege('authenticated', 'public.order_payment_proofs', 'INSERT')
  and not has_table_privilege('authenticated', 'public.order_payment_proofs', 'UPDATE')
  and not has_table_privilege('authenticated', 'public.order_payment_proofs', 'DELETE')
  and not has_table_privilege('anon', 'public.order_payment_proofs', 'SELECT')
  and has_table_privilege('service_role', 'public.order_payment_proofs', 'SELECT,INSERT,UPDATE,DELETE'),
  'payment proof metadata is read-only to authenticated vendors and service-role managed'
);
select zuta_0036_test.assert(
  exists (
    select 1 from pg_constraint
    where conrelid = 'public.order_payment_proofs'::regclass
      and conname = 'order_payment_proofs_status_check'
      and pg_get_constraintdef(oid) like '%superseded%'
  )
  and exists (
    select 1 from pg_constraint
    where conrelid = 'public.order_payment_proofs'::regclass
      and conname = 'order_payment_proofs_content_type_check'
      and pg_get_constraintdef(oid) like '%application/pdf%'
  )
  and exists (
    select 1 from pg_constraint
    where conrelid = 'public.order_payment_proofs'::regclass
      and conname = 'order_payment_proofs_size_bytes_check'
      and pg_get_constraintdef(oid) like '%5242880%'
  )
  and exists (
    select 1 from pg_index
    where indrelid = 'public.order_payment_proofs'::regclass
      and indexrelid = 'public.order_payment_proofs_one_uploaded_idx'::regclass
      and pg_get_expr(indpred, indrelid) like '%uploaded%'
  ),
  'payment proof status, type, size, and one-current-proof constraints are installed'
);
select zuta_0036_test.assert(
  exists (
    select 1 from pg_constraint
    where conrelid = 'public.order_payment_proofs'::regclass
      and conname = 'order_payment_proofs_storefront_payment_fk'
  )
  and exists (
    select 1 from pg_constraint
    where conrelid = 'public.order_payment_events'::regclass
      and conname = 'order_payment_events_storefront_proof_fk'
      and confrelid = 'public.order_payment_proofs'::regclass
  )
  and exists (
    select 1 from pg_trigger
    where tgrelid = 'public.order_payment_proofs'::regclass
      and tgname = 'order_payment_proofs_enforce_storefront_access'
      and not tgisinternal and tgenabled <> 'D'
  )
  and exists (
    select 1 from pg_trigger
    where tgrelid = 'public.order_payment_proofs'::regclass
      and tgname = 'order_payment_proofs_storefront_ownership_guard'
      and not tgisinternal and tgenabled <> 'D'
  )
  and exists (
    select 1 from pg_trigger
    where tgrelid = 'public.order_payment_proofs'::regclass
      and tgname = 'order_payment_proofs_order_financial_scope'
      and not tgisinternal and tgenabled <> 'D'
  ),
  'payment proofs use Storefront-scoped relationships, audit links, and guard triggers'
);
select zuta_0036_test.assert(
  has_function_privilege('service_role', 'public.reserve_order_payment_proof(text,text,text,text,integer)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.finalize_order_payment_proof(uuid,text,text,text)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.cancel_order_payment_proof(uuid,text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.reject_order_payment(uuid,uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.reserve_order_payment_proof(text,text,text,text,integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.reserve_order_payment_proof(text,text,text,text,integer)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.finalize_order_payment_proof(uuid,text,text,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.finalize_order_payment_proof(uuid,text,text,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.cancel_order_payment_proof(uuid,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.cancel_order_payment_proof(uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.reject_order_payment(uuid,uuid,text)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.reject_order_payment(uuid,uuid,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'app_private.guard_order_financial_scope()', 'EXECUTE'),
  'proof RPCs use separate service-role upload and authenticated vendor rejection boundaries'
);

do $$
declare
  v_owner uuid := gen_random_uuid();
  v_manager uuid := gen_random_uuid();
  v_limited uuid := gen_random_uuid();
  v_outsider uuid := gen_random_uuid();
  v_owner_b uuid := gen_random_uuid();
  v_vendor uuid := gen_random_uuid();
  v_vendor_b uuid := gen_random_uuid();
  v_s1 uuid := gen_random_uuid();
  v_sb uuid := gen_random_uuid();
  v_p1 uuid := gen_random_uuid();
  v_pb uuid := gen_random_uuid();
  v_v1 uuid := gen_random_uuid();
  v_vb uuid := gen_random_uuid();
  v_mbank uuid := gen_random_uuid();
  v_mb uuid := gen_random_uuid();
  v_suffix text := substr(gen_random_uuid()::text, 1, 8);
begin
  perform set_config('request.jwt.claims', '{}', true);
  perform set_config('request.jwt.claim.sub', '', true);
  insert into auth.users(instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
  values
    ('00000000-0000-0000-0000-000000000000', v_owner, 'authenticated', 'authenticated', 'm36-owner-' || v_owner || '@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_manager, 'authenticated', 'authenticated', 'm36-manager-' || v_manager || '@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_limited, 'authenticated', 'authenticated', 'm36-limited-' || v_limited || '@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_outsider, 'authenticated', 'authenticated', 'm36-outsider-' || v_outsider || '@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_owner_b, 'authenticated', 'authenticated', 'm36-ownerb-' || v_owner_b || '@example.test', '', now(), '{}', '{}', now(), now());
  insert into public.vendors(id, owner_user_id, business_name, status)
  values
    (v_vendor, v_owner, '0036 Proofs Vendor ' || v_suffix, 'active'),
    (v_vendor_b, v_owner_b, '0036 Other Vendor ' || v_suffix, 'active');
  insert into public.vendor_members(vendor_id, user_id, role, status, permissions)
  values
    (v_vendor, v_manager, 'manager', 'active',
      '{"orders:manage":true,"payments:confirm":true,"payment_methods:manage":true,"documents:manage":true}'),
    (v_vendor, v_limited, 'staff', 'active', '{"orders:manage":true}');
  insert into public.storefronts(id, vendor_id, slug, display_name, status, deleted_at)
  values
    (v_s1, v_vendor, 'm36-s1-' || v_suffix, '0036 Main Storefront', 'published', null),
    (v_sb, v_vendor_b, 'm36-sb-' || v_suffix, '0036 Other Storefront', 'published', null);
  insert into public.storefront_members(vendor_id, storefront_id, user_id, status)
  values
    (v_vendor, v_s1, v_manager, 'active'),
    (v_vendor, v_s1, v_limited, 'active');
  insert into public.storefront_settings(vendor_id, storefront_id, delivery_enabled, pickup_enabled,
    flat_delivery_fee_kobo, free_delivery_threshold_kobo, reservation_expiry_minutes)
  values
    (v_vendor, v_s1, true, true, 1500, null, 60),
    (v_vendor_b, v_sb, true, true, 0, null, 60);
  insert into public.vendor_settings(vendor_id, delivery_enabled, pickup_enabled,
    flat_delivery_fee_kobo, free_delivery_threshold_kobo, reservation_expiry_minutes)
  values
    (v_vendor, true, true, 1500, null, 60),
    (v_vendor_b, true, true, 0, null, 60);
  insert into public.products(id, vendor_id, storefront_id, name, slug, product_type, status, visibility)
  values
    (v_p1, v_vendor, v_s1, '0036 Proof Product', 'm36-p1-' || v_suffix, 'simple', 'published', 'public'),
    (v_pb, v_vendor_b, v_sb, '0036 Other Product', 'm36-pb-' || v_suffix, 'simple', 'published', 'public');
  insert into public.product_variants(id, vendor_id, storefront_id, product_id, name, sku, price_kobo, is_default, variant_key, is_active)
  values
    (v_v1, v_vendor, v_s1, v_p1, 'Default', 'M36-V1-' || v_suffix, 2500, true, '__default__', true),
    (v_vb, v_vendor_b, v_sb, v_pb, 'Default', 'M36-VB-' || v_suffix, 1800, true, '__default__', true);
  update public.inventory_items set quantity_on_hand = 20, quantity_reserved = 0 where variant_id = v_v1;
  update public.inventory_items set quantity_on_hand = 10, quantity_reserved = 0 where variant_id = v_vb;
  insert into public.vendor_payment_methods(id, vendor_id, storefront_id, method_type, label, instructions,
    public_config, is_active, allow_unpaid_fulfillment)
  values
    (v_mbank, v_vendor, v_s1, 'bank_transfer', 'Main Bank Transfer', 'Use the account shown',
      '{"bank_name":"Proof Test Bank","account_name":"Proof Test Vendor","account_number":"0123456789"}'::jsonb, true, false),
    (v_mb, v_vendor_b, v_sb, 'bank_transfer', 'Other Bank Transfer', 'Use the account shown',
      '{"bank_name":"Other Proof Bank","account_name":"Other Proof Vendor","account_number":"1112223334"}'::jsonb, true, false);
  insert into zuta_0036_test.ids(k, v) values
    ('owner', v_owner), ('manager', v_manager), ('limited', v_limited), ('outsider', v_outsider), ('owner_b', v_owner_b),
    ('vendor', v_vendor), ('vendor_b', v_vendor_b), ('s1', v_s1), ('sb', v_sb),
    ('p1', v_p1), ('pb', v_pb), ('v1', v_v1), ('vb', v_vb), ('mbank', v_mbank), ('mb', v_mb);
end
$$;

set role authenticated;
select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0036_test.id('manager'), 'role', 'authenticated')::text, true);

do $$
declare
  v_vendor uuid := zuta_0036_test.id('vendor');
  v_s1 uuid := zuta_0036_test.id('s1');
  v_p1 uuid := zuta_0036_test.id('p1');
  v_v1 uuid := zuta_0036_test.id('v1');
  v_mbank uuid := zuta_0036_test.id('mbank');
  v_customer jsonb := '{"name":"Proof Customer","phone":"08030003601"}'::jsonb;
  v_delivery jsonb := '{"method":"pickup"}'::jsonb;
  v_lines jsonb := jsonb_build_array(jsonb_build_object('product_id', v_p1, 'variant_id', v_v1, 'quantity', 1));
  v_result jsonb;
begin
  v_result := public.create_vendor_order(v_s1, 'manual', v_customer, v_delivery, v_mbank, v_lines,
    'm36-main-' || gen_random_uuid()::text, v_vendor);
  perform zuta_0036_test.remember('order_main', (v_result ->> 'order_id')::uuid);
  perform zuta_0036_test.remember_text('token_main', v_result ->> 'order_access_token');
  v_result := public.create_vendor_order(v_s1, 'manual', v_customer, v_delivery, v_mbank, v_lines,
    'm36-cancel-' || gen_random_uuid()::text, v_vendor);
  perform zuta_0036_test.remember('order_cancel', (v_result ->> 'order_id')::uuid);
  perform zuta_0036_test.remember_text('token_cancel', v_result ->> 'order_access_token');
  v_result := public.create_vendor_order(v_s1, 'manual', v_customer, v_delivery, v_mbank, v_lines,
    'm36-unpaid-' || gen_random_uuid()::text, v_vendor);
  perform zuta_0036_test.remember('order_unpaid', (v_result ->> 'order_id')::uuid);
  perform zuta_0036_test.remember_text('token_unpaid', v_result ->> 'order_access_token');
  perform zuta_0036_test.assert(
    (select count(*) = 3 from public.orders where vendor_id = v_vendor and storefront_id = v_s1
      and order_status = 'pending' and payment_status = 'unpaid')
    and (select count(*) = 3 from public.order_payments where vendor_id = v_vendor
      and storefront_id = v_s1 and method_type = 'bank_transfer' and status = 'pending' and is_current),
    'bank-transfer Orders start pending and unpaid with one current payment attempt'
  );
end
$$;

select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0036_test.id('owner_b'), 'role', 'authenticated')::text, true);

do $$
declare
  v_vendor uuid := zuta_0036_test.id('vendor_b');
  v_sb uuid := zuta_0036_test.id('sb');
  v_pb uuid := zuta_0036_test.id('pb');
  v_vb uuid := zuta_0036_test.id('vb');
  v_mb uuid := zuta_0036_test.id('mb');
  v_customer jsonb := '{"name":"Other Proof Customer","phone":"08030003602"}'::jsonb;
  v_delivery jsonb := '{"method":"pickup"}'::jsonb;
  v_lines jsonb := jsonb_build_array(jsonb_build_object('product_id', v_pb, 'variant_id', v_vb, 'quantity', 1));
  v_result jsonb;
begin
  v_result := public.create_vendor_order(v_sb, 'manual', v_customer, v_delivery, v_mb, v_lines,
    'm36-other-' || gen_random_uuid()::text, v_vendor);
  perform zuta_0036_test.remember('order_b', (v_result ->> 'order_id')::uuid);
  perform zuta_0036_test.remember_text('token_b', v_result ->> 'order_access_token');
end
$$;

set role service_role;
select set_config('request.jwt.claims', jsonb_build_object('role', 'service_role')::text, true);

do $$
declare
  v_order uuid := zuta_0036_test.id('order_main');
  v_order_cancel uuid := zuta_0036_test.id('order_cancel');
  v_token text := zuta_0036_test.txt('token_main');
  v_token_cancel text := zuta_0036_test.txt('token_cancel');
  v_token_b text := zuta_0036_test.txt('token_b');
  v_vendor uuid := zuta_0036_test.id('vendor');
  v_proof jsonb;
  v_proof1 uuid;
  v_proof2 uuid;
  v_proof3 uuid;
  v_proof4 uuid;
  v_proof_cancel uuid;
  v_proof_b uuid;
  v_result jsonb;
  v_payment uuid;
  v_object_key text;
begin
  select id into v_payment from public.order_payments where order_id = v_order and is_current;

  perform zuta_0036_test.expect_error('proof upload rejects unsupported MIME types', format(
    'select public.reserve_order_payment_proof(%L,%L,%L,%L,%s)',
    v_token, '127.0.0.1', 'receipt.exe', 'application/octet-stream', 100
  ));
  perform zuta_0036_test.expect_error('proof upload rejects empty files', format(
    'select public.reserve_order_payment_proof(%L,%L,%L,%L,%s)',
    v_token, '127.0.0.1', 'receipt.png', 'image/png', 0
  ));
  perform zuta_0036_test.expect_error('proof upload rejects files above five megabytes', format(
    'select public.reserve_order_payment_proof(%L,%L,%L,%L,%s)',
    v_token, '127.0.0.1', 'receipt.png', 'image/png', 5242881
  ));
  perform zuta_0036_test.expect_error('proof upload rejects path traversal filenames', format(
    'select public.reserve_order_payment_proof(%L,%L,%L,%L,%s)',
    v_token, '127.0.0.1', '../receipt.png', 'image/png', 100
  ));
  perform zuta_0036_test.expect_error('proof upload rejects an invalid Order token', format(
    'select public.reserve_order_payment_proof(%L,%L,%L,%L,%s)',
    repeat('0', 64), '127.0.0.1', 'receipt.png', 'image/png', 100
  ));

  v_proof := public.reserve_order_payment_proof(v_token, '127.0.0.1', 'receipt.png', 'image/png', 2048);
  v_proof1 := (v_proof ->> 'proof_id')::uuid;
  v_object_key := v_proof ->> 'object_key';
  perform zuta_0036_test.remember('proof1', v_proof1);
  perform zuta_0036_test.assert(
    v_object_key = 'payment-proofs/' || zuta_0036_test.id('vendor')::text || '/'
      || zuta_0036_test.id('s1')::text || '/' || v_order::text || '/' || v_payment::text || '/' || v_proof1::text
    and (select status = 'pending' and uploaded_at is null and order_payment_id = v_payment and size_bytes = 2048
      from public.order_payment_proofs where id = v_proof1)
    and (select status = 'reserved' and requested_bytes = 2048 and object_key = v_object_key
      from public.vendor_storage_upload_reservations
      where id = (select storage_reservation_id from public.order_payment_proofs where id = v_proof1))
    and (select payment_status = 'unpaid' and order_status = 'pending' from public.orders where id = v_order)
    and (select status = 'pending' from public.order_payments where id = v_payment)
    and not exists (select 1 from public.order_payment_events where order_payment_id = v_payment),
    'proof reservation stores private server-generated identity and leaves Order and payment unchanged'
  );

  perform zuta_0036_test.expect_error('proof finalization rejects an invalid Order token', format(
    'select public.finalize_order_payment_proof(%L,%L,%L,%L)',
    v_proof1, repeat('0', 64), 'TRF-36', 'Transfer sent'
  ));
  perform zuta_0036_test.expect_error('proof finalization rejects an unknown proof id', format(
    'select public.finalize_order_payment_proof(%L,%L,%L,%L)',
    gen_random_uuid(), v_token, 'TRF-36', 'Transfer sent'
  ));

  v_result := public.finalize_order_payment_proof(v_proof1, v_token, ' TRF-36-ONE ', ' First transfer ');
  perform zuta_0036_test.assert(
    v_result ->> 'submitted' = 'true' and v_result ->> 'already_uploaded' = 'false'
    and (select status = 'uploaded' and uploaded_at is not null from public.order_payment_proofs where id = v_proof1)
    and (select status = 'awaiting_confirmation' and reference = 'TRF-36-ONE' from public.order_payments where id = v_payment)
    and (select order_status = 'pending' and payment_status = 'pending_confirmation' from public.orders where id = v_order)
    and (select count(*) = 1 from public.order_payment_events where order_payment_id = v_payment
      and order_payment_proof_id = v_proof1 and previous_status = 'pending' and new_status = 'awaiting_confirmation'
      and actor_type = 'customer' and reference = 'TRF-36-ONE' and note = 'First transfer')
    and (select count(*) = 1 from public.order_status_history where order_id = v_order and status_kind = 'payment'
      and previous_status = 'unpaid' and new_status = 'pending_confirmation' and actor_type = 'customer')
    and (select status = 'completed' from public.vendor_storage_upload_reservations
      where id = (select storage_reservation_id from public.order_payment_proofs where id = v_proof1))
    and exists (select 1 from public.vendor_storage_objects where vendor_id = v_vendor and object_key = v_object_key and size_bytes = 2048),
    'proof finalization atomically completes storage, confirms pending payment state, and audits without changing Order status'
  );

  v_result := public.finalize_order_payment_proof(v_proof1, v_token, 'TRF-36-ONE', 'Duplicate retry');
  perform zuta_0036_test.assert(
    v_result ->> 'already_uploaded' = 'true'
    and (select count(*) = 1 from public.order_payment_events where order_payment_id = v_payment)
    and (select count(*) = 1 from public.vendor_storage_objects where vendor_id = v_vendor and object_key = v_object_key)
    and (select count(*) = 1 from public.order_status_history where order_id = v_order and status_kind = 'payment'
      and new_status = 'pending_confirmation'),
    'repeat proof finalization is idempotent without duplicate audit or storage rows'
  );

  v_proof := public.reserve_order_payment_proof(v_token, '127.0.0.1', 'bank statement.pdf', 'application/pdf', 1024);
  v_proof2 := (v_proof ->> 'proof_id')::uuid;
  perform zuta_0036_test.remember('proof2', v_proof2);
  v_result := public.finalize_order_payment_proof(v_proof2, v_token, 'TRF-36-TWO', 'Corrected transfer');
  update public.order_payment_proofs
  set created_at = now() - interval '3 minutes',
      uploaded_at = now() - interval '2 minutes',
      superseded_at = now() - interval '1 minute'
  where id = v_proof1;
  perform zuta_0036_test.assert(
    v_result ->> 'already_uploaded' = 'false'
    and (select status = 'superseded' and superseded_at is not null from public.order_payment_proofs where id = v_proof1)
    and (select status = 'uploaded' from public.order_payment_proofs where id = v_proof2)
    and (select count(*) = 1 from public.order_payment_proofs where order_payment_id = v_payment and status = 'uploaded')
    and (select count(*) = 2 from public.order_payment_proofs where order_payment_id = v_payment)
    and exists (select 1 from public.vendor_storage_objects where vendor_id = v_vendor
      and object_key = 'payment-proofs/' || zuta_0036_test.id('vendor')::text || '/'
        || zuta_0036_test.id('s1')::text || '/' || v_order::text || '/' || v_payment::text || '/' || v_proof1::text)
    and (select order_status = 'pending' and payment_status = 'pending_confirmation' from public.orders where id = v_order),
    'a replacement proof supersedes the prior upload while retaining its stored object and audit evidence'
  );

  v_proof := public.reserve_order_payment_proof(v_token_cancel, '127.0.0.1', 'cancelled.jpg', 'image/jpeg', 512);
  v_proof_cancel := (v_proof ->> 'proof_id')::uuid;
  perform zuta_0036_test.remember('proof_cancel', v_proof_cancel);
  perform zuta_0036_test.expect_error('cancelling a pending proof rejects an invalid Order token', format(
    'select public.cancel_order_payment_proof(%L,%L)', v_proof_cancel, repeat('0', 64)
  ));
  perform zuta_0036_test.assert(
    public.cancel_order_payment_proof(v_proof_cancel, v_token_cancel),
    'cancelling a pending proof reports success'
  );
  perform zuta_0036_test.assert(
    (select status = 'failed' and uploaded_at is null from public.order_payment_proofs where id = v_proof_cancel),
    'cancelled pending proof is marked failed without an upload timestamp'
  );
  perform zuta_0036_test.assert(
    (select status = 'cancelled' from public.vendor_storage_upload_reservations
      where id = (select storage_reservation_id from public.order_payment_proofs where id = v_proof_cancel)),
    'cancelled pending proof releases its storage reservation'
  );
  perform zuta_0036_test.assert(
    not exists (select 1 from public.vendor_storage_objects where vendor_id = v_vendor
      and object_key = (select object_key from public.order_payment_proofs where id = v_proof_cancel)),
    'cancelled pending proof does not record a stored object'
  );
  perform zuta_0036_test.assert(
    (select order_status = 'pending' and payment_status = 'unpaid' from public.orders where id = v_order_cancel)
    and not exists (select 1 from public.order_payment_events e join public.order_payments p on p.id = e.order_payment_id
      where p.order_id = v_order_cancel),
    'failed R2 uploads leave Order and payment unsubmitted'
  );
  perform zuta_0036_test.assert(
    public.cancel_order_payment_proof(v_proof_cancel, v_token_cancel),
    'cancelling an already failed proof is idempotent'
  );

  v_proof := public.reserve_order_payment_proof(v_token_b, '127.0.0.1', 'other.webp', 'image/webp', 256);
  v_proof_b := (v_proof ->> 'proof_id')::uuid;
  perform zuta_0036_test.remember('proof_b', v_proof_b);
  v_result := public.finalize_order_payment_proof(v_proof_b, v_token_b, 'TRF-B', 'Other vendor transfer');
  perform zuta_0036_test.assert(
    v_result ->> 'submitted' = 'true'
    and (select status = 'uploaded' from public.order_payment_proofs where id = v_proof_b),
    'separate Vendor proof submission is isolated and valid'
  );
end
$$;

set role authenticated;
select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0036_test.id('limited'), 'role', 'authenticated')::text, true);

do $$
declare
  v_s1 uuid := zuta_0036_test.id('s1');
  v_order uuid := zuta_0036_test.id('order_main');
  v_order_b uuid := zuta_0036_test.id('order_b');
  v_proof2 uuid := zuta_0036_test.id('proof2');
  v_proof_b uuid := zuta_0036_test.id('proof_b');
begin
  perform zuta_0036_test.assert(
    (select count(*) = 3 from public.order_payment_proofs)
    and (select count(*) = 0 from public.order_payment_proofs where order_id = v_order_b),
    'orders:manage staff can read their Storefront proof metadata but not another tenant proof'
  );
  perform zuta_0036_test.expect_error('staff without payments:confirm cannot reject a submitted proof', format(
    'select public.reject_order_payment(%L,%L,%L)', v_s1, v_order, 'Not permitted'
  ));
  perform zuta_0036_test.expect_error('authenticated vendors cannot insert proof metadata directly', format(
    'insert into public.order_payment_proofs(vendor_id,storefront_id,order_id,order_payment_id,original_filename,content_type,size_bytes,storage_reservation_id) values(%L,%L,%L,%L,''x.png'',''image/png'',1,%L)',
    zuta_0036_test.id('vendor'), v_s1, v_order,
    (select id from public.order_payments where order_id = v_order and is_current), gen_random_uuid()
  ));
  perform zuta_0036_test.expect_error('authenticated vendors cannot update proof metadata directly', format(
    'update public.order_payment_proofs set status = ''uploaded'' where id = %L', v_proof2
  ));
  perform zuta_0036_test.expect_error('authenticated vendors cannot delete proof metadata directly', format(
    'delete from public.order_payment_proofs where id = %L', v_proof2
  ));
  perform zuta_0036_test.expect_error('authenticated vendors cannot reserve proof storage through the service RPC', format(
    'select public.reserve_order_payment_proof(%L,%L,%L,%L,%s)',
    zuta_0036_test.txt('token_unpaid'), '127.0.0.1', 'x.png', 'image/png', 100
  ));
  perform zuta_0036_test.assert(
    v_proof_b is not null,
    'fixture retains foreign proof id for cross-tenant checks'
  );
end
$$;

select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0036_test.id('outsider'), 'role', 'authenticated')::text, true);

do $$
begin
  perform zuta_0036_test.assert(
    (select count(*) = 0 from public.order_payment_proofs),
    'an unrelated authenticated user sees no proof metadata'
  );
end
$$;

select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0036_test.id('manager'), 'role', 'authenticated')::text, true);

do $$
declare
  v_s1 uuid := zuta_0036_test.id('s1');
  v_sb uuid := zuta_0036_test.id('sb');
  v_order uuid := zuta_0036_test.id('order_main');
  v_order_cancel uuid := zuta_0036_test.id('order_cancel');
  v_order_b uuid := zuta_0036_test.id('order_b');
  v_token text := zuta_0036_test.txt('token_main');
  v_proof2 uuid := zuta_0036_test.id('proof2');
  v_result jsonb;
begin
  perform zuta_0036_test.expect_error('rejection requires a non-empty reason', format(
    'select public.reject_order_payment(%L,%L,%L)', v_s1, v_order, '   '
  ));
  perform zuta_0036_test.expect_error('rejection rejects a mismatched Storefront', format(
    'select public.reject_order_payment(%L,%L,%L)', v_sb, v_order, 'Wrong storefront'
  ));
  perform zuta_0036_test.expect_error('manager cannot reject another Vendor Order', format(
    'select public.reject_order_payment(%L,%L,%L)', v_sb, v_order_b, 'Cross tenant'
  ));
  perform zuta_0036_test.expect_error('payment not awaiting confirmation cannot be rejected', format(
    'select public.reject_order_payment(%L,%L,%L)', v_s1, v_order_cancel, 'No proof submitted'
  ));

  v_result := public.reject_order_payment(v_s1, v_order, ' Transfer not seen in bank statement ');
  perform zuta_0036_test.assert(
    v_result ->> 'rejected' = 'true' and v_result ->> 'payment_status' = 'unpaid'
    and v_result ->> 'order_status' = 'pending' and v_result ->> 'proof_id' = v_proof2::text,
    'authorized rejection returns the latest proof and resets payment state without changing Order status'
  );
  perform zuta_0036_test.assert(
    (select status = 'rejected' and rejected_at is not null and rejected_by_user_id = zuta_0036_test.id('manager')
      and rejection_reason = 'Transfer not seen in bank statement' and superseded_at is null
      from public.order_payment_proofs where id = v_proof2)
    and (select status = 'pending' from public.order_payments where order_id = v_order and is_current)
    and (select order_status = 'pending' and payment_status = 'unpaid' from public.orders where id = v_order),
    'authorized rejection marks only the latest proof rejected and resets the payment attempt'
  );
  perform zuta_0036_test.assert(
    (select count(*) = 1 from public.order_payment_events where order_payment_id = (
        select id from public.order_payments where order_id = v_order and is_current)
      and order_payment_proof_id = v_proof2 and previous_status = 'awaiting_confirmation' and new_status = 'pending'
      and actor_type = 'vendor' and actor_user_id = zuta_0036_test.id('manager')
      and note = 'Transfer not seen in bank statement')
    and (select count(*) = 1 from public.order_status_history where order_id = v_order and status_kind = 'payment'
      and previous_status = 'pending_confirmation' and new_status = 'unpaid' and actor_type = 'vendor'
      and actor_user_id = zuta_0036_test.id('manager') and reason = 'Transfer not seen in bank statement'),
    'authorized rejection audits the reason against the proof, payment, and Order history'
  );
  perform zuta_0036_test.assert(
    public.get_public_order(v_token) ->> 'payment_status' = 'unpaid'
    and public.get_public_order(v_token) ->> 'order_status' = 'pending'
    and public.get_public_order(v_token) ->> 'payment_proof_status' = 'rejected'
    and public.get_public_order(v_token) ->> 'payment_rejection_reason' = 'Transfer not seen in bank statement',
    'public Order projection exposes the rejected proof status and reason'
  );

  perform zuta_0036_test.expect_error('a rejected payment awaiting a fresh proof cannot be rejected again', format(
    'select public.reject_order_payment(%L,%L,%L)', v_s1, v_order, 'Second rejection attempt'
  ));
end
$$;

select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0036_test.id('owner_b'), 'role', 'authenticated')::text, true);

do $$
begin
  perform zuta_0036_test.assert(
    (select count(*) = 1 from public.order_payment_proofs where order_id = zuta_0036_test.id('order_b')),
    'other Vendor owner sees their own proof metadata only'
  );
end
$$;

set role service_role;
select set_config('request.jwt.claims', jsonb_build_object('role', 'service_role')::text, true);

do $$
declare
  v_vendor uuid := zuta_0036_test.id('vendor');
  v_s1 uuid := zuta_0036_test.id('s1');
  v_order uuid := zuta_0036_test.id('order_main');
  v_token text := zuta_0036_test.txt('token_main');
  v_proof1 uuid := zuta_0036_test.id('proof1');
  v_proof2 uuid := zuta_0036_test.id('proof2');
  v_proof_cancel uuid := zuta_0036_test.id('proof_cancel');
  v_proof_b uuid := zuta_0036_test.id('proof_b');
  v_payment uuid;
  v_proof jsonb;
  v_proof3 uuid;
  v_result jsonb;
begin
  select id into v_payment from public.order_payments where order_id = v_order and is_current;
  perform zuta_0036_test.expect_error('proof metadata cannot be reassigned to another payment attempt', format(
    'update public.order_payment_proofs set order_payment_id = %L where id = %L',
    (select id from public.order_payments where order_id = zuta_0036_test.id('order_cancel') and is_current), v_proof1
  ));
  perform zuta_0036_test.expect_error('audit events cannot reference a proof from another payment attempt', format(
    'insert into public.order_payment_events(vendor_id,storefront_id,order_id,order_payment_id,order_payment_proof_id,previous_status,new_status,actor_type) values(%L,%L,%L,%L,%L,''pending'',''awaiting_confirmation'',''customer'')',
    v_vendor, v_s1, v_order, v_payment, v_proof_b
  ));
  perform zuta_0036_test.assert(
    (select status = 'superseded' from public.order_payment_proofs where id = v_proof1)
    and (select status = 'rejected' from public.order_payment_proofs where id = v_proof2)
    and (select status = 'failed' from public.order_payment_proofs where id = v_proof_cancel),
    'rejection and failed uploads preserve prior proof audit states'
  );

  v_proof := public.reserve_order_payment_proof(v_token, '127.0.0.1', 'retry.png', 'image/png', 128);
  v_proof3 := (v_proof ->> 'proof_id')::uuid;
  perform zuta_0036_test.remember('proof3', v_proof3);
  v_result := public.finalize_order_payment_proof(v_proof3, v_token, 'TRF-36-RETRY', 'Retry transfer');
  perform zuta_0036_test.assert(
    v_result ->> 'submitted' = 'true'
    and (select status = 'uploaded' from public.order_payment_proofs where id = v_proof3)
    and (select status = 'rejected' from public.order_payment_proofs where id = v_proof2)
    and (select order_status = 'pending' and payment_status = 'pending_confirmation' from public.orders where id = v_order)
    and (select status = 'awaiting_confirmation' and reference = 'TRF-36-RETRY' from public.order_payments where id = v_payment),
    'a customer can upload a fresh proof after rejection without clearing rejection history'
  );
end
$$;

set role authenticated;
select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0036_test.id('manager'), 'role', 'authenticated')::text, true);

do $$
declare
  v_s1 uuid := zuta_0036_test.id('s1');
  v_order uuid := zuta_0036_test.id('order_main');
  v_proof3 uuid := zuta_0036_test.id('proof3');
  v_result jsonb;
begin
  v_result := public.confirm_order_payment(v_s1, v_order, 'TRF-36-CONFIRMED', 'Bank credit verified');
  perform zuta_0036_test.assert(
    v_result ->> 'order_status' = 'pending' and v_result ->> 'payment_status' = 'paid'
    and (select order_status = 'pending' and payment_status = 'paid' and paid_at is not null from public.orders where id = v_order)
    and (select status = 'confirmed' and reference = 'TRF-36-CONFIRMED' from public.order_payments where order_id = v_order and is_current)
    and (select status = 'uploaded' from public.order_payment_proofs where id = v_proof3)
    and (select count(*) = 1 from public.receipts where order_id = v_order),
    'payment confirmation requires no Order status change and retains the uploaded proof'
  );
  perform zuta_0036_test.expect_error('paid Order proof submission cannot be rejected', format(
    'select public.reject_order_payment(%L,%L,%L)', v_s1, v_order, 'Too late'
  ));
end
$$;

set role service_role;
select set_config('request.jwt.claims', jsonb_build_object('role', 'service_role')::text, true);

do $$
declare
  v_order uuid := zuta_0036_test.id('order_main');
  v_token text := zuta_0036_test.txt('token_main');
begin
  perform zuta_0036_test.expect_error('paid Order cannot accept another proof reservation', format(
    'select public.reserve_order_payment_proof(%L,%L,%L,%L,%s)',
    v_token, '127.0.0.1', 'late.png', 'image/png', 100
  ));
  perform zuta_0036_test.assert(
    (select order_status = 'pending' and payment_status = 'paid' from public.orders where id = v_order)
    and not exists (select 1 from public.order_payment_proofs where order_id = v_order and status = 'pending'),
    'final paid Order state remains unchanged after blocked late proof upload'
  );
end
$$;

rollback;
