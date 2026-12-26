-- Internal order counters and rate-limit state are service/function-only.
alter table public.order_number_counters enable row level security;
alter table public.order_payment_submission_limits enable row level security;
revoke all on public.order_number_counters,public.order_payment_submission_limits from public,anon,authenticated;
grant all on public.order_number_counters,public.order_payment_submission_limits to service_role;
