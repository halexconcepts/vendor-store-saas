\set ON_ERROR_STOP on
begin;

create schema zuta_0038_test;
create table zuta_0038_test.ids(k text primary key, v uuid not null);
create table zuta_0038_test.texts(k text primary key, v text not null);
create function zuta_0038_test.id(p_key text) returns uuid language sql stable as $$
  select v from zuta_0038_test.ids where k = p_key
$$;
create function zuta_0038_test.txt(p_key text) returns text language sql stable as $$
  select v from zuta_0038_test.texts where k = p_key
$$;
create function zuta_0038_test.remember(p_key text, p_value uuid) returns void language sql security definer set search_path = '' as $$
  insert into zuta_0038_test.ids(k, v) values(p_key, p_value)
  on conflict(k) do update set v = excluded.v
$$;
create function zuta_0038_test.remember_text(p_key text, p_value text) returns void language sql security definer set search_path = '' as $$
  insert into zuta_0038_test.texts(k, v) values(p_key, p_value)
  on conflict(k) do update set v = excluded.v
$$;
create function zuta_0038_test.assert(p_ok boolean, p_label text) returns void language plpgsql as $$
begin
  if p_ok then
    raise notice 'PASS: %', p_label;
  else
    raise exception 'FAIL: %', p_label using errcode = 'P0001';
  end if;
end;
$$;
create function zuta_0038_test.expect_error(p_label text, p_sql text) returns void language plpgsql as $$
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
grant usage on schema zuta_0038_test to anon, authenticated, service_role;
grant select on zuta_0038_test.ids, zuta_0038_test.texts to anon, authenticated, service_role;
grant execute on function zuta_0038_test.id(text), zuta_0038_test.txt(text),
  zuta_0038_test.remember(text, uuid), zuta_0038_test.remember_text(text, text),
  zuta_0038_test.assert(boolean, text), zuta_0038_test.expect_error(text, text)
  to anon, authenticated, service_role;

select zuta_0038_test.assert(
  to_regprocedure('public.create_vendor_order(uuid,text,jsonb,jsonb,uuid,jsonb,text,uuid)') is null
  and to_regprocedure('public.create_vendor_order(uuid,text,jsonb,jsonb,uuid,jsonb,text,uuid,text,text)') is not null
  and to_regprocedure('public.create_public_storefront_order(uuid,jsonb,jsonb,uuid,jsonb,text)') is null
  and to_regprocedure('public.create_public_storefront_order(uuid,jsonb,jsonb,uuid,jsonb,text,text,text)') is not null
  and to_regprocedure('public.get_public_order_invoice(text)') is not null
  and to_regprocedure('public.get_public_order_receipt(text)') is not null,
  '0038 installs the token-aware checkout overloads and order-token document RPCs'
);
select zuta_0038_test.assert(
  has_function_privilege('authenticated', 'public.create_vendor_order(uuid,text,jsonb,jsonb,uuid,jsonb,text,uuid,text,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.create_vendor_order(uuid,text,jsonb,jsonb,uuid,jsonb,text,uuid,text,text)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.create_vendor_order(uuid,text,jsonb,jsonb,uuid,jsonb,text,uuid,text,text)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.create_public_storefront_order(uuid,jsonb,jsonb,uuid,jsonb,text,text,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.create_public_storefront_order(uuid,jsonb,jsonb,uuid,jsonb,text,text,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.create_public_storefront_order(uuid,jsonb,jsonb,uuid,jsonb,text,text,text)', 'EXECUTE')
  and has_function_privilege('anon', 'public.get_public_order_invoice(text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.get_public_order_invoice(text)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.get_public_order_invoice(text)', 'EXECUTE')
  and has_function_privilege('anon', 'public.get_public_order_receipt(text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.get_public_order_receipt(text)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.get_public_order_receipt(text)', 'EXECUTE')
  and not has_function_privilege('public', 'public.get_public_order_invoice(text)', 'EXECUTE')
  and not has_function_privilege('public', 'public.get_public_order_receipt(text)', 'EXECUTE'),
  'token-aware checkout and order-token documents keep narrow execution grants'
);

