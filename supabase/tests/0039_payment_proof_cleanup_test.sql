\set ON_ERROR_STOP on
begin;

create schema zuta_0039_test;
create table zuta_0039_test.ids(k text primary key, v uuid not null);
create table zuta_0039_test.texts(k text primary key, v text not null);
create function zuta_0039_test.id(p_key text) returns uuid language sql stable as $$
  select v from zuta_0039_test.ids where k = p_key
$$;
create function zuta_0039_test.txt(p_key text) returns text language sql stable as $$
  select v from zuta_0039_test.texts where k = p_key
$$;
create function zuta_0039_test.remember(p_key text, p_value uuid) returns void language sql security definer set search_path = '' as $$
  insert into zuta_0039_test.ids(k, v) values(p_key, p_value)
  on conflict(k) do update set v = excluded.v
$$;
create function zuta_0039_test.remember_text(p_key text, p_value text) returns void language sql security definer set search_path = '' as $$
  insert into zuta_0039_test.texts(k, v) values(p_key, p_value)
  on conflict(k) do update set v = excluded.v
$$;
create function zuta_0039_test.assert(p_ok boolean, p_label text) returns void language plpgsql as $$
begin
  if p_ok then
    raise notice 'PASS: %', p_label;
  else
    raise exception 'FAIL: %', p_label using errcode = 'P0001';
  end if;
end;
$$;
create function zuta_0039_test.expect_error(p_label text, p_sql text) returns void language plpgsql as $$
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
grant usage on schema zuta_0039_test to authenticated, anon, service_role;
grant select on zuta_0039_test.ids, zuta_0039_test.texts to authenticated, anon, service_role;
grant execute on function zuta_0039_test.id(text), zuta_0039_test.txt(text),
  zuta_0039_test.remember(text, uuid), zuta_0039_test.remember_text(text, text),
  zuta_0039_test.assert(boolean, text), zuta_0039_test.expect_error(text, text)
  to authenticated, anon, service_role;

select zuta_0039_test.assert(
  (select relrowsecurity from pg_class where oid = 'public.payment_proof_cleanup_outbox'::regclass)
  and not exists (
    select 1 from pg_policy where polrelid = 'public.payment_proof_cleanup_outbox'::regclass
  )
  and has_table_privilege('service_role', 'public.payment_proof_cleanup_outbox', 'SELECT')
  and not has_table_privilege('service_role', 'public.payment_proof_cleanup_outbox', 'INSERT')
  and not has_table_privilege('service_role', 'public.payment_proof_cleanup_outbox', 'UPDATE')
  and not has_table_privilege('service_role', 'public.payment_proof_cleanup_outbox', 'DELETE')
  and not has_table_privilege('authenticated', 'public.payment_proof_cleanup_outbox', 'SELECT')
  and not has_table_privilege('anon', 'public.payment_proof_cleanup_outbox', 'SELECT'),
  'cleanup outbox is RLS-protected with service-role read only access and no browser grants'
);
select zuta_0039_test.assert(
  has_function_privilege('service_role', 'public.process_stale_payment_proof_cleanup(integer,integer,boolean)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.process_unreferenced_payment_proof_cleanup(text[],timestamptz[],integer,boolean)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.claim_payment_proof_cleanup(integer,integer)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.recheck_payment_proof_cleanup(uuid,uuid)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.complete_payment_proof_cleanup(uuid,uuid)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.fail_payment_proof_cleanup(uuid,uuid,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.process_stale_payment_proof_cleanup(integer,integer,boolean)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.process_unreferenced_payment_proof_cleanup(text[],timestamptz[],integer,boolean)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.claim_payment_proof_cleanup(integer,integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.recheck_payment_proof_cleanup(uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.complete_payment_proof_cleanup(uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.fail_payment_proof_cleanup(uuid,uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.claim_payment_proof_cleanup(integer,integer)', 'EXECUTE')
  and not has_function_privilege('service_role', 'app_private.payment_proof_object_is_referenced(text)', 'EXECUTE'),
  'cleanup RPCs are service-role only and the reference helper stays private'
);

