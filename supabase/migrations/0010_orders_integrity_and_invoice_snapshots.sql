-- Additional order security, lifecycle audit, and invoice snapshot integrity.

create policy orders_select_products on public.products for select to authenticated
  using (status='published' and app_private.has_vendor_permission(vendor_id,'orders:manage'));
create policy orders_select_variants on public.product_variants for select to authenticated
  using (is_active and deleted_at is null and app_private.has_vendor_permission(vendor_id,'orders:manage'));
create policy orders_select_payment_methods on public.vendor_payment_methods for select to authenticated
  using (app_private.has_vendor_permission(vendor_id,'orders:manage'));

alter table public.invoices add column due_at timestamptz;
alter table public.invoices add column terms_snapshot text;
alter table public.invoices add column vendor_name_snapshot text;
alter table public.invoices add column vendor_phone_snapshot text;

create or replace function app_private.snapshot_invoice_details()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype; v_vendor public.vendors%rowtype; v_profile public.vendor_profiles%rowtype; v_settings public.vendor_settings%rowtype;
begin
  select * into v_order from public.orders where id=new.order_id and vendor_id=new.vendor_id;
  select * into v_vendor from public.vendors where id=new.vendor_id;
  select * into v_profile from public.vendor_profiles where vendor_id=new.vendor_id;
  select * into v_settings from public.vendor_settings where vendor_id=new.vendor_id;
  new.due_at:=now()+make_interval(days=>greatest(coalesce(v_settings.invoice_due_days,7),0));
  new.terms_snapshot:=v_settings.invoice_terms;
  new.vendor_name_snapshot:=v_vendor.business_name;
  new.vendor_phone_snapshot:=coalesce(v_profile.whatsapp_number,v_profile.contact_phone);
  return new;
end $$;
create trigger invoices_snapshot_details before insert on public.invoices
for each row execute function app_private.snapshot_invoice_details();

create or replace function app_private.serialize_vendor_order_creation()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('zuta-order-create:'||new.vendor_id::text,0));
  return new;
end $$;
create trigger orders_serialize_creation before insert on public.orders
for each row execute function app_private.serialize_vendor_order_creation();

