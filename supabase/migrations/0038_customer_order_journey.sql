begin;

drop function if exists public.create_public_storefront_order(uuid,jsonb,jsonb,uuid,jsonb,text);
drop function if exists public.create_vendor_order(uuid,text,jsonb,jsonb,uuid,jsonb,text,uuid);

create or replace function public.create_vendor_order(
  p_storefront_id uuid,
  p_channel text,
  p_customer jsonb,
  p_delivery jsonb,
  p_payment_method_id uuid,
  p_lines jsonb,
  p_idempotency_key text default null,
  p_vendor_id uuid default null,
  p_order_access_token text default null,
  p_invoice_access_token text default null
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := auth.uid();
  v_vendor_id uuid := p_vendor_id;
  v_method public.vendor_payment_methods%rowtype;
  v_product public.products%rowtype;
  v_variant public.product_variants%rowtype;
  v_inv public.inventory_items%rowtype;
  v_settings public.vendor_settings%rowtype;
  v_sf_settings public.storefront_settings%rowtype;
  v_line jsonb;
  v_order_id uuid := gen_random_uuid();
  v_item_id uuid;
  v_customer_id uuid;
  v_order_no text;
  v_invoice_no text;
  v_token text;
  v_invoice_token text;
  v_subtotal bigint := 0;
  v_ship bigint := 0;
  v_total bigint;
  v_free bigint;
  v_expiry integer;
  v_quantity integer;
  v_unit bigint;
  v_counter public.order_number_counters%rowtype;
  v_name text;
  v_phone text;
  v_email text;
  v_delivery text;
  v_options jsonb;
  v_image text;
  v_state text;
  v_payment_config jsonb := '{}'::jsonb;
begin
  if p_storefront_id is null then
    raise exception 'Storefront is required' using errcode = '22023';
  end if;
  if p_channel not in ('storefront','manual','whatsapp') then
    raise exception 'Invalid sales channel' using errcode = '22023';
  end if;
  if (p_order_access_token is not null or p_invoice_access_token is not null)
     and (coalesce(p_order_access_token,'') !~ '^[0-9a-f]{64}$'
       or coalesce(p_invoice_access_token,'') !~ '^[0-9a-f]{64}$') then
    raise exception 'Invalid checkout access token' using errcode = '22023';
  end if;

  if v_vendor_id is null then
    select s.vendor_id into v_vendor_id
    from public.storefronts s
    join public.vendors v on v.id = s.vendor_id
    where s.id = p_storefront_id
      and s.status = 'published' and s.deleted_at is null and v.status = 'active';
  end if;

  if v_actor is null then
    if p_channel <> 'storefront'
       or v_vendor_id is null
       or not exists (
         select 1 from public.storefronts s
         join public.vendors v on v.id = s.vendor_id
         where s.id = p_storefront_id
           and s.vendor_id = v_vendor_id
           and s.status = 'published'
           and s.deleted_at is null
           and v.status = 'active'
       ) then
      raise exception 'Published storefront unavailable' using errcode = '42501';
    end if;
  else
    if v_vendor_id is null
       or not exists (
         select 1 from public.storefronts s
         where s.id = p_storefront_id and s.vendor_id = v_vendor_id and s.deleted_at is null
       )
       or not app_private.has_storefront_permission(v_vendor_id, p_storefront_id, 'orders:manage') then
      raise exception 'Order permission required' using errcode = '42501';
    end if;
  end if;

  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) not between 1 and 50 then
    raise exception 'Invalid order items' using errcode = '22023';
  end if;

  if p_idempotency_key is not null then
    if char_length(p_idempotency_key) not between 16 and 128 then
      raise exception 'Invalid idempotency key' using errcode = '22023';
    end if;
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_vendor_id::text || ':' || p_idempotency_key, 0));
    if exists (
      select 1 from public.orders
      where vendor_id = v_vendor_id and storefront_id = p_storefront_id and idempotency_key = p_idempotency_key
    ) then
      if p_order_access_token is not null and not exists (
        select 1
        from public.orders o
        join public.invoices i
          on i.vendor_id = o.vendor_id and i.storefront_id = o.storefront_id and i.order_id = o.id
        where o.vendor_id = v_vendor_id and o.storefront_id = p_storefront_id and o.idempotency_key = p_idempotency_key
          and o.order_access_token_hash = encode(extensions.digest(p_order_access_token,'sha256'),'hex')
          and i.access_token_hash = encode(extensions.digest(p_invoice_access_token,'sha256'),'hex')
      ) then
        raise exception 'Idempotency key is already associated with another checkout' using errcode = '22023';
      end if;
      return (
        select jsonb_build_object(
          'order_id',o.id,
          'order_number',o.order_number,
          'total_kobo',o.total_kobo,
          'order_status',o.order_status,
          'payment_status',o.payment_status,
          'already_created',true,
          'order_access_token',case
            when p_order_access_token is not null
              and o.order_access_token_hash = encode(extensions.digest(p_order_access_token,'sha256'),'hex')
            then p_order_access_token end,
          'invoice_access_token',case
            when p_invoice_access_token is not null
              and i.access_token_hash = encode(extensions.digest(p_invoice_access_token,'sha256'),'hex')
            then p_invoice_access_token end
        )
        from public.orders o
        join public.invoices i
          on i.vendor_id = o.vendor_id and i.storefront_id = o.storefront_id and i.order_id = o.id
        where o.vendor_id = v_vendor_id and o.storefront_id = p_storefront_id and o.idempotency_key = p_idempotency_key
      );
    end if;
    if exists (
      select 1 from public.orders
      where vendor_id = v_vendor_id and idempotency_key = p_idempotency_key
    ) then
      raise exception 'Idempotency key is already used for another Storefront' using errcode = '22023';
    end if;
  end if;

  v_name := nullif(btrim(p_customer->>'name'),'');
  v_phone := nullif(btrim(p_customer->>'phone'),'');
  v_email := nullif(lower(btrim(p_customer->>'email')),'');
  if v_name is null or (v_phone is null and v_email is null) then
    raise exception 'Customer name and phone or email are required' using errcode = '22023';
  end if;

  select * into v_method from public.vendor_payment_methods
  where id = p_payment_method_id and vendor_id = v_vendor_id and storefront_id = p_storefront_id and is_active
  for share;
  if not found then
    raise exception 'Payment method unavailable' using errcode = 'P0002';
  end if;

  select * into v_settings from public.vendor_settings where vendor_id = v_vendor_id;
  if not found then
    raise exception 'Vendor settings unavailable' using errcode = '55000';
  end if;
  select * into v_sf_settings from public.storefront_settings where vendor_id = v_vendor_id and storefront_id = p_storefront_id;
  if not found then
    raise exception 'Storefront settings unavailable' using errcode = '55000';
  end if;
  v_ship := v_sf_settings.flat_delivery_fee_kobo;
  v_free := v_sf_settings.free_delivery_threshold_kobo;
  v_expiry := v_sf_settings.reservation_expiry_minutes;

  v_delivery := coalesce(p_delivery->>'method','pickup');
  if v_delivery not in ('delivery','pickup','digital') then
    raise exception 'Invalid delivery method' using errcode = '22023';
  end if;
  if v_delivery = 'delivery' and (
    nullif(btrim(p_delivery->>'address_line1'),'') is null
    or nullif(btrim(p_delivery->>'city'),'') is null
    or nullif(btrim(p_delivery->>'state'),'') is null
  ) then
    raise exception 'Delivery address is incomplete' using errcode = '22023';
  end if;
  if v_delivery = 'delivery' and not v_sf_settings.delivery_enabled then
    raise exception 'Delivery is disabled' using errcode = '22023';
  end if;
  if v_delivery = 'pickup' and not v_sf_settings.pickup_enabled then
    raise exception 'Pickup is disabled' using errcode = '22023';
  end if;

  for v_line in select value from jsonb_array_elements(p_lines) loop
    v_quantity := (v_line->>'quantity')::integer;
    if v_quantity is null or v_quantity not between 1 and 1000 then
      raise exception 'Invalid item quantity' using errcode = '22023';
    end if;
    select * into v_product from public.products
    where id = (v_line->>'product_id')::uuid
      and vendor_id = v_vendor_id
      and storefront_id = p_storefront_id
      and status = 'published'
    for share;
    if not found then
      raise exception 'Product unavailable' using errcode = 'P0002';
    end if;
    select * into v_variant from public.product_variants
    where id = (v_line->>'variant_id')::uuid
      and vendor_id = v_vendor_id
      and storefront_id = p_storefront_id
      and product_id = v_product.id
      and is_active
      and deleted_at is null
    for share;
    if not found
       or (v_product.product_type = 'variable' and v_variant.is_default)
       or (v_product.product_type <> 'variable' and not v_variant.is_default)
       or v_variant.sku is null then
      raise exception 'Variation unavailable' using errcode = 'P0002';
    end if;
    v_subtotal := v_subtotal + coalesce(v_variant.sale_price_kobo, v_variant.price_kobo)::bigint * v_quantity::bigint;
    if v_subtotal > 9000000000000000 then
      raise exception 'Order total is too large' using errcode = '22003';
    end if;
  end loop;

  if v_delivery = 'delivery' and v_free is not null and v_subtotal >= v_free then
    v_ship := 0;
  end if;
  if v_delivery <> 'delivery' then
    v_ship := 0;
  end if;
  v_total := v_subtotal + v_ship;

  if v_method.method_type = 'bank_transfer' then
    v_payment_config := jsonb_build_object(
      'bank_name', coalesce(v_method.public_config->>'bank_name',''),
      'account_name', coalesce(v_method.public_config->>'account_name',''),
      'account_number', coalesce(v_method.public_config->>'account_number','')
    );
  end if;

  if v_phone is not null then
    insert into public.customers(vendor_id,full_name,phone,phone_normalized,email)
    values(v_vendor_id,v_name,v_phone,nullif(regexp_replace(v_phone,'[^0-9+]','','g'),''),v_email)
    on conflict(vendor_id,phone_normalized) where phone_normalized is not null and deleted_at is null
    do update set full_name=excluded.full_name,phone=excluded.phone,email=coalesce(excluded.email,public.customers.email)
    returning id into v_customer_id;
  else
    insert into public.customers(vendor_id,full_name,email) values(v_vendor_id,v_name,v_email) returning id into v_customer_id;
  end if;

  insert into public.order_number_counters(vendor_id) values(v_vendor_id) on conflict do nothing;
  update public.order_number_counters set next_order_number=next_order_number+1 where vendor_id=v_vendor_id returning * into v_counter;
  v_order_no := coalesce(v_settings.order_number_prefix,'ZN') || '-' || lpad((v_counter.next_order_number-1)::text,6,'0');
  v_token := coalesce(p_order_access_token, encode(extensions.gen_random_bytes(32),'hex'));
  v_invoice_token := coalesce(p_invoice_access_token, encode(extensions.gen_random_bytes(32),'hex'));

  insert into public.orders(
    id,vendor_id,storefront_id,customer_id,order_number,channel,order_status,payment_status,
    subtotal_kobo,shipping_fee_kobo,total_kobo,customer_name_snapshot,customer_phone_snapshot,customer_email_snapshot,
    delivery_method,recipient_name,recipient_phone,delivery_address_line1,delivery_address_line2,delivery_city,delivery_state,
    delivery_landmark,delivery_notes,customer_note,selected_payment_method_id,payment_method_type_snapshot,
    payment_method_label_snapshot,payment_instructions_snapshot,payment_public_config_snapshot,allow_unpaid_fulfillment,
    reservation_expires_at,created_by_user_id,idempotency_key,order_access_token_hash,order_access_token_expires_at
  ) values (
    v_order_id,v_vendor_id,p_storefront_id,v_customer_id,v_order_no,p_channel,'pending','unpaid',
    v_subtotal,v_ship,v_total,v_name,v_phone,v_email,v_delivery,coalesce(p_delivery->>'recipient_name',v_name),coalesce(p_delivery->>'recipient_phone',v_phone),
    p_delivery->>'address_line1',p_delivery->>'address_line2',p_delivery->>'city',p_delivery->>'state',p_delivery->>'landmark',p_delivery->>'notes',p_customer->>'note',
    v_method.id,v_method.method_type,v_method.label,v_method.instructions,v_payment_config,v_method.allow_unpaid_fulfillment,
    now()+make_interval(mins=>greatest(coalesce(v_expiry,60),1)),v_actor,p_idempotency_key,
    encode(extensions.digest(v_token,'sha256'),'hex'),now()+interval '7 days'
  );

  insert into public.order_payments(vendor_id,storefront_id,order_id,method_type,method_label_snapshot,instructions_snapshot,amount_kobo)
  values(v_vendor_id,p_storefront_id,v_order_id,v_method.method_type,v_method.label,v_method.instructions,v_total);

  insert into public.order_status_history(vendor_id,storefront_id,order_id,status_kind,new_status,actor_type,actor_user_id)
  values
    (v_vendor_id,p_storefront_id,v_order_id,'order','pending',case when v_actor is null then 'customer' else 'vendor' end,v_actor),
    (v_vendor_id,p_storefront_id,v_order_id,'payment','unpaid',case when v_actor is null then 'customer' else 'vendor' end,v_actor);

  for v_line in select value from jsonb_array_elements(p_lines) loop
    select * into v_product from public.products
    where id=(v_line->>'product_id')::uuid and vendor_id=v_vendor_id and storefront_id=p_storefront_id;
    select * into v_variant from public.product_variants
    where id=(v_line->>'variant_id')::uuid and vendor_id=v_vendor_id and storefront_id=p_storefront_id and product_id=v_product.id;
    v_quantity := (v_line->>'quantity')::integer;
    v_unit := coalesce(v_variant.sale_price_kobo,v_variant.price_kobo);

    select coalesce(jsonb_agg(jsonb_build_object('option',pa.name,'value',pav.value,'color_hex',pav.color_hex) order by po.position,pov.position),'[]'::jsonb)
    into v_options
    from public.product_variant_option_values pvov
    join public.product_options po on po.id=pvov.product_option_id and po.vendor_id=pvov.vendor_id and po.storefront_id=pvov.storefront_id
    join public.product_attributes pa on pa.id=po.attribute_id and pa.vendor_id=po.vendor_id and pa.storefront_id=po.storefront_id
    join public.product_attribute_values pav on pav.id=pvov.attribute_value_id and pav.vendor_id=pvov.vendor_id and pav.storefront_id=pvov.storefront_id
    join public.product_option_values pov on pov.product_option_id=po.id and pov.attribute_value_id=pav.id and pov.vendor_id=po.vendor_id and pov.storefront_id=po.storefront_id
    where pvov.variant_id=v_variant.id and pvov.vendor_id=v_vendor_id and pvov.storefront_id=p_storefront_id;

    select coalesce(
      (select r2_key from public.product_images
       where vendor_id=v_vendor_id and storefront_id=p_storefront_id and product_id=v_product.id and variant_id=v_variant.id and deleted_at is null
       order by is_primary desc,position limit 1),
      (select r2_key from public.product_images
       where vendor_id=v_vendor_id and storefront_id=p_storefront_id and product_id=v_product.id and variant_id is null and deleted_at is null
       order by is_primary desc,position limit 1)
    ) into v_image;

    select * into v_inv from public.inventory_items
    where vendor_id=v_vendor_id and storefront_id=p_storefront_id and variant_id=v_variant.id
    for update;

    v_state := 'none';
    if found and v_inv.track_inventory then
      if v_inv.quantity_on_hand - v_inv.quantity_reserved < v_quantity then
        raise exception 'Insufficient stock for %',v_product.name using errcode='23514';
      end if;
      update public.inventory_items set quantity_reserved=quantity_reserved+v_quantity where id=v_inv.id returning * into v_inv;
      v_state := 'reserved';
    end if;

    v_item_id := gen_random_uuid();
    insert into public.order_items(
      id,vendor_id,storefront_id,order_id,product_id,variant_id,product_type_snapshot,product_name_snapshot,
      product_slug_snapshot,variant_name_snapshot,sku_snapshot,option_values_snapshot,image_object_key_snapshot,
      regular_price_kobo,sale_price_kobo,unit_price_kobo,quantity,weight_grams_snapshot,length_cm_snapshot,
      width_cm_snapshot,height_cm_snapshot,track_inventory_snapshot,inventory_state
    ) values (
      v_item_id,v_vendor_id,p_storefront_id,v_order_id,v_product.id,v_variant.id,v_product.product_type,v_product.name,
      v_product.slug,v_variant.name,v_variant.sku,v_options,v_image,v_variant.price_kobo,v_variant.sale_price_kobo,
      v_unit,v_quantity,v_variant.weight_grams,v_variant.length_cm,v_variant.width_cm,v_variant.height_cm,
      coalesce(v_inv.track_inventory,false),v_state
    );

    if v_state = 'reserved' then
      insert into public.inventory_movements(
        vendor_id,storefront_id,variant_id,order_id,order_item_id,movement_type,reserved_delta,
        on_hand_after,reserved_after,idempotency_key,actor_type,actor_user_id
      ) values (
        v_vendor_id,p_storefront_id,v_variant.id,v_order_id,v_item_id,'reservation',v_quantity,
        v_inv.quantity_on_hand,v_inv.quantity_reserved,'reserve:'||v_item_id,
        case when v_actor is null then 'system' else 'vendor' end,v_actor
      );
    end if;
  end loop;

  update public.order_number_counters set next_invoice_number=next_invoice_number+1 where vendor_id=v_vendor_id returning * into v_counter;
  v_invoice_no := coalesce(v_settings.invoice_number_prefix,'INV') || '-' || lpad((v_counter.next_invoice_number-1)::text,6,'0');
  insert into public.invoices(vendor_id,storefront_id,order_id,invoice_number,access_token_hash)
  values(v_vendor_id,p_storefront_id,v_order_id,v_invoice_no,encode(extensions.digest(v_invoice_token,'sha256'),'hex'));

  return jsonb_build_object(
    'order_id',v_order_id,
    'order_number',v_order_no,
    'order_status','pending',
    'payment_status','unpaid',
    'total_kobo',v_total,
    'order_access_token',v_token,
    'invoice_access_token',v_invoice_token
  );