do $$
declare
  v_owner uuid := gen_random_uuid();
  v_manager uuid := gen_random_uuid();
  v_vendor uuid := gen_random_uuid();
  v_storefront uuid := gen_random_uuid();
  v_product uuid := gen_random_uuid();
  v_variant uuid := gen_random_uuid();
  v_method uuid := gen_random_uuid();
  v_suffix text := substr(gen_random_uuid()::text, 1, 8);
begin
  perform set_config('request.jwt.claims', '{}', true);
  perform set_config('request.jwt.claim.sub', '', true);
  insert into auth.users(instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
  values
    ('00000000-0000-0000-0000-000000000000', v_owner, 'authenticated', 'authenticated',
      'm39-owner-' || v_owner || '@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_manager, 'authenticated', 'authenticated',
      'm39-manager-' || v_manager || '@example.test', '', now(), '{}', '{}', now(), now());
  insert into public.vendors(id, owner_user_id, business_name, status)
  values (v_vendor, v_owner, '0039 Cleanup Vendor ' || v_suffix, 'active');
  insert into public.vendor_members(vendor_id, user_id, role, status, permissions)
  values (v_vendor, v_manager, 'manager', 'active',
    '{"orders:manage":true,"payments:confirm":true,"payment_methods:manage":true,"documents:manage":true}');
  insert into public.storefronts(id, vendor_id, slug, display_name, status, deleted_at)
  values (v_storefront, v_vendor, 'm39-s-' || v_suffix, '0039 Cleanup Storefront', 'published', null);
  insert into public.storefront_members(vendor_id, storefront_id, user_id, status)
  values (v_vendor, v_storefront, v_manager, 'active');
  insert into public.storefront_settings(vendor_id, storefront_id, delivery_enabled, pickup_enabled,
    flat_delivery_fee_kobo, free_delivery_threshold_kobo, reservation_expiry_minutes)
  values (v_vendor, v_storefront, true, true, 0, null, 60);
  insert into public.vendor_settings(vendor_id, delivery_enabled, pickup_enabled,
    flat_delivery_fee_kobo, free_delivery_threshold_kobo, reservation_expiry_minutes)
  values (v_vendor, true, true, 0, null, 60);
  insert into public.products(id, vendor_id, storefront_id, name, slug, product_type, status, visibility)
  values (v_product, v_vendor, v_storefront, '0039 Cleanup Product', 'm39-p-' || v_suffix,
    'simple', 'published', 'public');
  insert into public.product_variants(id, vendor_id, storefront_id, product_id, name, sku,
    price_kobo, is_default, variant_key, is_active)
  values (v_variant, v_vendor, v_storefront, v_product, 'Default', 'M39-V-' || v_suffix,
    1500, true, '__default__', true);
  update public.inventory_items set quantity_on_hand = 50, quantity_reserved = 0 where variant_id = v_variant;
  insert into public.vendor_payment_methods(id, vendor_id, storefront_id, method_type, label, instructions,
    public_config, is_active, allow_unpaid_fulfillment)
  values (v_method, v_vendor, v_storefront, 'bank_transfer', 'Cleanup Bank Transfer', 'Use the shown account',
    '{"bank_name":"Cleanup Bank","account_name":"Cleanup Vendor","account_number":"0123456789"}'::jsonb, true, false);
  insert into zuta_0039_test.ids(k, v) values
    ('owner', v_owner), ('manager', v_manager), ('vendor', v_vendor), ('storefront', v_storefront),
    ('product', v_product), ('variant', v_variant), ('method', v_method);
end
$$;

set role authenticated;
select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0039_test.id('manager'), 'role', 'authenticated')::text, true);

do $$
declare
  v_result jsonb;
  v_order uuid;
  v_payment uuid;