do $$
declare
  v_owner uuid := gen_random_uuid();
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
  values ('00000000-0000-0000-0000-000000000000', v_owner, 'authenticated', 'authenticated',
    'm38-owner-' || v_owner || '@example.test', '', now(), '{}', '{}', now(), now());
  insert into public.vendors(id, owner_user_id, business_name, status)
  values (v_vendor, v_owner, '0038 Journey Vendor ' || v_suffix, 'active');
  insert into public.vendor_profiles(vendor_id, whatsapp_number)
  values (v_vendor, '+2348011103838');
  insert into public.storefronts(id, vendor_id, slug, display_name, status, deleted_at)
  values (v_storefront, v_vendor, 'm38-store-' || v_suffix, '0038 Journey Storefront', 'published', null);
  insert into public.storefront_settings(vendor_id, storefront_id, delivery_enabled, pickup_enabled,
    flat_delivery_fee_kobo, free_delivery_threshold_kobo, reservation_expiry_minutes)
  values (v_vendor, v_storefront, true, true, 1200, null, 60);
  insert into public.vendor_settings(vendor_id, delivery_enabled, pickup_enabled,
    flat_delivery_fee_kobo, free_delivery_threshold_kobo, reservation_expiry_minutes)
  values (v_vendor, true, true, 1200, null, 60);
  insert into public.products(id, vendor_id, storefront_id, name, slug, product_type, status, visibility)
  values (v_product, v_vendor, v_storefront, '0038 Journey Product', 'm38-product-' || v_suffix, 'simple', 'published', 'public');
  insert into public.product_variants(id, vendor_id, storefront_id, product_id, name, sku, price_kobo, is_default, variant_key, is_active)
  values (v_variant, v_vendor, v_storefront, v_product, 'Default', 'M38-V1-' || v_suffix, 4200, true, '__default__', true);
  update public.inventory_items set quantity_on_hand = 15, quantity_reserved = 0 where variant_id = v_variant;
  insert into public.vendor_payment_methods(id, vendor_id, storefront_id, method_type, label, instructions,
    public_config, is_active, allow_unpaid_fulfillment)
  values (v_method, v_vendor, v_storefront, 'bank_transfer', 'Journey Bank Transfer', 'Use the account shown',
    '{"bank_name":"Journey Test Bank","account_name":"Journey Test Vendor","account_number":"0123456789"}'::jsonb, true, false);
  insert into zuta_0038_test.ids(k, v) values
    ('owner', v_owner), ('vendor', v_vendor), ('storefront', v_storefront), ('product', v_product),
    ('variant', v_variant), ('method', v_method);
  insert into zuta_0038_test.texts(k, v) values
    ('slug', 'm38-store-' || v_suffix),
    ('order_token', repeat('a', 64)),
    ('invoice_token', repeat('b', 64)),
    ('wrong_token', repeat('c', 64));
end
$$;

set role service_role;
select set_config('request.jwt.claims', jsonb_build_object('role', 'service_role')::text, true);

select zuta_0038_test.expect_error(
  'checkout rejects an order token without an invoice token',
  format($sql$
    select public.create_public_storefront_order(
      %L, '{"name":"Journey Customer","phone":"08030003838"}'::jsonb, '{"method":"pickup"}'::jsonb,
      %L, jsonb_build_array(jsonb_build_object('product_id', %L, 'variant_id', %L, 'quantity', 1)),
      'm38-partial-token-%s', %L, null
    )
  $sql$, zuta_0038_test.id('storefront'), zuta_0038_test.id('method'), zuta_0038_test.id('product'),
    zuta_0038_test.id('variant'), gen_random_uuid(), zuta_0038_test.txt('order_token'))
);
select zuta_0038_test.expect_error(
  'checkout rejects malformed access tokens',
  format($sql$
    select public.create_public_storefront_order(
      %L, '{"name":"Journey Customer","phone":"08030003838"}'::jsonb, '{"method":"pickup"}'::jsonb,
      %L, jsonb_build_array(jsonb_build_object('product_id', %L, 'variant_id', %L, 'quantity', 1)),
      'm38-bad-token-%s', %L, %L
    )
  $sql$, zuta_0038_test.id('storefront'), zuta_0038_test.id('method'), zuta_0038_test.id('product'),
    zuta_0038_test.id('variant'), gen_random_uuid(), repeat('A', 64), repeat('b', 64))
);

