begin;

create table public.order_payment_proofs (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null,
  storefront_id uuid not null,
  order_id uuid not null,
  order_payment_id uuid not null,
  object_key text generated always as (
    'payment-proofs/' || vendor_id::text || '/' || storefront_id::text || '/' || order_id::text || '/' || order_payment_id::text || '/' || id::text
  ) stored,
  original_filename text not null,
  content_type text not null,
  size_bytes integer not null,
  storage_reservation_id uuid not null,
  status text not null default 'pending',
  uploaded_at timestamptz,
  superseded_at timestamptz,
  rejected_at timestamptz,
  rejected_by_user_id uuid references auth.users(id) on delete set null,
  rejection_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint order_payment_proofs_vendor_storefront_fk
    foreign key (vendor_id, storefront_id) references public.storefronts(vendor_id, id),
  constraint order_payment_proofs_storefront_order_fk
    foreign key (vendor_id, storefront_id, order_id) references public.orders(vendor_id, storefront_id, id),
  constraint order_payment_proofs_storefront_payment_fk
    foreign key (vendor_id, storefront_id, order_id, order_payment_id)
    references public.order_payments(vendor_id, storefront_id, order_id, id),
  constraint order_payment_proofs_storage_reservation_fk
    foreign key (storage_reservation_id) references public.vendor_storage_upload_reservations(id),
  constraint order_payment_proofs_identity_key
    unique (vendor_id, storefront_id, order_id, order_payment_id, id),
  constraint order_payment_proofs_object_key_key unique (object_key),
  constraint order_payment_proofs_storage_reservation_key unique (storage_reservation_id),
  constraint order_payment_proofs_status_check
    check (status in ('pending','uploaded','superseded','rejected','failed')),
  constraint order_payment_proofs_content_type_check
    check (content_type in ('image/jpeg','image/png','image/webp','application/pdf')),
  constraint order_payment_proofs_size_bytes_check
    check (size_bytes between 1 and 5242880),
  constraint order_payment_proofs_filename_check
    check (
      char_length(original_filename) between 1 and 180
      and original_filename = btrim(original_filename)
      and original_filename !~ '[/\\]'
      and original_filename !~ '[[:cntrl:]]'
    ),
  constraint order_payment_proofs_object_key_check
    check (char_length(object_key) between 1 and 512 and object_key like 'payment-proofs/%'),
  constraint order_payment_proofs_rejection_check
    check (rejection_reason is null or (char_length(btrim(rejection_reason)) between 1 and 500)),
  constraint order_payment_proofs_state_check
    check (
      (status = 'pending' and uploaded_at is null and superseded_at is null and rejected_at is null
        and rejected_by_user_id is null and rejection_reason is null)
      or (status = 'uploaded' and uploaded_at is not null and superseded_at is null and rejected_at is null
        and rejected_by_user_id is null and rejection_reason is null)
      or (status = 'superseded' and uploaded_at is not null and superseded_at is not null and rejected_at is null
        and rejected_by_user_id is null and rejection_reason is null)
      or (status = 'rejected' and uploaded_at is not null and rejected_at is not null and rejected_by_user_id is not null
        and rejection_reason is not null and superseded_at is null)
      or (status = 'failed' and uploaded_at is null and superseded_at is null and rejected_at is null
        and rejected_by_user_id is null and rejection_reason is null)
    )
);

create unique index order_payment_proofs_one_uploaded_idx
  on public.order_payment_proofs(order_payment_id) where status = 'uploaded';
create index order_payment_proofs_order_created_idx
  on public.order_payment_proofs(vendor_id, storefront_id, order_id, created_at desc);
create index order_payment_proofs_payment_idx
  on public.order_payment_proofs(order_payment_id, created_at desc);

alter table public.order_payment_proofs enable row level security;

create policy order_payment_proofs_select_vendor on public.order_payment_proofs
  for select to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'orders:manage'));

alter table public.order_payment_events
  add column order_payment_proof_id uuid,
  add constraint order_payment_events_storefront_proof_fk
    foreign key (vendor_id, storefront_id, order_id, order_payment_id, order_payment_proof_id)
    references public.order_payment_proofs(vendor_id, storefront_id, order_id, order_payment_id, id);