begin
  v_result := public.create_vendor_order(
    zuta_0039_test.id('storefront'), 'manual',
    '{"name":"Cleanup Customer","phone":"08030003901"}'::jsonb,
    '{"method":"pickup"}'::jsonb,
    zuta_0039_test.id('method'),
    jsonb_build_array(jsonb_build_object(
      'product_id', zuta_0039_test.id('product'),
      'variant_id', zuta_0039_test.id('variant'),
      'quantity', 1
    )),
    'm39-order-' || gen_random_uuid()::text,
    zuta_0039_test.id('vendor')
  );
  v_order := (v_result ->> 'order_id')::uuid;
  select id into v_payment from public.order_payments where order_id = v_order and is_current;
  perform zuta_0039_test.remember('order', v_order);
  perform zuta_0039_test.remember('payment', v_payment);
  perform zuta_0039_test.remember_text('token', v_result ->> 'order_access_token');
end
$$;

set role service_role;
select set_config('request.jwt.claims', jsonb_build_object('role', 'service_role')::text, true);

do $$
declare
  v_token text := zuta_0039_test.txt('token');
  v_order uuid := zuta_0039_test.id('order');
  v_payment uuid := zuta_0039_test.id('payment');
  v_vendor uuid := zuta_0039_test.id('vendor');
  v_storefront uuid := zuta_0039_test.id('storefront');
  v_proof jsonb;
  v_proof_id uuid;
  v_res uuid;
  v_key text;
  v_reservation uuid;
  v_pending_old uuid;
  v_failed_old uuid;
  v_pending_recent uuid;
  v_pending_race uuid;
  v_uploaded uuid;
  v_superseded uuid;
  v_unreferenced_old text;
  v_unreferenced_recent text;
  v_dummy uuid := gen_random_uuid();
begin
  v_proof := public.reserve_order_payment_proof(v_token, '127.0.0.1', 'pending-old.png', 'image/png', 100);
  v_pending_old := (v_proof ->> 'proof_id')::uuid;
  perform zuta_0039_test.remember('proof_pending_old', v_pending_old);
  perform zuta_0039_test.remember_text('key_pending_old', v_proof ->> 'object_key');

  v_proof := public.reserve_order_payment_proof(v_token, '127.0.0.1', 'failed-old.png', 'image/png', 100);
  v_failed_old := (v_proof ->> 'proof_id')::uuid;
  if not public.cancel_order_payment_proof(v_failed_old, v_token) then
    raise exception 'Could not mark failed proof';
  end if;
  perform zuta_0039_test.remember('proof_failed_old', v_failed_old);
  perform zuta_0039_test.remember_text('key_failed_old', v_proof ->> 'object_key');

  v_proof := public.reserve_order_payment_proof(v_token, '127.0.0.1', 'pending-recent.png', 'image/png', 100);
  v_pending_recent := (v_proof ->> 'proof_id')::uuid;
  perform zuta_0039_test.remember('proof_pending_recent', v_pending_recent);
  perform zuta_0039_test.remember_text('key_pending_recent', v_proof ->> 'object_key');

  v_proof := public.reserve_order_payment_proof(v_token, '127.0.0.1', 'pending-race.png', 'image/png', 100);
  v_pending_race := (v_proof ->> 'proof_id')::uuid;
  select storage_reservation_id into v_reservation from public.order_payment_proofs where id = v_pending_race;
  perform zuta_0039_test.remember('proof_pending_race', v_pending_race);
  perform zuta_0039_test.remember('reservation_race', v_reservation);
  perform zuta_0039_test.remember_text('key_pending_race', v_proof ->> 'object_key');

  v_proof := public.reserve_order_payment_proof(v_token, '127.0.0.1', 'uploaded-old.png', 'image/png', 100);
  v_uploaded := (v_proof ->> 'proof_id')::uuid;
  perform public.finalize_order_payment_proof(v_uploaded, v_token, 'REF-UPLOAD', null);
  perform zuta_0039_test.remember('proof_uploaded', v_uploaded);
  perform zuta_0039_test.remember_text('key_uploaded', v_proof ->> 'object_key');

  v_proof := public.reserve_order_payment_proof(v_token, '127.0.0.1', 'superseded-old.png', 'image/png', 100);
  v_superseded := (v_proof ->> 'proof_id')::uuid;
  perform public.finalize_order_payment_proof(v_superseded, v_token, 'REF-SUPERSEDED', null);
  perform zuta_0039_test.remember('proof_superseded', v_superseded);
  perform zuta_0039_test.remember_text('key_superseded', v_proof ->> 'object_key');

  v_proof := public.reserve_order_payment_proof(v_token, '127.0.0.1', 'current.png', 'image/png', 100);
  v_uploaded := (v_proof ->> 'proof_id')::uuid;
  perform public.finalize_order_payment_proof(v_uploaded, v_token, 'REF-CURRENT', null);
  perform zuta_0039_test.remember('proof_current', v_uploaded);
  perform zuta_0039_test.remember_text('key_current', v_proof ->> 'object_key');

  v_unreferenced_old := 'payment-proofs/' || v_vendor || '/' || v_storefront || '/' || v_order
    || '/' || v_payment || '/' || v_dummy;
  v_unreferenced_recent := 'payment-proofs/' || v_vendor || '/' || v_storefront || '/' || v_order
    || '/' || v_payment || '/' || gen_random_uuid();
  perform zuta_0039_test.remember_text('key_unreferenced_old', v_unreferenced_old);
  perform zuta_0039_test.remember_text('key_unreferenced_recent', v_unreferenced_recent);