do $$
declare
  v_order jsonb;
  v_replay jsonb;
  v_storefront uuid := zuta_0038_test.id('storefront');
  v_method uuid := zuta_0038_test.id('method');
  v_product uuid := zuta_0038_test.id('product');
  v_variant uuid := zuta_0038_test.id('variant');
  v_key text := 'm38-token-checkout-' || gen_random_uuid()::text;
  v_lines jsonb := jsonb_build_array(jsonb_build_object('product_id', v_product, 'variant_id', v_variant, 'quantity', 2));
begin
  v_order := public.create_public_storefront_order(
    v_storefront, '{"name":"Journey Customer","phone":"08030003838"}'::jsonb, '{"method":"pickup"}'::jsonb,
    v_method, v_lines, v_key, zuta_0038_test.txt('order_token'), zuta_0038_test.txt('invoice_token')
  );
  perform zuta_0038_test.remember('order_id', (v_order ->> 'order_id')::uuid);
  perform zuta_0038_test.assert(
    v_order ->> 'order_access_token' = zuta_0038_test.txt('order_token')
    and v_order ->> 'invoice_access_token' = zuta_0038_test.txt('invoice_token')
    and (v_order ->> 'total_kobo')::bigint = 8400
    and v_order ->> 'order_status' = 'pending'
    and v_order ->> 'payment_status' = 'unpaid'
    and coalesce((v_order ->> 'already_created')::boolean, false) = false,
    'checkout accepts client-generated access tokens and returns the created Order'
  );
  perform zuta_0038_test.assert(
    (select o.order_access_token_hash = encode(extensions.digest(zuta_0038_test.txt('order_token'), 'sha256'), 'hex')
       from public.orders o where o.id = (v_order ->> 'order_id')::uuid)
    and (select i.access_token_hash = encode(extensions.digest(zuta_0038_test.txt('invoice_token'), 'sha256'), 'hex')
       from public.invoices i where i.order_id = (v_order ->> 'order_id')::uuid),
    'checkout stores only SHA-256 hashes of the supplied tokens'
  );

  v_replay := public.create_public_storefront_order(
    v_storefront, '{"name":"Journey Customer","phone":"08030003838"}'::jsonb, '{"method":"pickup"}'::jsonb,
    v_method, v_lines, v_key, zuta_0038_test.txt('order_token'), zuta_0038_test.txt('invoice_token')
  );
  perform zuta_0038_test.assert(
    v_replay ->> 'order_id' = v_order ->> 'order_id'
    and v_replay ->> 'already_created' = 'true'
    and v_replay ->> 'order_access_token' = zuta_0038_test.txt('order_token')
    and v_replay ->> 'invoice_access_token' = zuta_0038_test.txt('invoice_token')
    and (select count(*) = 1 from public.orders where id = (v_order ->> 'order_id')::uuid)
    and (select count(*) = 1 from public.invoices where order_id = (v_order ->> 'order_id')::uuid),
    'idempotent replay recovers matching raw tokens without creating duplicates'
  );
  perform zuta_0038_test.expect_error(
    'idempotent replay rejects a mismatched token pair',
    format($sql$
      select public.create_public_storefront_order(
        %L, '{"name":"Journey Customer","phone":"08030003838"}'::jsonb, '{"method":"pickup"}'::jsonb,
        %L, %L::jsonb, %L, %L, %L
      )
    $sql$, v_storefront, v_method, v_lines::text, v_key, zuta_0038_test.txt('wrong_token'), zuta_0038_test.txt('invoice_token'))
  );
  perform zuta_0038_test.expect_error(
    'idempotent replay rejects a mismatched invoice token',
    format($sql$
      select public.create_public_storefront_order(
        %L, '{"name":"Journey Customer","phone":"08030003838"}'::jsonb, '{"method":"pickup"}'::jsonb,
        %L, %L::jsonb, %L, %L, %L
      )
    $sql$, v_storefront, v_method, v_lines::text, v_key, zuta_0038_test.txt('order_token'), zuta_0038_test.txt('wrong_token'))
  );
  v_replay := public.create_public_storefront_order(
    v_storefront, '{"name":"Journey Customer","phone":"08030003838"}'::jsonb, '{"method":"pickup"}'::jsonb,
    v_method, v_lines, v_key
  );
  perform zuta_0038_test.assert(
    v_replay ->> 'order_id' = v_order ->> 'order_id'
    and v_replay ->> 'already_created' = 'true'
    and v_replay -> 'order_access_token' = 'null'::jsonb
    and v_replay -> 'invoice_access_token' = 'null'::jsonb,
    'idempotent replay without tokens never re-exposes either raw token'
  );

  v_order := public.create_public_storefront_order(
    v_storefront, '{"name":"Generated Token Customer","phone":"08030003839"}'::jsonb, '{"method":"pickup"}'::jsonb,
    v_method, v_lines, 'm38-generated-token-' || gen_random_uuid()::text
  );
  perform zuta_0038_test.remember_text('generated_order_token', v_order ->> 'order_access_token');
  perform zuta_0038_test.assert(
    (v_order ->> 'order_id') <> ''
    and (v_order ->> 'order_access_token') ~ '^[0-9a-f]{64}$'
    and (v_order ->> 'invoice_access_token') ~ '^[0-9a-f]{64}$'
    and (v_order ->> 'order_access_token') <> (v_order ->> 'invoice_access_token'),
    'checkout without client tokens still generates high-entropy tokens'
  );