create or replace function public.reserve_order_payment_proof(
  p_access_token text,
  p_client_ip text,
  p_file_name text,
  p_content_type text,
  p_size_bytes integer
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders%rowtype;
  v_payment public.order_payments%rowtype;
  v_proof public.order_payment_proofs%rowtype;
  v_proof_id uuid := gen_random_uuid();
  v_token_hash text;
  v_client_hash text;
  v_window timestamptz;
  v_count integer;
  v_file_name text := btrim(coalesce(p_file_name,''));
  v_object_key text;
  v_reservation_id uuid;
begin
  if p_access_token is null or p_access_token !~ '^[0-9a-f]{64}$'
     or char_length(coalesce(p_client_ip,'')) > 64
     or v_file_name = '' or char_length(v_file_name) > 180
     or v_file_name ~ '[/\\]' or v_file_name ~ '[[:cntrl:]]'
     or p_content_type is null
     or p_content_type not in ('image/jpeg','image/png','image/webp','application/pdf')
     or p_size_bytes is null or p_size_bytes < 1 or p_size_bytes > 5242880 then
    raise exception 'Invalid payment proof upload' using errcode = '22023';
  end if;

  v_token_hash := encode(extensions.digest(p_access_token,'sha256'),'hex');
  v_client_hash := encode(extensions.digest(coalesce(p_client_ip,''),'sha256'),'hex');
  v_window := to_timestamp(floor(extract(epoch from now())/600)*600);
  insert into public.order_payment_submission_limits(token_hash,client_hash,window_start)
  values(v_token_hash,v_client_hash,v_window)
  on conflict(token_hash,client_hash,window_start) do update
    set attempt_count = public.order_payment_submission_limits.attempt_count + 1
    where public.order_payment_submission_limits.attempt_count < 8
  returning attempt_count into v_count;
  delete from public.order_payment_submission_limits where window_start < now() - interval '1 day';
  if v_count is null then return jsonb_build_object('rate_limited',true); end if;

  select * into v_order from public.orders
  where order_access_token_hash = v_token_hash
    and order_access_token_revoked_at is null
    and order_access_token_expires_at > now()
  for update;
  if not found or v_order.order_status = 'cancelled' or v_order.payment_status = 'paid' then
    raise exception 'Order access expired or invalid' using errcode = 'P0002';
  end if;

  select * into v_payment from public.order_payments
  where vendor_id = v_order.vendor_id and storefront_id = v_order.storefront_id
    and order_id = v_order.id and is_current
  for update;
  if not found or v_payment.method_type <> 'bank_transfer'
     or v_payment.status not in ('pending','awaiting_confirmation')
     or v_order.payment_status not in ('unpaid','pending_confirmation') then
    raise exception 'Payment proof upload is unavailable' using errcode = '55000';
  end if;

  v_object_key := 'payment-proofs/' || v_order.vendor_id::text || '/' || v_order.storefront_id::text
    || '/' || v_order.id::text || '/' || v_payment.id::text || '/' || v_proof_id::text;
  v_reservation_id := public.reserve_vendor_storage_upload(
    v_order.vendor_id, v_proof_id, v_object_key, p_size_bytes
  );

  insert into public.order_payment_proofs(
    id, vendor_id, storefront_id, order_id, order_payment_id, original_filename,
    content_type, size_bytes, storage_reservation_id
  ) values (
    v_proof_id, v_order.vendor_id, v_order.storefront_id, v_order.id, v_payment.id,
    v_file_name, p_content_type, p_size_bytes, v_reservation_id
  ) returning * into v_proof;

  return jsonb_build_object(
    'proof_id', v_proof.id,
    'object_key', v_proof.object_key,
    'max_bytes', 5242880
  );
end;
$$;

create or replace function public.finalize_order_payment_proof(
  p_proof_id uuid,
  p_access_token text,
  p_reference text,
  p_note text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders%rowtype;
  v_payment public.order_payments%rowtype;
  v_proof public.order_payment_proofs%rowtype;
  v_token_hash text;
  v_previous_payment_status text;
  v_payment_event_previous text;
  v_reference text := nullif(btrim(coalesce(p_reference,'')),'');
  v_note text := nullif(btrim(coalesce(p_note,'')),'');
begin
  if p_proof_id is null or p_access_token is null or p_access_token !~ '^[0-9a-f]{64}$'
     or char_length(coalesce(p_reference,'')) not between 1 and 120
     or char_length(coalesce(p_note,'')) > 500 then
    raise exception 'Invalid payment proof submission' using errcode = '22023';
  end if;

  v_token_hash := encode(extensions.digest(p_access_token,'sha256'),'hex');
  select * into v_order from public.orders
  where order_access_token_hash = v_token_hash
    and order_access_token_revoked_at is null
    and order_access_token_expires_at > now()
  for update;
  if not found then
    raise exception 'Order access expired or invalid' using errcode = 'P0002';
  end if;

  select * into v_payment from public.order_payments
  where vendor_id = v_order.vendor_id and storefront_id = v_order.storefront_id
    and order_id = v_order.id and is_current
  for update;
  if not found or v_payment.method_type <> 'bank_transfer' then
    raise exception 'Payment proof submission is unavailable' using errcode = '55000';
  end if;

  select * into v_proof from public.order_payment_proofs
  where id = p_proof_id and vendor_id = v_order.vendor_id and storefront_id = v_order.storefront_id
    and order_id = v_order.id and order_payment_id = v_payment.id
  for update;
  if not found then
    raise exception 'Payment proof upload not found' using errcode = 'P0002';
  end if;
  if v_proof.status = 'uploaded' then
    return jsonb_build_object('submitted',true,'already_uploaded',true,'proof_id',v_proof.id);
  end if;
  if v_proof.status <> 'pending' then
    raise exception 'Payment proof upload can no longer be submitted' using errcode = '55000';
  end if;
  if v_order.order_status = 'cancelled' or v_order.payment_status = 'paid'
     or v_payment.status not in ('pending','awaiting_confirmation')
     or v_order.payment_status not in ('unpaid','pending_confirmation') then
    raise exception 'Payment proof submission is unavailable' using errcode = '55000';
  end if;

  v_previous_payment_status := v_order.payment_status;
  v_payment_event_previous := v_payment.status;

  update public.order_payment_proofs
  set status = 'superseded', superseded_at = now(), updated_at = now()
  where vendor_id = v_order.vendor_id and storefront_id = v_order.storefront_id
    and order_id = v_order.id and order_payment_id = v_payment.id and status = 'uploaded';

  update public.order_payment_proofs
  set status = 'uploaded', uploaded_at = now(), updated_at = now()
  where id = v_proof.id;

  if not public.complete_vendor_storage_upload(v_proof.storage_reservation_id, v_proof.size_bytes) then
    raise exception 'Payment proof storage reservation could not be completed' using errcode = '55000';
  end if;

  update public.order_payments
  set status = 'awaiting_confirmation', reference = v_reference, updated_at = now()
  where id = v_payment.id;

  update public.orders
  set payment_status = 'pending_confirmation'
  where id = v_order.id and payment_status = 'unpaid';

  insert into public.order_payment_events(
    vendor_id, storefront_id, order_id, order_payment_id, order_payment_proof_id,
    previous_status, new_status, actor_type, reference, note
  ) values (
    v_order.vendor_id, v_order.storefront_id, v_order.id, v_payment.id, v_proof.id,
    v_payment_event_previous, 'awaiting_confirmation', 'customer', v_reference, v_note
  );

  if v_previous_payment_status = 'unpaid' then
    insert into public.order_status_history(
      vendor_id, storefront_id, order_id, status_kind, previous_status, new_status, actor_type
    ) values (
      v_order.vendor_id, v_order.storefront_id, v_order.id, 'payment',
      v_previous_payment_status, 'pending_confirmation', 'customer'
    );
  end if;

  return jsonb_build_object('submitted',true,'already_uploaded',false,'proof_id',v_proof.id);
end;
$$;

create or replace function public.cancel_order_payment_proof(
  p_proof_id uuid,
  p_access_token text
) returns boolean language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders%rowtype;
  v_proof public.order_payment_proofs%rowtype;
begin
  if p_proof_id is null or p_access_token is null or p_access_token !~ '^[0-9a-f]{64}$' then
    raise exception 'Invalid payment proof upload' using errcode = '22023';
  end if;
  select * into v_order from public.orders
  where order_access_token_hash = encode(extensions.digest(p_access_token,'sha256'),'hex')
    and order_access_token_revoked_at is null
    and order_access_token_expires_at > now()
  for update;
  if not found then
    raise exception 'Order access expired or invalid' using errcode = 'P0002';
  end if;
  select * into v_proof from public.order_payment_proofs
  where id = p_proof_id and vendor_id = v_order.vendor_id and storefront_id = v_order.storefront_id
    and order_id = v_order.id
  for update;
  if not found then return false; end if;
  if v_proof.status = 'failed' then return true; end if;
  if v_proof.status <> 'pending' then return false; end if;
  update public.order_payment_proofs
  set status = 'failed', updated_at = now()
  where id = v_proof.id;
  perform public.cancel_vendor_storage_upload(v_proof.storage_reservation_id);
  return true;
end;
$$;

create or replace function public.reject_order_payment(
  p_storefront_id uuid,
  p_order_id uuid,
  p_reason text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders%rowtype;
  v_payment public.order_payments%rowtype;
  v_proof public.order_payment_proofs%rowtype;
  v_actor uuid := auth.uid();
  v_reason text := btrim(coalesce(p_reason,''));
begin
  if v_reason = '' or char_length(v_reason) > 500 then
    raise exception 'A payment rejection reason of 500 characters or fewer is required' using errcode = '22023';
  end if;
  select * into v_order from public.orders
  where id = p_order_id and storefront_id = p_storefront_id
  for update;
  if not found or v_actor is null
     or not exists(select 1 from public.storefronts s
       where s.vendor_id = v_order.vendor_id and s.id = p_storefront_id and s.deleted_at is null)
     or not app_private.has_storefront_permission(v_order.vendor_id, p_storefront_id, 'payments:confirm') then
    raise exception 'Order not found or payment permission denied' using errcode = 'P0002';
  end if;
  if v_order.payment_status <> 'pending_confirmation' or v_order.order_status = 'cancelled' then
    raise exception 'This payment is not awaiting confirmation' using errcode = '55000';
  end if;
  select * into v_payment from public.order_payments
  where vendor_id = v_order.vendor_id and storefront_id = p_storefront_id
    and order_id = v_order.id and is_current
  for update;
  if not found or v_payment.status <> 'awaiting_confirmation' then
    raise exception 'This payment is not awaiting confirmation' using errcode = '55000';
  end if;
  select * into v_proof from public.order_payment_proofs
  where vendor_id = v_order.vendor_id and storefront_id = p_storefront_id
    and order_id = v_order.id and order_payment_id = v_payment.id and status = 'uploaded'
  order by uploaded_at desc, id desc
  limit 1
  for update;

  if found then
    update public.order_payment_proofs
    set status = 'rejected', rejected_at = now(), rejected_by_user_id = v_actor,
        rejection_reason = v_reason, updated_at = now()
    where id = v_proof.id;
  end if;

  update public.order_payments set status = 'pending', updated_at = now() where id = v_payment.id;
  update public.orders set payment_status = 'unpaid'
  where id = v_order.id and storefront_id = p_storefront_id and payment_status = 'pending_confirmation';

  insert into public.order_payment_events(
    vendor_id, storefront_id, order_id, order_payment_id, order_payment_proof_id,
    previous_status, new_status, actor_type, actor_user_id, reference, note
  ) values (
    v_order.vendor_id, p_storefront_id, v_order.id, v_payment.id, v_proof.id,
    'awaiting_confirmation', 'pending', 'vendor', v_actor, v_payment.reference, v_reason
  );
  insert into public.order_status_history(
    vendor_id, storefront_id, order_id, status_kind, previous_status, new_status,
    actor_type, actor_user_id, reason
  ) values (
    v_order.vendor_id, p_storefront_id, v_order.id, 'payment',
    'pending_confirmation', 'unpaid', 'vendor', v_actor, v_reason
  );

  return jsonb_build_object(
    'order_id', v_order.id,
    'order_status', v_order.order_status,
    'payment_status', 'unpaid',
    'proof_id', v_proof.id,
    'rejected', true
  );
end;
$$;

create or replace function app_private.guard_order_financial_scope()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_vendor_id uuid;
  v_storefront_id uuid;
  v_order_id uuid;
  v_payment_id uuid;
begin
  if tg_op = 'DELETE' then return old; end if;
  v_vendor_id := new.vendor_id;
  v_storefront_id := new.storefront_id;
  if v_vendor_id is null or v_storefront_id is null or not exists (
    select 1 from public.storefronts s
    where s.vendor_id = v_vendor_id and s.id = v_storefront_id and s.deleted_at is null
  ) then
    raise exception 'Active Storefront ownership is required' using errcode = '23503';
  end if;
  if tg_table_name = 'orders' then return new; end if;
  v_order_id := new.order_id;
  if v_order_id is null or not exists (
    select 1 from public.orders o
    where o.vendor_id = v_vendor_id and o.storefront_id = v_storefront_id and o.id = v_order_id
  ) then
    raise exception 'Order does not belong to this Storefront' using errcode = '23503';
  end if;
  if tg_table_name in ('order_payment_events','order_payment_proofs') then
    v_payment_id := new.order_payment_id;
    if v_payment_id is null or not exists (
      select 1 from public.order_payments p
      where p.vendor_id = v_vendor_id and p.storefront_id = v_storefront_id
        and p.order_id = v_order_id and p.id = v_payment_id
    ) then
      raise exception 'Payment attempt does not belong to this Order and Storefront' using errcode = '23503';
    end if;
  end if;
  if tg_op = 'UPDATE' then
    if old.order_id is distinct from new.order_id then
      raise exception 'Order ownership cannot be reassigned' using errcode = '42501';
    end if;
    if tg_table_name in ('order_payment_events','order_payment_proofs')
       and old.order_payment_id is distinct from new.order_payment_id then
      raise exception 'Payment attempt ownership cannot be reassigned' using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;

create or replace function public.submit_order_payment_details(
  p_access_token text,
  p_reference text,
  p_note text,
  p_client_ip text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders%rowtype;
  v_payment public.order_payments%rowtype;
  v_token_hash text;
  v_client_hash text;
  v_window timestamptz;
  v_count integer;
begin
  if p_access_token is null or p_access_token !~ '^[0-9a-f]{64}$'
     or char_length(coalesce(p_reference,'')) not between 1 and 120
     or char_length(coalesce(p_note,'')) > 500
     or char_length(coalesce(p_client_ip,'')) > 64 then
    raise exception 'Invalid payment submission' using errcode = '22023';
  end if;
  v_token_hash := encode(extensions.digest(p_access_token,'sha256'),'hex');
  v_client_hash := encode(extensions.digest(coalesce(p_client_ip,''),'sha256'),'hex');
  v_window := to_timestamp(floor(extract(epoch from now())/600)*600);
  insert into public.order_payment_submission_limits(token_hash,client_hash,window_start)
  values(v_token_hash,v_client_hash,v_window)
  on conflict(token_hash,client_hash,window_start) do update
    set attempt_count = public.order_payment_submission_limits.attempt_count + 1
    where public.order_payment_submission_limits.attempt_count < 8
  returning attempt_count into v_count;
  delete from public.order_payment_submission_limits where window_start < now() - interval '1 day';
  if v_count is null then return jsonb_build_object('submitted',false,'rate_limited',true); end if;
  select * into v_order from public.orders
  where order_access_token_hash = v_token_hash
    and order_access_token_revoked_at is null
    and order_access_token_expires_at > now()
  for update;
  if not found or v_order.order_status = 'cancelled' then
    raise exception 'Order access expired or invalid' using errcode = 'P0002';
  end if;
  select * into v_payment from public.order_payments
  where order_id = v_order.id and storefront_id = v_order.storefront_id and is_current
  for update;
  if not found
     or v_payment.status not in ('pending','awaiting_confirmation')
     or v_payment.method_type <> 'custom_instructions' then
    raise exception 'Payment submission is unavailable' using errcode = '55000';
  end if;
  if v_payment.status = 'awaiting_confirmation' then
    update public.order_payments
    set reference = nullif(btrim(p_reference),''), updated_at = now()
    where id = v_payment.id;
    return jsonb_build_object('submitted',true,'already_pending',true);
  end if;
  update public.order_payments
  set status = 'awaiting_confirmation', reference = nullif(btrim(p_reference),''), updated_at = now()
  where id = v_payment.id;
  update public.orders set payment_status = 'pending_confirmation'
  where id = v_order.id and payment_status = 'unpaid';
  insert into public.order_payment_events(
    vendor_id, storefront_id, order_id, order_payment_id, previous_status, new_status,
    actor_type, reference, note
  ) values (
    v_order.vendor_id, v_order.storefront_id, v_order.id, v_payment.id, v_payment.status,
    'awaiting_confirmation', 'customer', nullif(btrim(p_reference),''), nullif(btrim(p_note),'')
  );
  insert into public.order_status_history(
    vendor_id, storefront_id, order_id, status_kind, previous_status, new_status, actor_type
  ) values (
    v_order.vendor_id, v_order.storefront_id, v_order.id, 'payment',
    v_order.payment_status, 'pending_confirmation', 'customer'
  );
  return jsonb_build_object('submitted',true,'already_pending',false);
end;
$$;

create or replace function public.get_public_order(p_token text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'order_number',o.order_number,
    'order_status',o.order_status,
    'payment_status',o.payment_status,
    'currency',o.currency,
    'subtotal_kobo',o.subtotal_kobo,
    'shipping_fee_kobo',o.shipping_fee_kobo,
    'total_kobo',o.total_kobo,
    'customer_name',o.customer_name_snapshot,
    'delivery_method',o.delivery_method,
    'delivery_address_line1',o.delivery_address_line1,
    'delivery_city',o.delivery_city,
    'delivery_state',o.delivery_state,
    'payment_method_type',o.payment_method_type_snapshot,
    'payment_method_label',o.payment_method_label_snapshot,
    'payment_instructions',o.payment_instructions_snapshot,
    'payment_public_config',o.payment_public_config_snapshot,
    'payment_proof_status',(
      select pp.status from public.order_payment_proofs pp
      where pp.vendor_id=o.vendor_id and pp.storefront_id=o.storefront_id and pp.order_id=o.id
        and pp.order_payment_id=p.id
      order by pp.created_at desc, pp.id desc limit 1
    ),
    'payment_rejection_reason',(
      select pp.rejection_reason from public.order_payment_proofs pp
      where pp.vendor_id=o.vendor_id and pp.storefront_id=o.storefront_id and pp.order_id=o.id
        and pp.order_payment_id=p.id and pp.status='rejected'
      order by pp.rejected_at desc nulls last, pp.id desc limit 1
    ),
    'placed_at',o.placed_at,
    'items',coalesce((
      select jsonb_agg(jsonb_build_object(
        'name',oi.product_name_snapshot,'variant',oi.variant_name_snapshot,'sku',oi.sku_snapshot,
        'options',oi.option_values_snapshot,'quantity',oi.quantity,
        'unit_price_kobo',oi.unit_price_kobo,'line_total_kobo',oi.line_total_kobo
      ) order by oi.id)
      from public.order_items oi
      where oi.vendor_id=o.vendor_id and oi.storefront_id=o.storefront_id and oi.order_id=o.id
    ),'[]'::jsonb)
  )
  from public.orders o
  join public.vendor_payment_methods pm
    on pm.vendor_id=o.vendor_id and pm.storefront_id=o.storefront_id and pm.id=o.selected_payment_method_id
  left join public.order_payments p
    on p.vendor_id=o.vendor_id and p.storefront_id=o.storefront_id and p.order_id=o.id and p.is_current
  join public.storefronts s on s.vendor_id=o.vendor_id and s.id=o.storefront_id
  where o.order_access_token_hash=encode(extensions.digest(coalesce(p_token,''),'sha256'),'hex')
    and o.order_access_token_revoked_at is null
    and o.order_access_token_expires_at>now()
$$;

drop trigger if exists order_payment_proofs_enforce_storefront_access on public.order_payment_proofs;
create trigger order_payment_proofs_enforce_storefront_access
before insert or update or delete on public.order_payment_proofs
for each row execute function app_private.enforce_storefront_access();

drop trigger if exists order_payment_proofs_storefront_ownership_guard on public.order_payment_proofs;
create trigger order_payment_proofs_storefront_ownership_guard
before update on public.order_payment_proofs
for each row execute function app_private.guard_storefront_order_ownership();

drop trigger if exists order_payment_proofs_order_financial_scope on public.order_payment_proofs;
create trigger order_payment_proofs_order_financial_scope
before insert or update on public.order_payment_proofs
for each row execute function app_private.guard_order_financial_scope();

revoke all on public.order_payment_proofs from public,anon,authenticated,service_role;
grant select on public.order_payment_proofs to authenticated;
grant all on public.order_payment_proofs to service_role;

revoke all on function public.reserve_order_payment_proof(text,text,text,text,integer) from public,anon,authenticated,service_role;
grant execute on function public.reserve_order_payment_proof(text,text,text,text,integer) to service_role;
revoke all on function public.finalize_order_payment_proof(uuid,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.finalize_order_payment_proof(uuid,text,text,text) to service_role;
revoke all on function public.cancel_order_payment_proof(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.cancel_order_payment_proof(uuid,text) to service_role;
revoke all on function public.reject_order_payment(uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.reject_order_payment(uuid,uuid,text) to authenticated;
revoke all on function public.submit_order_payment_details(text,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.submit_order_payment_details(text,text,text,text) to service_role;
revoke all on function public.get_public_order(text) from public,anon,authenticated,service_role;
grant execute on function public.get_public_order(text) to anon,authenticated,service_role;
revoke all on function app_private.guard_order_financial_scope() from public,anon,authenticated,service_role;

commit;