end
$$;

reset role;
select set_config('request.jwt.claims', '{}', true);

do $$
declare
  v_pending_old uuid := zuta_0039_test.id('proof_pending_old');
  v_failed_old uuid := zuta_0039_test.id('proof_failed_old');
  v_pending_recent uuid := zuta_0039_test.id('proof_pending_recent');
  v_pending_race uuid := zuta_0039_test.id('proof_pending_race');
  v_uploaded uuid := zuta_0039_test.id('proof_uploaded');
  v_superseded uuid := zuta_0039_test.id('proof_superseded');
  v_current uuid := zuta_0039_test.id('proof_current');
begin
  update public.order_payment_proofs set created_at = now() - interval '8 days', updated_at = now() - interval '8 days'
  where id in (v_pending_old, v_failed_old, v_pending_race, v_uploaded, v_superseded);
  update public.order_payment_proofs set created_at = now() - interval '2 days', updated_at = now() - interval '2 days'
  where id = v_pending_recent;
  update public.order_payment_proofs set created_at = now() - interval '9 days', updated_at = now() - interval '9 days'
  where id = v_current;

  update public.vendor_storage_upload_reservations
  set expires_at = now() - interval '7 days'
  where id in (
    select storage_reservation_id from public.order_payment_proofs
    where id in (v_pending_old, v_pending_recent, v_pending_race)
  );

  update public.vendor_storage_upload_reservations
  set expires_at = now() - interval '1 day'
  where id in (
    select storage_reservation_id from public.order_payment_proofs where id = v_pending_recent
  );

  update public.order_payment_proofs
  set status = 'rejected', superseded_at = null, rejected_at = now() - interval '8 days',
      rejected_by_user_id = zuta_0039_test.id('manager'), rejection_reason = 'Cleanup test rejection',
      updated_at = now() - interval '8 days'
  where id = v_superseded;
end
$$;

set role service_role;
select set_config('request.jwt.claims', jsonb_build_object('role', 'service_role')::text, true);