end
$$;

set role anon;
select set_config('request.jwt.claims', jsonb_build_object('role', 'anon')::text, true);

select zuta_0038_test.assert(
  public.get_public_order(zuta_0038_test.txt('order_token')) ->> 'storefront_slug' = zuta_0038_test.txt('slug')
  and public.get_public_order(zuta_0038_test.txt('order_token')) ->> 'storefront_name' = '0038 Journey Storefront'
  and public.get_public_order(zuta_0038_test.txt('order_token')) ->> 'whatsapp_number' = '+2348011103838'
  and public.get_public_order(zuta_0038_test.txt('order_token')) ->> 'order_number' is not null
  and public.get_public_order(zuta_0038_test.txt('order_token')) ->> 'payment_reference' is null,
  'public Order includes Storefront identity and falls back to Vendor WhatsApp'
);
select zuta_0038_test.assert(
  jsonb_array_length(public.get_public_order(zuta_0038_test.txt('order_token')) -> 'items') = 1
  and (public.get_public_order(zuta_0038_test.txt('order_token')) #>> '{items,0,name}') = '0038 Journey Product'
  and (public.get_public_order(zuta_0038_test.txt('order_token')) #>> '{items,0,line_total_kobo}')::bigint = 8400
  and public.get_public_order(zuta_0038_test.txt('order_token')) ->> 'invoice_number' is not null
  and public.get_public_order(zuta_0038_test.txt('order_token')) ->> 'invoice_status' = 'unpaid'
  and public.get_public_order(zuta_0038_test.txt('order_token')) -> 'receipt_number' = 'null'::jsonb
  and (public.get_public_order(zuta_0038_test.txt('order_token')) ->> 'amount_paid_kobo')::bigint = 0,
  'public Order exposes document references and authoritative item/payment totals'
);
select zuta_0038_test.assert(
  public.get_public_order(zuta_0038_test.txt('generated_order_token')) ->> 'order_number' is not null
  and public.get_public_order(zuta_0038_test.txt('wrong_token')) is null
  and public.get_public_order(zuta_0038_test.txt('invoice_token')) is null,
  'public Order accepts only the matching unrevoked Order token'
);

do $$
declare
  v_invoice jsonb := public.get_public_order_invoice(zuta_0038_test.txt('order_token'));
begin
  perform zuta_0038_test.assert(
    v_invoice ->> 'order_number' is not null
    and v_invoice ->> 'invoice_number' = public.get_public_order(zuta_0038_test.txt('order_token')) ->> 'invoice_number'
    and v_invoice ->> 'status' = 'unpaid'
    and (v_invoice ->> 'total_kobo')::bigint = 8400
    and jsonb_array_length(v_invoice -> 'items') = 1
    and (v_invoice #>> '{items,0,line_total_kobo}')::bigint = 8400,
    'order-token invoice RPC returns the authoritative invoice snapshot and items'
  );
  perform zuta_0038_test.assert(
    public.get_public_order_invoice(zuta_0038_test.txt('invoice_token')) is null
    and public.get_public_order_invoice(zuta_0038_test.txt('wrong_token')) is null,
    'invoice RPC rejects invoice tokens and unrelated tokens as Order access'
  );
  perform zuta_0038_test.assert(
    public.get_public_order_receipt(zuta_0038_test.txt('order_token')) is null,
    'receipt RPC returns nothing before a receipt exists'
  );
end
$$;

reset role;
select set_config('request.jwt.claims', '{}', true);

update public.storefronts set whatsapp_number = '+2348011103999' where id = zuta_0038_test.id('storefront');
insert into public.receipts(vendor_id, storefront_id, order_id, receipt_number, amount_paid_kobo, access_token_hash)
select o.vendor_id, o.storefront_id, o.id, 'RCPT-M38-' || substr(o.id::text, 1, 8), o.total_kobo,
  encode(extensions.digest(repeat('d', 64), 'sha256'), 'hex')
from public.orders o where o.id = zuta_0038_test.id('order_id')
on conflict (vendor_id, order_id) do update
  set amount_paid_kobo = excluded.amount_paid_kobo;

set role anon;
select set_config('request.jwt.claims', jsonb_build_object('role', 'anon')::text, true);

do $$
declare
  v_receipt jsonb := public.get_public_order_receipt(zuta_0038_test.txt('order_token'));
begin
  perform zuta_0038_test.assert(
    public.get_public_order(zuta_0038_test.txt('order_token')) ->> 'whatsapp_number' = '+2348011103999'
    and public.get_public_order(zuta_0038_test.txt('order_token')) ->> 'receipt_number' = v_receipt ->> 'receipt_number'
    and v_receipt ->> 'receipt_number' like 'RCPT-M38-%'
    and (v_receipt ->> 'amount_paid_kobo')::bigint = 8400
    and (v_receipt ->> 'total_kobo')::bigint = 8400
    and v_receipt ->> 'order_number' = public.get_public_order(zuta_0038_test.txt('order_token')) ->> 'order_number'
    and jsonb_array_length(v_receipt -> 'items') = 1,
    'Storefront WhatsApp override wins and order-token receipt returns the receipt snapshot'
  );
  perform zuta_0038_test.assert(
    public.get_public_order_receipt(zuta_0038_test.txt('wrong_token')) is null
    and public.get_public_order_receipt(zuta_0038_test.txt('invoice_token')) is null,
    'receipt RPC accepts only the matching Order token'
  );
end
$$;

reset role;
select set_config('request.jwt.claims', '{}', true);
update public.orders set order_access_token_revoked_at = now() where id = zuta_0038_test.id('order_id');

set role anon;
select set_config('request.jwt.claims', jsonb_build_object('role', 'anon')::text, true);
select zuta_0038_test.assert(
  public.get_public_order(zuta_0038_test.txt('order_token')) is null
  and public.get_public_order_invoice(zuta_0038_test.txt('order_token')) is null
  and public.get_public_order_receipt(zuta_0038_test.txt('order_token')) is null,
  'revoking the Order token immediately blocks the Order, invoice, and receipt RPCs'
);

reset role;
rollback;
