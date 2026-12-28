begin;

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
    if tg_table_name in ('order_payment_events','order_payment_proofs') then
      if old.order_payment_id is distinct from new.order_payment_id then
        raise exception 'Payment attempt ownership cannot be reassigned' using errcode = '42501';
      end if;
    end if;
  end if;
  return new;
end;
$$;

revoke all on function app_private.guard_order_financial_scope() from public,anon,authenticated,service_role;

commit;
