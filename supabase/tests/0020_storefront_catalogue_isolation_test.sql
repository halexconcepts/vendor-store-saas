\set ON_ERROR_STOP on
begin;

create schema zuta_0020_test;
create table zuta_0020_test.ids(k text primary key,v uuid not null);
create function zuta_0020_test.id(p_key text) returns uuid language sql stable as $$ select v from zuta_0020_test.ids where k=p_key $$;
create function zuta_0020_test.storefront_slug(p_storefront_id uuid) returns text
language sql stable security definer set search_path = '' as $$
  select s.slug from public.storefronts s where s.id=p_storefront_id
$$;
create function zuta_0020_test.assert(p_ok boolean,p_label text) returns void language plpgsql as $$
begin if p_ok then raise notice 'PASS: %',p_label; else raise exception 'FAIL: %',p_label using errcode='P0001'; end if; end;
$$;
create function zuta_0020_test.expect_error(p_label text,p_sql text) returns void language plpgsql as $$
begin execute p_sql; raise exception 'FAIL: % (expected error)',p_label using errcode='P0001';
exception when raise_exception then if sqlerrm like 'FAIL: %' then raise; end if; raise notice 'PASS: %',p_label;
when others then raise notice 'PASS: %',p_label; end;
$$;
create function zuta_0020_test.count_public_product(p_slug text,p_id uuid) returns integer
language sql stable security definer set search_path = '' as $$
  select count(*)::integer from pg_catalog.jsonb_array_elements(public.get_public_storefront_catalog(p_slug)->'products') p
  where p->>'id'=p_id::text
$$;
grant usage on schema zuta_0020_test to authenticated,anon;
grant select on zuta_0020_test.ids to authenticated,anon;
grant execute on function zuta_0020_test.id(text),zuta_0020_test.assert(boolean,text),
  zuta_0020_test.expect_error(text,text),zuta_0020_test.count_public_product(text,uuid),
  zuta_0020_test.storefront_slug(uuid) to authenticated,anon;

select zuta_0020_test.assert((select count(*)=11 from pg_catalog.pg_attribute a
  where a.attrelid in ('public.categories'::regclass,'public.tags'::regclass,'public.product_tags'::regclass,
    'public.product_attributes'::regclass,'public.product_attribute_values'::regclass,'public.products'::regclass,
    'public.product_options'::regclass,'public.product_option_values'::regclass,'public.product_variants'::regclass,
    'public.product_variant_option_values'::regclass,'public.product_images'::regclass)
    and a.attname='storefront_id' and a.attnotnull and not a.attisdropped),
  'all catalogue tables require Storefront ownership');
select zuta_0020_test.assert((select count(*)>=16 from pg_catalog.pg_constraint c
  where c.connamespace='public'::regnamespace and c.contype='f' and c.convalidated
    and pg_catalog.pg_get_constraintdef(c.oid) like '%storefront_id%'),
  'validated composite ownership foreign keys are installed across catalogue relationships');
select zuta_0020_test.assert(not has_table_privilege('anon','public.products','SELECT')
  and not has_table_privilege('anon','public.product_images','SELECT')
  and has_function_privilege('anon','public.get_public_storefront_catalog(text)','EXECUTE'),
  'anonymous users receive the curated public projection instead of raw catalogue tables');
select zuta_0020_test.assert((select count(*)=11 from pg_catalog.pg_trigger t
  where t.tgrelid in ('public.categories'::regclass,'public.tags'::regclass,'public.product_tags'::regclass,
    'public.product_attributes'::regclass,'public.product_attribute_values'::regclass,'public.products'::regclass,
    'public.product_options'::regclass,'public.product_option_values'::regclass,'public.product_variants'::regclass,
    'public.product_variant_option_values'::regclass,'public.product_images'::regclass)
    and t.tgfoid='app_private.guard_storefront_catalog_write()'::regprocedure
    and not t.tgisinternal and t.tgenabled<>'D'),
  'catalogue write guard is enabled for every catalogue table');

