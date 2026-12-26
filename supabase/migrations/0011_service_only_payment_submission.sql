-- Customer payment-proof submissions go through a same-origin Worker endpoint.
-- The public only holds an order bearer token; it never executes service RPCs.
create table public.order_payment_submission_limits (
  id uuid primary key default gen_random_uuid(),
  token_hash text not null check (token_hash ~ '^[0-9a-f]{64}$'),
  client_hash text not null check (client_hash ~ '^[0-9a-f]{64}$'),
  window_start timestamptz not null,
  attempt_count integer not null default 1 check (attempt_count between 1 and 8),
  unique(token_hash,client_hash,window_start)
);
revoke all on public.order_payment_submission_limits from public,anon,authenticated;
grant all on public.order_payment_submission_limits to service_role;

create or replace function public.submit_order_payment_details(p_access_token text,p_reference text,p_note text,p_client_ip text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype; v_payment public.order_payments%rowtype; v_token_hash text; v_client_hash text; v_window timestamptz; v_count integer;
begin
  if p_access_token is null or p_access_token !~ '^[0-9a-f]{64}$' or char_length(coalesce(p_reference,'')) not between 1 and 120 or char_length(coalesce(p_note,''))>500 or char_length(coalesce(p_client_ip,''))>64 then
    raise exception 'Invalid payment submission' using errcode='22023';
  end if;
  v_token_hash:=encode(extensions.digest(p_access_token,'sha256'),'hex');
  v_client_hash:=encode(extensions.digest(p_client_ip,'sha256'),'hex');
  v_window:=to_timestamp(floor(extract(epoch from now())/600)*600);
  insert into public.order_payment_submission_limits(token_hash,client_hash,window_start) values(v_token_hash,v_client_hash,v_window)
    on conflict(token_hash,client_hash,window_start) do update set attempt_count=public.order_payment_submission_limits.attempt_count+1
    where public.order_payment_submission_limits.attempt_count<8 returning attempt_count into v_count;
  delete from public.order_payment_submission_limits where window_start<now()-interval '1 day';
  if v_count is null then return jsonb_build_object('submitted',false,'rate_limited',true); end if;
  select * into v_order from public.orders where order_access_token_hash=v_token_hash and order_access_token_revoked_at is null and order_access_token_expires_at>now() for update;
  if not found or v_order.fulfillment_status='cancelled' then raise exception 'Order access expired or invalid' using errcode='P0002'; end if;
  select * into v_payment from public.order_payments where order_id=v_order.id and is_current for update;
  if not found or v_payment.status not in ('pending','awaiting_confirmation') then raise exception 'Payment submission is unavailable' using errcode='55000'; end if;
  if v_payment.status='awaiting_confirmation' then
    update public.order_payments set reference=nullif(btrim(p_reference),''),updated_at=now() where id=v_payment.id;
    return jsonb_build_object('submitted',true,'already_pending',true);
  end if;
  update public.order_payments set status='awaiting_confirmation',reference=nullif(btrim(p_reference),''),updated_at=now() where id=v_payment.id;
  update public.orders set payment_status='pending_confirmation' where id=v_order.id and payment_status='unpaid';
  insert into public.order_payment_events(vendor_id,order_id,order_payment_id,previous_status,new_status,actor_type,reference,note)
    values(v_order.vendor_id,v_order.id,v_payment.id,v_payment.status,'awaiting_confirmation','customer',nullif(btrim(p_reference),''),nullif(btrim(p_note),''));
  insert into public.order_status_history(vendor_id,order_id,status_kind,previous_status,new_status,actor_type)
    values(v_order.vendor_id,v_order.id,'payment',v_order.payment_status,'pending_confirmation','customer');
  return jsonb_build_object('submitted',true,'already_pending',false);
end $$;

revoke all on function public.submit_order_payment_details(text,text,text),public.submit_order_payment_details(text,text,text,text) from public,anon,authenticated;
grant execute on function public.submit_order_payment_details(text,text,text,text) to service_role;