do $$
declare
  v_dry jsonb;
  v_result jsonb;
  v_key_pending text := zuta_0039_test.txt('key_pending_old');
  v_key_failed text := zuta_0039_test.txt('key_failed_old');
  v_key_race text := zuta_0039_test.txt('key_pending_race');
  v_key_unref text := zuta_0039_test.txt('key_unreferenced_old');
  v_key_protected text := zuta_0039_test.txt('key_current');
  v_outbox_count integer;
  v_pending_old uuid := zuta_0039_test.id('proof_pending_old');
  v_failed_old uuid := zuta_0039_test.id('proof_failed_old');
  v_race uuid := zuta_0039_test.id('proof_pending_race');
  v_unref_outbox uuid;
  v_unref_token uuid;
  v_pending_outbox uuid;
  v_pending_token uuid;
  v_failed_outbox uuid;
  v_failed_token uuid;
  v_race_outbox uuid;
  v_race_token uuid;
  v_row record;
begin
  v_dry := public.process_stale_payment_proof_cleanup(168, 100, true);
  perform zuta_0039_test.assert(
    (v_dry ->> 'dry_run')::boolean
    and (v_dry ->> 'count')::integer = 3
    and (v_dry::text like '%' || v_key_pending || '%')
    and (v_dry::text like '%' || v_key_failed || '%')
    and (v_dry::text like '%' || v_key_race || '%')
    and (v_dry::text not like '%' || v_key_protected || '%')
    and (select count(*) = 0 from public.payment_proof_cleanup_outbox),
    'stale dry-run reports only old pending/failed proofs and writes no outbox rows'
  );
  perform zuta_0039_test.assert(
    v_dry::text not like '%' || zuta_0039_test.txt('key_pending_recent') || '%'
    and v_dry::text not like '%' || zuta_0039_test.txt('key_uploaded') || '%'
    and v_dry::text not like '%' || zuta_0039_test.txt('key_superseded') || '%',
    'stale dry-run excludes recent, uploaded, and rejected proofs'
  );

  perform zuta_0039_test.expect_error('cleanup rejects retention below 24 hours', 'select public.process_stale_payment_proof_cleanup(23, 10, true)');
  perform zuta_0039_test.expect_error('cleanup rejects retention above 90 days', 'select public.process_stale_payment_proof_cleanup(2161, 10, true)');
  perform zuta_0039_test.expect_error('cleanup rejects non-positive limit', 'select public.process_stale_payment_proof_cleanup(168, 0, true)');
  perform zuta_0039_test.expect_error('cleanup rejects malformed unreferenced keys', format(
    'select public.process_unreferenced_payment_proof_cleanup(array[%L], array[now() - interval ''8 days''], 168, true)',
    '../payment-proofs/not-a-key'
  ));
  perform zuta_0039_test.expect_error('cleanup rejects recent unreferenced objects', format(
    'select public.process_unreferenced_payment_proof_cleanup(array[%L], array[now() - interval ''1 hour''], 168, true)',
    zuta_0039_test.txt('key_unreferenced_recent')
  ));
  perform zuta_0039_test.expect_error('cleanup rejects mismatched unreferenced arrays', format(
    'select public.process_unreferenced_payment_proof_cleanup(array[%L, %L], array[now() - interval ''8 days''], 168, true)',
    v_key_unref, v_key_unref
  ));

  v_result := public.process_stale_payment_proof_cleanup(168, 100, false);
  perform zuta_0039_test.assert(
    not (v_result ->> 'dry_run')::boolean and (v_result ->> 'enqueued')::integer = 3
    and (select count(*) = 3 from public.payment_proof_cleanup_outbox where status = 'queued')
    and (select count(*) = 1 from public.payment_proof_cleanup_outbox
      where proof_id = v_pending_old and reason = 'expired_pending_upload')
    and (select count(*) = 1 from public.payment_proof_cleanup_outbox
      where proof_id = v_failed_old and reason = 'failed_upload')
    and (select bool_and(eligible_after <= now() and attempt_count = 0)
      from public.payment_proof_cleanup_outbox where proof_id in (v_pending_old, v_failed_old, v_race)),
    'stale apply enqueues old pending and failed proofs with their proof metadata'
  );
  v_result := public.process_stale_payment_proof_cleanup(168, 100, false);
  perform zuta_0039_test.assert(
    (v_result ->> 'enqueued')::integer = 0
    and (select count(*) = 3 from public.payment_proof_cleanup_outbox),
    'stale apply is idempotent for existing outbox keys'
  );

  v_result := public.process_unreferenced_payment_proof_cleanup(
    array[v_key_unref, v_key_protected, v_key_pending],
    array[now() - interval '8 days', now() - interval '8 days', now() - interval '8 days'],
    168, true
  );
  perform zuta_0039_test.assert(
    (v_result ->> 'dry_run')::boolean
    and (v_result ->> 'count')::integer = 1
    and v_result::text like '%' || v_key_unref || '%'
    and v_result::text not like '%' || v_key_protected || '%'
    and v_result::text not like '%' || v_key_pending || '%'
    and (select count(*) = 3 from public.payment_proof_cleanup_outbox),
    'unreferenced dry-run skips proof, reservation, and storage-object references'
  );

  v_result := public.process_unreferenced_payment_proof_cleanup(
    array[v_key_unref, v_key_protected, v_key_pending],
    array[now() - interval '8 days', now() - interval '8 days', now() - interval '8 days'],
    168, false
  );
  perform zuta_0039_test.assert(
    not (v_result ->> 'dry_run')::boolean and (v_result ->> 'enqueued')::integer = 1
    and (select count(*) = 4 from public.payment_proof_cleanup_outbox)
    and (select count(*) = 1 from public.payment_proof_cleanup_outbox
      where object_key = v_key_unref and proof_id is null and reason = 'unreferenced_object'),
    'unreferenced apply enqueues only truly unreferenced old objects'
  );
  v_result := public.process_unreferenced_payment_proof_cleanup(
    array[v_key_unref], array[now() - interval '8 days'], 168, false
  );
  perform zuta_0039_test.assert((v_result ->> 'enqueued')::integer = 0,
    'unreferenced apply is idempotent for existing outbox keys');

  for v_row in select * from public.claim_payment_proof_cleanup(10, 300) loop
    if v_row.reason = 'unreferenced_object' then
      v_unref_outbox := v_row.outbox_id;
      v_unref_token := v_row.claim_token;
    elsif v_row.proof_id = v_pending_old then
      v_pending_outbox := v_row.outbox_id;
      v_pending_token := v_row.claim_token;
    elsif v_row.proof_id = v_failed_old then
      v_failed_outbox := v_row.outbox_id;
      v_failed_token := v_row.claim_token;
    elsif v_row.proof_id = v_race then
      v_race_outbox := v_row.outbox_id;
      v_race_token := v_row.claim_token;
    end if;
  end loop;
  perform zuta_0039_test.assert(
    v_unref_outbox is not null and v_pending_outbox is not null
    and v_failed_outbox is not null and v_race_outbox is not null
    and (select count(*) = 4 from public.payment_proof_cleanup_outbox
      where status = 'claimed' and attempt_count = 1 and claim_token is not null),
    'claim returns leased jobs with unique tokens and increments attempts'
  );
  perform zuta_0039_test.assert(
    (select count(*) = 0 from public.claim_payment_proof_cleanup(10, 300)),
    'claimed jobs cannot be claimed again while their lease is active'
  );
  perform zuta_0039_test.expect_error('recheck rejects the wrong claim token', format(
    'select public.recheck_payment_proof_cleanup(%L, %L)',
    v_unref_outbox, gen_random_uuid()
  ));
  perform zuta_0039_test.expect_error('claim rejects an invalid lease', 'select public.claim_payment_proof_cleanup(1, 10)');

  perform zuta_0039_test.remember('claim_unref', v_unref_outbox);
  perform zuta_0039_test.remember('token_unref', v_unref_token);
  perform zuta_0039_test.remember('claim_pending', v_pending_outbox);
  perform zuta_0039_test.remember('token_pending', v_pending_token);
  perform zuta_0039_test.remember('claim_failed', v_failed_outbox);
  perform zuta_0039_test.remember('token_failed', v_failed_token);
  perform zuta_0039_test.remember('claim_race', v_race_outbox);
  perform zuta_0039_test.remember('token_race', v_race_token);