do $$
declare v_owner uuid:=gen_random_uuid(); v_manager uuid:=gen_random_uuid(); v_staff uuid:=gen_random_uuid(); v_other uuid:=gen_random_uuid(); v_draft_owner uuid:=gen_random_uuid();
  v_vendor uuid:=gen_random_uuid(); v_other_vendor uuid:=gen_random_uuid(); v_draft_vendor uuid:=gen_random_uuid(); v_old uuid:=gen_random_uuid(); v_active uuid:=gen_random_uuid(); v_other_store uuid:=gen_random_uuid(); v_draft uuid:=gen_random_uuid();
  v_category uuid:=gen_random_uuid(); v_old_category uuid:=gen_random_uuid(); v_tag uuid:=gen_random_uuid(); v_old_tag uuid:=gen_random_uuid();
  v_attribute uuid:=gen_random_uuid(); v_old_attribute uuid:=gen_random_uuid(); v_value uuid:=gen_random_uuid(); v_old_value uuid:=gen_random_uuid();
  v_product uuid:=gen_random_uuid(); v_public_product uuid:=gen_random_uuid(); v_old_product uuid:=gen_random_uuid(); v_other_product uuid:=gen_random_uuid(); v_draft_product uuid:=gen_random_uuid();
  v_variant uuid:=gen_random_uuid(); v_public_variant uuid:=gen_random_uuid(); v_old_variant uuid:=gen_random_uuid(); v_option uuid:=gen_random_uuid(); v_old_option uuid:=gen_random_uuid();
  v_option_value uuid:=gen_random_uuid(); v_old_option_value uuid:=gen_random_uuid(); v_image uuid:=gen_random_uuid();