create or replace function public.get_public_invoice(p_token text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('invoice_number',i.invoice_number,'status',i.status,'order_number',o.order_number,'currency',o.currency,
    'subtotal_kobo',o.subtotal_kobo,'shipping_fee_kobo',o.shipping_fee_kobo,'discount_kobo',o.discount_kobo,'total_kobo',o.total_kobo,
    'customer_name',o.customer_name_snapshot,'vendor_name',i.vendor_name_snapshot,'vendor_phone',i.vendor_phone_snapshot,
    'due_at',i.due_at,'terms',i.terms_snapshot,'created_at',i.created_at,
    'items',coalesce((select jsonb_agg(jsonb_build_object('name',oi.product_name_snapshot,'variant',oi.variant_name_snapshot,'sku',oi.sku_snapshot,'options',oi.option_values_snapshot,'quantity',oi.quantity,'unit_price_kobo',oi.unit_price_kobo,'line_total_kobo',oi.line_total_kobo) order by oi.id) from public.order_items oi where oi.order_id=o.id),'[]'::jsonb))
  from public.invoices i join public.orders o on o.id=i.order_id and o.vendor_id=i.vendor_id
  where i.access_token_hash=encode(extensions.digest(coalesce(p_token,''),'sha256'),'hex') and i.token_revoked_at is null and (i.token_expires_at is null or i.token_expires_at>now())
$$;
revoke all on function public.get_public_invoice(text) from public;
grant execute on function public.get_public_invoice(text) to anon,authenticated;

create or replace function public.confirm_order_payment(p_order_id uuid,p_reference text default null,p_note text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype; v_payment public.order_payments%rowtype; v_actor uuid:=auth.uid();
  v_receipt_token text; v_receipt_no text; v_counter public.order_number_counters%rowtype; v_previous text;
begin
  select * into v_order from public.orders where id=p_order_id for update;
  if not found or not app_private.has_vendor_permission(v_order.vendor_id,'payments:confirm') then raise exception 'Order not found or payment permission denied' using errcode='P0002'; end if;
  select * into v_payment from public.order_payments where order_id=p_order_id and is_current for update;
  if not found then raise exception 'Current payment attempt not found' using errcode='P0002'; end if;
  if v_payment.status='confirmed' then return jsonb_build_object('order_id',v_order.id,'payment_status','paid','idempotent',true); end if;
  if v_payment.status not in ('pending','awaiting_confirmation') or v_order.payment_status='paid' or v_order.fulfillment_status='cancelled' then raise exception 'Payment attempt cannot be confirmed' using errcode='55000'; end if;
  v_previous:=v_order.payment_status;
  perform app_private.apply_order_stock(v_order.id,'deduct',v_actor,p_note);
  update public.order_payments set status='confirmed',reference=nullif(btrim(p_reference),''),confirmed_by_user_id=v_actor,confirmed_at=now() where id=v_payment.id;
  update public.orders set payment_status='paid',amount_paid_kobo=total_kobo,paid_at=now() where id=v_order.id returning * into v_order;
  update public.invoices set status='paid' where order_id=v_order.id;
  insert into public.order_status_history(vendor_id,order_id,status_kind,previous_status,new_status,actor_type,actor_user_id,reason)
    values(v_order.vendor_id,v_order.id,'payment',v_previous,'paid','vendor',v_actor,nullif(btrim(p_note),''));
  insert into public.order_payment_events(vendor_id,order_id,order_payment_id,previous_status,new_status,actor_type,actor_user_id,reference,note)
    values(v_order.vendor_id,v_order.id,v_payment.id,v_payment.status,'confirmed','vendor',v_actor,nullif(btrim(p_reference),''),nullif(btrim(p_note),''));
  v_receipt_token:=encode(extensions.gen_random_bytes(32),'hex');
  insert into public.order_number_counters(vendor_id) values(v_order.vendor_id) on conflict do nothing;
  update public.order_number_counters set next_receipt_number=next_receipt_number+1 where vendor_id=v_order.vendor_id returning * into v_counter;
  select coalesce(receipt_number_prefix,'RCP') into v_receipt_no from public.vendor_settings where vendor_id=v_order.vendor_id;
  v_receipt_no:=coalesce(v_receipt_no,'RCP')||'-'||lpad((v_counter.next_receipt_number-1)::text,6,'0');
  insert into public.receipts(vendor_id,order_id,receipt_number,amount_paid_kobo,access_token_hash)
    values(v_order.vendor_id,v_order.id,v_receipt_no,v_order.total_kobo,encode(extensions.digest(v_receipt_token,'sha256'),'hex'));
  return jsonb_build_object('order_id',v_order.id,'payment_status','paid','receipt_access_token',v_receipt_token,'idempotent',false);
end $$;

create or replace function public.cancel_order(p_order_id uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype; v_actor uuid:=auth.uid(); v_previous text; v_payment_previous text;
begin
  select * into v_order from public.orders where id=p_order_id for update;
  if not found or not app_private.has_vendor_permission(v_order.vendor_id,'orders:manage') then raise exception 'Order not found or permission denied' using errcode='P0002'; end if;
  if v_order.fulfillment_status not in ('pending','confirmed','processing') then raise exception 'Orders cannot be cancelled after dispatch' using errcode='55000'; end if;
  if nullif(btrim(p_reason),'') is null or char_length(p_reason)>500 then raise exception 'A cancellation reason is required' using errcode='22023'; end if;
  v_previous:=v_order.fulfillment_status; v_payment_previous:=v_order.payment_status;
  if v_order.payment_status='paid' then perform app_private.apply_order_stock(v_order.id,'cancel_restore',v_actor,p_reason); else perform app_private.apply_order_stock(v_order.id,'release',v_actor,p_reason); end if;
  update public.order_payments set status='cancelled',is_current=false where order_id=v_order.id and is_current and status in ('pending','awaiting_confirmation');
  update public.orders set fulfillment_status='cancelled',payment_status=case when payment_status='pending_confirmation' then 'unpaid' else payment_status end,cancelled_at=now(),cancelled_reason=btrim(p_reason),reservation_expires_at=null where id=v_order.id returning * into v_order;
  insert into public.order_status_history(vendor_id,order_id,status_kind,previous_status,new_status,actor_type,actor_user_id,reason)
    values(v_order.vendor_id,v_order.id,'fulfillment',v_previous,'cancelled','vendor',v_actor,btrim(p_reason));
  if v_payment_previous='pending_confirmation' then insert into public.order_status_history(vendor_id,order_id,status_kind,previous_status,new_status,actor_type,actor_user_id,reason)
    values(v_order.vendor_id,v_order.id,'payment','pending_confirmation','unpaid','vendor',v_actor,btrim(p_reason)); end if;
  return jsonb_build_object('order_id',v_order.id,'fulfillment_status','cancelled','payment_status',v_order.payment_status);
end $$;