end
$$;

reset role;
select set_config('request.jwt.claims', '{}', true);

do $$
declare
  v_race uuid := zuta_0039_test.id('proof_pending_race');
  v_res uuid := zuta_0039_test.id('reservation_race');
  v_race_key text := zuta_0039_test.txt('key_pending_race');
  v_result jsonb;
  v_done boolean;
  v_repeat boolean;
  v_failed boolean;
  v_claim_count integer;
begin
  update public.vendor_storage_upload_reservations
  set expires_at = now() + interval '1 hour'
  where id = v_res;

  set local role service_role;
  perform set_config('request.jwt.claims', jsonb_build_object('role', 'service_role')::text, true);

  v_result := public.finalize_order_payment_proof(
    v_race, zuta_0039_test.txt('token'), 'RACE-FINALIZE', null
  );
  if coalesce((v_result ->> 'submitted')::boolean, false) is not true then
    raise exception 'Could not finalize race proof';
  end if;

  v_result := public.recheck_payment_proof_cleanup(
    zuta_0039_test.id('claim_race'), zuta_0039_test.id('token_race')
  );
  perform zuta_0039_test.assert(
    (v_result ->> 'eligible')::boolean is false
    and (v_result ->> 'skipped')::boolean is true
    and (select status = 'uploaded' from public.order_payment_proofs where id = v_race)
    and (select status = 'completed' from public.vendor_storage_upload_reservations where id = v_res)
    and exists (select 1 from public.vendor_storage_objects where object_key = v_race_key)
    and (select status = 'skipped' from public.payment_proof_cleanup_outbox
      where id = zuta_0039_test.id('claim_race')),
    'recheck skips a proof that became uploaded/completed instead of deleting it'
  );

  v_result := public.recheck_payment_proof_cleanup(
    zuta_0039_test.id('claim_pending'), zuta_0039_test.id('token_pending')
  );
  perform zuta_0039_test.assert(
    (v_result ->> 'eligible')::boolean is true
    and (select status = 'failed' from public.order_payment_proofs where id = zuta_0039_test.id('proof_pending_old'))
    and (select status = 'cancelled' from public.vendor_storage_upload_reservations
      where id = (select storage_reservation_id from public.order_payment_proofs
        where id = zuta_0039_test.id('proof_pending_old'))),
    'recheck invalidates an expired pending proof before its object can be deleted'
  );

  v_result := public.recheck_payment_proof_cleanup(
    zuta_0039_test.id('claim_failed'), zuta_0039_test.id('token_failed')
  );
  perform zuta_0039_test.assert((v_result ->> 'eligible')::boolean is true,
    'recheck allows a stale failed proof whose reservation is already cancelled');

  v_result := public.recheck_payment_proof_cleanup(
    zuta_0039_test.id('claim_unref'), zuta_0039_test.id('token_unref')
  );
  perform zuta_0039_test.assert(
    (v_result ->> 'eligible')::boolean is true
    and (v_result ->> 'object_key') = zuta_0039_test.txt('key_unreferenced_old'),
    'recheck allows an unreferenced old R2 object'
  );

  v_done := public.complete_payment_proof_cleanup(
    zuta_0039_test.id('claim_unref'), zuta_0039_test.id('token_unref')
  );
  v_repeat := public.complete_payment_proof_cleanup(
    zuta_0039_test.id('claim_unref'), zuta_0039_test.id('token_unref')
  );
  perform zuta_0039_test.assert(
    v_done and not v_repeat
    and (select status = 'deleted' and completed_at is not null and claim_token is null
      from public.payment_proof_cleanup_outbox where id = zuta_0039_test.id('claim_unref')),
    'completion marks deleted once and is idempotent without touching proof metadata'
  );

  perform zuta_0039_test.assert(
    public.complete_payment_proof_cleanup(
      zuta_0039_test.id('claim_pending'), zuta_0039_test.id('token_pending')
    )
    and exists (select 1 from public.order_payment_proofs where id = zuta_0039_test.id('proof_pending_old')),
    'completing pending cleanup removes only the outbox job, preserving proof history'
  );

  v_failed := public.fail_payment_proof_cleanup(
    zuta_0039_test.id('claim_failed'),
    zuta_0039_test.id('token_failed'),
    repeat('r2-failure-', 80)
  );
  select count(*) into v_claim_count from public.claim_payment_proof_cleanup(10, 300);
  perform zuta_0039_test.assert(
    v_failed
    and (select status = 'failed' and claim_token is null and available_at > now()
      and char_length(last_error) = 500
      from public.payment_proof_cleanup_outbox where id = zuta_0039_test.id('claim_failed'))
    and v_claim_count = 0,
    'failed deletes are retryable only after the backoff window and errors are bounded'
  );

  reset role;
  update public.payment_proof_cleanup_outbox
  set available_at = now() - interval '1 second'
  where id = zuta_0039_test.id('claim_failed');