begin
  insert into auth.users(instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
  values('00000000-0000-0000-0000-000000000000',v_owner,'authenticated','authenticated','m20-owner-'||v_owner||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_manager,'authenticated','authenticated','m20-manager-'||v_manager||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_staff,'authenticated','authenticated','m20-staff-'||v_staff||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_other,'authenticated','authenticated','m20-other-'||v_other||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_draft_owner,'authenticated','authenticated','m20-draft-'||v_draft_owner||'@example.test','',now(),'{}','{}',now(),now());
  insert into public.vendors(id,owner_user_id,business_name,status)
    values(v_vendor,v_owner,'0020 Catalogue Test','active'),(v_other_vendor,v_other,'0020 Other Vendor','active'),
      (v_draft_vendor,v_draft_owner,'0020 Draft Vendor','active');
  insert into public.vendor_members(vendor_id,user_id,role,status,permissions)
    values(v_vendor,v_manager,'manager','active','{"catalog:manage":true,"orders:manage":true}'),
      (v_vendor,v_staff,'staff','active','{}');
  insert into public.storefronts(id,vendor_id,slug,display_name,status,deleted_at)
    values(v_old,v_vendor,'m20-archived-'||substr(v_old::text,1,8),'Archived','disabled',now()),
      (v_active,v_vendor,'m20-published-'||substr(v_active::text,1,8),'Published','published',null),
      (v_other_store,v_other_vendor,'m20-other-'||substr(v_other_store::text,1,8),'Other','published',null),
      (v_draft,v_draft_vendor,'m20-draft-'||substr(v_draft::text,1,8),'Draft','draft',null);
  insert into public.storefront_members(vendor_id,storefront_id,user_id,status)
    values(v_vendor,v_active,v_manager,'active'),(v_vendor,v_active,v_staff,'active'),
      (v_vendor,v_old,v_manager,'active');
  insert into public.categories(id,vendor_id,storefront_id,name,slug) values
    (v_category,v_vendor,v_active,'Active category','active-category'),(v_old_category,v_vendor,v_old,'Old category','old-category');
  insert into public.tags(id,vendor_id,storefront_id,name,slug) values
    (v_tag,v_vendor,v_active,'Active tag','active-tag'),(v_old_tag,v_vendor,v_old,'Old tag','old-tag');
  insert into public.product_attributes(id,vendor_id,storefront_id,name,slug,input_type) values
    (v_attribute,v_vendor,v_active,'Size','size','select'),(v_old_attribute,v_vendor,v_old,'Old size','old-size','select');
  insert into public.product_attribute_values(id,vendor_id,storefront_id,attribute_id,value,slug) values
    (v_value,v_vendor,v_active,v_attribute,'Small','small'),(v_old_value,v_vendor,v_old,v_old_attribute,'Large','large');
  insert into public.products(id,vendor_id,storefront_id,category_id,name,slug,product_type,status,visibility,currency) values
    (v_product,v_vendor,v_active,v_category,'Active variable','active-variable','variable','draft','public','NGN'),
    (v_public_product,v_vendor,v_active,v_category,'Active public product','active-public-product','simple','draft','public','NGN'),
    (v_old_product,v_vendor,v_old,v_old_category,'Archived product','archived-product','simple','published','public','NGN'),
    (v_other_product,v_other_vendor,v_other_store,null,'Other product','other-product','simple','published','public','NGN'),
    (v_draft_product,v_draft_vendor,v_draft,null,'Draft product','draft-product','simple','published','public','NGN');
  insert into public.product_tags(vendor_id,storefront_id,product_id,tag_id) values(v_vendor,v_active,v_product,v_tag);
  insert into public.product_options(id,vendor_id,storefront_id,product_id,attribute_id) values
    (v_option,v_vendor,v_active,v_product,v_attribute),(v_old_option,v_vendor,v_old,v_old_product,v_old_attribute);
  insert into public.product_option_values(id,vendor_id,storefront_id,product_option_id,attribute_value_id) values
    (v_option_value,v_vendor,v_active,v_option,v_value),(v_old_option_value,v_vendor,v_old,v_old_option,v_old_value);
  insert into public.product_variants(id,vendor_id,storefront_id,product_id,name,sku,price_kobo,is_default,variant_key) values
    (v_variant,v_vendor,v_active,v_product,'Small','M20-ACTIVE',1000,false,'m20-active'),
    (v_public_variant,v_vendor,v_active,v_public_product,'Default','M20-PUBLIC',1000,true,'__default__'),
    (v_old_variant,v_vendor,v_old,v_old_product,'Default','M20-ARCHIVED',2000,true,'__default__');
  update public.products set status='published' where id=v_public_product;
  insert into public.product_variant_option_values(vendor_id,storefront_id,variant_id,product_option_id,attribute_value_id)
    values(v_vendor,v_active,v_variant,v_option,v_value);
  insert into public.product_images(id,vendor_id,storefront_id,product_id,variant_id,r2_key,mime_type,size_bytes)
    values(v_image,v_vendor,v_active,v_product,v_variant,'m20-test-existing-object-key','image/png',123);
  insert into zuta_0020_test.ids values('owner',v_owner),('manager',v_manager),('staff',v_staff),('other',v_other),
    ('vendor',v_vendor),('other_vendor',v_other_vendor),('old',v_old),('active',v_active),('other_store',v_other_store),('draft',v_draft),
    ('category',v_category),('old_category',v_old_category),('tag',v_tag),('old_tag',v_old_tag),('attribute',v_attribute),('old_attribute',v_old_attribute),
    ('value',v_value),('old_value',v_old_value),('product',v_product),('public_product',v_public_product),('old_product',v_old_product),('other_product',v_other_product),('draft_product',v_draft_product),
    ('variant',v_variant),('public_variant',v_public_variant),('old_variant',v_old_variant),('option',v_option),('old_option',v_old_option),('option_value',v_option_value),
    ('old_option_value',v_old_option_value),('image',v_image);
end $$;

select zuta_0020_test.assert((select count(*)=3 from public.products where id in (zuta_0020_test.id('product'),zuta_0020_test.id('public_product'),zuta_0020_test.id('old_product')))
  and (select count(*)=1 from public.product_images where id=zuta_0020_test.id('image')),
  'existing product and image identifiers and relationships remain intact');

set role authenticated;
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0020_test.id('manager'),'role','authenticated')::text,true);
select zuta_0020_test.assert((select count(*)=2 from public.products where storefront_id=zuta_0020_test.id('active'))
  and (select count(*)=1 from public.categories where storefront_id=zuta_0020_test.id('active')),
  'authorized member reads only the assigned active Storefront catalogue');
insert into public.products(vendor_id,storefront_id,name,slug,product_type,status,visibility,currency)
  values(zuta_0020_test.id('vendor'),zuta_0020_test.id('active'),'New active product','new-active-product','simple','draft','public','NGN');
select zuta_0020_test.assert(exists(select 1 from public.products where slug='new-active-product'
  and vendor_id=zuta_0020_test.id('vendor') and storefront_id=zuta_0020_test.id('active')),
  'product creation stores the authorized Storefront ownership');