end;
$$;

create or replace function public.create_public_storefront_order(
  p_storefront_id uuid,
  p_customer jsonb,
  p_delivery jsonb,
  p_payment_method_id uuid,
  p_lines jsonb,
  p_idempotency_key text default null,
  p_order_access_token text default null,
  p_invoice_access_token text default null
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_vendor_id uuid;
begin
  if auth.uid() is not null then
    raise exception 'Public checkout must use the service boundary' using errcode = '42501';
  end if;
  select s.vendor_id into v_vendor_id
  from public.storefronts s
  join public.vendors v on v.id = s.vendor_id
  where s.id = p_storefront_id
    and s.status = 'published'
    and s.deleted_at is null
    and v.status = 'active';
  if v_vendor_id is null then
    raise exception 'Published storefront unavailable' using errcode = '42501';
  end if;
  return public.create_vendor_order(
    p_storefront_id,'storefront',p_customer,p_delivery,p_payment_method_id,p_lines,p_idempotency_key,
    v_vendor_id,p_order_access_token,p_invoice_access_token
  );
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
    'storefront_slug',s.slug,
    'storefront_name',s.display_name,
    'whatsapp_number',coalesce(
      nullif(btrim(s.whatsapp_number),''),
      nullif(btrim(vp.whatsapp_number),'')
    ),
    'payment_method_type',o.payment_method_type_snapshot,
    'payment_method_label',o.payment_method_label_snapshot,
    'payment_instructions',o.payment_instructions_snapshot,
    'payment_public_config',o.payment_public_config_snapshot,
    'payment_reference',p.reference,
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
    'invoice_number',(
      select i.invoice_number from public.invoices i
      where i.vendor_id=o.vendor_id and i.storefront_id=o.storefront_id and i.order_id=o.id
    ),
    'invoice_status',(
      select i.status from public.invoices i
      where i.vendor_id=o.vendor_id and i.storefront_id=o.storefront_id and i.order_id=o.id
    ),
    'receipt_number',(
      select r.receipt_number from public.receipts r
      where r.vendor_id=o.vendor_id and r.storefront_id=o.storefront_id and r.order_id=o.id
    ),
    'amount_paid_kobo',o.amount_paid_kobo,
    'paid_at',o.paid_at,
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
  left join public.vendor_profiles vp on vp.vendor_id=o.vendor_id
  where o.order_access_token_hash=encode(extensions.digest(coalesce(p_token,''),'sha256'),'hex')
    and o.order_access_token_revoked_at is null
    and o.order_access_token_expires_at>now()
$$;

create or replace function public.get_public_order_invoice(p_order_token text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'invoice_number',i.invoice_number,'status',i.status,'order_number',o.order_number,'currency',o.currency,
    'subtotal_kobo',o.subtotal_kobo,'shipping_fee_kobo',o.shipping_fee_kobo,'discount_kobo',o.discount_kobo,'total_kobo',o.total_kobo,
    'customer_name',o.customer_name_snapshot,'vendor_name',i.vendor_name_snapshot,'vendor_phone',i.vendor_phone_snapshot,
    'due_at',i.due_at,'terms',i.terms_snapshot,'created_at',i.created_at,
    'items',coalesce((
      select jsonb_agg(jsonb_build_object(
        'name',oi.product_name_snapshot,'variant',oi.variant_name_snapshot,'sku',oi.sku_snapshot,
        'options',oi.option_values_snapshot,'quantity',oi.quantity,'unit_price_kobo',oi.unit_price_kobo,'line_total_kobo',oi.line_total_kobo
      ) order by oi.id)
      from public.order_items oi
      where oi.vendor_id=o.vendor_id and oi.storefront_id=o.storefront_id and oi.order_id=o.id
    ),'[]'::jsonb)
  )
  from public.orders o
  join public.invoices i
    on i.vendor_id=o.vendor_id and i.storefront_id=o.storefront_id and i.order_id=o.id
  join public.storefronts s on s.vendor_id=o.vendor_id and s.id=o.storefront_id
  where o.order_access_token_hash=encode(extensions.digest(coalesce(p_order_token,''),'sha256'),'hex')
    and o.order_access_token_revoked_at is null
    and o.order_access_token_expires_at>now()
$$;

create or replace function public.get_public_order_receipt(p_order_token text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'receipt_number',r.receipt_number,'amount_paid_kobo',r.amount_paid_kobo,'order_number',o.order_number,
    'currency',o.currency,'customer_name',o.customer_name_snapshot,'created_at',r.created_at,
    'subtotal_kobo',o.subtotal_kobo,'shipping_fee_kobo',o.shipping_fee_kobo,'total_kobo',o.total_kobo,
    'payment_method_type',o.payment_method_type_snapshot,'payment_method_label',o.payment_method_label_snapshot,
    'vendor_name',i.vendor_name_snapshot,'vendor_phone',i.vendor_phone_snapshot,
    'items',coalesce((
      select jsonb_agg(jsonb_build_object(
        'name',oi.product_name_snapshot,'variant',oi.variant_name_snapshot,'sku',oi.sku_snapshot,
        'options',oi.option_values_snapshot,'quantity',oi.quantity,'unit_price_kobo',oi.unit_price_kobo,'line_total_kobo',oi.line_total_kobo
      ) order by oi.id)
      from public.order_items oi
      where oi.vendor_id=o.vendor_id and oi.storefront_id=o.storefront_id and oi.order_id=o.id
    ),'[]'::jsonb)
  )
  from public.orders o
  join public.receipts r
    on r.vendor_id=o.vendor_id and r.storefront_id=o.storefront_id and r.order_id=o.id
  join public.invoices i
    on i.vendor_id=o.vendor_id and i.storefront_id=o.storefront_id and i.order_id=o.id
  join public.storefronts s on s.vendor_id=o.vendor_id and s.id=o.storefront_id
  where o.order_access_token_hash=encode(extensions.digest(coalesce(p_order_token,''),'sha256'),'hex')
    and o.order_access_token_revoked_at is null
    and o.order_access_token_expires_at>now()
$$;

revoke all on function public.create_vendor_order(uuid,text,jsonb,jsonb,uuid,jsonb,text,uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.create_vendor_order(uuid,text,jsonb,jsonb,uuid,jsonb,text,uuid,text,text) to authenticated;

revoke all on function public.create_public_storefront_order(uuid,jsonb,jsonb,uuid,jsonb,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.create_public_storefront_order(uuid,jsonb,jsonb,uuid,jsonb,text,text,text) to service_role;

revoke all on function public.get_public_order(text),public.get_public_order_invoice(text),public.get_public_order_receipt(text) from public,anon,authenticated,service_role;
grant execute on function public.get_public_order(text),public.get_public_order_invoice(text),public.get_public_order_receipt(text) to anon,authenticated,service_role;

commit;