end
$$;

do $$
declare
  v_row record;
  v_old_token uuid := zuta_0039_test.id('token_failed');
  v_order uuid := zuta_0039_test.id('order');
  v_payment uuid := zuta_0039_test.id('payment');
  v_uploaded uuid := zuta_0039_test.id('proof_current');
  v_stale_done boolean;
  v_retry_done boolean;
begin
  set local role service_role;
  perform set_config('request.jwt.claims', jsonb_build_object('role', 'service_role')::text, true);

  select * into v_row from public.claim_payment_proof_cleanup(10, 300);
  perform zuta_0039_test.assert(
    v_row.outbox_id = zuta_0039_test.id('claim_failed')
    and v_row.attempt_count = 2
    and v_row.claim_token <> v_old_token,
    'retry claims the failed outbox row again with a new token'
  );
  v_stale_done := public.complete_payment_proof_cleanup(v_row.outbox_id, v_old_token);
  v_retry_done := public.complete_payment_proof_cleanup(v_row.outbox_id, v_row.claim_token);
  perform zuta_0039_test.assert(
    not v_stale_done
    and v_retry_done
    and (select status = 'deleted' from public.payment_proof_cleanup_outbox where id = v_row.outbox_id)
    and exists (select 1 from public.orders where id = v_order)
    and exists (select 1 from public.order_payments where id = v_payment)
    and exists (select 1 from public.order_payment_proofs where id = zuta_0039_test.id('proof_failed_old'))
    and exists (select 1 from public.order_payment_proofs where id = v_uploaded and status = 'superseded')
    and (select count(*) = 0 from public.payment_proof_cleanup_outbox where status in ('queued', 'claimed', 'failed')),
    'stale completion tokens cannot close retried jobs and all order/proof history is preserved'
  );
end
$$;

reset role;
select set_config('request.jwt.claims', '{}', true);

set role authenticated;
select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0039_test.id('manager'), 'role', 'authenticated')::text, true);
select zuta_0039_test.expect_error(
  'authenticated vendors cannot run payment proof cleanup RPCs',
  'select public.claim_payment_proof_cleanup(10, 300)'
);
select zuta_0039_test.expect_error(
  'authenticated vendors cannot read the cleanup outbox',
  'select count(*) from public.payment_proof_cleanup_outbox'
);

reset role;
select set_config('request.jwt.claims', '{}', true);
rollback;