select zuta_0020_test.expect_error('cross-Storefront tag cannot attach to product',format(
  'insert into public.product_tags(vendor_id,storefront_id,product_id,tag_id) values (%L,%L,%L,%L)',
  zuta_0020_test.id('vendor'),zuta_0020_test.id('active'),zuta_0020_test.id('product'),zuta_0020_test.id('old_tag')));
select zuta_0020_test.expect_error('cross-Storefront attribute cannot attach to product option',format(
  'insert into public.product_options(vendor_id,storefront_id,product_id,attribute_id) values (%L,%L,%L,%L)',
  zuta_0020_test.id('vendor'),zuta_0020_test.id('active'),zuta_0020_test.id('product'),zuta_0020_test.id('old_attribute')));
select zuta_0020_test.expect_error('cross-Storefront category cannot be assigned to product',format(
  'update public.products set category_id=%L where id=%L',zuta_0020_test.id('old_category'),zuta_0020_test.id('product')));
select zuta_0020_test.expect_error('catalogue ownership cannot be reassigned',format(
  'update public.products set storefront_id=%L where id=%L',zuta_0020_test.id('old'),zuta_0020_test.id('product')));
select zuta_0020_test.assert((select count(*)=0 from public.products where id=zuta_0020_test.id('other_product')),
  'manager cannot read another Vendor catalogue');
select zuta_0020_test.expect_error('manager cannot create product in another Vendor Storefront',format(
  'insert into public.products(vendor_id,storefront_id,name,slug,product_type,status,visibility,currency) values (%L,%L,''Denied'',''denied-m20'',''simple'',''draft'',''public'',''NGN'')',
  zuta_0020_test.id('other_vendor'),zuta_0020_test.id('other_store')));
select zuta_0020_test.assert((select count(*)=1 from public.products where id=zuta_0020_test.id('product') and storefront_id=zuta_0020_test.id('active')),
  'active product update remains available to authorized Storefront catalogue manager');
update public.products set short_description='Updated in active Storefront' where id=zuta_0020_test.id('product');
update public.products set status='archived' where id=zuta_0020_test.id('product');
select zuta_0020_test.assert((select status='archived' from public.products where id=zuta_0020_test.id('product')),
  'authorized product deletion is represented by the existing archive status');
update public.products set status='published' where id=zuta_0020_test.id('product');
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0020_test.id('staff'),'role','authenticated')::text,true);
update public.products set short_description='unauthorized' where id=zuta_0020_test.id('product');
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0020_test.id('manager'),'role','authenticated')::text,true);
select zuta_0020_test.assert((select short_description='Updated in active Storefront' from public.products
  where id=zuta_0020_test.id('product')),'staff without catalog permission cannot change a product');
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0020_test.id('other'),'role','authenticated')::text,true);
select zuta_0020_test.assert((select count(*)=0 from public.products where id=zuta_0020_test.id('product')),
  'other Vendor cannot read private catalogue rows');
reset role;

set role anon;
select set_config('request.jwt.claims','{"role":"anon"}',true);
select zuta_0020_test.assert(zuta_0020_test.count_public_product(
  zuta_0020_test.storefront_slug(zuta_0020_test.id('active')),zuta_0020_test.id('public_product'))=1,
  'published public Storefront exposes its own published product');
select zuta_0020_test.assert(zuta_0020_test.count_public_product(
  zuta_0020_test.storefront_slug(zuta_0020_test.id('active')),zuta_0020_test.id('old_product'))=0
  and zuta_0020_test.count_public_product(zuta_0020_test.storefront_slug(zuta_0020_test.id('other_store')),
    zuta_0020_test.id('product'))=0,
  'public catalogue cannot expose archived or cross-Vendor products');
select zuta_0020_test.assert(zuta_0020_test.count_public_product(
  zuta_0020_test.storefront_slug(zuta_0020_test.id('draft')),zuta_0020_test.id('draft_product'))=0,
  'Draft Storefront catalogue is not public');
select zuta_0020_test.assert(not has_table_privilege('anon','public.product_images','SELECT'),
  'public clients cannot read image metadata or R2 keys');

reset role;
rollback;
\echo 'RESULT: Migration 0020 catalogue ownership, RLS, public projection, child isolation and image metadata regression tests passed; transaction rolled back.'
