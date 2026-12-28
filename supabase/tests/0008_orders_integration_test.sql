\set ON_ERROR_STOP on
begin;

create schema zuta_orders_test;
create function zuta_orders_test.assert(p_ok boolean,p_message text) returns void language plpgsql as $$ begin
  if not p_ok then raise exception 'FAIL: %',p_message; end if; raise notice 'PASS: %',p_message;
end $$;

do $$
declare
  u uuid:=gen_random_uuid(); u2 uuid:=gen_random_uuid(); v uuid:=gen_random_uuid(); v2 uuid:=gen_random_uuid(); s uuid:=gen_random_uuid(); s2 uuid:=gen_random_uuid(); p uuid:=gen_random_uuid(); p2 uuid:=gen_random_uuid(); p3 uuid:=gen_random_uuid();
  a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); m uuid:=gen_random_uuid(); m2 uuid; o uuid; item uuid; token text; invoice_token text; receipt_token text; rotated_token text; result jsonb;
  qty integer; reserved integer; price bigint; i integer;
begin
  insert into auth.users(instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
  values('00000000-0000-0000-0000-000000000000',u,'authenticated','authenticated','orders-test-'||u||'@example.test','',now(),'{}','{}',now(),now());
  insert into public.vendors(id,owner_user_id,business_name,status) values(v,u,'Orders Test Vendor','active');
  insert into auth.users(instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
  values('00000000-0000-0000-0000-000000000000',u2,'authenticated','authenticated','orders-test-other-'||u2||'@example.test','',now(),'{}','{}',now(),now());
  insert into public.vendors(id,owner_user_id,business_name,status) values(v2,u2,'Other Orders Vendor','active');
  insert into public.storefronts(id,vendor_id,slug,display_name,status)
  values(s,v,'orders-test-'||substr(s::text,1,8),'Orders Test Store','published'),
        (s2,v2,'orders-other-'||substr(s2::text,1,8),'Other Orders Store','published');
  insert into public.storefront_settings(vendor_id,storefront_id,delivery_enabled,pickup_enabled,flat_delivery_fee_kobo,free_delivery_threshold_kobo,reservation_expiry_minutes)
  values(v,s,true,true,1200,500000,60),(v2,s2,true,true,0,null,60);
  insert into public.vendor_settings(vendor_id,delivery_enabled,pickup_enabled,flat_delivery_fee_kobo,free_delivery_threshold_kobo,reservation_expiry_minutes)
  values(v,true,true,1200,500000,60),(v2,true,true,0,null,60);
  insert into public.products(id,vendor_id,storefront_id,name,slug,product_type,status,visibility) values
    (p,v,s,'Orders Test Product','orders-test-product','simple','published','public'),
    (p2,v,s,'Orders Test Product Two','orders-test-product-two','simple','published','public'),
    (p3,v2,s2,'Other Tenant Product','other-tenant-product','simple','published','public');
  insert into public.product_variants(id,vendor_id,storefront_id,product_id,name,sku,price_kobo,is_default,variant_key) values
    (a,v,s,p,'Default','ORD-TEST-A',12500,true,'__default__'),(b,v,s,p2,'Default','ORD-TEST-B',6000,true,'__default__'),(gen_random_uuid(),v2,s2,p3,'Default','ORD-TEST-OTHER',3000,true,'__default__');
  update public.inventory_items ii set storefront_id=p.storefront_id
  from public.product_variants pv join public.products p on p.vendor_id=pv.vendor_id and p.id=pv.product_id
  where ii.vendor_id=pv.vendor_id and ii.variant_id=pv.id;
  update public.inventory_items set quantity_on_hand=10 where variant_id=a;
  update public.inventory_items set quantity_on_hand=10 where variant_id=b;
  insert into public.vendor_payment_methods(id,vendor_id,storefront_id,method_type,label,instructions,allow_unpaid_fulfillment)
    values(m,v,s,'custom_instructions','Bank transfer','Use the configured bank details',false);
  insert into public.vendor_payment_methods(vendor_id,storefront_id,method_type,label)
    values(v2,s2,'bank_transfer','Other tenant transfer');
  perform set_config('request.jwt.claim.sub',u::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated')::text,true);

  result:=public.create_vendor_order(s,'manual',jsonb_build_object('name','A Customer','phone','08030000000'),jsonb_build_object('method','pickup'),m,
    jsonb_build_array(jsonb_build_object('product_id',p,'variant_id',a,'quantity',2,'unit_price_kobo',1)),repeat('x',24),v);
  o:=(result->>'order_id')::uuid; token:=result->>'order_access_token'; invoice_token:=result->>'invoice_access_token';
  result:=public.create_vendor_order(s,'manual',jsonb_build_object('name','A Customer','phone','08030000000'),jsonb_build_object('method','pickup'),m,
    jsonb_build_array(jsonb_build_object('product_id',p,'variant_id',a,'quantity',2)),repeat('x',24),v);
  perform zuta_orders_test.assert((result->>'already_created')::boolean and (result->>'order_id')::uuid=o,'idempotent retry does not create another order');
  select quantity_on_hand,quantity_reserved into qty,reserved from public.inventory_items where variant_id=a;
  perform zuta_orders_test.assert(qty=10 and reserved=2,'trusted catalogue price and stock reservation');
  select total_kobo into price from public.orders where id=o;
  perform zuta_orders_test.assert(price=25000,'server calculated total ignores client price');
  perform zuta_orders_test.assert(public.get_public_invoice(invoice_token)->>'invoice_number' is not null,'invoice token returns limited invoice data');
  perform zuta_orders_test.assert(public.get_public_invoice(invoice_token)->>'vendor_name'='Orders Test Vendor' and public.get_public_invoice(invoice_token)->>'due_at' is not null,'invoice snapshots vendor identity and due date');
  perform zuta_orders_test.assert(public.get_public_order(token)->>'order_number' is not null,'order token returns limited order data');
  result:=public.manage_order_access_token(s,o,'rotate'); rotated_token:=result->>'access_token';
  perform zuta_orders_test.assert(public.get_public_order(token) is null and public.get_public_order(rotated_token) is not null,'order token rotation invalidates prior token');
  token:=rotated_token;
  perform public.submit_order_payment_details(token,'TRANSFER-123','Transfer made','192.0.2.10');
  for i in 1..7 loop
    perform public.submit_order_payment_details(token,'TRANSFER-123','Transfer made','192.0.2.10');
  end loop;
  perform zuta_orders_test.assert((public.submit_order_payment_details(token,'TRANSFER-123','Transfer made','192.0.2.10')->>'rate_limited')::boolean,'payment proof endpoint rate limits repeated submissions');
  perform zuta_orders_test.assert((select payment_status='pending_confirmation' and order_status='pending' from public.orders where id=o),'payment submission leaves fulfillment pending');
  result:=public.confirm_order_payment(s,o,'TRANSFER-123','Verified offline transfer'); receipt_token:=result->>'receipt_access_token';
  select quantity_on_hand,quantity_reserved into qty,reserved from public.inventory_items where variant_id=a;
  perform zuta_orders_test.assert(qty=8 and reserved=0,'payment confirmation deducts reserved stock once');
  perform zuta_orders_test.assert((select payment_status='paid' and order_status='pending' from public.orders where id=o),'payment and fulfillment lifecycles remain independent');
  perform zuta_orders_test.assert(public.get_public_receipt(receipt_token)->>'receipt_number' is not null,'receipt token returns limited receipt data');
  perform zuta_orders_test.assert((public.confirm_order_payment(s,o,'TRANSFER-123',null)->>'idempotent')::boolean,'duplicate payment confirmation is idempotent');
  perform public.transition_order_status(s,o,'start_processing',null,false);
  perform public.transition_order_status(s,o,'complete',null,false);
  select id into item from public.order_items where order_id=o and variant_id=a;
  perform public.restore_returned_order_stock(s,o,item,'Customer returned the item in resalable condition');
  select quantity_on_hand,quantity_reserved into qty,reserved from public.inventory_items where variant_id=a;
  perform zuta_orders_test.assert(qty=10 and reserved=0,'authorized return restoration restores only returned item stock');
  perform zuta_orders_test.assert((public.restore_returned_order_stock(s,o,item,'Duplicate return report')->>'idempotent')::boolean,'duplicate return restoration is idempotent');
  perform zuta_orders_test.assert((select count(*)=1 from public.inventory_movements where order_item_id=item and movement_type='return_restore'),'one return ledger movement is recorded');
  result:=public.manage_document_token('invoice',(select id from public.invoices where order_id=o),'rotate'); rotated_token:=result->>'access_token';
  perform zuta_orders_test.assert(public.get_public_invoice(invoice_token) is null and public.get_public_invoice(rotated_token) is not null,'rotated invoice token invalidates the prior token');
  perform public.manage_document_token('invoice',(select id from public.invoices where order_id=o),'revoke');
  perform zuta_orders_test.assert(public.get_public_invoice(rotated_token) is null,'revoked invoice token is rejected');
  perform public.manage_document_token('receipt',(select id from public.receipts where order_id=o),'revoke');
  perform zuta_orders_test.assert(public.get_public_receipt(receipt_token) is null,'revoked receipt token is rejected');

  result:=public.create_vendor_order(s,'manual',jsonb_build_object('name','Another Customer','phone','08030000001'),jsonb_build_object('method','pickup'),m,
    jsonb_build_array(jsonb_build_object('product_id',p2,'variant_id',b,'quantity',3)),repeat('y',24),v);
  o:=(result->>'order_id')::uuid;
  perform public.cancel_order(s,o,'Customer cancelled before payment');
  select quantity_on_hand,quantity_reserved into qty,reserved from public.inventory_items where variant_id=b;
  perform zuta_orders_test.assert(qty=10 and reserved=0,'cancellation releases unpaid reservation without stock deduction');
  perform zuta_orders_test.assert((select order_status='cancelled' and payment_status='unpaid' from public.orders where id=o),'cancellation updates fulfillment and retains independent unpaid payment state');

  insert into public.vendor_payment_methods(vendor_id,storefront_id,method_type,label,allow_unpaid_fulfillment) values(v,s,'cash_on_delivery','Cash on delivery',true) returning id into m;
  result:=public.create_vendor_order(s,'whatsapp',jsonb_build_object('name','COD Customer','phone','08030000002'),jsonb_build_object('method','pickup'),m,
    jsonb_build_array(jsonb_build_object('product_id',p,'variant_id',a,'quantity',1)),repeat('z',24),v);
  o:=(result->>'order_id')::uuid;
  perform public.transition_order_status(s,o,'start_processing',null,false);
  perform public.transition_order_status(s,o,'complete',null,false);
  perform zuta_orders_test.assert((select order_status='completed' and payment_status='unpaid' from public.orders where id=o),'COD fulfillment can complete while payment remains unpaid');
  select quantity_reserved into reserved from public.inventory_items where variant_id=a;
  perform zuta_orders_test.assert(reserved=1,'accepted unpaid COD reservation stays protected');
  result:=public.confirm_order_payment(s,o,'CASH-1','Cash collected');
  select quantity_on_hand,quantity_reserved into qty,reserved from public.inventory_items where variant_id=a;
  perform zuta_orders_test.assert(qty=9 and reserved=0,'COD cash confirmation deducts stock after fulfilment');
  perform zuta_orders_test.assert((select order_status='completed' and payment_status='paid' from public.orders where id=o),'COD payment confirmation does not change completed fulfilment');

  insert into public.vendor_payment_methods(vendor_id,storefront_id,method_type,label) values(v,s,'custom_instructions','Custom transfer') returning id into m;
  result:=public.create_vendor_order(s,'manual',jsonb_build_object('name','Expiry Customer','phone','08030000003'),jsonb_build_object('method','pickup'),m,
    jsonb_build_array(jsonb_build_object('product_id',p2,'variant_id',b,'quantity',1)),repeat('e',24),v);
  o:=(result->>'order_id')::uuid;
  update public.orders set reservation_expires_at=now()-interval '1 minute' where id=o;
  perform zuta_orders_test.assert(public.expire_vendor_order_reservations(v,s,100)=1,'expired unaccepted reservations are processed');
  select quantity_on_hand,quantity_reserved into qty,reserved from public.inventory_items where variant_id=b;
  perform zuta_orders_test.assert(qty=10 and reserved=0,'expiry releases stock without deducting it');
  perform zuta_orders_test.assert((select order_status='cancelled' and payment_status='unpaid' from public.orders where id=o),'expiry cancels only the independent pending order and resets unpaid state');
  result:=public.create_vendor_order(s,'manual',jsonb_build_object('name','Delivery Customer','phone','08030000006'),jsonb_build_object('method','delivery','address_line1','12 Test Road','city','Lagos','state','Lagos'),m,
    jsonb_build_array(jsonb_build_object('product_id',p2,'variant_id',b,'quantity',1)),repeat('d',24),v);
  o:=(result->>'order_id')::uuid;
  perform zuta_orders_test.assert((result->>'total_kobo')::bigint=7200 and (select delivery_address_line1='12 Test Road' from public.orders where id=o),'delivery address and configured flat delivery fee are snapshotted and server calculated');
  perform public.cancel_order(s,o,'Test delivery cancellation');
  insert into public.vendor_payment_methods(vendor_id,storefront_id,method_type,label) values(v,s,'bank_transfer','Second bank transfer') returning id into m2;
  result:=public.create_vendor_order(s,'manual',jsonb_build_object('name','Replacement Customer','phone','08030000007'),jsonb_build_object('method','pickup'),m,
    jsonb_build_array(jsonb_build_object('product_id',p2,'variant_id',b,'quantity',1)),repeat('r',24),v);
  o:=(result->>'order_id')::uuid;
  perform public.replace_order_payment_attempt(s,o,m2);
  perform zuta_orders_test.assert((select selected_payment_method_id=m2 and payment_status='unpaid' from public.orders where id=o) and (select count(*)=1 from public.order_payments where order_id=o and is_current),'pending order payment method replacement preserves one current attempt');
  perform public.cancel_order(s,o,'Test replacement cancellation');
  result:=public.create_manual_order_with_payment(v,s,jsonb_build_object('name','Paid Manual Customer','phone','08030000008'),jsonb_build_object('method','pickup'),m2,
    jsonb_build_array(jsonb_build_object('product_id',p2,'variant_id',b,'quantity',1)),'CASH-MANUAL',repeat('i',24));
  o:=(result->>'order_id')::uuid;
  perform zuta_orders_test.assert((select payment_status='paid' and order_status='pending' from public.orders where id=o) and result->>'receipt_access_token' is not null,'manual immediate-paid order atomically confirms payment and issues receipt');
  select quantity_on_hand,quantity_reserved into qty,reserved from public.inventory_items where variant_id=b;
  perform zuta_orders_test.assert(qty=9 and reserved=0,'manual immediate-paid order reserves and deducts stock exactly once');
  perform set_config('request.jwt.claims','{"role":"anon"}',true);
  perform set_config('request.jwt.claim.sub','',true);
  result:=public.create_vendor_order(s,'storefront',jsonb_build_object('name','Storefront Customer','phone','08030000005'),jsonb_build_object('method','pickup'),m,
    jsonb_build_array(jsonb_build_object('product_id',p2,'variant_id',b,'quantity',1)),repeat('s',24),v);
  o:=(result->>'order_id')::uuid;
  perform zuta_orders_test.assert((select channel='storefront' and created_by_user_id is null from public.orders where id=o),'published storefront accepts anonymous checkout with no vendor actor');
  perform set_config('request.jwt.claim.sub',u::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated')::text,true);
  begin
    perform public.create_vendor_order(s2,'manual',jsonb_build_object('name','Cross Tenant','phone','08030000004'),jsonb_build_object('method','pickup'),(select id from public.vendor_payment_methods where vendor_id=v2 limit 1),jsonb_build_array(jsonb_build_object('product_id',p3,'variant_id',(select id from public.product_variants where product_id=p3),'quantity',1)),repeat('c',24),v);
    raise exception 'FAIL: cross-tenant order creation was allowed';
  exception when insufficient_privilege then raise notice 'PASS: cross-tenant order creation is denied';
  end;
  perform zuta_orders_test.assert(not has_table_privilege('anon','public.orders','select') and not has_table_privilege('authenticated','public.orders','insert'),'direct order table reads and writes stay closed');
  perform zuta_orders_test.assert(not has_function_privilege('anon','public.submit_order_payment_details(text,text,text,text)','execute') and has_function_privilege('service_role','public.submit_order_payment_details(text,text,text,text)','execute'),'payment-proof submission is service-role only');
end $$;

rollback;
