-- Aşama 8 testleri: sipariş, EFT, kapıda ödeme, mağazadan teslim. Sonunda geri alınır.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

create schema tests;
create table tests.users (name text primary key, id uuid not null, session_id uuid not null);

create function tests.new_user(p_name text, p_role text default null)
returns void language plpgsql as $$
declare
  v_id uuid := gen_random_uuid();
  v_session uuid := gen_random_uuid();
begin
  insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at)
  values (v_id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
    p_name || '@pgtap.test', now());
  insert into auth.sessions (id, user_id) values (v_session, v_id);
  insert into tests.users values (p_name, v_id, v_session);
  insert into public.user_roles (user_id, role_id)
  select v_id, id from public.roles where key = p_role;
end $$;

-- Personel aal2, müşteri aal1 ile çalışır. Hata iletisi de döner.
create function tests.run_as(p_name text, p_sql text, p_aal text default 'aal2')
returns text language plpgsql as $$
declare
  v_user tests.users;
  v_result text;
begin
  select * into v_user from tests.users where name = p_name;
  perform set_config('request.jwt.claims', case when p_name is null then '{"role":"anon"}' else
    json_build_object('sub', v_user.id, 'role', 'authenticated', 'aal', p_aal,
      'session_id', v_user.session_id)::text end, true);
  begin
    perform set_config('role', case when p_name is null then 'anon' else 'authenticated' end, true);
    execute p_sql into v_result;
    perform set_config('role', 'postgres', true);
  exception when others then
    v_result := 'HATA ' || sqlstate || ' ' || sqlerrm;
  end;
  perform set_config('request.jwt.claims', '', true);
  return v_result;
end $$;
create function tests.uid(p_name text) returns uuid language sql as
$$ select id from tests.users where name = p_name $$;

select tests.new_user('a');
select tests.new_user('b');
select tests.new_user('pasif');
select tests.new_user('sa', 'super_admin');
select tests.new_user('sa2', 'super_admin');
select tests.new_user('ad', 'admin');
select tests.new_user('om', 'order_manager');
select tests.new_user('cs', 'customer_service');
select tests.new_user('pm', 'product_manager');
select tests.new_user('sm', 'stock_manager');

-- Ürünler
create table tests.v (name text primary key, id uuid not null);
create function tests.product(p_slug text) returns uuid language plpgsql as $$
declare
  v_id uuid;
begin
  insert into public.products (name, slug, audience, gender, vat_bps, description, material)
  values ('Ürün ' || p_slug, p_slug, 'baby', 'unisex', 1000, 'Açıklama', 'Pamuk') returning id into v_id;
  insert into public.product_categories (product_id, category_id, is_primary)
  select v_id, id, true from public.categories where slug = 't-siparis';
  insert into public.product_images (product_id, path, width, height, alt, sort_order)
  values (v_id, gen_random_uuid() || '.webp', 800, 1000, 'Genel', 0);
  update public.products set status = 'published' where id = v_id;
  return v_id;
end $$;
create function tests.variant(p_name text, p_product uuid, p_size text, p_price bigint, p_stock integer)
returns void language plpgsql as $$
declare
  v_id uuid;
begin
  insert into public.product_variants (product_id, color_id, size_id, sku, price, is_active)
  values (p_product, (select id from public.colors where slug = 'mavi'),
    (select id from public.sizes where code = p_size),
    upper('TST-' || substr(md5(gen_random_uuid()::text), 1, 12)), p_price, true) returning id into v_id;
  insert into tests.v values (p_name, v_id);
  perform private.apply_stock(private.lock_inventory(v_id), p_stock, 'initial', null, gen_random_uuid());
end $$;
create function tests.v(p_name text) returns uuid language sql as $$ select id from tests.v where name = p_name $$;
insert into public.categories (name, slug, sort_order) values ('Sipariş', 't-siparis', 900);
do $$
declare
  x uuid := tests.product('t-o1');
begin
  perform tests.variant('ucuz', x, '3-6A', 10000, 1000);
  perform tests.variant('tam', x, '6-9A', 100000, 1000);
  perform tests.variant('az', x, '9-12A', 99999, 2);
end $$;

create function tests.stock(p_name text) returns text language sql as
$$ select on_hand || '/' || reserved from public.inventory where variant_id = tests.v(p_name) $$;

create sequence tests.n;
create table tests.o (name text primary key, id uuid, no text, token text, key uuid);

create function tests.addr() returns jsonb language sql as
$$ select '{"recipient":"Deneme Kişi","phone":"+905550000000","city":"Eskişehir","district":"Odunpazarı","line":"Deneme Mahallesi 1","postal_code":"26000"}'::jsonb $$;
create function tests.docs() returns jsonb language sql as
$$ select jsonb_agg(id) from (select distinct on (kind) id from public.legal_documents order by kind, version desc) d $$;

create function tests.req(p_total bigint, p_over jsonb default '{}') returns jsonb language sql volatile as $$
  select jsonb_build_object('key', gen_random_uuid(), 'email', 'm' || n || '@ornek.test',
    'phone', '+90555' || lpad(n::text, 7, '0'), 'name', 'Deneme Kişi', 'delivery', 'shipping',
    'payment', 'transfer', 'gift', false, 'expected_total', p_total, 'documents', tests.docs(),
    'address', tests.addr()) || p_over
  from (select nextval('tests.n') as n) x $$;

-- Sepeti doldurur; misafirse kodunu döndürür.
create function tests.fill(p_as text, p_variant text, p_qty integer) returns text language plpgsql as $$
declare
  r text := tests.run_as(p_as, format('select public.cart_add(null, %L, %s)', tests.v(p_variant), p_qty), 'aal1');
begin
  if r like 'HATA%' then raise exception 'sepet: %', r; end if;
  return r::jsonb ->> 'token';
end $$;
-- Misafir siparişini Next sunucusu gizli anahtarla (service_role) verir.
create function tests.place(p_as text, p_token text, p jsonb) returns text language plpgsql volatile as $$
declare
  v_sql text := format('select public.place_order(%L, %L)', p_token, p);
  v_result text;
begin
  if p_as is not null then return tests.run_as(p_as, v_sql, 'aal1'); end if;
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  begin
    perform set_config('role', 'service_role', true);
    execute v_sql into v_result;
    perform set_config('role', 'postgres', true);
  exception when others then
    v_result := 'HATA ' || sqlstate || ' ' || sqlerrm;
  end;
  perform set_config('request.jwt.claims', '', true);
  return v_result;
end $$;

-- Tek adımda sipariş verir ve adıyla saklar.
create function tests.order(p_name text, p_as text, p_variant text, p_qty integer, p_total bigint, p_over jsonb default '{}')
returns text language plpgsql as $$
declare
  v_token text := tests.fill(p_as, p_variant, p_qty);
  r text := tests.place(p_as, v_token, tests.req(p_total, p_over));
begin
  if r like 'HATA%' then return r; end if;
  insert into tests.o select p_name, o.id, o.order_no, r::jsonb ->> 'token', o.idempotency_key
  from public.orders o where o.order_no = r::jsonb ->> 'order_no';
  return 'ok';
end $$;
create function tests.o(p_name text) returns uuid language sql as $$ select id from tests.o where name = p_name $$;
create function tests.st(p_name text) returns text language sql as
$$ select order_status || '/' || payment_status from public.orders where id = tests.o(p_name) $$;
create function tests.call(p_as text, p_fn text, p_name text, p_rest text default '', p_aal text default 'aal2')
returns text language sql as
$$ select tests.run_as(p_as, format('select public.%s(%L%s)', p_fn, tests.o(p_name), p_rest), p_aal) $$;
create function tests.match(p_as text, p_name text, p_amount bigint, p_ref text) returns text language sql volatile as
$$ select tests.call(p_as, 'match_transfer', p_name, format(', %s, %L, %L', p_amount, p_ref, gen_random_uuid())) $$;
create function tests.confirm(p_as text, p_ref text, p_over boolean default false) returns text language sql volatile as
$$ select tests.run_as(p_as, format('select public.confirm_transfer(%L, %L)',
     (select id from public.bank_transfers where reference = p_ref), p_over)) $$;
create function tests.set(p jsonb, p_as text default 'sa') returns text language sql volatile as
$$ select tests.run_as(p_as, format('select public.set_settings(%L)', p)) $$;

-- ---------------------------------------------------------------------------
-- Ayarlar
-- ---------------------------------------------------------------------------
select is(left(tests.set('{"gift_fee": 600}', u), 10), 'HATA 42501', coalesce(u, 'ziyaretçi') || ': ayar değiştiremez')
from unnest(array[null, 'a', 'ad', 'om', 'cs', 'pm', 'sm']) u;
select is(left(tests.run_as('sa', $$ select public.set_settings('{"gift_fee": 600}') $$, 'aal1'), 10), 'HATA 42501', 'iki adımsız ayar değişmez');
select is(tests.run_as(u, 'select count(*) from public.settings'), '0', u || ': ayar okuyamaz') from unnest(array['a', 'om']) u;
-- Aşama 12: Admin yalnızca temel ayarları okur (rapor.test.sql).
select is(tests.run_as('ad', 'select count(*) from public.settings'), '3', 'ad: yalnızca temel ayarları okur');
select is(tests.run_as('sa', 'select count(*) from public.settings'), (select count(*)::text from public.settings), 'Super Admin ayar okur');
select is(left(tests.set(x), 10), 'HATA 22023', 'geçersiz ayar: ' || x::text)
from unnest(array['{"uydurma": 1}', '{"gift_fee": -1}', '{"gift_fee": 1.5}', '{"gift_fee": "5"}', '{"gift_fee": null}',
  '{"phone_check": 1}', '{"transfer_days": 0}', '{"transfer_days": 31}', '{"max_unpaid": 0}', '{"link_days": 366}',
  '{"shipping_vat_bps": 10001}', '{"holidays": "2026-01-01"}', '{"holidays": ["2026-13-01"]}', '{"holidays": [1]}',
  '{"bank_iban": "TR330006100519786457841327", "bank_holder": "X"}', '{"bank_iban": "DE330006100519786457841326", "bank_holder": "X"}',
  '{"bank_iban": "TR330006100519786457841326"}', '{"cod_enabled": true}', '{"pickup_address": " "}',
  '{"test_mode": false}', '[]', '1']::jsonb[]) x;
select is((select value from public.settings where key = 'cod_enabled'), 'false'::jsonb, 'reddedilen ayar yazılmaz');
select is(tests.set('{"bank_iban": "TR330006100519786457841326", "bank_holder": "Deneme"}'), '', 'IBAN girilir');
select is((select count(*) from public.audit_logs where action = 'settings.update' and actor_id = tests.uid('sa')), 2::bigint, 'her değişen ayar geçmişe yazılır');
select is(tests.set('{"bank_holder": "Deneme"}'), '', 'değişmeyen ayar');
select is((select count(*) from public.audit_logs where action = 'settings.update' and actor_id = tests.uid('sa')), 2::bigint, 'değişmeyen ayar yazılmaz');
select is(left(tests.set('{"test_mode": false, "shipping_vat_bps": 2000, "gift_vat_bps": 2000, "cod_vat_bps": 2000}'), 10),
  'HATA 22023', 'taslak metinle deneme modu kapanmaz');
update public.legal_documents set is_draft = false;
select is(left(tests.set('{"test_mode": false}'), 10), 'HATA 22023', 'KDV oranı girilmeden deneme modu kapanmaz');
update public.legal_documents set is_draft = true;

-- İş günü: 27.11.2026 Cuma
select is(private.add_business_days('2026-11-27 10:00+03', 2), '2026-12-01 10:00+03'::timestamptz, 'hafta sonu sayılmaz');
update public.settings set value = '["2026-11-30"]' where key = 'holidays';
select is(private.add_business_days('2026-11-27 10:00+03', 2), '2026-12-02 10:00+03'::timestamptz, 'tatil sayılmaz');
update public.settings set value = '[]' where key = 'holidays';

-- ---------------------------------------------------------------------------
-- Erişim
-- ---------------------------------------------------------------------------
create table tests.tables (t text);
insert into tests.tables select unnest(array['settings', 'orders', 'order_items', 'order_addresses',
  'order_status_history', 'order_access_tokens', 'stock_reservations', 'payments', 'bank_transfers',
  'legal_documents', 'order_legal_acceptances', 'outbox_jobs', 'payment_attempts', 'payment_events',
  'carriers', 'shipments', 'shipment_items', 'shipment_events', 'cod_settlements', 'cod_receipts',
  'cancellation_requests', 'return_requests', 'return_items', 'refund_accounts', 'refunds', 'refund_events']);
select is(left(tests.run_as(null, 'select count(*) from public.' || t), 10), 'HATA 42501', 'ziyaretçi okuyamaz: ' || t) from tests.tables;
select is(left(tests.run_as('sa', 'select count(*) from public.' || t), 10), 'HATA 42501', 'kimse okuyamaz: ' || t)
from unnest(array['order_access_tokens', 'outbox_jobs', 'legal_documents', 'shipments', 'shipment_items', 'shipment_events',
  'cod_settlements', 'cod_receipts', 'cancellation_requests', 'return_requests', 'return_items', 'refund_accounts', 'refunds', 'refund_events']) t;
select is_empty($$ select t, r, x from tests.tables, unnest(array['anon', 'authenticated', 'service_role']) r,
  unnest(array['insert', 'update', 'delete', 'truncate']) x
  where has_table_privilege(r, 'public.' || t, x)
     or case when x in ('insert', 'update') then has_any_column_privilege(r, 'public.' || t, x) else false end $$,
  'bu tablolara kimse doğrudan yazamaz');
select ok((select bool_and(c.relrowsecurity) from pg_class c join tests.tables t on c.oid = ('public.' || t.t)::regclass), 'RLS hepsinde açık');

-- ---------------------------------------------------------------------------
-- Tutar
-- ---------------------------------------------------------------------------
select is(tests.order('k1', null, 'ucuz', 2, 40000), 'ok', 'kargo 200 TL eklenir');
select is(tests.order('k2', null, 'tam', 1, 100000), 'ok', 'tam 1.000 TL kargosuz');
select is(tests.order('k3', null, 'az', 1, 119999), 'ok', '999,99 TL kargolu');
select is(left(tests.order('x', null, 'ucuz', 2, 39999), 10), 'HATA 22023', 'eksik tutar reddedilir');
select is(left(tests.order('x', null, 'ucuz', 2, 1), 10), 'HATA 22023', 'uydurma tutar reddedilir');
select is(left(tests.order('x', null, 'ucuz', 2, 40000, '{"expected_total": null}'), 10), 'HATA 22023', 'boş tutar reddedilir');
select is(tests.order('k4', null, 'ucuz', 1, 30500, '{"gift": true}'), 'ok', 'hediye paketi 5 TL');
select is(left(tests.order('x', null, 'az', 1, 100499, '{"gift": true}'), 10), 'HATA 22023', 'hediye paketi ücretsiz kargoya saydırmaz');
select is(tests.order('k5', null, 'ucuz', 3, 30500, '{"gift": true, "delivery": "pickup", "payment": "store", "address": null, "invoice": {"recipient":"Ad Soyad","phone":"+905550000000","city":"Bursa","district":"Nilüfer","line":"Deneme Mah. 1"}}'), 'ok', 'mağazadan teslim kargosuz, hediye sipariş başına');
select is(tests.st('k1'), 'pending_payment/pending', 'EFT ödeme bekler');
select is(tests.st('k5'), 'awaiting_approval/pending', 'mağazada ödeme onay bekler');
select is((select total || ':' || shipping_fee || ':' || gift_fee from public.orders where id = tests.o('k4')), '30500:20000:500', 'tutar parçaları');
select is((select name || ':' || unit_price || ':' || quantity || ':' || vat_bps from public.order_items where order_id = tests.o('k1')), 'Ürün t-o1:10000:2:1000', 'ürün bilgisi kopyalanır');
update public.product_variants set price = 12000 where id = tests.v('ucuz');
select is((select unit_price from public.order_items where order_id = tests.o('k1')), 10000::bigint, 'fiyat değişince eski sipariş değişmez');
select is(left(tests.order('x', null, 'ucuz', 2, 40000), 10), 'HATA 22023', 'fiyat değiştiyse yeniden onay istenir');
update public.product_variants set price = 10000 where id = tests.v('ucuz');
select is((select count(*) from public.order_addresses where order_id = tests.o('k1')), 2::bigint, 'teslimat ve fatura adresi');
select is((select string_agg(kind, ',') from public.order_addresses where order_id = tests.o('k5')), 'invoice', 'mağazada teslimat adresi yok');
select is((select count(*) from public.order_legal_acceptances where order_id = tests.o('k1')), 2::bigint, 'iki sözleşme saklanır');
select ok((select bool_and(rendered_body like '%TASLAK%') from public.order_legal_acceptances where order_id = tests.o('k1')), 'metnin kendisi saklanır');
select is((select count(*) from public.outbox_jobs where payload ->> 'order_id' = tests.o('k1')::text), 1::bigint, 'e-posta kuyruğa girer');
select is_empty($$ select 1 from public.outbox_jobs j, tests.o o where o.token is not null and j.payload::text like '%' || o.token || '%' $$, 'gizli kod kuyrukta durmaz');

-- ---------------------------------------------------------------------------
-- Girdi denetimi
-- ---------------------------------------------------------------------------
select is(left(tests.order('x', null, 'ucuz', 1, 30000, o), 10), 'HATA 22023', 'reddedilir: ' || o::text)
from unnest(array['{"documents": []}', '{"documents": null}', '{"documents": ["x"]}', '{"key": null}', '{"key": "x"}',
  '{"delivery": "drone"}', '{"payment": "card"}', '{"payment": "cod"}', '{"payment": "store"}', '{"phone": null}',
  '{"email": null}', '{"address": null}', '{"gift": "evet"}']::jsonb[]) o;
select is(left(tests.order('x', null, 'ucuz', 1, 30000, o), 10), 'HATA 23514', 'kural dışı: ' || o::text)
from unnest(array['{"phone": "05550000000"}', '{"email": "eposta"}', '{"name": "A"}']::jsonb[]) o;
select is(left(tests.order('x', null, 'ucuz', 1, 30000, jsonb_build_object('address', tests.addr() || a)), 10), 'HATA ' || c, 'adres: ' || a::text)
from (values ('{"city": "Atlantis"}'::jsonb, '22023'), ('{"line": "kısa"}', '23514'), ('{"phone": "1"}', '23514'), ('{"postal_code": "1"}', '23514')) x (a, c);
select is(left(tests.order('x', null, 'ucuz', 1, 30000, jsonb_build_object('invoice', tests.addr() || a)), 10), 'HATA 23514', 'fatura: ' || a::text)
from unnest(array['{"company": "Şirket"}', '{"company": "Şirket", "tax_office": "VD", "tax_no": "123"}']::jsonb[]) a;
select is(tests.order('k6', null, 'ucuz', 1, 30000, jsonb_build_object('invoice', tests.addr() || '{"company": "Şirket", "tax_office": "VD", "tax_no": "1234567890"}')), 'ok', 'kurumsal fatura');
select is(left(tests.place(null, null, tests.req(30000)), 16), 'HATA 22023 Sepet', 'boş sepetten sipariş çıkmaz');
select is(left(tests.place(null, repeat('0', 64), tests.req(30000)), 16), 'HATA 22023 Sepet', 'uydurma sepet koduyla sipariş çıkmaz');
do $$
declare
  t text := tests.fill(null, 'ucuz', 1);
  r text := tests.place(null, t, tests.req(30000));
begin
  insert into tests.o (name, no) values ('bos', r || '|' || tests.run_as(null, format('select public.cart_count(%L)', t)));
end $$;
select matches((select no from tests.o where name = 'bos'), '^[{].*[|]0$', 'sipariş verince sepet boşalır');
update public.settings set value = 'false' where key = 'pickup_enabled';
select is(left(tests.order('x', null, 'ucuz', 1, 10000, '{"delivery": "pickup"}'), 10), 'HATA 22023', 'kapalıyken mağazadan teslim yok');
update public.settings set value = 'true' where key = 'pickup_enabled';
update public.settings set value = 'false' where key = 'pickup_pay';
select is(left(tests.order('x', null, 'ucuz', 1, 10000, '{"delivery": "pickup", "payment": "store"}'), 10), 'HATA 22023', 'kapalıyken mağazada ödeme yok');
update public.settings set value = 'true' where key = 'pickup_pay';
update public.settings set value = '""' where key = 'bank_iban';
select is(left(tests.order('x', null, 'ucuz', 1, 30000), 10), 'HATA 22023', 'IBAN yokken EFT yok');
update public.settings set value = '"TR330006100519786457841326"' where key = 'bank_iban';

-- ---------------------------------------------------------------------------
-- Tekrar ve sınırlar
-- ---------------------------------------------------------------------------
do $$
declare
  t text := tests.fill(null, 'ucuz', 1);
  q jsonb := tests.req(30000);
  r1 text := tests.place(null, t, q);
  r2 text := tests.place(null, t, q);
begin
  insert into tests.o (name, no, token, key) values ('r1', r1::jsonb ->> 'order_no', r1::jsonb ->> 'token', (q ->> 'key')::uuid),
    ('r2', r2::jsonb ->> 'order_no', r2::jsonb ->> 'token', (q ->> 'key')::uuid);
  insert into tests.o (name, no) values ('r3', tests.place(null, t, q || '{"email": "baska@ornek.test"}')),
    ('r4', tests.place('a', null, q));
end $$;
select is((select no from tests.o where name = 'r2'), (select no from tests.o where name = 'r1'), 'aynı istek ikinci sipariş üretmez');
select is((select count(*) from public.orders where idempotency_key = (select key from tests.o where name = 'r1')), 1::bigint, 'tek kayıt');
select is(left((select no from tests.o where name = x), 10), 'HATA 22023', 'başkası aynı anahtarla siparişe ulaşamaz: ' || x) from unnest(array['r3', 'r4']) x;

select is(tests.order('s' || i, null, 'ucuz', 1, 30000, '{"phone": "+905559999999"}'), 'ok', 'ödenmemiş sipariş ' || i) from generate_series(1, 3) i;
select is(left(tests.order('x', null, 'ucuz', 1, 30000, '{"phone": "+905559999999"}'), 10), 'HATA 22023', 'aynı telefonla dördüncü reddedilir');
select is(tests.order('baskatel', null, 'ucuz', 1, 30000), 'ok', 'başka telefon etkilenmez');
select is(tests.call('om', 'cancel_order', 's1', $$, 'deneme'$$), '', 'biri iptal edilir');
select is(tests.order('s4', null, 'ucuz', 1, 30000, '{"phone": "+905559999999"}'), 'ok', 'iptalden sonra yer açılır');
select is(tests.order('e' || i, null, 'ucuz', 1, 30000, '{"email": "ayni@ornek.test"}'), 'ok', 'e-posta ' || i) from generate_series(1, 3) i;
select is(left(tests.order('x', null, 'ucuz', 1, 30000, '{"email": " AYNI@ornek.test "}'), 10), 'HATA 22023', 'aynı e-postayla dördüncü reddedilir');

-- ---------------------------------------------------------------------------
-- Stok
-- ---------------------------------------------------------------------------
select is(tests.stock('az'), '2/1', 'sipariş stoğu ayırır, düşürmez');
select is(tests.order('z1', null, 'az', 1, 119999), 'ok', 'kalan son ürün');
select is(tests.stock('az'), '2/2', 'tümü ayrıldı');
select is(left(tests.run_as(null, format('select public.cart_add(null, %L, 1)', tests.v('az'))), 10), 'HATA 22023', 'ayrılan stok satılamaz');
select is(tests.call('om', 'cancel_order', 'z1', $$, 'deneme'$$), '', 'onaysız iptal');
select is(tests.stock('az'), '2/1', 'ayırma kalkar');
select is(tests.st('z1'), 'cancelled/cancelled', 'ödenmemiş iptal');
do $$
declare
  t text := tests.fill(null, 'az', 1);
begin
  update public.inventory set reserved = 2 where variant_id = tests.v('az');
  insert into tests.o (name, no) values ('gec', tests.place(null, t, tests.req(119999)));
  update public.inventory set reserved = 1 where variant_id = tests.v('az');
end $$;
select is(left((select no from tests.o where name = 'gec'), 10), 'HATA 22023', 'sepetteyken tükenen ürün sipariş edilemez');

-- ---------------------------------------------------------------------------
-- EFT
-- ---------------------------------------------------------------------------
select is(left(tests.match(u, 'k1', 40000, 'R-yetki'), 10), 'HATA 42501', u || ': havale eşleştiremez') from unnest(array['a', 'cs', 'pm', 'sm']) u;
select is(left(tests.match('om', 'k1', x, 'R-x'), 10), 'HATA 22023', 'geçersiz tutar ' || x) from unnest(array[0, -5]) x;
select is(left(tests.match('om', 'k1', 40000, ' '), 10), 'HATA 22023', 'banka numarası zorunlu');
select is(left(tests.match('om', 'k5', 30500, 'R-5'), 10), 'HATA 22023', 'EFT olmayan siparişe havale yazılamaz');
select ok(tests.match('om', 'k1', 40000, 'R-1') not like 'HATA%', 'eşleşir');
select is(tests.st('k1'), 'pending_payment/pending', 'eşleşme ödeme sayılmaz');
select is(left(tests.match('om', 'k2', 100000, 'R-1'), 10), 'HATA 22023', 'aynı banka işlemi ikinci siparişe yazılamaz');
select is(left(tests.confirm(u, 'R-1'), 10), 'HATA 42501', u || ': havale onaylayamaz') from unnest(array['a', 'om', 'cs', 'pm', 'sm']) u;
select is(tests.confirm('ad', 'R-1'), 'paid', 'tam tutar ödendi sayılır');
select is(tests.st('k1'), 'awaiting_approval/paid', 'onay bekler');
select is(tests.confirm('ad', 'R-1'), 'paid', 'ikinci onay işlemez');
select is((select count(*) from public.order_status_history where order_id = tests.o('k1') and field = 'order_status'), 2::bigint, 'geçmişte tek geçiş');
select is((select status from public.payments where order_id = tests.o('k1')), 'paid', 'ödeme kaydı');
-- Tek kişi yeterli
select ok(tests.match('sa', 'k2', 60000, 'R-2a') not like 'HATA%', 'eksik havale');
select is(tests.confirm('sa', 'R-2a'), 'review', 'eksik tutar incelemeye düşer');
select is(tests.st('k2'), 'pending_payment/review', 'eksik tutarla onaya geçmez');
select ok(tests.match('sa', 'k2', 40000, 'R-2b') not like 'HATA%', 'kalan havale');
select is(tests.confirm('sa', 'R-2b'), 'paid', 'toplam tamamlanınca ödendi');
select ok(tests.match('sa', 'k4', 30600, 'R-4') not like 'HATA%', 'fazla havale');
select is(tests.confirm('sa', 'R-4'), 'review', 'fazla tutar incelemeye düşer');
select is(tests.confirm('sa', 'R-4', true), 'paid', 'fazla tutar bilerek kabul edilir');
select is(left(tests.call('om', 'approve_order', 'k4', ', true'), 10), 'HATA 22023', 'tutar uyuşmazlığı toplu onaya girmez');
select is(left(tests.call('om', 'approve_order', 'k4', ', null'), 10), 'HATA 22023', 'boş değer toplu sayılır');
-- İki kişi ayarı
select is(tests.set('{"transfer_two_person": true}'), '', 'iki kişi şartı açılır');
select ok(tests.match('sa', 'k6', 30000, 'R-6') not like 'HATA%', 'eşleştirme');
select is(left(tests.confirm('sa', 'R-6'), 10), 'HATA 42501', 'eşleştiren onaylayamaz');
select is(tests.confirm('sa2', 'R-6'), 'paid', 'başkası onaylar');
select is(tests.set('{"transfer_two_person": false}'), '', 'iki kişi şartı kapanır');
-- Tekrar
do $$
declare
  k uuid := gen_random_uuid();
begin
  insert into tests.o (name, no) select 't' || i, tests.call('om', 'match_transfer', 's2', format(', %s, %L, %L', a, 'R-t', k))
  from (values (1, 30000), (2, 30000), (3, 29999)) x (i, a) order by i;
end $$;
select is((select no from tests.o where name = 't2'), (select no from tests.o where name = 't1'), 'aynı eşleştirme tek kayıt');
select is(left((select no from tests.o where name = 't3'), 10), 'HATA 22023', 'aynı anahtar başka tutarla kullanılamaz');

-- ---------------------------------------------------------------------------
-- Süre bitimi ve geç gelen para
-- ---------------------------------------------------------------------------
select is(tests.order('d' || i, null, 'ucuz', 1, 30000), 'ok', 'süre siparişi ' || i) from generate_series(1, 5) i;
select ok(tests.match('sa', 'd2', 30000, 'R-d2') not like 'HATA%', 'd2 parası görüldü');
update public.orders set payment_due_at = now() - interval '1 second' where id in (tests.o('d1'), tests.o('d2'), tests.o('d4'), tests.o('d5'));
create temp table bas as select tests.stock('ucuz') as s;
select is(private.expire_orders(), 3, 'yalnızca parası görülmemiş üç sipariş düşer');
select is(tests.st('d1'), 'cancelled/cancelled', 'süresi dolan iptal');
select is((select cancel_code from public.orders where id = tests.o('d1')), 'expired', 'iptal nedeni');
select is(tests.st('d2'), 'pending_payment/pending', 'parası görülen iptal olmaz');
select is(tests.st('d3'), 'pending_payment/pending', 'süresi dolmayan iptal olmaz');
select is(split_part(tests.stock('ucuz'), '/', 2)::int, (select split_part(s, '/', 2)::int - 3 from bas), 'ayırma kalkar');
select is(private.expire_orders(), 0, 'ikinci çalışma değiştirmez');
select ok(tests.match('sa', 'd1', 30000, 'R-d1') not like 'HATA%', 'geç gelen para eşleşir');
select is(tests.confirm('sa', 'R-d1'), 'paid', 'stok varsa sipariş sürer');
select is(tests.st('d1'), 'awaiting_approval/paid', 'onay bekler');
select is((select count(*) from public.stock_reservations r join public.order_items i on i.id = r.order_item_id
  where i.order_id = tests.o('d1') and r.status = 'active'), 1::bigint, 'stok yeniden ayrılır');
select ok(tests.match('sa', 'd4', 20000, 'R-d4') not like 'HATA%', 'geç ve eksik para');
select is(tests.confirm('sa', 'R-d4'), 'refund_pending', 'eksik geç para iade bekler');
update public.inventory set reserved = on_hand where variant_id = tests.v('ucuz');
select ok(tests.match('sa', 'd5', 30000, 'R-d5') not like 'HATA%', 'geç para, stok yok');
select is(tests.confirm('sa', 'R-d5'), 'refund_pending', 'stok yoksa iade bekler');
select is(tests.st('d5'), 'cancelled/refund_pending', 'sipariş iptal kalır');
update public.inventory set reserved = (select coalesce(sum(quantity), 0) from public.stock_reservations
  where variant_id = tests.v('ucuz') and status = 'active') where variant_id = tests.v('ucuz');
select is(left(tests.match('sa', 's1', 30000, 'R-s1'), 10), 'HATA 22023', 'personelin iptal ettiğine havale yazılamaz');

-- ---------------------------------------------------------------------------
-- Onay
-- ---------------------------------------------------------------------------
select is(left(tests.call(u, 'approve_order', 'k1'), 10), 'HATA 42501', u || ': onaylayamaz') from unnest(array['a', 'cs', 'pm', 'sm']) u;
select is(left(tests.call('om', 'approve_order', 'k1', '', 'aal1'), 10), 'HATA 42501', 'iki adımsız onay yok');
select is(left(tests.call('om', 'approve_order', 'k3'), 10), 'HATA 22023', 'ödenmemiş EFT onaylanamaz');
create temp table once as select tests.stock('ucuz') as s;
select is(tests.call('om', 'approve_order', 'k1', ', true'), '', 'sorunsuz sipariş toplu onaylanır');
select is(tests.st('k1'), 'approved/paid', 'onaylandı');
select is(tests.stock('ucuz'), (select (split_part(s, '/', 1)::int - 2) || '/' || (split_part(s, '/', 2)::int - 2) from once), 'onayda stok ve ayırma birlikte düşer');
select is((select delta || ':' || reason from public.stock_movements where order_id = tests.o('k1')), '-2:sale', 'satış hareketi siparişe bağlı');
select is((select approved_by from public.orders where id = tests.o('k1')), tests.uid('om'), 'onaylayan kayıtlı');
select is(left(tests.call('om', 'approve_order', 'k1'), 10), 'HATA 22023', 'ikinci onay reddedilir');
select is(left(tests.run_as('sa', format('select public.reverse_stock_movement(%L, %L, %L)',
  (select id from public.stock_movements where order_id = tests.o('k1')), 'x', gen_random_uuid())), 10), 'HATA 22023', 'satış hareketi elle ters çevrilemez');
-- Onaydan sonra iptal
select is(tests.call('om', 'cancel_order', 'k1', $$, 'müşteri vazgeçti'$$), '', 'onaydan sonra iptal');
select is(tests.st('k1'), 'cancelled/refund_pending', 'ödenmiş iptal iade bekler');
select is(tests.stock('ucuz'), (select split_part(s, '/', 1) || '/' || (split_part(s, '/', 2)::int - 2) from once), 'stok geri gelir');
select is((select string_agg(delta || ':' || reason, ' ' order by seq) from public.stock_movements where order_id = tests.o('k1')), '-2:sale 2:cancel', 'ters stok kaydı');
select is(left(tests.call('om', 'cancel_order', 'k1', $$, 'x'$$), 10), 'HATA 22023', 'iptal yinelenmez');
select is((select note from public.order_status_history where order_id = tests.o('k1') and to_value = 'cancelled'), 'müşteri vazgeçti', 'neden geçmişte');
select is(tests.call('ad', 'approve_order', 'k4'), '', 'fazla ödenen tek tek onaylanır');
select is((select note from public.order_status_history where order_id = tests.o('k4') and to_value = 'approved'), null, 'not başka işleme taşınmaz');
select is(tests.call('sa', 'approve_order', 'k2'), '', 'Super Admin onaylar');
select is(left(tests.call('om', 'cancel_order', 'k2', $$, ' '$$), 10), 'HATA 22023', 'iptal nedeni zorunlu');
select is(left(tests.call(u, 'cancel_order', 'k2', $$, 'x'$$), 10), 'HATA 42501', u || ': iptal edemez') from unnest(array['a', 'cs', 'pm', 'sm']) u;
-- Parası görülmüş ama onaylanmamış sipariş iptali
select is(tests.call('om', 'cancel_order', 'd2', $$, 'x'$$), '', 'parası görülmüş sipariş iptali');
select is(tests.st('d2'), 'cancelled/refund_pending', 'görülen para unutulmaz');

-- ---------------------------------------------------------------------------
-- Kapıda ödeme
-- ---------------------------------------------------------------------------
select is(left(tests.order('x', null, 'ucuz', 1, 30000, '{"payment": "cod"}'), 10), 'HATA 22023', 'kapalıyken kapıda ödeme yok');
select is(tests.set('{"cod_enabled": true, "cod_limit": 50000, "cod_fee": 1500}'), '', 'kapıda ödeme açılır');
select is(tests.order('c1', null, 'ucuz', 1, 31500, '{"payment": "cod"}'), 'ok', 'kapıda ödeme ücretiyle');
select is(tests.st('c1'), 'awaiting_approval/cod_due', 'kapıda ödeme onay bekler');
select is(left(tests.order('x', null, 'ucuz', 3, 51500, '{"payment": "cod"}'), 10), 'HATA 22023', 'sınır üstü reddedilir');
select is(left(tests.order('x', null, 'ucuz', 1, 11500, '{"payment": "cod", "delivery": "pickup"}'), 10), 'HATA 22023', 'mağazadan teslimde kapıda ödeme yok');
select is(left(tests.call('om', 'approve_order', 'c1'), 10), 'HATA 22023', 'telefon doğrulanmadan onaylanmaz');
select is(left(tests.call(u, 'verify_order_phone', 'c1'), 10), 'HATA 42501', u || ': telefon doğrulayamaz') from unnest(array['a', 'pm', 'sm']) u;
select is(tests.call('cs', 'verify_order_phone', 'c1'), '', 'müşteri hizmetleri doğrular');
select is(tests.call('om', 'verify_order_phone', 'c1'), '', 'yinelenen doğrulama hata değil');
select is((select phone_verified_by from public.orders where id = tests.o('c1')), tests.uid('cs'), 'ilk doğrulayan kalır');
select is(tests.set('{"cod_limit": 20000}'), '', 'sınır düşürülür');
select is(left(tests.call('om', 'approve_order', 'c1', ', true'), 10), 'HATA 22023', 'sınır üstü toplu onaya girmez');
select is(tests.call('om', 'approve_order', 'c1'), '', 'tek tek onaylanır');
select is(tests.set('{"cod_limit": 50000, "phone_check": false}'), '', 'telefon doğrulaması kapatılır');
select is(tests.order('c2', null, 'ucuz', 1, 31500, '{"payment": "cod"}'), 'ok', 'ikinci kapıda ödeme');
select is(tests.call('om', 'approve_order', 'c2', ', true'), '', 'ayar kapalıyken doğrulama istenmez');
select is(tests.set('{"phone_check": true}'), '', 'doğrulama açılır');
select is(tests.call('om', 'advance_order', 'c1', $$, 'preparing'$$), '', 'hazırlanıyor');
select is(left(tests.call('om', 'advance_order', 'c1', $$, 'ready_for_pickup'$$), 10), 'HATA 22023', 'kargolu sipariş mağazada hazır olamaz');
select matches(tests.call('om', 'advance_order', 'c1', $$, 'shipped'$$), 'Önce gönderiyi işleyin', 'gönderisiz kargolanamaz');
create function tests.shp(p_name text) returns uuid language sql as
$$ select id from public.shipments where order_id = tests.o(p_name) and status <> 'cancelled' $$;
create function tests.ship(p_as text, p_name text, p_to text) returns text language sql volatile as
$$ select tests.run_as(p_as, format('select public.advance_shipment(%L, %L)', tests.shp(p_name), p_to)) $$;
create function tests.track(p_as text, p_name text, p_no text, p_carrier text default 'Pgtap Kargo') returns text language sql volatile as
$$ select tests.run_as(p_as, format('select public.update_shipment(%L, %L, %L)', tests.shp(p_name),
     (select id from public.carriers where name = p_carrier), p_no)) $$;
create function tests.carrier(p_as text, p_name text, p_url text, p_active boolean default true, p_id uuid default null) returns text language sql volatile as
$$ select tests.run_as(p_as, format('select public.save_carrier(%L, %L, %L, %L)', p_id, p_name, p_url, p_active)) $$;
select ok(tests.carrier('ad', 'Pgtap Kargo', 'https://kargo.test/takip?no={no}') not like 'HATA%', 'firma eklenir');
select ok(tests.call('om', 'create_shipment', 'c1') not like 'HATA%', 'gönderi oluşur');
select is(tests.track('om', 'c1', 'CC11111'), '', 'takip numarası');
select is(tests.ship('om', 'c1', 'handed_over'), '', 'kargoda');
select is(left(tests.call('om', 'cancel_order', 'c1', $$, 'x'$$), 10), 'HATA 22023', 'kargodaki iptal edilemez');
select matches(tests.call('om', 'advance_order', 'c1', $$, 'delivered'$$), 'Önce gönderiyi işleyin', 'sipariş gönderisiz teslim edilemez');
select is(tests.ship('om', 'c1', 'delivered'), '', 'teslim');
select is(tests.st('c1'), 'delivered/cod_due', 'teslim tahsilat sayılmaz');

-- ---------------------------------------------------------------------------
-- Mağazadan teslim
-- ---------------------------------------------------------------------------
select is(left(tests.call('om', 'collect_store_payment', 'k5', $$, 'cash'$$), 10), 'HATA 22023', 'hazır olmadan tahsilat yok');
select is(tests.call('om', 'approve_order', 'k5', ', true'), '', 'mağaza siparişi onaylanır');
select is(tests.call('om', 'advance_order', 'k5', $$, 'preparing'$$), '', 'hazırlanıyor');
select is(left(tests.call('om', 'advance_order', 'k5', $$, 'shipped'$$), 10), 'HATA 22023', 'mağaza siparişi kargolanamaz');
select is(left(tests.call('sm', 'advance_order', 'k5', $$, 'ready_for_pickup'$$), 10), 'HATA 42501', 'yetkisiz ilerletemez');
select is(tests.call('om', 'advance_order', 'k5', $$, 'ready_for_pickup'$$), '', 'mağazada hazır');
select is(left(tests.call('om', 'advance_order', 'k5', $$, 'delivered'$$), 10), 'HATA 22023', 'tahsilatsız teslim edilemez');
select is(left(tests.call(u, 'collect_store_payment', 'k5', $$, 'cash'$$), 10), 'HATA 42501', u || ': tahsilat yazamaz') from unnest(array['a', 'cs', 'pm', 'sm']) u;
select is(left(tests.call('om', 'collect_store_payment', 'k5', $$, 'çek'$$), 10), 'HATA 22023', 'geçersiz tahsilat türü');
create function tests.overdue() returns boolean language sql as
$$ select tests.run_as('om', format('select overdue::text from public.list_orders(null, %L)', (select no from tests.o where name = 'k5')))::boolean $$;
select is(tests.overdue(), false, 'süre dolmadan uyarı yok');
update public.orders set ready_at = now() - interval '8 days' where id = tests.o('k5');
select is(tests.overdue(), true, '7 gün sonra uyarı');
select is(tests.st('k5'), 'ready_for_pickup/pending', 'uyarı siparişi iptal etmez');
select is(tests.call('om', 'collect_store_payment', 'k5', $$, 'card'$$), '', 'POS tahsilatı');
select is(left(tests.call('om', 'collect_store_payment', 'k5', $$, 'cash'$$), 10), 'HATA 22023', 'ikinci tahsilat yok');
select is(tests.call('om', 'advance_order', 'k5', $$, 'delivered'$$), '', 'teslim edildi');
select is((select collected_as || ':' || status from public.payments where order_id = tests.o('k5')), 'card:paid', 'tahsilat kaydı');

-- ---------------------------------------------------------------------------
-- Bütün durum geçişleri (izinli ve yasak), doğrudan yazımda
-- ---------------------------------------------------------------------------
create function tests.step(p_from text, p_to text, p_delivery text, p_paid text, p_ship text default null) returns text language plpgsql as $$
declare
  v_id uuid;
begin
  insert into public.orders (order_no, contact_name, email, phone, delivery_method, payment_method, order_status,
    payment_status, subtotal, shipping_fee, gift_fee, cod_fee, total, gift_wrap, payment_due_at, cancel_code, idempotency_key)
  values (private.new_order_no(), 'Geçiş Deneme', 'g@ornek.test', '+905550000000', p_delivery, 'transfer', p_from,
    p_paid, 1000, 0, 0, 0, 1000, false, now(), case when p_from = 'cancelled' then 'staff' end, gen_random_uuid())
  returning id into v_id;
  begin
    update public.orders set order_status = p_to, cancel_code = case when p_to = 'cancelled' then 'staff' end,
      shipment_status = coalesce(p_ship, shipment_status) where id = v_id;
    return 'olur';
  exception when sqlstate '22023' then
    return 'olmaz';
  end;
end $$;
create table tests.allowed (f text, t text, d text);
insert into tests.allowed
select f, t, d from unnest(array['shipping', 'pickup']) d, (values
  ('pending_payment', 'awaiting_approval'), ('pending_payment', 'cancelled'), ('awaiting_approval', 'approved'),
  ('awaiting_approval', 'cancelled'), ('approved', 'preparing'), ('approved', 'cancelled'), ('preparing', 'cancelled'),
  ('ready_for_pickup', 'delivered'), ('ready_for_pickup', 'cancelled'), ('shipped', 'delivered'), ('shipped', 'returned_to_sender')) x (f, t)
union all values ('preparing', 'shipped', 'shipping'), ('preparing', 'ready_for_pickup', 'pickup');
create table tests.states (s text);
insert into tests.states select unnest(array['pending_payment', 'awaiting_approval', 'approved', 'preparing',
  'ready_for_pickup', 'shipped', 'delivered', 'cancelled', 'returned_to_sender']);
select is(tests.step(f.s, t.s, yol, 'paid', case when yol = 'shipping' then case t.s when 'shipped' then 'handed_over'
    when 'delivered' then 'delivered' when 'returned_to_sender' then 'returned' end end),
  case when exists (select 1 from tests.allowed a where a.f = f.s and a.t = t.s and a.d = yol) then 'olur' else 'olmaz' end,
  yol || ': ' || f.s || ' -> ' || t.s)
from tests.states f, tests.states t, unnest(array['shipping', 'pickup']) yol where f.s <> t.s;
select is(tests.step(f, t, 'shipping', 'paid', g), 'olmaz', f || ' -> ' || t || ', gönderi ' || coalesce(g, 'yok')) from (values
  ('preparing', 'shipped', null), ('preparing', 'shipped', 'created'), ('shipped', 'delivered', null), ('shipped', 'delivered', 'handed_over'),
  ('shipped', 'returned_to_sender', null), ('shipped', 'returned_to_sender', 'delivered')) x (f, t, g);
select is(tests.step('pending_payment', 'awaiting_approval', 'shipping', 'pending'), 'olmaz', 'ödenmeden onaya geçilemez');
select is(tests.step('ready_for_pickup', 'delivered', 'pickup', 'pending'), 'olmaz', 'ödenmeden mağazadan teslim olmaz');
select is(left(tests.call('om', 'advance_order', 'k2', format(', %L', s)), 10), 'HATA 22023', 'approved -> ' || s || ' atlanamaz')
from unnest(array['ready_for_pickup', 'shipped', 'delivered', 'returned_to_sender', 'approved', 'cancelled', 'uydurma']) s;
select throws_ok(format('update public.orders set total = 1, subtotal = 1, shipping_fee = 0 where id = %L', tests.o('k2')), '42501', null, 'tutar sonradan değişmez');
select throws_ok(format('update public.orders set user_id = %L where id = %L', tests.uid('b'), tests.o('k2')), '42501', null, 'sahibi değişmez');
select throws_ok(format('delete from public.orders where id = %L', tests.o('k2')), '42501', null, 'sipariş silinemez');
select throws_ok('delete from public.order_status_history', '42501', null, 'geçmiş silinemez');
select throws_ok('update public.order_legal_acceptances set rendered_body = ''x''', '42501', null, 'sözleşme kaydı değişmez');
select throws_ok(format($$ insert into public.stock_movements (variant_id, delta, on_hand_after, reason, idempotency_key)
  values (%L, -1, 1, 'sale', gen_random_uuid()) $$, tests.v('az')), '23514', null, 'siparişsiz satış hareketi olmaz');

-- ---------------------------------------------------------------------------
-- Başkasının siparişi
-- ---------------------------------------------------------------------------
select is(tests.order('ua', 'a', 'ucuz', 1, 30000, '{"email": "baskasi@ornek.test"}'), 'ok', 'üye siparişi');
select is((select email from public.orders where id = tests.o('ua')), 'a@pgtap.test', 'üyenin e-postası hesabından alınır');
select is((select token from tests.o where name = 'ua'), null, 'üyeye gizli bağlantı verilmez');
create function tests.get(p_as text, p_name text, p_token text default null) returns text language sql as
$$ select tests.run_as(p_as, format('select public.get_order(%L, %L) ->> ''order_no''', (select no from tests.o where name = p_name), p_token), 'aal1') $$;
select is(tests.get('a', 'ua'), (select no from tests.o where name = 'ua'), 'üye kendi siparişini görür');
select is(tests.get(u, 'ua'), null, coalesce(u, 'ziyaretçi') || ': göremez') from unnest(array[null, 'b', 'sa']) u;
select is(tests.get(null, 'k4'), null, 'sipariş numarası tek başına yetmez');
select is(tests.get(null, 'k2', (select token from tests.o where name = 'k2')), (select no from tests.o where name = 'k2'), 'misafir koduyla görür');
select is(tests.get(null, 'k2', x), null, 'yanlış kod: ' || coalesce(left(x, 8), 'boş'))
from unnest(array[null, '', repeat('0', 64), (select token from tests.o where name = 'k4'), (select upper(token) from tests.o where name = 'k2')]) x;
select is_empty($$ select 1 from public.order_access_tokens t join tests.o on o.token = t.token_hash $$, 'kodun kendisi saklanmaz');
update public.order_access_tokens set expires_at = now() - interval '1 second' where order_id = tests.o('k2');
select is(tests.get(null, 'k2', (select token from tests.o where name = 'k2')), null, 'süresi dolan kod açmaz');
select is(left(tests.run_as(u, format('select public.cancel_my_order(%L)', (select no from tests.o where name = 'ua')), 'aal1'), 10), 'HATA P0002', coalesce(u, 'ziyaretçi') || ': başkasınınkini iptal edemez') from unnest(array[null, 'b']) u;
select is(tests.run_as('a', 'select count(*) from public.my_orders()', 'aal1'), '1', 'a''nın siparişleri');
select is(tests.run_as('b', 'select count(*) from public.my_orders()', 'aal1'), '0', 'b''nin siparişi yok');
select is(left(tests.run_as(null, 'select count(*) from public.my_orders()'), 10), 'HATA 42501', 'ziyaretçi listeleyemez');
select is(tests.run_as('a', 'select count(*) from public.' || t, 'aal1'), '0', 'müşteri tablodan okuyamaz: ' || t)
from unnest(array['orders', 'order_items', 'order_addresses', 'order_status_history', 'payments', 'bank_transfers', 'stock_reservations', 'order_legal_acceptances']) t;
select is(tests.run_as(u, 'select count(*) from public.orders'), '0', u || ': sipariş okuyamaz') from unnest(array['pm', 'sm']) u;
select isnt(tests.run_as(u, 'select count(*) from public.orders'), '0', u || ': sipariş okur') from unnest(array['sa', 'ad', 'om', 'cs']) u;
select is(tests.run_as('om', 'select count(*) from public.orders', 'aal1'), '0', 'iki adımsız okunmaz');
select is(left(tests.run_as(u, 'select count(*) from public.list_orders()'), 10), 'HATA 42501', u || ': listeleyemez') from unnest(array['a', 'pm', 'sm']) u;
select is(tests.run_as('cs', format('select count(*) from public.list_orders(null, %L)', (select no from tests.o where name = 'ua'))), '1', 'numarayla aranır');
select is(left(tests.call(u, 'add_order_note', 'ua', $$, 'not'$$), 10), 'HATA 42501', u || ': not yazamaz') from unnest(array['a', 'pm', 'sm']) u;
select is(tests.call('cs', 'add_order_note', 'ua', $$, 'Arandı'$$), '', 'not yazılır');
select is(left(tests.call('cs', 'add_order_note', 'ua', format(', %L', repeat('a', 501))), 10), 'HATA 22023', 'uzun not reddedilir');
select is(tests.run_as('a', format('select public.cancel_my_order(%L)', (select no from tests.o where name = 'ua')), 'aal1'), '', 'üye iptal eder');
select is((select cancel_code from public.orders where id = tests.o('ua')), 'customer', 'iptal eden müşteri');
select is(left(tests.run_as('a', format('select public.cancel_my_order(%L)', (select no from tests.o where name = 'ua')), 'aal1'), 10), 'HATA 22023', 'iki kez iptal olmaz');
select is(tests.run_as(null, format('select public.cancel_my_order(%L, %L)', no, token)), '', 'misafir koduyla iptal eder') from tests.o where name = 'd3';
select is(left(tests.run_as(null, format('select public.cancel_my_order(%L, %L)', no, token)), 10), 'HATA 22023', 'onaylanan sipariş müşteri tarafından iptal edilemez') from tests.o where name = 'k4';
select tests.fill('pasif', 'ucuz', 1);
update public.profiles set is_active = false where id = tests.uid('pasif');
select is(left(tests.place('pasif', null, tests.req(30000)), 10), 'HATA 42501', 'pasif hesap sipariş veremez');

-- ---------------------------------------------------------------------------
-- Mutasyon denetiminin gösterdiği eksikler
-- ---------------------------------------------------------------------------
-- Sepetteyken yayından kalkan ürün; stok vardır ama satılamaz.
do $$
declare
  t text := tests.fill(null, 'tam', 1);
begin
  update public.products set status = 'draft' where slug = 't-o1';
  insert into tests.o (name, no) values ('yayinsiz', tests.place(null, t, tests.req(100000)));
  update public.products set status = 'published' where slug = 't-o1';
end $$;
select matches((select no from tests.o where name = 'yayinsiz'), '^HATA 22023 Sepetinizdeki', 'yayından kalkan ürün sipariş edilemez');
select matches(tests.place(null, null, tests.req(30000)), 'Sepetiniz boş', 'boş sepet kendi iletisiyle reddedilir');

-- Üye, kendi e-postasıyla verilmiş misafir siparişine istek anahtarıyla ulaşamaz.
select is(tests.order('misafir_a', null, 'ucuz', 1, 30000, '{"email": "a@pgtap.test"}'), 'ok', 'misafir, üyenin e-postasıyla');
select is(left(tests.place('a', null, tests.req(30000, jsonb_build_object('key', (select key from tests.o where name = 'misafir_a')))), 10),
  'HATA 22023', 'aynı e-posta kimlik sayılmaz');

-- Kapıda ödeme: tutar ve sınır uygunken bile kapalıysa reddedilir.
update public.settings set value = 'false' where key = 'cod_enabled';
select matches(tests.order('x', null, 'ucuz', 1, 31500, '{"payment": "cod"}'), 'Kapıda ödeme kullanılamaz', 'kapalı kapıda ödeme');
update public.settings set value = 'true' where key = 'cod_enabled';

-- Teslim edilmiş kapıda ödeme ödenmemiş sipariş sayılmaz.
update public.settings set value = '1' where key = 'max_unpaid';
select is(tests.order('c3', null, 'ucuz', 1, 30000, jsonb_build_object('phone', (select phone from public.orders where id = tests.o('c1')))), 'ok', 'teslim edilen sınıra sayılmaz');
update public.settings set value = '3' where key = 'max_unpaid';

select is_empty($$ select 1 from public.outbox_jobs where kind = 'order_placed' and payload - 'order_id' <> '{}' $$, 'kuyrukta sipariş kimliğinden başka bilgi yok');

-- Yalnızca onaylanan havale sayılır.
select is(tests.order('h1', null, 'ucuz', 1, 30000), 'ok', 'iki parça havale');
select ok(tests.match('sa', 'h1', 15000, 'R-h1a') not like 'HATA%', 'ilk parça');
select ok(tests.match('sa', 'h1', 15000, 'R-h1b') not like 'HATA%', 'ikinci parça');
select is(tests.confirm('sa', 'R-h1a'), 'review', 'onaylanmayan parça toplanmaz');
select is(tests.confirm('sa', 'R-h1b'), 'paid', 'ikisi onaylanınca ödendi');

-- Ayrılmış stoğu olmayan sipariş hiçbir yolla onaylanmaz.
create temp table ayr as select s.* from public.stock_reservations s join public.order_items i on i.id = s.order_item_id where i.order_id = tests.o('h1');
update public.stock_reservations set status = 'released' where order_item_id in (select order_item_id from ayr);
select matches(tests.call('om', 'approve_order', 'h1', x), 'ayrılmış stoğu yok', 'stok ayrılmamışsa onay yok' || x) from unnest(array['', ', true']) x;
update public.stock_reservations set status = 'active' where order_item_id in (select order_item_id from ayr);
select is(tests.call('om', 'approve_order', 'h1'), '', 'ayrılınca onaylanır');

select is(left(tests.call('cs', 'verify_order_phone', 'h1'), 10), 'HATA 22023', 'onaylanmış siparişte telefon doğrulanmaz');
select is(left(tests.call('cs', 'add_order_note', 'h1', format(', %L', x)), 10), 'HATA 22023', 'boş not yazılmaz') from unnest(array['', '  ', null]) x;
select is(left(tests.call('cs', 'advance_order', 'h1', format(', %L', x)), 10), 'HATA 42501', 'müşteri hizmetleri ilerletemez: ' || x)
from unnest(array['preparing', 'shipped', 'delivered']) x;

-- Mağazada hazır: süre, liste, özet ve ödenmiş iptal
select is(tests.order('m1', null, 'ucuz', 1, 10000, '{"delivery": "pickup", "payment": "store"}'), 'ok', 'mağaza siparişi');
select is(tests.call('om', 'approve_order', 'm1'), '', 'onay');
select is(tests.call('om', 'advance_order', 'm1', format(', %L', x)), '', x) from unnest(array['preparing', 'ready_for_pickup']) with ordinality u (x, n) order by n;
select is((select ready_at from public.orders where id = tests.o('m1')), now(), 'hazır olma zamanı yazılır');
create function tests.late() returns text language sql as
$$ select tests.run_as('om', format('select overdue from public.list_orders(null, %L)', (select no from tests.o where name = 'm1')))
  || ':' || tests.run_as('om', 'select overdue from public.order_summary()') $$;
update public.orders set ready_at = now() - interval '6 days' where id = tests.o('m1');
select is(tests.late(), 'false:0', 'altıncı günde uyarı yok');
update public.orders set ready_at = now() - interval '8 days' where id = tests.o('m1');
select is(tests.late(), 'true:1', 'sekizinci günde listede ve özette uyarı');
select is(tests.run_as('om', $$ select string_agg(distinct order_status, ',') from public.list_orders('ready_for_pickup') $$), 'ready_for_pickup', 'durum süzgeci');
select is(tests.call('om', 'collect_store_payment', 'm1', $$, 'cash'$$), '', 'nakit tahsilat');
select is(tests.call('om', 'cancel_order', 'm1', $$, 'müşteri vazgeçti'$$), '', 'ödenmiş mağaza siparişi iptali');
select is(tests.st('m1'), 'cancelled/refund_pending', 'mağazada alınan para iade bekler');
select is_empty($$ select 1 from public.orders o join public.order_items i on i.order_id = o.id
  join public.stock_reservations s on s.order_item_id = i.id
  where o.order_status = 'cancelled' and s.status <> 'released' $$, 'iptal edilen siparişte açık ayırma kalmaz');

-- ---------------------------------------------------------------------------
-- Panel ayrıntısı, özet ve e-posta kuyruğu
-- ---------------------------------------------------------------------------
select is(left(tests.call(u, 'order_detail', 'k1'), 10), 'HATA 42501', u || ': ayrıntı göremez') from unnest(array['a', 'pm', 'sm']) u;
select is(left(tests.call('om', 'order_detail', 'k1', '', 'aal1'), 10), 'HATA 42501', 'iki adımsız ayrıntı yok');
select is((tests.call(u, 'order_detail', 'k1')::jsonb ->> 'order_no'), (select no from tests.o where name = 'k1'), u || ': ayrıntı görür') from unnest(array['sa', 'ad', 'om', 'cs']) u;
select is(tests.run_as('om', format('select public.order_detail(%L)', gen_random_uuid())), null, 'olmayan sipariş');
select is((tests.call('om', 'order_detail', 'k6')::jsonb #>> '{addresses,invoice,tax_no}'), '1234567890', 'kurumsal fatura bilgisi görünür');
select is(jsonb_array_length(tests.call('om', 'order_detail', 'k2')::jsonb -> 'transfers'), 2, 'havaleler görünür');
select is((tests.call('om', 'order_detail', 'k2')::jsonb -> 'flags'), '[]'::jsonb, 'onaylanmış siparişte uyarı yok');
select ok(position('token' in tests.call('om', 'order_detail', 'k2')) = 0, 'ayrıntıda gizli kod yok');
select is(left(tests.run_as(u, 'select awaiting from public.order_summary()'), 10), 'HATA 42501', u || ': özet göremez') from unnest(array['a', 'pm', 'sm']) u;
select is(tests.run_as('cs', 'select awaiting || '':'' || review || '':'' || refund || '':'' || overdue from public.order_summary()'),
  (select count(*) filter (where order_status = 'awaiting_approval') || ':' || count(*) filter (where payment_status = 'review')
    || ':' || count(*) filter (where payment_status = 'refund_pending')
    || ':' || count(*) filter (where order_status = 'ready_for_pickup' and ready_at < now() - interval '7 days') from public.orders), 'özet sayıları');
select is(left(tests.run_as(u, 'select count(*) from public.claim_emails()'), 10), 'HATA 42501', coalesce(u, 'ziyaretçi') || ': kuyruğu okuyamaz') from unnest(array[null, 'a', 'sa']) u;
select is(left(tests.run_as('sa', format('select public.finish_email(%L, true)', gen_random_uuid())), 10), 'HATA 42501', 'kuyruk kapatılamaz');
update public.outbox_jobs set status = 'sent' where payload ->> 'order_id' not in (tests.o('k4')::text, tests.o('ua')::text) or kind <> 'order_placed';
create temp table posta as select x from public.claim_emails() x;
select is((select count(*) from posta), 2::bigint, 'bekleyen iletiler alınır');
select is((select count(*) from public.claim_emails()), 0::bigint, 'aynı ileti ikinci kez alınmaz');
select is(tests.get(null, 'k4', (select x ->> 'token' from posta where x ->> 'order_no' = (select no from tests.o where name = 'k4'))), (select no from tests.o where name = 'k4'), 'iletideki kod siparişi açar');
select is((select x ->> 'token' from posta where x ->> 'order_no' = (select no from tests.o where name = 'ua')), null, 'üye iletisinde kod yok');
select public.finish_email((x ->> 'id')::uuid, false) from posta;
update public.outbox_jobs set run_after = now() where status = 'pending';
select is((select count(*) from public.claim_emails()), 2::bigint, 'gönderilemeyen ileti yeniden denenir');
update public.outbox_jobs set attempts = 5 where status = 'pending';
select public.finish_email((x ->> 'id')::uuid, x ->> 'token' is null) from posta;
select is((select string_agg(status, ',' order by status) from public.outbox_jobs where id in (select (x ->> 'id')::uuid from posta)), 'failed,sent', 'beşinci başarısızlıkta durur');

-- ---------------------------------------------------------------------------
-- Kart ödemesi (Aşama 9)
-- ---------------------------------------------------------------------------
create table tests.a (name text primary key, id uuid);
create function tests.a(p_name text) returns uuid language sql as $$ select id from tests.a where name = p_name $$;
create function tests.tok(p_name text) returns text language sql as $$ select token from tests.o where name = p_name $$;
create function tests.no(p_name text) returns text language sql as $$ select no from tests.o where name = p_name $$;
create function tests.kart(p_name text, p_over jsonb default '{}') returns text language sql volatile as
$$ select tests.order(p_name, null, 'ucuz', 1, 30000, '{"payment": "card"}' || p_over) $$;
create function tests.begin(p_as text, p_name text, p_token text, p_inst text default '1') returns text language sql volatile as
$$ select tests.run_as(p_as, format('select public.begin_card_payment(%L, %L, %s)', tests.no(p_name), p_token, p_inst), 'aal1') $$;
create function tests.mine(p_name text, p_call text) returns text language sql volatile as
$$ select tests.run_as(null, format('select public.' || p_call, tests.no(p_name), tests.tok(p_name))) $$;
-- Denemeyi sahibinin koduyla başlatır ve adıyla saklar.
create function tests.try(p_name text, p_order text) returns text language plpgsql as $$
declare
  r text := tests.begin(null, p_order, tests.tok(p_order));
begin
  if r like 'HATA%' then return r; end if;
  insert into tests.a values (p_name, (r::jsonb ->> 'attempt')::uuid);
  return 'ok';
end $$;
create function tests.srv(p_sql text) returns text language plpgsql as $$
declare
  r text;
begin
  begin
    perform set_config('role', 'service_role', true);
    execute p_sql into r;
    perform set_config('role', 'postgres', true);
  exception when others then
    r := 'HATA ' || sqlstate || ' ' || sqlerrm;
  end;
  return r;
end $$;
create function tests.event(p_attempt text, p_event text, p_status text, p_amount bigint default 30000,
  p_currency text default 'TRY', p_ref text default null, p_provider text default 'fake') returns text language sql volatile as
$$ select tests.srv(format('select public.record_card_event(%L, %L, %L, %L, %L, %L, %L, %L)', p_provider, p_event,
  tests.a(p_attempt), coalesce(p_ref, 'ref-' || tests.a(p_attempt)), p_status, p_amount, p_currency, 'kod')) $$;
create function tests.attach(p_attempt text, p_ref text, p_url text) returns text language sql volatile as
$$ select tests.srv(format('select public.attach_card_attempt(%L, %L, %L)', tests.a(p_attempt), p_ref, p_url)) $$;
create function tests.ast(p_name text) returns text language sql as
$$ select status from public.payment_attempts where id = tests.a(p_name) $$;
create function tests.rez(p_name text) returns text language sql as $$ select r.status from public.stock_reservations r
  join public.order_items i on i.id = r.order_item_id where i.order_id = tests.o(p_name) $$;

-- Ayar ve kapalı hâl
select is(left(tests.set(x), 10), 'HATA 22023', 'geçersiz kart ayarı: ' || x::text)
from unnest(array['{"card_enabled": 1}', '{"card_minutes": 4}', '{"card_minutes": 121}', '{"card_provider": "iyzico"}',
  '{"card_max_installments": 6}']::jsonb[]) x;
select matches(tests.kart('x'), 'Kart ödemesi şu anda kapalı', 'kart kapalı başlar');
select is(tests.run_as(null, $$ select public.checkout_options() ->> 'card' $$), 'false', 'kapalıyken seçenek görünmez');
select is(tests.set('{"card_enabled": true}'), '', 'kart açılır');
select is(tests.run_as(null, $$ select public.checkout_options() ->> 'card' $$), 'true', 'açıkken seçenek görünür');
select matches(tests.set('{"test_mode": false}'), 'Sahte kart ödemesi', 'sahte sağlayıcıyla deneme modu kapanmaz');

-- Sipariş
select is(tests.kart('y' || i), 'ok', 'kart siparişi ' || i) from generate_series(1, 14) i;
select is(tests.st('y1'), 'pending_payment/pending', 'kart ödeme bekler');
select is((select payment_due_at from public.orders where id = tests.o('y1')), now() + interval '30 minutes', '30 dakika süre');
select is((select provider || ':' || status from public.payments where order_id = tests.o('y1')), 'card:pending', 'ödeme kaydı');
select is(tests.rez('y1'), 'active', 'stok ayrılır');
select is(left(tests.call('om', 'approve_order', 'y1'), 10), 'HATA 22023', 'ödenmemiş kart siparişi onaylanamaz');
select matches(tests.match('om', 'y1', 30000, 'R-kart'), 'havale yazılamaz', 'kart siparişine havale yazılamaz');
select is(tests.mine('y1', 'get_order(%L, %L) ->> ''can_pay'''), 'true', 'müşteri ödeyebilir');

-- Kim başlatabilir
select is(left(tests.begin(u, 'y1', t), 10), 'HATA P0002', 'başlatamaz: ' || coalesce(u, 'ziyaretçi') || coalesce(left(t, 4), ''))
from (values (null, null), (null, ''), (null, repeat('0', 64)), ('b', null), ('sa', null)) x (u, t);
select is(left(tests.begin(null, 'y1', tests.tok('y2')), 10), 'HATA P0002', 'başka siparişin kodu açmaz');
select is(tests.order('yu', 'a', 'ucuz', 1, 30000, '{"payment": "card"}'), 'ok', 'üye kart siparişi');
select is(left(tests.begin('b', 'yu', null), 10), 'HATA P0002', 'başka üye başlatamaz');
select ok(tests.begin('a', 'yu', null) not like 'HATA%', 'üye kendi siparişini öder');
select is(left(tests.begin(null, 'y1', tests.tok('y1'), x), 10), 'HATA 22023', 'taksit yok: ' || x) from unnest(array['0', '2', 'null']) x;
select is(left(tests.begin(null, 'k6', tests.tok('k6')), 10), 'HATA 22023', 'EFT siparişi kartla ödenmez');
select is(tests.try('a1', 'y1'), 'ok', 'deneme başlar');
select is((tests.begin(null, 'y1', tests.tok('y1'))::jsonb ->> 'attempt')::uuid, tests.a('a1'), 'ikinci tıklama aynı denemeyi döndürür');
select is((select amount || ':' || installments || ':' || status from public.payment_attempts where id = tests.a('a1')), '30000:1:started', 'tutar siparişten alınır');
update public.settings set value = 'false' where key = 'test_mode';
select matches(tests.try('x', 'y2'), 'kapalı', 'deneme modu kapalıyken sahte ödeme başlamaz');
select matches(tests.kart('x'), 'kapalı', 'deneme modu kapalıyken sahte kart siparişi olmaz');
update public.settings set value = 'true' where key = 'test_mode';

-- Sunucu dışında kimse para bildiremez
select is(left(tests.run_as(u, format(q, tests.a('a1'))), 10), 'HATA 42501', coalesce(u, 'ziyaretçi') || ' çağıramaz: ' || left(q, 30))
from unnest(array[null, 'a', 'sa']) u, unnest(array[
  'select public.record_card_event(''fake'', ''s'', %L, ''r'', ''paid'', 30000, ''TRY'')',
  'select public.attach_card_attempt(%L, ''r'', ''u'')',
  'select count(*) from public.claim_card_checks(null) where attempt = %L',
  'select count(*) from public.payment_attempts where id = %L',
  'select count(*) from public.payment_events where attempt_id = %L']) q;
select is_empty($$ select column_name from information_schema.columns where table_schema = 'public'
  and table_name in ('payments', 'payment_attempts', 'payment_events') and column_name ~ 'card|cvv|cvc|pan|holder|expir|payload|raw' $$, 'kart bilgisi veya ham bildirim alanı yok');

-- Sayfa adresi: ilk yazan geçerli
select is(tests.attach('a1', 'ref-' || tests.a('a1'), 'https://bir.test'), 'https://bir.test', 'adres yazılır');
select is(tests.attach('a1', 'ref-baska', 'https://iki.test'), 'https://bir.test', 'ikinci adres yazılmaz');
select is((select provider_ref from public.payment_attempts where id = tests.a('a1')), 'ref-' || tests.a('a1'), 'numara değişmez');

-- Sahte veya bozuk bildirim
select is(left(tests.event('a1', 'b1', 'paid', 30000, 'TRY', 'ref-baska'), 10), 'HATA 22023', 'başka numaralı bildirim reddedilir');
select is(left(tests.event('a1', 'b2', 'paid', 30000, 'TRY', null, 'iyzico'), 10), 'HATA P0002', 'başka sağlayıcının bildirimi reddedilir');
select is(left(tests.event('yok', 'b3', 'paid', 30000, 'TRY', 'x'), 10), 'HATA P0002', 'olmayan deneme');
select is(left(tests.event('a1', e, s), 10), 'HATA 22023', 'geçersiz bildirim') from (values (null, 'paid'), ('b4', null), ('b5', 'refunded')) x (e, s);
select is(tests.st('y1') || (select count(*) from public.payment_events where attempt_id = tests.a('a1')), 'pending_payment/pending0', 'reddedilen bildirim iz bırakmaz');

-- Başarılı ödeme ve tekrarlar
select is(tests.event('a1', 'e1', 'paid'), 'paid', 'ödeme doğrulanır');
select is(tests.st('y1'), 'awaiting_approval/paid', 'yönetici onayına düşer');
select is((select status from public.payments where order_id = tests.o('y1')), 'paid', 'ödeme kaydı');
select is(tests.event('a1', 'e1', 'paid'), 'duplicate', 'aynı olay bir kez işlenir');
select is(left(tests.event('a1', 'e1', 'failed'), 10), 'HATA 22023', 'aynı numara başka sonuçla gelemez');
select is(tests.event('a1', 'e1b', 'paid'), 'ignored', 'aynı ödemenin ikinci haberi');
select is(tests.event('a1', 'e1c', 'failed'), 'ignored', 'sonradan gelen red ödemeyi bozmaz');
select is(tests.st('y1') || tests.ast('a1'), 'awaiting_approval/paidpaid', 'durum korunur');
select is((select count(*) from public.order_status_history where order_id = tests.o('y1') and field = 'order_status'), 2::bigint, 'tek geçiş');
select is(left(tests.begin(null, 'y1', tests.tok('y1')), 10), 'HATA 22023', 'ödenmiş sipariş yeniden ödenmez');
select is(tests.mine('y1', 'get_order(%L, %L) ->> ''can_pay'''), 'false', 'ödenince düğme kalkar');
select is(tests.call('om', 'approve_order', 'y1', ', true'), '', 'sorunsuz kart siparişi toplu onaylanır');
select is(tests.call('om', 'cancel_order', 'y1', $$, 'x'$$), '', 'onaydan sonra iptal');
select is(tests.st('y1'), 'cancelled/refund_pending', 'karttan gelen para iade bekler');

-- Red ve yeniden deneme
select is(tests.try('a2', 'y2'), 'ok', 'deneme');
select is(tests.event('a2', 'e2', 'failed'), 'failed', 'kart reddedildi');
select is(tests.st('y2'), 'pending_payment/failed', 'sipariş beklemede kalır');
select is((select error_code from public.payment_attempts where id = tests.a('a2')), 'kod', 'red nedeni');
select is(left(tests.event('a2', 'e1b', 'paid'), 10), 'HATA 22023', 'başka denemenin olay numarası kullanılamaz');
select is(tests.mine('y2', 'get_order(%L, %L) ->> ''can_pay'''), 'true', 'yeniden denenebilir');
select is(tests.try('a2b', 'y2'), 'ok', 'yeni deneme');
select isnt(tests.a('a2b'), tests.a('a2'), 'ayrı deneme');
select is(tests.st('y2'), 'pending_payment/pending', 'yeniden beklemede');
select is(tests.event('a2', 'e2x', 'failed'), 'ignored', 'eski denemenin reddi yenisini etkilemez');
select is(tests.st('y2'), 'pending_payment/pending', 'durum değişmez');

-- İki deneme de ödendi
select is(tests.event('a2', 'e2p', 'paid'), 'paid', 'reddedilen denemenin parası sonradan geldi');
select is(tests.event('a2b', 'e2q', 'paid'), 'refund_due', 'ikinci para iade bekler');
select is(tests.st('y2'), 'awaiting_approval/paid', 'sipariş sürer');
select ok(tests.call('om', 'order_detail', 'y2')::jsonb -> 'flags' ? 'double', 'panelde uyarı');
select is(tests.run_as('om', format('select count(*) from public.list_orders(''refund'', %L)', tests.no('y2'))), '1', 'iade süzgecinde görünür');
select is(tests.run_as('om', format('select count(*) from public.list_orders(''refund'', %L)', tests.no('y3'))), '0', 'iadesi olmayan görünmez');
select is(left(tests.call('om', 'approve_order', 'y2', ', true'), 10), 'HATA 22023', 'fazla ödeme toplu onaya girmez');
select is(tests.call('om', 'approve_order', 'y2'), '', 'tek tek onaylanır');
select is(tests.run_as('om', 'select refund from public.order_summary()'), (select count(*)::text from public.orders o where payment_status = 'refund_pending'
  or exists (select 1 from public.payment_attempts a join public.payments y on y.id = a.payment_id where y.order_id = o.id and a.status = 'refund_due')), 'özet fazla ödemeyi sayar');

-- Yanlış tutar veya para birimi
select is(tests.try('a' || i, 'y' || i), 'ok', 'deneme ' || i) from generate_series(3, 9) i;
select is(tests.event(a, 'w' || a, 'paid', t, c), 'review', 'farklı tutar incelemeye düşer: ' || coalesce(t::text, 'yok') || coalesce(c, ''))
from (values ('a3', 29999::bigint, 'TRY'), ('a4', 30001, 'TRY'), ('a5', null, 'TRY'), ('a6', 30000, 'USD'), ('a7', 30000, null)) x (a, t, c);
select is(tests.st('y' || i), 'pending_payment/review', 'onaya geçmez') from generate_series(3, 7) i;
select is((select paid_amount from public.payment_attempts where id = tests.a('a3')), 29999::bigint, 'gelen tutar yazılır');
select is(left(tests.begin(null, 'y3', tests.tok('y3')), 10), 'HATA 22023', 'incelemedeyken yeniden ödenmez');
select is(tests.event('a3', 'w3b', 'paid'), 'ignored', 'incelenen deneme ikinci haberle ödenmiş sayılmaz');
update public.orders set payment_due_at = now() - interval '1 second' where id in (tests.o('y3'), tests.o('y8'), tests.o('y9'), tests.o('y10'));
select is(tests.mine('y4', 'cancel_my_order(%L, %L)'), '', 'müşteri iptal eder');
select is(tests.st('y4'), 'cancelled/refund_pending', 'incelenen para unutulmaz');

-- Süre bitimi
select is(left(tests.begin(null, 'y10', tests.tok('y10')), 10), 'HATA 22023', 'süre dolunca ödeme başlamaz');
select is(tests.event('a9', 'e9f', 'failed'), 'failed', 'süresi dolanın kartı reddedildi');
select is(private.expire_orders(), 3, 'bekleyen ve reddedilenler düşer, incelenen düşmez');
select is(tests.st('y3') || ' ' || tests.st('y8') || ' ' || tests.st('y9'), 'pending_payment/review cancelled/cancelled cancelled/cancelled', 'durumlar');
select is(tests.event('a8', 'e8', 'paid'), 'paid', 'geç gelen para, stok var');
select is(tests.st('y8'), 'awaiting_approval/paid', 'sipariş sürer');
select is(tests.rez('y8'), 'active', 'stok yeniden ayrılır');
update public.inventory set reserved = on_hand where variant_id = tests.v('ucuz');
select is(tests.event('a9', 'e9', 'paid'), 'refund_due', 'geç gelen para, stok yok');
select is(tests.st('y9'), 'cancelled/refund_pending', 'iade bekler');
update public.inventory set reserved = (select coalesce(sum(quantity), 0) from public.stock_reservations
  where variant_id = tests.v('ucuz') and status = 'active') where variant_id = tests.v('ucuz');
select is(tests.event('a9', 'e9b', 'paid'), 'ignored', 'iade bekleyen para stok gelince siparişi açmaz');
select is(tests.st('y9'), 'cancelled/refund_pending', 'iptal kalır');

-- Bildirim sayfa adresinden önce gelirse numarası korunur
select is(tests.kart('kz' || i, jsonb_build_object('phone', '+90555777000' || i)), 'ok', 'kart siparişi z' || i) from generate_series(1, 4) i;
select is(tests.try('kz1', 'kz1'), 'ok', 'deneme');
select is(left(tests.srv(format('select public.record_card_event(''fake'', ''zn'', %L, null, ''paid'', 30000, ''TRY'')', tests.a('kz1'))), 10), 'HATA 22023', 'numarasız bildirim reddedilir');
select set_config('app.order_note', 'sızan not', true);
select is(tests.event('kz1', 'kz1', 'failed'), 'failed', 'adres yazılmadan gelen bildirim');
select is((select count(*) from public.order_status_history where order_id = tests.o('kz1') and note is not null), 0::bigint, 'önceki not taşınmaz');
select is((select provider_ref from public.payment_attempts where id = tests.a('kz1')), 'ref-' || tests.a('kz1'), 'numara bildirimden alınır');
select is(tests.attach('kz1', 'ref-baska', 'https://baska.test'), null, 'başka numarayla adres yazılmaz');

-- İncelenen para, öbür denemenin reddiyle unutulmaz; ödenince iade uyarısı kalır
select is(tests.try('kz1b', 'kz1'), 'ok', 'ikinci deneme');
select is(tests.event('kz1', 'kz1w', 'paid', 100), 'review', 'eski denemeden eksik para');
select is(tests.event('kz1b', 'kz1f', 'failed'), 'failed', 'yeni deneme reddedildi');
select is(tests.st('kz1'), 'pending_payment/review', 'inceleme sürer');
select is(tests.run_as('om', format('select count(*) from public.list_orders(''refund'', %L)', tests.no('kz1'))), '0', 'incelenen henüz iade listesinde değil');
select is(tests.event('kz1b', 'kz1p', 'paid'), 'paid', 'tam para geldi');
select ok(tests.call('om', 'order_detail', 'kz1')::jsonb -> 'flags' ? 'double', 'eksik gelen para uyarıda kalır');
select is((select paid_amount from public.payment_attempts where id = tests.a('a2b')), 30000::bigint, 'iade edilecek tutar yazılır');

-- Açık kalan başka deneme varken red, siparişi reddedildi yapmaz
update public.settings set value = '2' where key = 'card_max_installments';
select is(tests.try('kz2', 'kz2'), 'ok', 'tek çekim');
select ok(tests.begin(null, 'kz2', tests.tok('kz2'), '2') not like 'HATA%', 'taksitli deneme');
select is(tests.event('kz2', 'kz2f', 'failed'), 'failed', 'tek çekim reddedildi');
select is(tests.st('kz2'), 'pending_payment/pending', 'öbür deneme bekleniyor');
update public.settings set value = '1' where key = 'card_max_installments';

-- Süresi dolmamış, ödeme bekleyen EFT siparişi de kartla ödenmez
select is(tests.order('kze', null, 'ucuz', 1, 30000, '{"payment": "transfer", "phone": "+905557770009"}'), 'ok', 'EFT siparişi');
select is(tests.st('kze'), 'pending_payment/pending', 'ödeme bekliyor');
select is(left(tests.begin(null, 'kze', tests.tok('kze')), 10), 'HATA 22023', 'EFT siparişine kart denemesi açılmaz');

select is(tests.try('a' || i, 'y' || i), 'ok', 'deneme ' || i) from generate_series(11, 12) i;
select is(tests.mine('y' || i, 'cancel_my_order(%L, %L)'), '', 'ödeme sürerken iptal ' || i) from generate_series(11, 12) i;
select is(tests.st('y11'), 'cancelled/cancelled', 'iptal');
select is(tests.event('a11', 'e11', 'paid'), 'refund_due', 'iptalden sonra gelen para siparişi açmaz');
select is(tests.st('y11'), 'cancelled/refund_pending', 'iade bekler');
select is(tests.event('a12', 'e12', 'paid', 100), 'review', 'iptalden sonra yanlış tutar');
select is(tests.st('y12'), 'cancelled/refund_pending', 'yanlış tutar da iade bekler');

-- Sınırlar
do $$
begin
  for i in 1..10 loop
    perform tests.try('l' || i, 'y13');
    perform tests.event('l' || i, 'l' || i, 'failed');
  end loop;
end $$;
select is((select count(*) from public.payment_attempts a join public.payments y on y.id = a.payment_id where y.order_id = tests.o('y13')), 10::bigint, 'on deneme');
select matches(tests.try('l11', 'y13'), 'Çok fazla deneme', 'on birinci deneme reddedilir');
select is(tests.kart('p' || i, '{"phone": "+905558888888"}'), 'ok', 'ödenmemiş ' || i) from generate_series(1, 3) i;
select is(tests.try('p' || i, 'p' || i), 'ok', 'deneme') from generate_series(1, 3) i;
select is(tests.event('p' || i, 'p' || i, 'failed'), 'failed', 'red ' || i) from generate_series(1, 3) i;
select matches(tests.kart('x', '{"phone": "+905558888888"}'), 'Ödenmemiş siparişleriniz', 'reddedilen kart da ödenmemiş sayılır');

-- Sorgu sırası
select is(tests.try('a14', 'y14'), 'ok', 'deneme');
create function tests.check(p_no text default null) returns text language sql volatile as
$$ select tests.srv(format('select count(*) from public.claim_card_checks(%L) where attempt = %L', p_no, tests.a('a14'))) $$;
select is(tests.check(tests.no('y14')), '0', 'numarası olmayan sorgulanmaz');
select is(tests.attach('a14', 'ref-' || tests.a('a14'), 'https://a14.test'), 'https://a14.test', 'numara');
select is(tests.check(), '0', 'yeni deneme sıraya girmez');
select is(tests.check(tests.no('y13')), '0', 'başka siparişin denemesi gelmez');
select is(tests.check(tests.no('y14')), '1', 'siparişin denemesi gelir');
select is(tests.check(tests.no('y14')), '0', 'hemen ardından yeniden sorgulanmaz');
update public.payment_attempts set created_at = now() - interval '10 minutes', checked_at = now() - interval '1 minute' where id = tests.a('a14');
select is(tests.check(), '0', 'yakında sorgulanan beklenir');
update public.payment_attempts set checked_at = null where id = tests.a('a14');
select is(tests.check(), '1', 'beklenen sonuç sorgulanır');
update public.payment_attempts set checked_at = null, created_at = now() - interval '2 days' where id = tests.a('a14');
select is(tests.check(), '0', 'bir günden eski sorgulanmaz');
update public.payment_attempts set created_at = now() - interval '10 minutes', status = 'failed' where id = tests.a('a14');
select is(tests.check(), '0', 'sonucu bilinen sorgulanmaz');

select throws_ok('update public.payment_events set result = ''paid''', '42501', null, 'olay kaydı değişmez');
select throws_ok('delete from public.payment_events', '42501', null, 'olay kaydı silinmez');
select is(jsonb_array_length(tests.call('cs', 'order_detail', 'y2')::jsonb -> 'attempts'), 2, 'panel denemeleri görür');
select ok(position('bir.test' in tests.call('cs', 'order_detail', 'y1')) = 0, 'ödeme adresi panele verilmez');

-- ---------------------------------------------------------------------------
-- Kargo: firmalar
-- ---------------------------------------------------------------------------
select is(left(tests.carrier(u, 'Yetkisiz Kargo', null), 10), 'HATA 42501', coalesce(u, 'ziyaretçi') || ': firma ekleyemez')
from unnest(array[null, 'a', 'om', 'cs', 'pm', 'sm']) u;
select is(left(tests.run_as('sa', $$ select public.save_carrier(null, 'Yetkisiz Kargo', null, true) $$, 'aal1'), 10), 'HATA 42501', 'iki adımsız firma eklenmez');
select is(tests.run_as(u, 'select count(*) from public.carriers'), '0', u || ': firma okuyamaz') from unnest(array['a', 'pm', 'sm']) u;
select is(tests.run_as(u, $$ select count(*) from public.carriers where name = 'Pgtap Kargo' $$), '1', u || ': firma okur') from unnest(array['sa', 'ad', 'om', 'cs']) u;
select is(left(tests.carrier('sa', 'Kötü Adres', x), 10), 'HATA 23514', 'geçersiz takip adresi: ' || x)
from unnest(array['http://kargo.test/{no}', 'javascript:alert(1)//{no}', 'https://kargo.test/takip', 'https://{no}.kargo.test/',
  'https://kargo.test{no}', 'https://kargo/{no}', 'https://kisi@kargo.test/{no}', 'https://kargo.test/a b{no}',
  'https://kargo.test/"{no}', 'https://kargo.test/<{no}', 'https://kargo.test/{no}{no}', 'https://kargo.test/{x}{no}',
  'https://kargo.test/{no}' || repeat('a', 300)]) x;
select is(left(tests.carrier('sa', x, null), 10), 'HATA 23514', 'geçersiz firma adı: ' || x) from unnest(array['x', ' ', repeat('a', 61)]) x;
select is(left(tests.carrier('sa', null, null), 10), 'HATA 23502', 'adsız firma olmaz');
select is(left(tests.carrier('sa', 'pgtap kargo', null), 10), 'HATA 23505', 'aynı ad iki kez olmaz');
select is(left(tests.carrier('sa', 'Boş', null, null), 10), 'HATA 22023', 'kullanım durumu boş olamaz');
select is(left(tests.carrier('sa', 'Yok', null, true, gen_random_uuid()), 10), 'HATA P0002', 'olmayan firma');
select ok(tests.carrier('sa', ' Pgtap Eski ', '  ') not like 'HATA%', 'adresi olmayan firma');
select is((select name || coalesce(url_template, '-') from public.carriers where name like 'Pgtap Eski%'), 'Pgtap Eski-', 'boşluk atılır');
select is((select count(*) from public.audit_logs where action = 'carriers.insert' and actor_id in (tests.uid('sa'), tests.uid('ad'))), 2::bigint, 'ekleme geçmişe yazılır');

-- Gönderi
select is(tests.set('{"cod_limit": 50000, "phone_check": false, "cod_enabled": true}'), '', 'kapıda ödeme açık');
create function tests.ready(p_name text, p_over jsonb default '{"payment": "cod"}', p_qty integer default 1) returns text language plpgsql as $f$
declare
  r text := tests.order(p_name, null, 'ucuz', p_qty, 10000 * p_qty + 21500, p_over);
begin
  if r <> 'ok' then return r; end if;
  return tests.call('om', 'approve_order', p_name) || tests.call('om', 'advance_order', p_name, $$, 'preparing'$$);
end $f$;
create function tests.create_ship(p_as text, p_name text) returns text language sql volatile as
$$ select tests.call(p_as, 'create_shipment', p_name) $$;
select is(tests.ready('krg1', '{"payment": "cod"}', 2), '', 'hazırlanan sipariş');
select is(left(tests.create_ship(u, 'krg1'), 10), 'HATA 42501', coalesce(u, 'ziyaretçi') || ': gönderi oluşturamaz')
from unnest(array[null, 'a', 'cs', 'pm', 'sm']) u;
select is(left(tests.call('om', 'create_shipment', 'krg1', '', 'aal1'), 10), 'HATA 42501', 'iki adımsız gönderi yok');
select is(left(tests.run_as('om', format('select public.create_shipment(%L)', gen_random_uuid())), 10), 'HATA P0002', 'olmayan sipariş');
select is(left(tests.create_ship('om', x), 10), 'HATA 22023', 'gönderi olmaz: ' || tests.st(x)) from unnest(array['c1', 'c2', 'k2', 'k5', 'm1']) x;
create table tests.s as select tests.create_ship('om', 'krg1') as id;
select is(tests.create_ship(u, 'krg1'), (select id from tests.s), u || ': ikinci istek aynı gönderi') from unnest(array['om', 'ad', 'sa']) u;
select is((select string_agg(our_ref || ':' || status || ':' || provider, ',') from public.shipments where order_id = tests.o('krg1')), tests.no('krg1') || '-1:created:manual', 'tek gönderi');
select is((select string_agg(i.quantity || '', ',') from public.shipment_items i where i.shipment_id = tests.shp('krg1')), '2', 'gönderi satırı');
select is((select shipment_status from public.orders where id = tests.o('krg1')), 'created', 'siparişte gönderi durumu');
select throws_ok(format($$ insert into public.shipments (order_id, our_ref) values (%L, 'X') $$, tests.o('krg1')), '23505', null, 'veritabanı ikinci gönderiyi reddeder');
select is(tests.run_as(null, format('select (public.get_order(%L, %L) -> ''shipment'')::text', tests.no('krg1'), tests.tok('krg1'))), 'null', 'yola çıkmayan gönderi müşteriye görünmez');

-- Takip bilgisi
create function tests.see(p_name text) returns jsonb language sql volatile as
$$ select tests.mine(p_name, 'get_order(%L, %L)')::jsonb -> 'shipment' $$;
select matches(tests.ship('om', 'krg1', 'handed_over'), 'takip numarasını yazın', 'takip numarasız verilemez');
select is(left(tests.track(u, 'krg1', 'AB12345'), 10), 'HATA 42501', coalesce(u, 'ziyaretçi') || ': takip yazamaz') from unnest(array[null, 'a', 'cs', 'pm', 'sm']) u;
select is(left(tests.track('om', 'krg1', x), 10), 'HATA 22023', 'geçersiz takip: ' || coalesce(x, 'yok'))
from unnest(array['1234', '', ' ', null, 'ABC_12', 'ÇA12345', 'ıabcde', 'AB12/34', repeat('1', 41)]) x;
select is(left(tests.track('om', 'krg1', 'AB12345', 'Uydurma'), 10), 'HATA 22023', 'olmayan firma seçilmez');
select is(tests.carrier('sa', 'Pgtap Eski', null, false, (select id from public.carriers where name = 'Pgtap Eski')) not like 'HATA%', true, 'firma kapatılır');
select is((select count(*) from public.audit_logs where action = 'carriers.update' and (before ->> 'is_active') = 'true' and (after ->> 'is_active') = 'false'
  and entity_id = (select id from public.carriers where name = 'Pgtap Eski')), 1::bigint, 'değişiklik geçmişte');
select is(left(tests.track('om', 'krg1', 'AB12345', 'Pgtap Eski'), 10), 'HATA 22023', 'kapalı firma seçilmez');
select is(left(tests.track('om', 'krg1', 'CC11111'), 10), 'HATA 22023', 'başka gönderinin numarası yazılmaz');
select is((select tracking_no from public.shipments where id = tests.shp('krg1')), null, 'reddedilen yazılmaz');
select is(tests.track('om', 'krg1', ' ab 123-45 '), '', 'boşluk ve küçük harf düzelir');
select is((select tracking_no from public.shipments where id = tests.shp('krg1')), 'AB123-45', 'düzelmiş numara');
select is(tests.see('krg1'), 'null'::jsonb, 'numara yazılsa da yola çıkmadan görünmez');
select is(tests.track('om', 'krg1', 'AB123-45'), '', 'aynı değer');
select is((select count(*) from public.shipment_events where shipment_id = tests.shp('krg1') and field = 'tracking_no'), 1::bigint, 'değişmeyen geçmişe yazılmaz');

-- Durumlar
select is(left(tests.ship(u, 'krg1', x), 10), 'HATA 42501', coalesce(u, 'ziyaretçi') || ': ' || x || ' yapamaz')
from unnest(array[null, 'a', 'cs', 'pm', 'sm']) u, unnest(array['handed_over', 'delivered', 'returned', 'cancelled']) x;
select is(left(tests.ship('om', 'krg1', x), 10), 'HATA 22023', 'created -> ' || coalesce(x, 'boş')) from unnest(array['delivered', 'returned', 'created', 'in_transit', 'uydurma', null]) x;
select is(left(tests.run_as('om', format('select public.advance_shipment(%L, ''handed_over'')', gen_random_uuid())), 10), 'HATA P0002', 'olmayan gönderi');
select is(tests.ship('om', 'krg1', 'handed_over'), '', 'kargoya verildi');
select is(tests.ship('om', 'krg1', 'handed_over'), '', 'ikinci tıklama hata değil');
select is(tests.st('krg1'), 'shipped/cod_due', 'sipariş kargoda');
select is((select count(*) from public.outbox_jobs where payload = jsonb_build_object('order_id', tests.o('krg1'), 'status', 'shipped')), 1::bigint, 'tek e-posta');
select is((select handed_over_at is not null and closed_at is null from public.shipments where id = tests.shp('krg1')), true, 'veriliş zamanı');
select is(left(tests.ship('om', 'krg1', x), 10), 'HATA 22023', 'handed_over -> ' || coalesce(x, 'boş')) from unnest(array['cancelled', 'created', 'uydurma', null]) x;
select is(left(tests.call('om', 'cancel_order', 'krg1', $$, 'x'$$), 10), 'HATA 22023', 'yola çıkan iptal edilemez');
select is(tests.create_ship('om', 'krg1') like 'HATA 22023%', true, 'yola çıkan siparişe yeni gönderi yok');
select is((select count(*) from public.shipments where order_id = tests.o('krg1')), 1::bigint, 'hâlâ tek gönderi');

-- Müşterinin gördüğü
select is(tests.see('krg1') - 'handed_over_at', '{"status": "handed_over", "carrier": "Pgtap Kargo", "tracking_no": "AB123-45",
  "url": "https://kargo.test/takip?no=AB123-45", "closed_at": null}'::jsonb, 'müşteri takip bilgisini görür');
select is(tests.run_as(x, format('select public.get_order(%L, %L)', tests.no('krg1'), 'yanlis-kod')), null, coalesce(x, 'ziyaretçi') || ': başkasının gönderisini göremez') from unnest(array[null, 'a']) x;

-- Kargodayken düzeltme
select is(tests.track('om', 'krg1', 'DUZELT99'), '', 'numara düzeltilir');
select is(tests.see('krg1') ->> 'tracking_no', 'DUZELT99', 'müşteri yenisini görür');
select is((select string_agg(field || ':' || coalesce(from_value, '-') || '>' || to_value || ':' || (actor_id = tests.uid('om')), ' ' order by seq)
  from public.shipment_events where shipment_id = tests.shp('krg1')),
  'status:->created:true carrier:->Pgtap Kargo:true tracking_no:->AB123-45:true status:created>handed_over:true tracking_no:AB123-45>DUZELT99:true', 'geçmiş eksiksiz');
select is(tests.carrier('sa', 'Pgtap Kargo', 'https://kargo.test/takip?no={no}', false, (select id from public.carriers where name = 'Pgtap Kargo')) not like 'HATA%', true, 'kullanılan firma kapanır');
select is(tests.track('om', 'krg1', 'DUZELT98'), '', 'kapanan firmadaki gönderi düzeltilebilir');
select is(tests.carrier('sa', 'Pgtap Kargo', 'https://kargo.test/takip?no={no}', true, (select id from public.carriers where name = 'Pgtap Kargo')) not like 'HATA%', true, 'yeniden açılır');
select throws_ok(format('update public.shipment_events set to_value = ''x'' where shipment_id = %L', tests.shp('krg1')), '42501', null, 'gönderi geçmişi değişmez');
select throws_ok('delete from public.shipment_events', '42501', null, 'gönderi geçmişi silinmez');
select throws_ok('truncate public.shipment_events', '42501', null, 'gönderi geçmişi boşaltılamaz');

-- İletide takip bilgisi
update public.outbox_jobs set status = 'sent' where payload ->> 'order_id' <> tests.o('krg1')::text or payload ->> 'status' is distinct from 'shipped';
update public.outbox_jobs set status = 'pending', attempts = 0, run_after = now() where payload = jsonb_build_object('order_id', tests.o('krg1'), 'status', 'shipped');
select is((select x -> 'shipment' from public.claim_emails() x), '{"carrier": "Pgtap Kargo", "tracking_no": "DUZELT98", "url": "https://kargo.test/takip?no=DUZELT98"}'::jsonb, 'iletide takip bilgisi');

-- Panel
create function tests.detail(p_name text, p_as text default 'cs') returns jsonb language sql volatile as
$$ select tests.call(p_as, 'order_detail', p_name)::jsonb $$;
select is(tests.detail('krg1') #>> '{shipment,our_ref}', tests.no('krg1') || '-1', 'panel gönderiyi görür');
select is(jsonb_array_length(tests.detail('krg1') -> 'shipment_events'), 6, 'panel geçmişi görür');
select is(tests.detail('krg1') -> 'cod', 'null'::jsonb, 'teslimden önce tahsilat kaydı yok');

-- Teslim ve tahsilat
select is(tests.ship('om', 'krg1', 'delivered'), '', 'teslim');
select is(tests.ship('om', 'krg1', 'delivered'), '', 'ikinci teslim hata değil');
select is(left(tests.ship('om', 'krg1', x), 10), 'HATA 22023', 'delivered -> ' || x) from unnest(array['handed_over', 'returned', 'cancelled']) x;
select is(left(tests.track('om', 'krg1', 'SONRA123'), 10), 'HATA 22023', 'teslim edilen düzeltilemez');
select is(tests.st('krg1'), 'delivered/cod_due', 'teslim tahsilat sayılmaz');
create function tests.cod_id(p_name text) returns uuid language sql as
$$ select x.id from public.cod_settlements x join public.shipments s on s.id = x.shipment_id where s.order_id = tests.o(p_name) $$;
create function tests.cod(p_as text, p_name text, p_amount bigint, p_key uuid default gen_random_uuid(), p_ref text default 'Dekont', p_aal text default 'aal2') returns text language sql volatile as
$$ select tests.run_as(p_as, format('select public.record_cod(%L, %L, %L, %L)', tests.cod_id(p_name), p_amount, p_ref, p_key), p_aal) $$;
select is((select expected || ':' || status from public.cod_settlements where id = tests.cod_id('krg1')), '41500:pending', 'beklenen tutar');
create function tests.waiting(p_name text) returns boolean language sql volatile as
$$ select tests.run_as('om', format('select count(*) from public.list_orders(''cod'', %L)', tests.no(p_name))) = '1' $$;
create function tests.codsum() returns bigint language sql volatile as $$ select tests.run_as('om', 'select cod from public.order_summary()')::bigint $$;
create table tests.before as select tests.codsum() as n;
select ok(tests.waiting('krg1'), 'para beklenenler listesinde');
select is(left(tests.cod(u, 'krg1', 41500), 10), 'HATA 42501', coalesce(u, 'ziyaretçi') || ': tahsilat yazamaz') from unnest(array[null, 'a', 'om', 'cs', 'pm', 'sm']) u;
select is(left(tests.cod('sa', 'krg1', 41500, p_aal => 'aal1'), 10), 'HATA 42501', 'iki adımsız tahsilat yok');
select is(left(tests.cod('sa', 'krg1', x), 10), 'HATA 22023', 'geçersiz tutar: ' || coalesce(x::text, 'yok')) from unnest(array[0, null, 1000000001, -1000000001]::bigint[]) x;
select is(left(tests.cod('sa', 'krg1', 100, p_ref => x), 10), 'HATA 22023', 'geçersiz açıklama: ' || coalesce(x, 'yok')) from unnest(array['', ' ', null, repeat('a', 101)]) x;
select is(left(tests.cod('sa', 'krg1', 100, null), 10), 'HATA 22023', 'anahtarsız istek yok');
select is(left(tests.run_as('sa', format('select public.record_cod(%L, 1, ''x'', %L)', gen_random_uuid(), gen_random_uuid())), 10), 'HATA P0002', 'olmayan tahsilat');
select is(left(tests.cod('sa', 'krg1', -1), 10), 'HATA 22023', 'düzeltme kaydı eksiye düşüremez');
select is((select count(*) from public.cod_receipts where settlement_id = tests.cod_id('krg1')), 0::bigint, 'reddedilen kayıt yazılmaz');
create table tests.k as select gen_random_uuid() as k;
select is(tests.cod('ad', 'krg1', 41000, (select k from tests.k)), 'short', 'eksik para');
select is(tests.cod('ad', 'krg1', 41000, (select k from tests.k)), 'short', 'yinelenen istek');
select is(left(tests.cod('ad', 'krg1', 500, (select k from tests.k)), 10), 'HATA 22023', 'anahtar başka tutarda kullanılmaz');
select is((select count(*) || ':' || sum(amount) from public.cod_receipts where settlement_id = tests.cod_id('krg1')), '1:41000', 'para bir kez sayılır');
select is(tests.st('krg1'), 'delivered/cod_due', 'eksik para tahsilat sayılmaz');
select ok(tests.waiting('krg1'), 'eksik uyarıda kalır');
select is(tests.cod('sa', 'krg1', 500), 'settled', 'tamamlandı');
select is(tests.st('krg1'), 'delivered/cod_collected', 'tahsil edildi');
select is((select status || (paid_at is not null) from public.payments where order_id = tests.o('krg1')), 'paidtrue', 'ödeme kaydı');
select ok(not tests.waiting('krg1'), 'uyarı kalkar');
select is(tests.codsum(), (select n - 1 from tests.before), 'özet azalır');
select is(tests.cod('sa', 'krg1', 1), 'over', 'fazla para');
select is(tests.st('krg1'), 'delivered/cod_collected', 'fazlada da tahsil edilmiş');
select ok(tests.waiting('krg1'), 'fazla uyarıda kalır');
select is(tests.cod('sa', 'krg1', -1001, p_ref => 'Yanlış kayıt'), 'short', 'eksi kayıtla düzeltilir');
select is(tests.st('krg1') || (select status || (paid_at is null) from public.payments where order_id = tests.o('krg1')), 'delivered/cod_duependingtrue', 'düzeltme geri alır');
select is(tests.cod('sa', 'krg1', -40500), 'pending', 'sıfıra inen kayıt beklemeye döner');
select is(tests.cod('sa', 'krg1', 41500), 'settled', 'yeniden tamam');
select is(jsonb_array_length(tests.detail('krg1') #> '{cod,receipts}'), 6, 'panelde bütün kayıtlar');
select is((select recorded_by from public.cod_receipts where idempotency_key = (select k from tests.k)), tests.uid('ad'), 'kaydeden kişi');
select throws_ok('update public.cod_receipts set amount = 1', '42501', null, 'tahsilat kaydı değişmez');
select throws_ok('delete from public.cod_receipts', '42501', null, 'tahsilat kaydı silinmez');
select throws_ok('truncate public.cod_receipts', '42501', null, 'tahsilat kaydı boşaltılamaz');

-- Geri dönüş: ürün kontrol edilmeden stoğa eklenmez
select is(tests.ready('krg2'), '', 'dönecek sipariş');
select ok(tests.create_ship('om', 'krg2') not like 'HATA%', 'gönderi');
select is(tests.track('om', 'krg2', 'DONEN123'), '', 'takip');
select is(tests.ship('om', 'krg2', 'handed_over'), '', 'verildi');
create table tests.st2 as select tests.stock('ucuz') as v;
select is(tests.ship('om', 'krg2', 'returned'), '', 'geri döndü');
select is(tests.st('krg2') || ':' || (select shipment_status from public.orders where id = tests.o('krg2')), 'returned_to_sender/cancelled:returned', 'kapıda ödeme beklenmez');
select is((select status from public.payments where order_id = tests.o('krg2')), 'cancelled', 'ödeme kaydı kapanır');
select is(tests.stock('ucuz'), (select v from tests.st2), 'dönen ürün kendiliğinden stoğa girmez');
select is(tests.cod_id('krg2'), null, 'dönen gönderide tahsilat beklenmez');
select is(left(tests.ship('om', 'krg2', x), 10), 'HATA 22023', 'returned -> ' || x) from unnest(array['handed_over', 'delivered', 'cancelled']) x;
select is(tests.see('krg2') ->> 'status', 'returned', 'müşteri geri dönüşü görür');

-- Önceden ödenmiş sipariş
select is(tests.order('krg3', null, 'ucuz', 1, 30000), 'ok', 'havale siparişi');
select ok(tests.match('om', 'krg3', 30000, 'KRG3') not like 'HATA%', 'para görüldü');
select is(tests.confirm('sa', 'KRG3'), 'paid', 'onaylandı');
select is(tests.call('om', 'approve_order', 'krg3') || tests.call('om', 'advance_order', 'krg3', $$, 'preparing'$$), '', 'hazırlanıyor');
select ok(tests.create_ship('om', 'krg3') not like 'HATA%', 'gönderi');

-- Gönderi iptali ve yenisi
select is(tests.track('om', 'krg3', 'TEKRAR01'), '', 'takip');
select is(tests.ship('om', 'krg3', 'cancelled'), '', 'gönderi iptal edilir');
select is(tests.st('krg3') || ':' || (select shipment_status from public.orders where id = tests.o('krg3')), 'preparing/paid:none', 'sipariş hazırlanmaya devam eder');
select is(tests.detail('krg3') -> 'shipment', 'null'::jsonb, 'iptal edilen panelde açık görünmez');
select ok(tests.create_ship('om', 'krg3') not like 'HATA%', 'yeni gönderi');
select is((select string_agg(our_ref || status, ',' order by our_ref) from public.shipments where order_id = tests.o('krg3')), tests.no('krg3') || '-1cancelled,' || tests.no('krg3') || '-2created', 'numaralar ayrı');
select is(tests.track('om', 'krg3', 'TEKRAR01'), '', 'iptal edilenin numarası yeniden kullanılabilir');
select is(tests.ship('om', 'krg3', 'handed_over') || tests.ship('om', 'krg3', 'delivered'), '', 'teslim');
select is(tests.st('krg3'), 'delivered/paid', 'ödenmiş sipariş teslim');
select is(tests.cod_id('krg3'), null, 'ödenmişte kapıda tahsilat yok');

-- Sipariş iptali açık gönderiyi kapatır
select is(tests.ready('krg4'), '', 'iptal edilecek sipariş');
select ok(tests.create_ship('om', 'krg4') not like 'HATA%', 'gönderi');
select is(tests.call('om', 'cancel_order', 'krg4', $$, 'vazgeçti'$$), '', 'sipariş iptal');
select is((select s.status || ':' || o.shipment_status from public.shipments s join public.orders o on o.id = s.order_id where o.id = tests.o('krg4')), 'cancelled:none', 'gönderi de iptal');
select is(tests.run_as('om', format('select public.advance_shipment(%L, ''handed_over'')', (select id from public.shipments where order_id = tests.o('krg4')))) like 'HATA 22023%', true, 'iptal edilen gönderi yola çıkamaz');
select is(left(tests.create_ship('om', 'krg4'), 10), 'HATA 22023', 'iptal edilen siparişe gönderi yok');

-- Mağaza siparişi, ödenmiş geri dönüş, başka kaydın anahtarı ve not sızıntısı
select is(tests.order('krg5', null, 'ucuz', 1, 10000, '{"delivery": "pickup", "payment": "store"}'), 'ok', 'mağaza siparişi');
select is(tests.call('om', 'approve_order', 'krg5') || tests.call('om', 'advance_order', 'krg5', $$, 'preparing'$$), '', 'hazırlanıyor');
select is(left(tests.create_ship('om', 'krg5'), 10), 'HATA 22023', 'mağazadan teslimde gönderi yok');
select is(tests.order('krg6', null, 'ucuz', 1, 30000), 'ok', 'havale siparişi');
select ok(tests.match('om', 'krg6', 30000, 'KRG6') not like 'HATA%', 'para görüldü');
select is(tests.confirm('sa', 'KRG6'), 'paid', 'onaylandı');
select is(tests.call('om', 'approve_order', 'krg6') || tests.call('om', 'advance_order', 'krg6', $$, 'preparing'$$), '', 'hazırlanıyor');
select ok(tests.create_ship('om', 'krg6') not like 'HATA%', 'gönderi');
select is(tests.track('om', 'krg6', 'KRG66666'), '', 'takip');
select throws_ok(format('update public.shipments set tracking_no = ''CC11111'' where id = %L', tests.shp('krg6')), '23505', null, 'veritabanı aynı takip numarasını reddeder');
select is(tests.call('om', 'cancel_order', 'krg5', $$, 'başkasının notu'$$), '', 'başka sipariş iptal');
select is(tests.ship('om', 'krg6', 'handed_over'), '', 'verildi');
select is((select note from public.order_status_history where order_id = tests.o('krg6') and to_value = 'shipped'), null, 'başka siparişin notu yazılmaz');
select is(tests.ship('om', 'krg6', 'returned'), '', 'geri döndü');
select is(tests.st('krg6') || (select status from public.payments where order_id = tests.o('krg6')), 'returned_to_sender/paidpaid', 'ödenmiş para kaybolmaz');
select is(tests.ready('krg7'), '', 'ikinci kapıda ödeme');
select ok(tests.create_ship('om', 'krg7') not like 'HATA%', 'gönderi');
select is(tests.track('om', 'krg7', 'KRG77777') || tests.ship('om', 'krg7', 'handed_over') || tests.ship('om', 'krg7', 'delivered'), '', 'teslim');
select is(left(tests.cod('ad', 'krg7', 41000, (select k from tests.k)), 10), 'HATA 22023', 'başka tahsilatın anahtarı kullanılmaz');

-- İlçe listesi
select is(private.valid_district(c, d), s, c || '/' || d) from (values ('Eskişehir', 'Odunpazarı', true), ('Eskişehir', 'Nilüfer', false),
  ('Bursa', 'Nilüfer', true), ('Samsun', '19 Mayıs', true), ('Uydurma', 'Merkez', false), ('Eskişehir', 'odunpazarı', false), ('Eskişehir', '', false)) x (c, d, s);
select is(private.valid_district(c, d), false, 'boş il veya ilçe') from (values (null, 'Odunpazarı'), ('Eskişehir', null), (null, null)) x (c, d);
select is(left(tests.order('ilce', null, 'ucuz', 1, 30000, jsonb_build_object('address', tests.addr() || jsonb_build_object('district', x))), 10), 'HATA 22023', 'sipariş adresinde ilçe listede yok: ' || coalesce(x, 'yok'))
from unnest(array['Nilüfer', 'Uydurma', '', null]) x;

-- ---------------------------------------------------------------------------
-- İptal talebi, iade, değişim ve para iadesi (Aşama 11)
-- ---------------------------------------------------------------------------
do $$
declare
  x uuid := (select product_id from public.product_variants where id = tests.v('ucuz'));
begin
  perform tests.variant('es', x, '12-18A', 10000, 5);
  perform tests.variant('es2', x, '18-24A', 10000, 1);
  perform tests.variant('baska', tests.product('t-o2'), '3-6A', 10000, 5);
end $$;
create function tests.ids(p_fn text, p_id text, p_rest text default '') returns text language sql as
$$ select format('select public.%s(%L%s)', p_fn, p_id, p_rest) $$;
create function tests.do(p_as text, p_fn text, p_id uuid, p_rest text default '', p_aal text default 'aal2') returns text language sql volatile as
$$ select tests.run_as(p_as, tests.ids(p_fn, p_id::text, p_rest), p_aal) $$;
-- Havalesi onaylı sipariş; p_to: approved, preparing veya delivered.
create function tests.paid(p_name text, p_qty integer default 1, p_to text default 'delivered', p_variant text default 'ucuz') returns text language plpgsql as $f$
declare
  v_total bigint := (select price * p_qty + case when price * p_qty >= 100000 then 0 else 20000 end from public.product_variants where id = tests.v(p_variant));
  r text := tests.order(p_name, null, p_variant, p_qty, v_total);
begin
  if r <> 'ok' then return r; end if;
  if tests.match('om', p_name, v_total, 'IADE-' || p_name) like 'HATA%' then return 'eşleşmedi'; end if;
  r := tests.confirm('sa', 'IADE-' || p_name);
  if r <> 'paid' then return r; end if;
  r := tests.call('om', 'approve_order', p_name);
  if p_to = 'approved' then return r; end if;
  r := r || tests.call('om', 'advance_order', p_name, $$, 'preparing'$$);
  if p_to = 'preparing' then return r; end if;
  return r || tests.send(p_name, p_to);
end $f$;
create function tests.send(p_name text, p_to text default 'delivered') returns text language plpgsql as $f$
declare
  r text := tests.create_ship('om', p_name);
begin
  if r like 'HATA%' then return r; end if;
  r := tests.track('om', p_name, 'T' || tests.no(p_name)) || tests.ship('om', p_name, 'handed_over');
  if p_to = 'shipped' then return r; end if;
  return r || tests.ship('om', p_name, p_to);
end $f$;
create function tests.item(p_name text) returns uuid language sql as $$ select id from public.order_items where order_id = tests.o(p_name) order by id limit 1 $$;
create function tests.body(p_name text, p_qty integer default 1, p_over jsonb default '{}', p_new text default null, p_variant text default 'ucuz') returns jsonb language sql as
$$ select jsonb_build_object('kind', case when p_new is null then 'return' else 'exchange' end, 'reason', 'size', 'note', null, 'items',
  jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('item', tests.item(p_name), 'variant', tests.v(p_variant), 'quantity', p_qty, 'new_variant', tests.v(p_new))))) || p_over $$;
create table tests.q (name text primary key, id uuid);
create function tests.q(p_name text) returns uuid language sql as $$ select id from tests.q where name = p_name $$;
create function tests.open(p_q text, p_name text, p jsonb, p_as text default null) returns text language plpgsql as $$
declare
  r text := case when p_as is null then tests.run_as(null, format('select public.open_my_return(%L, %L, %L)', tests.no(p_name), tests.tok(p_name), p))
    else tests.run_as(p_as, format('select public.open_return(%L, %L)', tests.o(p_name), p)) end;
begin
  if r like 'HATA%' then return r; end if;
  insert into tests.q values (p_q, r::uuid);
  return 'ok';
end $$;
create function tests.qs(p_q text) returns text language sql as $$ select status from public.return_requests where id = tests.q(p_q) $$;
create function tests.inspect(p_as text, p_q text, p_sell integer, p_dam integer, p_dis integer, p_send boolean default false) returns text language sql volatile as
$$ select tests.do(p_as, 'inspect_return', tests.q(p_q), format(', %L, %L', (select jsonb_agg(jsonb_build_object('item', order_item_id, 'variant', variant_id,
  'sellable', p_sell, 'damaged', p_dam, 'disputed', p_dis)) from public.return_items where request_id = tests.q(p_q)), p_send)) $$;
-- Onay, teslim alma ve kontrol tek adımda.
create function tests.back(p_q text, p_sell integer default 1, p_dam integer default 0, p_dis integer default 0) returns text language sql volatile as
$$ select tests.do('om', 'decide_return', tests.q(p_q), ', true') || tests.do('sm', 'receive_return', tests.q(p_q)) || tests.inspect('sm', p_q, p_sell, p_dam, p_dis) $$;
create table tests.f (name text primary key, id uuid);
create function tests.f(p_name text) returns uuid language sql as $$ select id from tests.f where name = p_name $$;
create function tests.fs(p_name text) returns text language sql as $$ select status from public.refunds where id = tests.f(p_name) $$;
create function tests.refund(p_f text, p_name text, p_amount bigint, p_method text default 'bank', p_q text default null, p_a text default null,
  p_key uuid default gen_random_uuid(), p_as text default 'om', p_aal text default 'aal2') returns text language plpgsql as $$
declare
  r text := tests.run_as(p_as, format('select public.request_refund(%L, %L, %L, %L, %L, %L)', tests.o(p_name), p_amount, p_method, tests.q(p_q), tests.a(p_a), p_key), p_aal);
begin
  if r like 'HATA%' then return r; end if;
  insert into tests.f values (p_f, r::uuid) on conflict (name) do update set id = excluded.id;
  return 'ok';
end $$;
create function tests.iban(p_name text, p_iban text default 'TR33 0006 1005 1978 6457 8413 26', p_holder text default 'Deneme Kişi') returns text language sql volatile as
$$ select tests.run_as(null, format('select public.set_my_refund_account(%L, %L, %L, %L)', tests.no(p_name), tests.tok(p_name), p_holder, p_iban)) $$;
create function tests.pay(p_f text, p_ref text) returns text language sql volatile as
$$ select tests.do('ad', 'approve_refund', tests.f(p_f)) || ':' || tests.do('ad', 'record_manual_refund', tests.f(p_f), format(', true, %L', p_ref)) $$;
create function tests.need(p_name text) returns boolean language sql as $$ select private.needs_refund(o) from public.orders o where id = tests.o(p_name) $$;

-- İptal talebi
create function tests.ask(p_name text, p_reason text default 'Vazgeçtim', p_token text default null) returns text language sql volatile as
$$ select tests.run_as(null, format('select public.request_cancellation(%L, %L, %L)', tests.no(p_name), coalesce(p_token, tests.tok(p_name)), p_reason)) $$;
create function tests.creq(p_name text) returns uuid language sql as
$$ select id from public.cancellation_requests where order_id = tests.o(p_name) order by array_position(array['open', 'approved'], status), id limit 1 $$;
create function tests.cs(p_name text) returns text language sql as $$ select string_agg(status, ',' order by status desc) from public.cancellation_requests where order_id = tests.o(p_name) $$;
select is(tests.paid('ip1', 2, 'approved'), '', 'onaylı sipariş');
select is(left(tests.ask('ip1', 'x', repeat('a', 43)), 10), 'HATA P0002', 'yanlış kodla talep açılmaz');
select is(left(tests.run_as('a', format('select public.request_cancellation(%L, null, ''x'')', tests.no('ip1')), 'aal1'), 10), 'HATA P0002', 'başka üye talep açamaz');
select is(left(tests.ask('ip1', x), 10), 'HATA 22023', 'nedensiz talep yok') from unnest(array['', '   ', repeat('x', 501)]) x;
select is(tests.mine('ip1', 'get_order(%L, %L)')::jsonb -> 'can_request_cancel', 'true'::jsonb, 'müşteri talep açabilir');
select is(tests.ask('ip1'), '', 'talep açılır');
select is(tests.ask('ip1', 'ikinci'), '', 'çift tıklama hata vermez');
select is(tests.cs('ip1'), 'open', 'tek talep');
select is(tests.mine('ip1', 'get_order(%L, %L)')::jsonb -> 'can_request_cancel', 'false'::jsonb, 'açık talep varken yenisi önerilmez');
select is(tests.mine('ip1', 'get_order(%L, %L)')::jsonb -> 'cancellation' ->> 'status', 'open', 'müşteri talebini görür');
select is(left(tests.do(u, 'decide_cancellation', tests.creq('ip1'), ', true'), 10), 'HATA 42501', coalesce(u, 'ziyaretçi') || ': iptale karar veremez')
from unnest(array[null, 'a', 'cs', 'pm', 'sm']) u;
select is(left(tests.do('om', 'decide_cancellation', tests.creq('ip1'), ', true', 'aal1'), 10), 'HATA 42501', 'iki adımsız karar yok');
select is(left(tests.do('om', 'decide_cancellation', gen_random_uuid(), ', true'), 10), 'HATA P0002', 'olmayan talep');
select is(left(tests.do('om', 'decide_cancellation', tests.creq('ip1'), x), 10), 'HATA 22023', 'geçersiz karar ' || x) from unnest(array[', false', $$, false, ' '$$, ', null', $$, false, repeat('x', 501)$$]) x;
select is(tests.st('ip1'), 'approved/paid', 'talep tek başına siparişi değiştirmez');
create temp table ips as select tests.stock('ucuz') as s;
select is(tests.do('om', 'decide_cancellation', tests.creq('ip1'), $$, false, 'Hazırlandı'$$), '', 'reddedilir');
select is(tests.do('om', 'decide_cancellation', tests.creq('ip1'), $$, false, 'Hazırlandı'$$), '', 'aynı red yinelenir');
select is(left(tests.do('om', 'decide_cancellation', tests.creq('ip1'), ', true'), 10), 'HATA 22023', 'reddedilen onaylanmaz');
select is(tests.mine('ip1', 'get_order(%L, %L)')::jsonb -> 'cancellation', '{"status": "rejected", "note": "Hazırlandı"}'::jsonb, 'müşteri nedeni görür');
select is((select count(*) from public.outbox_jobs where kind = 'cancel_rejected' and payload ->> 'order_id' = tests.o('ip1')::text), 1::bigint, 'bir red iletisi');
select is(tests.ask('ip1', 'Yeniden'), '', 'redden sonra yeniden açılır');
select is(tests.do('ad', 'decide_cancellation', tests.creq('ip1'), ', true'), '', 'onaylanır');
select is(tests.do('ad', 'decide_cancellation', tests.creq('ip1'), ', true'), '', 'aynı onay yinelenir');
select is(tests.st('ip1') || ':' || tests.cs('ip1'), 'cancelled/refund_pending:rejected,approved', 'sipariş iptal, para iade bekler');
select is(tests.stock('ucuz'), (select (split_part(s, '/', 1)::integer + 2) || '/' || split_part(s, '/', 2) from ips), 'stok bir kez geri gelir');
select is((select note from public.order_status_history where order_id = tests.o('ip1') and to_value = 'cancelled'), 'Müşterinin iptal talebi: Yeniden', 'neden geçmişe yazılır');
select is(tests.paid('ip2', 1, 'preparing'), '', 'hazırlanan sipariş');
select is(tests.ask('ip2'), '', 'hazırlanırken talep');
select is(tests.send('ip2', 'shipped'), '', 'paket çıkar');
select is(tests.cs('ip2'), 'closed', 'paket çıkınca talep kapanır');
select is(left(tests.do('om', 'decide_cancellation', tests.creq('ip2'), ', true'), 10), 'HATA 22023', 'kapanan talep onaylanmaz');
select is(left(tests.ask(x), 10), 'HATA 22023', 'talep açılmaz: ' || tests.st(x)) from unnest(array['ip1', 'ip2', 'krg3', 'krg2', 'c1']) x;
select is(tests.paid('ip3', 1, 'approved'), '', 'sipariş');
select is(tests.ask('ip3'), '', 'talep');
select is(tests.call('om', 'cancel_order', 'ip3', $$, 'stok hatası'$$), '', 'personel iptal eder');
select is(tests.cs('ip3'), 'closed', 'iptal talebi kapatır');
select is(tests.paid('ip4', 1, 'approved'), '', 'sipariş');
select is(tests.ask('ip4') || tests.do('om', 'decide_cancellation', tests.creq('ip4'), $$, false, 'x'$$), '', 'talep ve red ' || n) from generate_series(1, 3) n;
select is(left(tests.ask('ip4'), 10), 'HATA 22023', 'üç reddin ardından talep açılmaz');
select throws_ok(format($$ insert into public.cancellation_requests (order_id, reason) select %L, 'x' from generate_series(1, 2) $$, tests.o('ip4')), '23505', null, 'veritabanı ikinci açık talebi reddeder');

-- Ürün iadesi: açma
select is(tests.paid('ia1', 3), '', 'teslim edilen üç adet');
select is(left(tests.open('yok', x, tests.body(x)), 10), 'HATA 22023', 'iade açılmaz: ' || tests.st(x)) from unnest(array['ip1', 'ip2', 'krg2', 'krg4']) x;
select is(left(tests.run_as(null, format('select public.open_my_return(%L, %L, %L)', tests.no('ia1'), repeat('a', 43), tests.body('ia1'))), 10), 'HATA P0002', 'yanlış kodla iade yok');
select is(left(tests.run_as('a', format('select public.open_my_return(%L, null, %L)', tests.no('ia1'), tests.body('ia1')), 'aal1'), 10), 'HATA P0002', 'başka üye iade açamaz');
select is(left(tests.open('yok', 'ia1', tests.body('ia1'), u), 10), 'HATA 42501', u || ': müşteri adına açamaz') from unnest(array['a', 'pm', 'sm']) u;
select is(left(tests.run_as('cs', format('select public.open_return(%L, %L)', tests.o('ia1'), tests.body('ia1')), 'aal1'), 10), 'HATA 42501', 'iki adımsız personel açamaz');
select is(left(tests.open('yok', 'ia1', tests.body('ia1') || x), 10), 'HATA 22023', 'geçersiz istek: ' || x::text)
from unnest(array['{"kind": "undelivered"}', '{"kind": null}', '{"reason": "undelivered"}', '{"reason": null}', '{"reason": "other"}', '{"reason": "other", "note": "  "}',
  '{"items": []}', '{"items": null}', '{"items": [{}]}', '{"items": [1]}', '{"kind": "exchange"}']::jsonb[]) x;
select is(left(tests.open('yok', 'ia1', tests.body('ia1', q)), 10), 'HATA 22023', 'geçersiz adet: ' || q) from unnest(array[-1, 0, 4, 100]) q;
select is(left(tests.open('yok', 'ia1', tests.body('ia1', 1, '{}', null, 'tam')), 10), 'HATA 22023', 'siparişte olmayan varyant');
select is(left(tests.open('yok', 'ia1', tests.body('ia1') || jsonb_build_object('items', tests.body('ip1') -> 'items')), 10), 'HATA 22023', 'başka siparişin ürünü');
select is(left(tests.open('yok', 'ia1', tests.body('ia1') || jsonb_build_object('items', (tests.body('ia1') -> 'items') || (tests.body('ia1') -> 'items'))), 10), 'HATA 22023', 'aynı ürün iki satırda');
select is(left(tests.open('yok', 'ia1', tests.body('ia1', 1, jsonb_build_object('note', repeat('x', 501)))), 10), 'HATA 22023', 'uzun açıklama');
select is((select count(*) from public.return_requests where order_id = tests.o('ia1')), 0::bigint, 'reddedilen istek yazılmaz');
select is(tests.mine('ia1', 'get_order(%L, %L)')::jsonb -> 'can_return', 'true'::jsonb, 'müşteri iade açabilir');
select is(tests.mine('ia1', 'get_order(%L, %L)') ~* 'TST-|sku|barcode', false, 'müşteriye SKU verilmez');
select is(tests.open('i1', 'ia1', tests.body('ia1', 2)), 'ok', 'iade açılır');
select is(tests.qs('i1'), 'open', 'karar bekler');
select matches((select code from public.return_requests where id = tests.q('i1')), '^IA[2-9A-HJ-NP-Z]{10}$', 'iade kodu');
select is(tests.mine('ia1', 'get_order(%L, %L)')::jsonb -> 'returns' -> 0 -> 'code', 'null'::jsonb, 'kod onaydan önce görünmez');
select is(tests.mine('ia1', 'get_order(%L, %L)') ~* 'TST-|sku', false, 'talepte de SKU yok');
select is(left(tests.open('yok', 'ia1', tests.body('ia1')), 10), 'HATA 22023', 'açık talep varken ikincisi yok');
select throws_ok(format($$ insert into public.return_requests (order_id, code, kind, reason) values (%L, 'IA2222222222', 'return', 'size') $$, tests.o('ia1')), '23505', null, 'veritabanı ikinci açık iadeyi reddeder');

-- Karar
select is(left(tests.do(u, 'decide_return', tests.q('i1'), ', true'), 10), 'HATA 42501', coalesce(u, 'ziyaretçi') || ': iadeye karar veremez') from unnest(array[null, 'a', 'cs', 'pm', 'sm']) u;
select is(left(tests.do('om', 'decide_return', tests.q('i1'), ', true', 'aal1'), 10), 'HATA 42501', 'iki adımsız karar yok');
select is(left(tests.do('om', 'decide_return', tests.q('i1'), x), 10), 'HATA 22023', 'geçersiz karar ' || x) from unnest(array[', false', $$, false, '  '$$, ', null', $$, true, repeat('x', 501)$$]) x;
select is(left(tests.do('sm', f, tests.q('i1')), 10), 'HATA 22023', 'onaylanmadan olmaz: ' || f) from unnest(array['receive_return']) f;
select is(left(tests.inspect('sm', 'i1', 2, 0, 0), 10), 'HATA 22023', 'teslim alınmadan kontrol yok');
select is(tests.do('om', 'decide_return', tests.q('i1'), ', true'), '', 'onaylanır');
select is(tests.do('om', 'decide_return', tests.q('i1'), ', true'), '', 'aynı onay yinelenir');
select is(left(tests.do('om', 'decide_return', tests.q('i1'), $$, false, 'x'$$), 10), 'HATA 22023', 'onaylanan reddedilmez');
select is((select store_pays from public.return_requests where id = tests.q('i1')), true, 'iade kargosunu mağaza öder');
select is(tests.mine('ia1', 'get_order(%L, %L)')::jsonb -> 'returns' -> 0 ->> 'code', (select code from public.return_requests where id = tests.q('i1')), 'müşteri kodu görür');

-- Teslim alma ve kontrol
select is(left(tests.do(u, 'receive_return', tests.q('i1')), 10), 'HATA 42501', coalesce(u, 'ziyaretçi') || ': teslim alamaz') from unnest(array[null, 'a', 'cs', 'pm']) u;
create temp table ias as select tests.stock('ucuz') as s;
select is(tests.do('sm', 'receive_return', tests.q('i1')), '', 'depo teslim alır');
select is(tests.do('sm', 'receive_return', tests.q('i1')), '', 'yinelenir');
select is(tests.stock('ucuz'), (select s from ias), 'teslim alma stoğu değiştirmez');
select is(left(tests.do('om', 'cancel_return', tests.q('i1')), 10), 'HATA 22023', 'gelen iadeden vazgeçilmez');
select is(left(tests.mine('ia1', 'cancel_my_return(%L, %L, ' || quote_literal(tests.q('i1')) || ')'), 10), 'HATA 22023', 'müşteri de vazgeçemez');
select is(left(tests.inspect(u, 'i1', 2, 0, 0), 10), 'HATA 42501', coalesce(u, 'ziyaretçi') || ': kontrol edemez') from unnest(array[null, 'a', 'cs', 'pm']) u;
select is(left(tests.inspect('sm', 'i1', s, d, t), 10), 'HATA 22023', format('kontrol adedi: %s %s %s', s, d, t)) from (values (1, 0, 0), (2, 1, 0), (0, 0, 0), (3, -1, 0), (3, 0, 0)) x (s, d, t);
select is(left(tests.inspect('sm', 'i1', 2, 0, 0, true), 10), 'HATA 22023', 'iadede değişim gönderilmez');
select is(left(tests.do('sm', 'inspect_return', tests.q('i1'), x), 10), 'HATA 22023', 'bozuk kontrol ' || x) from unnest(array[$$, '[]', false$$, $$, 'null', false$$, $$, '{}', false$$, $$, '[{}]', false$$, $$, '[]', null$$]) x;
select is(tests.stock('ucuz'), (select s from ias), 'reddedilen kontrol stoğu değiştirmez');
select is(tests.inspect('sm', 'i1', 1, 1, 0), '', 'kontrol edilir');
select is(left(tests.inspect('sm', 'i1', 1, 1, 0), 10), 'HATA 22023', 'ikinci kez kontrol edilmez');
select is(tests.stock('ucuz'), (select (split_part(s, '/', 1)::integer + 1) || '/' || split_part(s, '/', 2) from ias), 'yalnızca satılabilir stoğa girer');
select is((select count(*) from public.stock_movements where order_id = tests.o('ia1') and reason = 'return' and delta = 1 and actor_id = tests.uid('sm')), 1::bigint, 'hareketi yapan yazılır');
select is((select returned_qty from public.order_items where order_id = tests.o('ia1')), 2, 'iade adedi siparişe yazılır');
select is((select received_by = tests.uid('sm') and inspected_by = tests.uid('sm') and decided_by = tests.uid('om') from public.return_requests where id = tests.q('i1')), true, 'yapanlar yazılır');
select is(tests.need('ia1'), true, 'para iadesi bekler');
select is(left(tests.open('yok', 'ia1', tests.body('ia1', 2)), 10), 'HATA 22023', 'kalan adet aşılmaz');

-- Para iadesi: kim, ne kadar
select is(left(tests.refund('yok', 'ia1', 100, 'bank', 'i1', null, gen_random_uuid(), u), 10), 'HATA 42501', u || ': para iadesi isteyemez') from unnest(array['a', 'cs', 'pm', 'sm']) u;
select is(left(tests.refund('yok', 'ia1', 100, 'bank', 'i1', null, gen_random_uuid(), 'om', 'aal1'), 10), 'HATA 42501', 'iki adımsız istek yok');
select is(left(tests.refund('yok', 'ia1', x, 'bank', 'i1'), 10), 'HATA 22023', 'geçersiz tutar: ' || x) from unnest(array[-1, 0, 20001]::bigint[]) x;
select is(left(tests.refund('yok', 'ia1', null, 'bank', 'i1'), 10), 'HATA 22023', 'tutar zorunlu');
select is(left(tests.refund('yok', 'ia1', 100, 'bank', 'i1', null, null), 10), 'HATA 22023', 'anahtar zorunlu');
select is(left(tests.refund('yok', 'ia1', 100, x, 'i1'), 10), 'HATA 22023', 'havalede yol: ' || coalesce(x, 'yok')) from unnest(array['card', 'cash', 'pos', 'uydurma', null]) x;
select is(left(tests.refund('yok', 'ia1', 100), 10), 'HATA 22023', 'ürün gelmeden para yok');
select is((tests.call('cs', 'order_returns', 'ia1')::jsonb -> 'returns' -> 0 -> x)::bigint, 20000::bigint, 'gelen ürünlerin tutarı: ' || x) from unnest(array['quote', 'cap']) x;
create table tests.rk as select gen_random_uuid() as k;
select is(tests.refund('f1', 'ia1', 15000, 'bank', 'i1', null, (select k from tests.rk)), 'ok', 'istek yazılır');
select is(tests.refund('f1b', 'ia1', 15000, 'bank', 'i1', null, (select k from tests.rk)), 'ok', 'aynı istek yinelenir');
select is(tests.f('f1'), tests.f('f1b'), 'aynı kayıt döner');
select is(left(tests.refund('yok', 'ia1', 14000, 'bank', 'i1', null, (select k from tests.rk)), 10), 'HATA 22023', 'aynı anahtar başka tutarla kullanılmaz');
select is(left(tests.refund('yok', 'ia1', 15000, 'bank', 'i1', null, (select k from tests.rk), 'ad'), 10), 'HATA 22023', 'başkasının anahtarı kullanılmaz');
select is(left(tests.refund('yok', 'ia1', 5001, 'bank', 'i1'), 10), 'HATA 22023', 'bekleyen istek kalan tutardan düşer');
select is(left(tests.do(u, f, tests.f('f1')), 10), 'HATA 42501', coalesce(u, 'ziyaretçi') || ' yapamaz: ' || f)
from unnest(array[null, 'a', 'om', 'cs', 'pm', 'sm']) u, unnest(array['approve_refund', 'cancel_refund', 'reveal_refund_account']) f;
select is(left(tests.do(u, 'record_manual_refund', tests.f('f1'), $$, true, 'X'$$), 10), 'HATA 42501', u || ': sonuç yazamaz') from unnest(array['a', 'om', 'cs']) u;
select is(left(tests.do('sa', f, tests.f('f1'), '', 'aal1'), 10), 'HATA 42501', 'iki adımsız olmaz: ' || f) from unnest(array['approve_refund', 'cancel_refund', 'reveal_refund_account']) f;
select is(left(tests.do('ad', 'approve_refund', tests.f('f1')), 10), 'HATA 22023', 'IBAN olmadan onaylanmaz');
select is(left(tests.do('ad', 'record_manual_refund', tests.f('f1'), $$, true, 'X'$$), 10), 'HATA 22023', 'onaylanmadan sonuç yazılmaz');

-- IBAN
select is(left(tests.iban('ia1', i, h), 10), 'HATA 22023', 'geçersiz hesap') from (values ('TR330006100519786457841327', 'Deneme'), ('', 'Deneme'), (null, 'Deneme'), ('TR330006100519786457841326', ' '),
  ('TR330006100519786457841326', null), ('TR330006100519786457841326', repeat('x', 101))) x (i, h);
select is(left(tests.run_as(null, format('select public.set_my_refund_account(%L, %L, ''X Y'', ''TR330006100519786457841326'')', tests.no('ia1'), repeat('a', 43))), 10), 'HATA P0002', 'yanlış kodla IBAN yazılmaz');
select is(left(tests.call(u, 'set_refund_account', 'ia1', $$, 'Deneme', 'TR330006100519786457841326'$$), 10), 'HATA 42501', u || ': IBAN yazamaz') from unnest(array['a', 'cs', 'pm', 'sm']) u;
select is(left(tests.iban(x), 10), 'HATA 22023', 'IBAN gerekmez: ' || tests.st(x)) from unnest(array['krg3', 'ip2', 'ip4']) x;
select is(tests.mine('ia1', 'get_order(%L, %L)')::jsonb -> 'needs_account', 'true'::jsonb, 'müşteriden IBAN istenir');
select is(tests.iban('ia1'), '', 'müşteri IBAN yazar');
select is((select string_agg(payload::text, ',') from public.outbox_jobs where kind = 'refund_account' and payload ->> 'order_id' = tests.o('ia1')::text), jsonb_build_object('order_id', tests.o('ia1'))::text, 'hesap kaydı müşteriye bildirilir; iletide IBAN yok');
select is(tests.mine('ia1', 'get_order(%L, %L)')::jsonb -> 'account', '{"holder": "Deneme Kişi", "iban": "TR** **** 1326"}', 'müşteri maskeli görür');
select is(tests.call(u, 'order_returns', 'ia1')::jsonb -> 'account' ->> 'iban', 'TR** **** 1326', u || ': panelde maskeli') from unnest(array['cs', 'om', 'ad', 'sa']) u;
select is(tests.call('sa', 'order_returns', 'ia1') like '%330006%', false, 'panel çıktısında açık IBAN yok');
select is(left(tests.do('ad', 'reveal_refund_account', tests.f('f1')), 10), 'HATA P0002', 'onaylanmadan açık IBAN görülmez');
select is(tests.do('ad', 'approve_refund', tests.f('f1')), 'bank', 'onaylanır');
select is(tests.do('ad', 'approve_refund', tests.f('f1')), 'bank', 'çift tıklama');
select is(tests.do('ad', 'reveal_refund_account', tests.f('f1'))::jsonb, '{"holder": "Deneme Kişi", "iban": "TR330006100519786457841326"}', 'havaleyi yapan açık IBAN görür');
select is((select count(*) from public.audit_logs where action = 'refund_account.revealed' and entity_id = tests.f('f1') and actor_id = tests.uid('ad')), 1::bigint, 'görme geçmişe yazılır');
select is((select count(*) from public.audit_logs where after::text like '%330006100519786457841326%' and entity_id = tests.f('f1')), 0::bigint, 'geçmişte IBAN yok');
select is(left(tests.iban('ia1', 'TR320010009999901234567890'), 10), 'HATA 22023', 'onaydan sonra IBAN değişmez');
select is(left(tests.do('ad', 'cancel_refund', tests.f('f1')), 10), 'HATA 22023', 'onaylanandan vazgeçilmez');
select is(left(tests.do('ad', 'record_manual_refund', tests.f('f1'), x), 10), 'HATA 22023', 'geçersiz sonuç' || x) from unnest(array[$$, true, ' '$$, ', true, null', $$, null, 'X'$$, $$, true, repeat('x', 51)$$]) x;
select is(tests.do('ad', 'record_manual_refund', tests.f('f1'), $$, true, 'BANKA-1'$$), '', 'havale yazılır');
select is(tests.do('ad', 'record_manual_refund', tests.f('f1'), $$, true, 'BANKA-1'$$), '', 'yinelenir');
select is(left(tests.do('ad', 'record_manual_refund', tests.f('f1'), $$, false, 'X'$$), 10), 'HATA 22023', 'biten iade değişmez');
select is(tests.st('ia1') || ':' || tests.fs('f1'), 'delivered/partially_refunded:done', 'kısmi iade');
select is((select count(*) from public.refund_accounts where order_id = tests.o('ia1')), 0::bigint, 'IBAN silinir');
select is(tests.need('ia1'), false, 'bekleyen para yok');
select is((select count(*) from public.outbox_jobs where kind = 'refund_done' and payload ->> 'refund_id' = tests.f('f1')::text), 1::bigint, 'bir ileti');
select is((select string_agg(coalesce(from_status, '-') || '>' || to_status, ' ' order by seq) from public.refund_events where refund_id = tests.f('f1')), '->requested requested>processing processing>done', 'para geçmişi');
select throws_ok(format('update public.refund_events set note = null where refund_id = %L', tests.f('f1')), '42501', null, 'para geçmişi değişmez');

-- Kalan ürün de dönünce: kargo ücreti ayara göre önerilir, başarısız iade parayı geri bırakır
select is(tests.open('i2', 'ia1', tests.body('ia1', 1, '{"reason": "damaged"}'), 'cs'), 'ok', 'personel müşteri adına açar');
select is(tests.back('i2', 0, 0, 1), '', 'tartışmalı ürün');
create function tests.qu(p_name text, p_q text) returns text language sql volatile as
$$ select (x ->> 'quote') || '/' || (x ->> 'cap') from jsonb_array_elements(tests.call('sa', 'order_returns', p_name)::jsonb -> 'returns') x where x ->> 'id' = tests.q(p_q)::text $$;
select is(tests.qu('ia1', 'i2'), '20000/30000', 'tartışmalı ürün önerilmez, kargo önerilir');
select is(tests.qu('ia1', 'i1'), '5000/5000', 'ilk iadenin kalanı');
select is(tests.set('{"refund_shipping": false}'), '', 'kargo iadesi kapatılır');
select is(tests.qu('ia1', 'i2'), '0/30000', 'kapalıyken önerilmez');
select is(tests.set('{"refund_shipping": true}'), '', 'açılır');
select is(tests.need('ia1'), true, 'para iadesi bekler');
select is(left(tests.refund('yok', 'ia1', 30001, 'bank', 'i2'), 10), 'HATA 22023', 'bu iadenin tutarı aşılmaz');
select is(tests.refund('f2', 'ia1', 30000, 'bank', 'i2'), 'ok', 'ürün ve kargo');
select is(tests.iban('ia1'), '', 'IBAN yeniden yazılır');
select is(tests.do('ad', 'approve_refund', tests.f('f2')), 'bank', 'onay');
select is(left(tests.do('ad', 'record_manual_refund', tests.f('f2'), $$, true, 'BANKA-1'$$), 10), 'HATA 22023', 'aynı banka işlemi ikinci kez yazılmaz');
select is(tests.do('ad', 'record_manual_refund', tests.f('f2'), $$, false, 'Hesap kapalı'$$), '', 'para gitmedi');
select is(tests.fs('f2') || ':' || tests.need('ia1') || ':' || (select count(*) from public.refund_accounts where order_id = tests.o('ia1')), 'failed:true:1', 'yeniden iade bekler, IBAN durur');
select is(left(tests.do('ad', 'approve_refund', tests.f('f2')), 10), 'HATA 22023', 'başarısız iade onaylanmaz');
select is(tests.iban('ia1', 'TR320010009999901234567890'), '', 'müşteri IBAN düzeltir');
select is(tests.refund('f3', 'ia1', 30000, 'bank', 'i2') || tests.pay('f3', 'BANKA-2'), 'okbank:', 'yeniden ödenir');
select is(tests.refund('f4', 'ia1', 5000, 'bank', 'i1'), 'ok', 'ilk iadenin kalanı');
select is(left(tests.refund('yok', 'ia1', 1, 'bank', 'i2'), 10), 'HATA 22023', 'ödenen aşılmaz');
select is(tests.do('ad', 'cancel_refund', tests.f('f4')), '', 'onaylanmadan vazgeçilir');
select is(tests.do('ad', 'cancel_refund', tests.f('f4')), '', 'yinelenir');
select is(left(tests.do('ad', 'approve_refund', tests.f('f4')), 10), 'HATA 22023', 'vazgeçilen onaylanmaz');
select is(tests.refund('f5', 'ia1', 5000, 'bank', 'i1'), 'ok', 'yeniden istenir');
select is(tests.iban('ia1') || tests.pay('f5', 'BANKA-3'), 'bank:', 'ödenir');
select is(tests.st('ia1') || (select returned_qty from public.order_items where order_id = tests.o('ia1')), 'delivered/refunded3', 'tamamı iade edildi');
select is(left(tests.open('yok', 'ia1', tests.body('ia1')), 10), 'HATA 22023', 'elde ürün kalmadı');
select is(left(tests.refund('yok', 'ia1', 1, 'bank', x), 10), 'HATA 22023', 'fazladan iade yok') from unnest(array['i1', 'i2', null]) x;

-- İptal edilen ödenmiş sipariş
select is(tests.iban('ip1'), '', 'IBAN');
select is(left(tests.refund('yok', 'ip1', 40001), 10), 'HATA 22023', 'ödenen aşılmaz');
select is(left(tests.refund('yok', 'ip1', 100, 'bank', 'i1'), 10), 'HATA 22023', 'başka siparişin iadesi seçilmez');
select is(tests.refund('p1', 'ip1', 15000) || tests.pay('p1', 'BANKA-4'), 'okbank:', 'parça iade');
select is(tests.st('ip1') || tests.need('ip1'), 'cancelled/refund_pendingtrue', 'kalan bekler');
select is((select count(*) from public.refund_accounts where order_id = tests.o('ip1')), 1::bigint, 'IBAN kalan için durur');
select is(tests.refund('p2', 'ip1', 25000) || tests.pay('p2', 'BANKA-5'), 'okbank:', 'kalan');
select is(tests.st('ip1') || tests.need('ip1'), 'cancelled/refundedfalse', 'bitti');

-- Kapıda ödeme: teslim edilmeden para yok; firma parası beklenirken uyarı
select is(tests.ready('ka1') || tests.send('ka1'), '', 'kapıda teslim');
select is(tests.open('k1', 'ka1', tests.body('ka1')) || tests.back('k1'), 'ok', 'iade geldi');
select is(tests.call('sa', 'order_returns', 'ka1')::jsonb -> 'cod_waiting', 'true', 'firma parası beklenir uyarısı');
select is(tests.qu('ka1', 'k1'), '30000/31500', 'kapıda ödeme ücreti önerilmez');
select is(tests.iban('ka1') || tests.refund('kf1', 'ka1', 30000, 'bank', 'k1') || tests.pay('kf1', 'BANKA-6'), 'okbank:', 'ödenir');
select is(tests.st('ka1'), 'delivered/partially_refunded', 'kısmi');
select is(tests.cod('ad', 'ka1', 31500), 'settled', 'firma öder');
select is(tests.st('ka1'), 'delivered/partially_refunded', 'tahsilat iade durumunu bozmaz');
select is(tests.need('krg2'), false, 'ödenmemiş geri dönüşte para iadesi yok');
select is(left(tests.refund('yok', 'krg2', 100), 10), 'HATA 22023', 'alınmayan para iade edilmez');

-- Geri dönen paket
select is((select string_agg(kind || ':' || status || ':' || (select sum(quantity) from public.return_items i where i.request_id = q.id), ',') from public.return_requests q where order_id = tests.o('krg2')), 'undelivered:approved:1', 'geri dönen pakete kontrol kaydı açılır');
insert into tests.q select 'g1', id from public.return_requests where order_id = tests.o('krg6');
insert into tests.q select 'g2', id from public.return_requests where order_id = tests.o('krg2');
select is(tests.mine('krg6', 'get_order(%L, %L)')::jsonb -> 'returns', '[]', 'müşteri bu kaydı görmez');
select is(left(tests.mine('krg6', 'cancel_my_return(%L, %L, ' || quote_literal(tests.q('g1')) || ')'), 10), 'HATA P0002', 'müşteri bu kaydı kapatamaz');
select is(tests.need('krg6'), true, 'ödenmiş geri dönüşte para bekler');
create temp table gs as select tests.stock('ucuz') as s;
select is(tests.do('sm', 'receive_return', tests.q('g2')) || tests.inspect('sm', 'g2', 1, 0, 0), '', 'kontrol');
select is(tests.stock('ucuz'), (select (split_part(s, '/', 1)::integer + 1) || '/' || split_part(s, '/', 2) from gs), 'stoğa girer');
select is(tests.do('sm', 'receive_return', tests.q('g1')) || tests.inspect('sm', 'g1', 0, 1, 0), '', 'hasarlı');
select is(tests.stock('ucuz'), (select (split_part(s, '/', 1)::integer + 1) || '/' || split_part(s, '/', 2) from gs), 'hasarlı stoğa girmez');
select is(tests.refund('gf', 'krg6', 10000) || ':' || tests.iban('krg6') || tests.pay('gf', 'BANKA-7'), 'ok:bank:', 'kargo düşülerek iade');
select is(tests.st('krg6') || tests.need('krg6'), 'returned_to_sender/partially_refundedfalse', 'karar verildi');
select is(tests.refund('yok', 'krg6', 20000) not like 'HATA%', true, 'kalan da istenebilir');
select is(left(tests.refund('yok2', 'krg6', 1), 10), 'HATA 22023', 'ödenen aşılmaz');
select is((select count(*) from public.outbox_jobs where kind = 'return_status' and payload ->> 'request_id' in (tests.q('g1')::text, tests.q('g2')::text)), 0::bigint, 'geri dönüşte iade iletisi yok');

-- Mağaza
select is(tests.order('ma1', null, 'ucuz', 2, 20000, '{"delivery": "pickup", "payment": "store"}'), 'ok', 'mağaza siparişi');
select is(tests.call('om', 'approve_order', 'ma1') || tests.call('om', 'advance_order', 'ma1', $$, 'preparing'$$) || tests.call('om', 'advance_order', 'ma1', $$, 'ready_for_pickup'$$), '', 'hazır');
select is(tests.ask('ma1'), '', 'hazırken talep');
select is(left(tests.call('om', 'collect_store_payment', 'ma1', $$, 'cash'$$), 4) <> 'HATA', true, 'tahsilat');
select is(tests.call('om', 'advance_order', 'ma1', $$, 'delivered'$$), '', 'teslim');
select is(tests.cs('ma1'), 'closed', 'teslimde talep kapanır');
select is((select delivered_at is not null from public.orders where id = tests.o('ma1')), true, 'teslim tarihi yazılır');
select is(tests.open('m1', 'ma1', tests.body('ma1', 1)) || tests.back('m1'), 'ok', 'mağazadan iade');
select is(left(tests.refund('yok', 'ma1', 100, 'card', 'm1'), 10), 'HATA 22023', 'mağazada kart sağlayıcısı yok');
select is(tests.refund('mf', 'ma1', 10000, 'cash', 'm1') || tests.pay('mf', 'FİŞ-1'), 'okcash:', 'nakit iade; IBAN gerekmez');
select is(tests.st('ma1'), 'delivered/partially_refunded', 'kısmi');
select is(tests.refund('yok', 'ma1', 1, 'pos') like 'HATA 22023%', true, 'ürün gelmeden para yok');

-- Süre ve ayarlar
select is(left(tests.set(x), 10), 'HATA 22023', 'geçersiz ayar ' || x::text) from unnest(array['{"return_days": 0}', '{"return_days": 366}', '{"return_days": "14"}', '{"return_store_pays": 1}', '{"refund_shipping": null}']::jsonb[]) x;
select is(tests.paid('su1', 1), '', 'sipariş');
update public.orders set delivered_at = now() - interval '14 days 1 minute' where id = tests.o('su1');
select is(tests.mine('su1', 'get_order(%L, %L)')::jsonb -> 'can_return', 'false', 'süre dolunca önerilmez');
select is(left(tests.open('yok', 'su1', tests.body('su1')), 10), 'HATA 22023', 'süre dolunca müşteri açamaz');
select is(tests.call('cs', 'order_returns', 'su1')::jsonb -> 'late', 'true', 'panelde süre uyarısı');
update public.orders set delivered_at = now() - interval '13 days 23 hours' where id = tests.o('su1');
select is(tests.mine('su1', 'get_order(%L, %L)')::jsonb -> 'can_return', 'true', 'son gün açıktır');
update public.orders set delivered_at = now() - interval '40 days' where id = tests.o('su1');
select is(tests.set('{"return_store_pays": false}'), '', 'iade kargosu müşteriye');
select is(tests.open('s1', 'su1', tests.body('su1'), 'om'), 'ok', 'personel süre dolsa da açar');
select is(tests.do('om', 'decide_return', tests.q('s1'), ', true'), '', 'onay');
select is((select store_pays from public.return_requests where id = tests.q('s1')), false, 'ayar uygulanır');
select is(tests.set('{"return_store_pays": true}'), '', 'ayar değişir');
select is((select store_pays from public.return_requests where id = tests.q('s1')), false, 'eski talep değişmez');
select is(left(tests.do(u, 'cancel_return', tests.q('s1')), 10), 'HATA 42501', u || ': talebi kapatamaz') from unnest(array['a', 'cs', 'sm', 'pm']) u;
select is(left(tests.mine('ia1', 'cancel_my_return(%L, %L, ' || quote_literal(tests.q('s1')) || ')'), 10), 'HATA P0002', 'başka siparişin talebinden vazgeçilmez');
select is(tests.iban('su1'), '', 'IBAN yazılır');
select is(tests.mine('su1', 'cancel_my_return(%L, %L, ' || quote_literal(tests.q('s1')) || ')'), '', 'müşteri vazgeçer');
select is((select count(*) from public.refund_accounts where order_id = tests.o('su1')), 0::bigint, 'vazgeçince IBAN silinir');
select is(left(tests.do('om', 'decide_return', tests.q('s1'), ', true'), 10), 'HATA 22023', 'vazgeçilen onaylanmaz');
select is(tests.open('s2', 'su1', tests.body('su1', 1, '{"reason": "wrong"}'), 'om') || tests.iban('su1') || tests.do('om', 'decide_return', tests.q('s2'), $$, false, 'Kullanılmış'$$), 'ok', 'red');
select is(tests.qs('s2') || (select count(*) from public.refund_accounts where order_id = tests.o('su1')), 'rejected0', 'redde IBAN silinir');
select is(tests.set('{"return_store_pays": false}'), '', 'iade kargosu müşteriye');
select is(tests.open('s-' || x, 'su1', tests.body('su1', 1, jsonb_build_object('reason', x)), 'om') || tests.do('om', 'decide_return', tests.q('s-' || x), ', true')
  || tests.do('om', 'cancel_return', tests.q('s-' || x)), 'ok', 'hasarlı veya yanlış ürün: ' || x) from unnest(array['damaged', 'wrong', 'size']) x;
select is((select string_agg(store_pays::text, ',' order by reason) from public.return_requests where id in (tests.q('s-damaged'), tests.q('s-wrong'), tests.q('s-size'))), 'true,false,true', 'kusurda her zaman mağaza öder');
select is(tests.set('{"return_store_pays": true}'), '', 'ayar geri');

-- Kart iadesi
select is(tests.set('{"card_enabled": true}'), '', 'kart açık');
select is(tests.kart('ki1') || tests.try('kia', 'ki1'), 'okok', 'kartlı sipariş');
select ok(tests.event('kia', 'ki-1', 'paid') not like 'HATA%', 'ödendi');
select is(left(tests.refund('yok', 'ki1', 100, 'card', null, 'kia'), 10), 'HATA 22023', 'süren siparişte para iadesi yok');
select is(tests.call('om', 'cancel_order', 'ki1', $$, 'stok yok'$$), '', 'iptal');
select is(left(tests.refund('yok', 'ki1', 100, 'bank'), 10), 'HATA 22023', 'kart parası havaleyle dönmez');
select is(left(tests.refund('yok', 'ki1', 100, 'card'), 10), 'HATA 22023', 'deneme zorunlu');
select is(left(tests.refund('yok', 'ki1', 30001, 'card', null, 'kia'), 10), 'HATA 22023', 'ödenen aşılmaz');
select is(left(tests.iban('ki1'), 10), 'HATA 22023', 'kartta IBAN istenmez');
select is(tests.refund('c1', 'ki1', 30000, 'card', null, 'kia'), 'ok', 'istek');
create function tests.claim(p_f text, p_missing boolean default false) returns text language sql volatile as
$$ select tests.srv(format('select public.claim_card_refund(%L, %L)', tests.f(p_f), p_missing)) $$;
create function tests.result(p_f text, p_ok boolean, p_ref text, p_err text default null) returns text language sql volatile as
$$ select tests.srv(format('select public.record_card_refund(%L, %L, %L, %L)', tests.f(p_f), p_ok, p_ref, p_err)) $$;
select is(tests.claim('c1'), null, 'onaylanmadan gönderilmez');
select is(tests.result('c1', true, 'X'), 'requested', 'onaylanmadan sonuç yazılmaz');
select is(tests.do('ad', 'approve_refund', tests.f('c1')), 'card', 'onay');
select is(left(tests.do(u, 'claim_card_refund', tests.f('c1')), 10), 'HATA 42501', coalesce(u, 'ziyaretçi') || ': sağlayıcıya gönderemez') from unnest(array[null, 'a', 'sa']) u;
select is(left(tests.do(u, 'record_card_refund', tests.f('c1'), $$, true, 'X', null$$), 10), 'HATA 42501', coalesce(u, 'ziyaretçi') || ': kart sonucu yazamaz') from unnest(array[null, 'a', 'sa']) u;
select is(left(tests.run_as(u, 'select public.stale_card_refunds()'), 10), 'HATA 42501', coalesce(u, 'ziyaretçi') || ': sırayı göremez') from unnest(array[null, 'a', 'sa']) u;
select is(left(tests.do('sa', 'record_manual_refund', tests.f('c1'), $$, true, 'X'$$), 10), 'HATA 22023', 'kart sonucu elle yazılmaz');
select is(tests.claim('c1')::jsonb - 'id' - 'ref', jsonb_build_object('amount', 30000, 'provider', 'fake', 'attempt', tests.a('kia'), 'send', true), 'bir kez gönderilir');
select is(tests.claim('c1')::jsonb ->> 'send', 'false', 'ikinci istek yalnızca sorgular');
select is(tests.claim('c1', true)::jsonb ->> 'send', 'false', 'hemen yeniden gönderilmez');
update public.refunds set sent_at = now() - interval '6 minutes', checked_at = now() - interval '2 minutes' where id = tests.f('c1');
select is(tests.srv('select count(*) from public.stale_card_refunds() x where x = ' || quote_literal(tests.f('c1'))), '1', 'cevapsız iade sıraya girer');
select is(tests.claim('c1')::jsonb ->> 'send', 'false', 'kayıt yok bilgisi olmadan yeniden gönderilmez');
select is(tests.srv('select count(*) from public.stale_card_refunds() x where x = ' || quote_literal(tests.f('c1'))), '0', 'az önce sorgulanan sırada değil');
select is(tests.claim('c1', true)::jsonb ->> 'send', 'true', 'sağlayıcıda yoksa 5 dakika sonra yeniden');
select is(left(tests.result('c1', x, r), 10), 'HATA 22023', 'geçersiz sonuç') from (values (true, null), (true, ' '), (null, 'X')) y (x, r);
select is(tests.result('c1', true, 'SAGLAYICI-1'), 'done', 'bitti');
select is(tests.result('c1', x, 'SAGLAYICI-2', 'kod'), 'done', 'geç gelen sonuç değiştirmez') from unnest(array[true, false]) x;
select is(tests.claim('c1'), null, 'biten gönderilmez');
select is((select reference from public.refunds where id = tests.f('c1')), 'SAGLAYICI-1', 'sağlayıcı numarası');
select is(tests.st('ki1') || tests.need('ki1'), 'cancelled/refundedfalse', 'iade edildi');

-- Çift ödeme: fazlası iade edilir, asıl ödeme durur
select is(tests.kart('ki2') || tests.try('kic', 'ki2'), 'okok', 'sipariş');
select ok(tests.event('kic', 'ki-2', 'failed') not like 'HATA%', 'ilk deneme reddedildi');
select is(tests.try('kid', 'ki2'), 'ok', 'ikinci deneme');
select ok(tests.event('kid', 'ki-3', 'paid') not like 'HATA%' and tests.event('kic', 'ki-4', 'paid') not like 'HATA%', 'ikisi de ödendi');
select is(tests.ast('kic') || tests.st('ki2') || tests.need('ki2'), 'refund_dueawaiting_approval/paidtrue', 'fazlası iade bekler');
select is(left(tests.refund('yok', 'ki2', 100, 'card', null, 'kid'), 10), 'HATA 22023', 'asıl ödeme iade edilmez');
select is(tests.refund('c2', 'ki2', 30000, 'card', null, 'kic') || tests.do('ad', 'approve_refund', tests.f('c2')), 'okcard', 'fazlası');
select is(left(tests.refund('yok', 'ki2', 1, 'card', null, 'kic'), 10), 'HATA 22023', 'aynı denemeden fazlası yok');
select is(tests.result('c2', false, null, 'reddedildi') || tests.need('ki2'), 'failedtrue', 'sağlayıcı reddeder, uyarı sürer');
select is(tests.refund('c3', 'ki2', 30000, 'card', null, 'kic') || tests.do('ad', 'approve_refund', tests.f('c3')) || tests.result('c3', true, 'S3'), 'okcarddone', 'yeniden');
select is(tests.st('ki2') || tests.need('ki2'), 'awaiting_approval/paidfalse', 'sipariş ödenmiş kalır');
select is(tests.call('om', 'approve_order', 'ki2') || tests.call('om', 'cancel_order', 'ki2', $$, 'x'$$), '', 'sonra iptal');
select is((tests.call('sa', 'order_returns', 'ki2')::jsonb ->> 'refundable')::bigint, 30000::bigint, 'yalnızca asıl ödeme kalır');
select is(tests.refund('c4', 'ki2', 30000, 'card', null, 'kid') || tests.do('ad', 'approve_refund', tests.f('c4')) || tests.result('c4', true, 'S4') || tests.st('ki2'), 'okcarddonecancelled/refunded', 'tamam');

-- Değişim
select is(tests.paid('de1', 2), '', 'teslim edilen iki adet');
select is(left(tests.open('yok', 'de1', tests.body('de1', 1, '{}', n)), 10), 'HATA 22023', 'değişim olmaz: ' || n) from unnest(array['tam', 'az', 'baska', 'ucuz']) n;
select is(left(tests.open('yok', 'de1', tests.body('de1', 2, '{}', 'es2')), 10), 'HATA 22023', 'stok yetmezse açılmaz');
select is(left(tests.open('yok', 'de1', tests.body('de1', 1, '{"kind": "return"}', 'es')), 10), 'HATA 22023', 'iadede yeni ürün seçilmez');
update public.product_variants set is_active = false where id = tests.v('es');
select is(left(tests.open('yok', 'de1', tests.body('de1', 1, '{}', 'es')), 10), 'HATA 22023', 'kapalı varyant');
update public.product_variants set is_active = true where id = tests.v('es');
select is((select string_agg(c ->> 'size', ',' order by c ->> 'size') from jsonb_array_elements(tests.mine('de1', 'get_order(%L, %L)')::jsonb -> 'held' -> 0 -> 'choices') c),
  (select string_agg(name, ',' order by name) from public.sizes where code in ('12-18A', '18-24A')), 'seçenekler aynı fiyatlı ve stokta olanlar');
select is(tests.open('d1', 'de1', tests.body('de1', 2, '{}', 'es')), 'ok', 'değişim açılır');
select is(tests.stock('es'), '5/0', 'onaysız ayrılmaz');
select is(left(tests.iban('de1'), 10), 'HATA 22023', 'değişimde IBAN istenmez');
select is(tests.do('om', 'decide_return', tests.q('d1'), ', true') || tests.do('om', 'decide_return', tests.q('d1'), ', true'), '', 'onay ve yinelenmesi');
select is(tests.stock('es'), '5/2', 'bir kez ayrılır');
select is(tests.do('om', 'cancel_return', tests.q('d1')) || tests.do('om', 'cancel_return', tests.q('d1')), '', 'vazgeçilir');
select is(tests.stock('es'), '5/0', 'ayrılan bırakılır');
select is(tests.paid('de2', 1), '', 'ikinci müşteri');
select is(tests.open('d2', 'de1', tests.body('de1', 1, '{}', 'es2')) || tests.open('d3', 'de2', tests.body('de2', 1, '{}', 'es2')), 'okok', 'son ürün iki talepte');
select is(tests.do('om', 'decide_return', tests.q('d2'), ', true'), '', 'ilki onaylanır');
select is(left(tests.do('om', 'decide_return', tests.q('d3'), ', true'), 10), 'HATA 22023', 'ikincisine stok yok');
select is(tests.stock('es2') || tests.qs('d3'), '1/1open', 'durum bozulmaz');
select is(left(tests.do('om', 'create_exchange_shipment', tests.q('d2')), 10), 'HATA 22023', 'eski ürün gelmeden gönderilmez');
select is(tests.do('sm', 'receive_return', tests.q('d2')), '', 'eski ürün geldi');
select is(left(tests.inspect('sm', 'd2', 0, 0, 1, true), 10), 'HATA 22023', 'tartışmalıyken gönderilmez');
create temp table ds as select tests.stock('ucuz') as s;
select is(tests.inspect('sm', 'd2', 1, 0, 0, true), '', 'kontrol');
select is(tests.stock('es2') || ' ' || tests.qs('d2'), '0/0 sending', 'yeni ürün stoktan düşer');
select is(tests.stock('ucuz'), (select (split_part(s, '/', 1)::integer + 1) || '/' || split_part(s, '/', 2) from ds), 'eski ürün stoğa girer');
select is((select returned_qty from public.order_items where order_id = tests.o('de1')), 0, 'değişim iade sayılmaz');
select is(tests.need('de1'), false, 'değişimde para iadesi yok');
select is(left(tests.do(u, f, tests.q('d2'), x), 10), 'HATA 42501', coalesce(u, 'ziyaretçi') || ' yapamaz: ' || f)
from unnest(array[null, 'a', 'cs', 'pm', 'sm']) u, (values ('create_exchange_shipment', ''), ('hand_over_exchange', ''), ('exchange_to_refund', ', true')) y (f, x);
create table tests.xs as select tests.do('om', 'create_exchange_shipment', tests.q('d2')) as id;
select is(tests.do('om', 'create_exchange_shipment', tests.q('d2')), (select id from tests.xs), 'ikinci istek aynı gönderi');
create function tests.xt(p_to text) returns text language sql volatile as $$ select tests.run_as('om', format('select public.advance_shipment(%L, %L)', (select id from tests.xs), p_to)) $$;
create function tests.xn(p_no text) returns text language sql volatile as $$ select tests.run_as('om', format('select public.update_shipment(%L, %L, %L)', (select id from tests.xs), (select id from public.carriers where name = 'Pgtap Kargo'), p_no)) $$;
select is(left(tests.do('om', f, tests.q('d2'), x), 10), 'HATA 22023', 'gönderi varken olmaz: ' || f) from (values ('hand_over_exchange', ''), ('exchange_to_refund', ', true')) y (f, x);
select is(tests.xn('DEGISIM1') || tests.xt('handed_over'), '', 'yola çıkar');
select is(tests.st('de1') || (select shipment_status from public.orders where id = tests.o('de1')), 'delivered/paiddelivered', 'siparişin durumu değişmez');
select is(tests.mine('de1', 'get_order(%L, %L)')::jsonb -> 'returns' @> '[{"kind": "exchange", "status": "sending", "shipment": {"tracking_no": "DEGISIM1"}}]', true, 'müşteri takip numarasını görür');
select is(tests.mine('de1', 'get_order(%L, %L)')::jsonb -> 'shipment' ->> 'tracking_no', 'T' || tests.no('de1'), 'ilk gönderi ayrı');
select is(tests.run_as('cs', format('select public.order_detail(%L) -> ''shipment'' ->> ''tracking_no''', tests.o('de1'))), 'T' || tests.no('de1'), 'panelde de ayrı');
select is(tests.xt('returned') || tests.qs('d2'), 'sending', 'değişim geri döner');
update tests.xs set id = tests.do('om', 'create_exchange_shipment', tests.q('d2'));
select is(tests.xn('DEGISIM2') || tests.xt('handed_over') || tests.xt('delivered'), '', 'yeniden gönderilir');
select is(tests.qs('d2') || tests.cod_id('de1'), null, 'kapıda tahsilat açılmaz');
select is(tests.qs('d2'), 'done', 'değişim biter');
select is(tests.mine('de1', 'get_order(%L, %L)') like '%18-24%' , true, 'müşteride yeni beden görünür');

-- Değişimle gelen ürünün iadesi; yalnızca sipariş fiyatı ödenir
select is(left(tests.open('yok', 'de1', tests.body('de1', 2)), 10), 'HATA 22023', 'eski varyanttan bir adet kaldı');
select is(tests.open('d4', 'de1', tests.body('de1', 1, '{}', null, 'es2')) || tests.back('d4'), 'ok', 'değişen ürün iade edilir');
select is(tests.stock('es2') || tests.qu('de1', 'd4'), '1/010000/10000', 'doğru varyant stoğa girer');
select is(tests.open('d5', 'de1', tests.body('de1', 1)) || tests.back('d5'), 'ok', 'kalan da iade');
select is((select returned_qty from public.order_items where order_id = tests.o('de1')), 2, 'iade adedi satılanı aşmaz');
select is(tests.qu('de1', 'd5'), '30000/30000', 'sipariş tümüyle döndü');

-- Gönderilemeyen değişim para iadesine çevrilir; reddedilen talebin stoğu bırakılmış olur
select is(tests.do('om', 'decide_return', tests.q('d3'), ', true') || tests.do('sm', 'receive_return', tests.q('d3')) || tests.inspect('om', 'd3', 1, 0, 0, true), '', 'gönderilecek');
select is(tests.stock('es2'), '0/0', 'stoktan düştü');
select is(tests.do('om', 'exchange_to_refund', tests.q('d3'), ', true'), '', 'iadeye çevrilir');
select is(tests.stock('es2') || tests.qs('d3') || tests.need('de2'), '1/0inspectedtrue', 'ürün stoğa, para iadeye');
select is(left(tests.do('om', 'exchange_to_refund', tests.q('d3'), ', true'), 10), 'HATA 22023', 'ikinci kez çevrilmez');
select is(tests.qu('de2', 'd3'), '30000/30000', 'tümü döndü');
select is(tests.paid('de3', 1), '', 'sipariş');
select is(tests.open('d6', 'de3', tests.body('de3', 1, '{}', 'es')) || tests.do('om', 'decide_return', tests.q('d6'), ', true') || tests.do('sm', 'receive_return', tests.q('d6')), 'ok', 'değişim geldi');
select is(tests.inspect('sm', 'd6', 0, 1, 0, false), '', 'gönderilmez');
select is(tests.stock('es') || tests.qs('d6'), '5/0inspected', 'ayrılan bırakılır, iade olur');
select is(tests.paid('de4', 1), '', 'sipariş');
select is(tests.open('d7', 'de4', tests.body('de4', 1, '{}', 'es')) || tests.do('om', 'decide_return', tests.q('d7'), ', true') || tests.do('sm', 'receive_return', tests.q('d7')) || tests.inspect('sm', 'd7', 1, 0, 0, true), 'ok', 'gönderilecek');
select is(left(tests.do('om', 'hand_over_exchange', tests.q(x)), 10), 'HATA 22023', 'elden verilmez: ' || tests.qs(x)) from unnest(array['d6', 'd4', 'i1']) x;
select is(tests.do('om', 'hand_over_exchange', tests.q('d7')) || tests.do('om', 'hand_over_exchange', tests.q('d7')), '', 'elden verilir');
select is(tests.qs('d7') || tests.stock('es'), 'done4/0', 'biter');
select is(left(tests.do('om', 'exchange_to_refund', tests.q('d7'), ', true'), 10), 'HATA 22023', 'biten değişim iadeye çevrilmez');
select is(tests.qs('d1') || left(tests.do('sm', 'receive_return', tests.q('d1')), 10), 'cancelledHATA 22023', 'vazgeçilen teslim alınmaz');

-- Yasak durum geçişleri: kapanan talepte hiçbir işlem yapılmaz
select is(left(tests.do('sa', f, tests.q(x), a), 10), 'HATA 22023', tests.qs(x) || ' talepte olmaz: ' || f)
from unnest(array['i1', 'd7', 's2']) x, (values ('decide_return', ', true'), ('receive_return', ''), ('cancel_return', ''), ('create_exchange_shipment', ''),
  ('inspect_return', $$, '[]', false$$), ('exchange_to_refund', ', true')) y (f, a);
select is(left(tests.do('sa', f, gen_random_uuid(), a), 10), 'HATA P0002', 'olmayan talep: ' || f)
from (values ('decide_return', ', true'), ('receive_return', ''), ('cancel_return', ''), ('create_exchange_shipment', ''), ('inspect_return', $$, '[]', false$$),
  ('hand_over_exchange', ''), ('exchange_to_refund', ', true'), ('approve_refund', ''), ('cancel_refund', ''), ('record_manual_refund', $$, true, 'x'$$)) y (f, a);

-- Panel okumaları
select is(tests.run_as(u, f) like 'HATA 42501%', u not in ('sa', 'ad', 'om', 'cs', 'sm'), u || ': ' || left(f, 40))
from unnest(array['sa', 'ad', 'om', 'cs', 'sm', 'pm', 'a']) u, unnest(array['select count(*) from public.list_returns()', 'select open from public.return_summary()',
  format('select public.return_detail(%L)', tests.q('i1'))]) f;
select is(left(tests.run_as(null, 'select count(*) from public.list_returns()'), 10), 'HATA 42501', 'ziyaretçi listeyi göremez');
select is(left(tests.call(u, 'order_returns', 'ia1'), 10), 'HATA 42501', u || ': sipariş iadelerini göremez') from unnest(array['a', 'sm', 'pm']) u;
select is(left(tests.run_as('sm', format('select public.return_detail(%L)', tests.q('i1')), 'aal1'), 10), 'HATA 42501', 'iki adımsız okunmaz');
select is(tests.run_as('sm', format('select public.return_detail(%L)', tests.q('i1'))) ~ 'ornek.test|\+90555|Deneme Mahallesi', false, 'depo müşteri bilgisi görmez');
select is(tests.run_as('sm', format('select string_agg(code, '','') from public.list_returns(null, %L)', lower((select code from public.return_requests where id = tests.q('i1'))))), (select code from public.return_requests where id = tests.q('i1')), 'kodla aranır');
select is(tests.run_as('sm', format('select count(*) from public.list_returns(%L, %L)', s, tests.no('ia1'))), n, 'durumla süzülür: ' || s) from (values ('inspected', '2'), ('open', '0')) x (s, n);
select is(tests.run_as('sm', 'select open || ''/'' || received from public.return_summary()'),
  (select count(*) filter (where status = 'open') || '/' || count(*) filter (where status = 'received') from public.return_requests), 'özet');
select is(tests.run_as('sm', format('select count(*) from public.orders where id = %L', tests.o('ia1'))), '0', 'depo siparişi okumaz');

-- İletiler
update public.outbox_jobs set status = 'sent' where status = 'pending' and not (payload ->> 'order_id' in (select id::text from tests.o where name in ('ia1', 'ip1', 'de1')) and kind <> 'order_status');
update public.outbox_jobs set run_after = now() - interval '1 day' where status = 'pending';
create temp table iposta as select null::jsonb as x where false;
insert into iposta select * from public.claim_emails();
insert into iposta select * from public.claim_emails();
insert into iposta select * from public.claim_emails();
insert into iposta select * from public.claim_emails();
select is((select x -> 'return' ->> 'code' from iposta where x ->> 'kind' = 'return_status' and x ->> 'status' = 'approved' limit 1) like 'IA%', true, 'onay iletisinde kod');
select is((select x -> 'shipment' ->> 'tracking_no' from iposta where x ->> 'kind' = 'return_status' and x ->> 'status' = 'shipped' limit 1) is null, true, 'teslim edilmiş gönderinin numarası yazılmaz');
select is((select x ->> 'cancel_note' from iposta where x ->> 'kind' = 'cancel_rejected'), 'Hazırlandı', 'red iletisinde neden');
select is((select count(*) from iposta where x ->> 'kind' = 'refund_done' and (x -> 'refund' ->> 'amount')::bigint > 0) >= 3, true, 'para iletisinde tutar');
select is((select count(*) from iposta where x::text like '%330006%'), 0::bigint, 'iletide IBAN yok');


-- Mutasyon denetiminin gösterdiği eksikler
select is(tests.paid('mu1', 3), '', 'sipariş');
update public.orders set delivered_at = now() - interval '13 days 23 hours' where id = tests.o('mu1');
select is(tests.open('mu1a', 'mu1', tests.body('mu1', 1)), 'ok', 'son gün açılır');
select is((select count(*) from public.outbox_jobs where payload ->> 'request_id' = tests.q('mu1a')::text and payload ->> 'status' = 'open'), 1::bigint, 'talep iletisi');
select is(tests.do('om', 'decide_return', tests.q('mu1a'), ', true') || tests.do('sm', 'receive_return', tests.q('mu1a')), '', 'geldi');
select is(tests.qu('mu1', 'mu1a'), '0/0', 'kontrol bitmeden tutar önerilmez');
select is(left(tests.do('sm', 'inspect_return', tests.q('mu1a'), format(', %L, false', jsonb_build_array(
  jsonb_build_object('item', tests.item('mu1'), 'variant', tests.v('ucuz'), 'sellable', 1, 'damaged', 0, 'disputed', 0),
  jsonb_build_object('item', gen_random_uuid(), 'variant', tests.v('ucuz'), 'sellable', 1, 'damaged', 0, 'disputed', 0)))), 10), 'HATA 22023', 'fazladan satır kontrol edilmez');
select is(tests.inspect('sm', 'mu1a', 0, 0, 1), '', 'tartışmalı');
select is(tests.need('mu1'), false, 'tartışmalı ürün tek başına para iadesi bekletmez');
select is(left(tests.refund('yok', 'de2', 100, 'bank', 'mu1a'), 10), 'HATA 22023', 'başka siparişin kontrolü biten iadesi seçilmez');
select is(tests.refund('mx', 'mu1', 100, 'bank', 'mu1a'), 'ok', 'tartışmalı için elle tutar istenebilir');
select is(tests.iban('mu1'), '', 'IBAN yazılır');
select is((select count(*)::text from public.refund_accounts where order_id = tests.o('mu1')), '1', 'bekleyen istek varken IBAN');
select is(tests.iban('mu1', 'TR320010009999901234567890'), '', 'IBAN yeniden yazılır');
select is((select iban from public.refund_accounts where order_id = tests.o('mu1')), 'TR320010009999901234567890', 'IBAN değişir');
select is(tests.do('ad', 'cancel_refund', tests.f('mx')), '', 'istek geri çekilir');
select is((select count(*)::text from public.refund_accounts where order_id = tests.o('mu1')), '0', 'bekleyen kalmayınca IBAN silinir');
select is(tests.open('mu1b', 'mu1', tests.body('mu1', 2, '{}', 'es')) || tests.do('om', 'decide_return', tests.q('mu1b'), ', true') || tests.do('sm', 'receive_return', tests.q('mu1b')) || tests.inspect('sm', 'mu1b', 2, 0, 0, true), 'ok', 'kalanı değişimde');
select is(tests.qu('mu1', 'mu1a'), '0/10000', 'değişim sürerken sipariş tümüyle dönmüş sayılmaz');
create temp table mus as select tests.stock('es') as s;
select is(tests.do('om', 'exchange_to_refund', tests.q('mu1b'), ', false') || tests.stock('es'), (select s from mus), 'sağlam değilse stoğa eklenmez');
select is(left(tests.run_as(null, format('select public.open_my_return(%L, %L, %L)', tests.no('su1'), tests.tok('su1'), tests.body('su1'))), 10), 'HATA 22023', 'süre');
update public.orders set delivered_at = now() where id = tests.o('su1');
insert into public.return_requests (order_id, code, kind, reason, status) select tests.o('su1'), 'IA' || substr(private.new_order_no(), 3), 'return', 'size', 'cancelled'
from generate_series(1, 20 - (select count(*)::integer from public.return_requests where order_id = tests.o('su1')));
select is(left(tests.open('yok', 'su1', tests.body('su1')), 10), 'HATA 22023', 'bir siparişte en fazla 20 talep');
select is(tests.paid('mu2', 1), '', 'sipariş');
select is(tests.stock('es2'), '1/0', 'tek ürün kaldı');
select is(tests.open('mu2a', 'mu2', tests.body('mu2', 1, '{}', 'es2')) || tests.do('om', 'decide_return', tests.q('mu2a'), ', true'), 'ok', 'ayrıldı');
select is(tests.paid('mu3', 1), '', 'sipariş');
select is(left(tests.open('yok', 'mu3', tests.body('mu3', 1, '{}', 'es2')), 10), 'HATA 22023', 'ayrılmış ürün seçilemez');
update public.products set status = 'draft' where id = (select product_id from public.product_variants where id = tests.v('es'));
select is(left(tests.open('yok', 'mu3', tests.body('mu3', 1, '{}', 'es')), 10), 'HATA 22023', 'yayında olmayan ürün seçilemez');
update public.products set status = 'published' where id = (select product_id from public.product_variants where id = tests.v('es'));
select is(tests.order('mu4', null, 'ucuz', 1, 10000, '{"delivery": "pickup", "payment": "store"}') || tests.call('om', 'cancel_order', 'mu4', $$, 'x'$$), 'ok', 'ödenmeden iptal');
select is(left(tests.refund('yok', 'mu4', 100, 'cash'), 10), 'HATA 22023', 'ödenmeyen sipariş iade edilmez');
select is(tests.run_as('om', format('select count(*) from public.list_orders(%L, %L)', 'cancel_request', tests.no(x))), n, 'iptal talebi süzgeci: ' || x) from (values ('ip4', '0'), ('ip3', '0')) y (x, n);
select is(tests.paid('mu5', 1, 'approved') || tests.ask('mu5') || tests.run_as('om', format('select count(*) from public.list_orders(%L, %L)', 'cancel_request', tests.no('mu5'))), '1', 'açık talep süzülür');

-- Kart: başka siparişin denemesi, süreler ve çift ödemeli iade
select is(tests.kart('mk1') || tests.try('mka', 'mk1') || tests.event('mka', 'mk-1', 'paid'), 'okokpaid', 'ödendi');
select is(tests.kart('mk2') || tests.try('mkb', 'mk2'), 'okok', 'ikinci sipariş');
select ok(tests.event('mkb', 'mk-2', 'paid') not like 'HATA%', 'ödendi');
select is(tests.call('om', 'cancel_order', 'mk1', $$, 'x'$$) || tests.call('om', 'cancel_order', 'mk2', $$, 'x'$$), '', 'ikisi de iptal');
select is(left(tests.refund('yok', 'mk1', 100, 'card', null, 'mkb'), 10), 'HATA P0002', 'başka siparişin kart ödemesi kullanılmaz');
select is(tests.refund('mc', 'mk1', 30000, 'card', null, 'mka') || tests.do('ad', 'approve_refund', tests.f('mc')) || (tests.claim('mc')::jsonb ->> 'send'), 'okcardtrue', 'gönderildi');
update public.refunds set sent_at = now() - interval '4 minutes 50 seconds' where id = tests.f('mc');
select is(tests.claim('mc', true)::jsonb ->> 'send', 'false', 'beş dakika dolmadan yeniden gönderilmez');
create function tests.stale(p_f text) returns text language sql volatile as $$ select tests.srv('select count(*) from public.stale_card_refunds() x where x = ' || quote_literal(tests.f(p_f))) $$;
update public.refunds set checked_at = now() - interval '50 seconds' where id = tests.f('mc');
select is(tests.stale('mc'), '0', 'bir dakika dolmadan sorulmaz');
update public.refunds set checked_at = now() - interval '70 seconds' where id = tests.f('mc');
select is(tests.stale('mc'), '1', 'sonra sorulur');
select is(tests.result('mc', true, 'MC') || tests.stale('mc'), 'done0', 'biten sorulmaz');
select is(tests.paid('mu6', 1, 'approved') || tests.call('om', 'cancel_order', 'mu6', $$, 'x'$$) || tests.iban('mu6') || tests.refund('mf6', 'mu6', 30000) || tests.do('ad', 'approve_refund', tests.f('mf6')), 'okbank', 'havale iadesi işlemde');
select is(left(tests.result('mf6', true, 'X'), 10), 'HATA 22023', 'havale sonucu kart yolundan yazılmaz');
select throws_ok(format($$ update public.refunds set status = 'done', done_at = now(), reference = 'BANKA-1' where id = %L $$, tests.f('mf6')), '23505', null, 'veritabanı aynı banka işlemini reddeder');
select is(tests.kart('mk3') || tests.try('mkc', 'mk3'), 'okok', 'çift ödenecek sipariş');
select ok(tests.event('mkc', 'mk-3', 'failed') not like 'HATA%' and tests.try('mkd', 'mk3') = 'ok', 'ikinci deneme');
select ok(tests.event('mkd', 'mk-4', 'paid') not like 'HATA%' and tests.event('mkc', 'mk-5', 'paid') not like 'HATA%', 'çift ödeme');
select is(tests.call('om', 'approve_order', 'mk3') || tests.call('om', 'advance_order', 'mk3', $$, 'preparing'$$) || tests.send('mk3'), '', 'teslim');
select is(tests.open('mk3q', 'mk3', tests.body('mk3')) || tests.back('mk3q'), 'ok', 'iade');
select is(left(tests.refund('yok', 'mk3', 100, 'card', 'mk3q', 'mkc'), 10), 'HATA 22023', 'fazla ödeme, ürün iadesi için kullanılmaz');
select is(tests.refund('mk3f', 'mk3', 30000, 'card', 'mk3q', 'mkd') || tests.do('ad', 'approve_refund', tests.f('mk3f')) || tests.result('mk3f', true, 'S') || tests.st('mk3') || tests.need('mk3'), 'okcarddonedelivered/refundedtrue', 'asıl para iade edildi, fazlası bekler');
select is(tests.paid('mu7', 1), '', 'sipariş');
select is(tests.open('mu7a', 'mu7', tests.body('mu7', 1, '{}', 'es')) || tests.do('om', 'decide_return', tests.q('mu7a'), ', true') || tests.do('sm', 'receive_return', tests.q('mu7a')) || tests.inspect('sm', 'mu7a', 1, 0, 0, true), 'ok', 'değişim gönderilecek');
select ok(tests.do('om', 'create_exchange_shipment', tests.q('mu7a')) not like 'HATA%', 'gönderi');
select throws_ok(format($$ insert into public.shipments (order_id, return_request_id, our_ref) values (%L, %L, 'X2') $$, tests.o('mu7'), tests.q('mu7a')), '23505', null, 'veritabanı ikinci değişim gönderisini reddeder');

-- Onaylanmayan havale ödenen para sayılmaz; iadesi başlayan sipariş canlanmaz
select is(tests.order('mh1', null, 'ucuz', 1, 30000), 'ok', 'EFT siparişi');
select ok(tests.match('om', 'mh1', 30000, 'R-mh1') not like 'HATA%', 'havale yazıldı, onaylanmadı');
select is(tests.call('om', 'cancel_order', 'mh1', $$, 'x'$$) || tests.st('mh1'), 'cancelled/refund_pending', 'iptal');
select is(left(tests.refund('yok', 'mh1', 1, 'bank'), 10), 'HATA 22023', 'onaylanmayan havale iade edilmez');
select is(left(tests.confirm('om', 'R-mh1'), 10), 'HATA 42501', 'iptal siparişte de onay yetkisi aranır');
select is(tests.confirm('ad', 'R-mh1') || tests.st('mh1'), 'refund_pendingcancelled/refund_pending', 'onaylanır, sipariş canlanmaz');
select is(left(tests.refund('yok', 'mh1', 30001, 'bank'), 10), 'HATA 22023', 'onaylanan tutar aşılmaz');
select is(tests.iban('mh1') || tests.refund('mhf', 'mh1', 30000) || tests.do('ad', 'approve_refund', tests.f('mhf')) || tests.do('ad', 'record_manual_refund', tests.f('mhf'), $$, true, 'MH1'$$), 'okbank', 'iade edilir');
select is(tests.confirm('ad', 'R-mh1') || tests.st('mh1'), 'refundedcancelled/refunded', 'yinelenen onay durumu bozmaz');
select is(tests.order('mh2', null, 'ucuz', 1, 30000), 'ok', 'EFT siparişi');
update public.orders set payment_due_at = now() - interval '1 minute' where id = tests.o('mh2');
select is(private.expire_orders() >= 1, true, 'süre doldu');
update public.inventory set reserved = on_hand where variant_id = tests.v('ucuz');
select ok(tests.match('sa', 'mh2', 30000, 'R-mh2') not like 'HATA%' and tests.confirm('sa', 'R-mh2') = 'refund_pending', 'geç para, stok yok');
update public.inventory set reserved = (select coalesce(sum(quantity), 0) from public.stock_reservations
  where variant_id = tests.v('ucuz') and status = 'active') + (select coalesce(sum(quantity), 0) from public.return_items
  where new_variant_id = tests.v('ucuz') and new_state = 'active') where variant_id = tests.v('ucuz');
select is(tests.refund('mhg', 'mh2', 30000), 'ok', 'iade istenir');
select is(tests.confirm('sa', 'R-mh2') || tests.st('mh2'), 'refund_pendingcancelled/refund_pending', 'stok gelse de iadesi istenen sipariş canlanmaz');
select is(tests.do('ad', 'cancel_refund', tests.f('mhg')) || tests.confirm('sa', 'R-mh2') || tests.st('mh2'), 'paidawaiting_approval/paid', 'iade geri çekilirse canlanır');

-- Ücret yalnızca son iadede önerilir; değişim yoldayken ürün müşteride sayılmaz
select is(tests.paid('mi1', 3), '', 'sipariş');
select is(tests.open('mi1a', 'mi1', tests.body('mi1', 2)) || tests.back('mi1a', 1, 0, 1), 'ok', 'biri tartışmalı');
select is(tests.open('mi1b', 'mi1', tests.body('mi1', 1)) || tests.back('mi1b'), 'ok', 'kalanı');
select is(tests.qu('mi1', 'mi1a') || ' ' || tests.qu('mi1', 'mi1b'), '10000/20000 30000/30000', 'kargo ücreti ilk iadede önerilmez');
select is((select count(*) from private.held_units(tests.o('mu7'))), 0::bigint, 'yoldaki değişim müşteride sayılmaz');

-- Değişmez eşitlikler
select is_empty($$ select o.order_no from public.orders o join tests.o t on t.id = o.id where (select coalesce(sum(amount), 0) from public.refunds f
  where f.order_id = o.id and f.status not in ('failed', 'cancelled')) > private.paid_total(o) $$, 'iade ödeneni aşmaz');
select is_empty($$ select i.id from public.order_items i join tests.o t on t.id = i.order_id where i.returned_qty <> (select coalesce(sum(r.quantity), 0) from public.return_items r
  join public.return_requests q on q.id = r.request_id where r.order_item_id = i.id and q.status = 'inspected') $$, 'iade adedi = kontrol edilen adet');
select is_empty($$ select a.order_id from public.refund_accounts a join tests.o t on t.id = a.order_id join public.orders o on o.id = t.id where not private.needs_refund(o)
  and not exists (select 1 from public.return_requests q where q.order_id = o.id and q.status in ('open', 'approved', 'received')) $$, 'gereksiz IBAN durmaz');

-- ---------------------------------------------------------------------------
-- Değişmez eşitlikler
-- ---------------------------------------------------------------------------
select is_empty($$ select v.name from tests.v v join public.inventory i on i.variant_id = v.id
  where i.on_hand <> (select sum(delta) from public.stock_movements m where m.variant_id = v.id) $$, 'stok = hareket toplamı');
select is_empty($$ select v.name from tests.v v join public.inventory i on i.variant_id = v.id
  where i.reserved <> (select coalesce(sum(quantity), 0) from public.stock_reservations r where r.variant_id = v.id and r.status = 'active')
    + (select coalesce(sum(quantity), 0) from public.return_items r where r.new_variant_id = v.id and r.new_state = 'active') $$, 'ayrılan = aktif ayırma toplamı');
select is_empty($$ select o.order_no from public.orders o join tests.o t on t.id = o.id left join public.shipments s on s.order_id = o.id and s.status <> 'cancelled' and s.return_request_id is null
  where o.shipment_status <> coalesce(s.status, 'none') $$, 'siparişin ve gönderinin durumu aynı');
select is_empty($$ select s.id from public.shipments s join tests.o t on t.id = s.order_id, public.order_items i where i.order_id = s.order_id and s.return_request_id is null
  and i.quantity is distinct from (select x.quantity from public.shipment_items x where x.shipment_id = s.id and x.order_item_id = i.id) $$, 'gönderi bütün siparişi kapsar');
select is((select count(*) from cron.job where jobname = 'siparis-suresi' and active), 1::bigint, 'süre zamanlayıcısı kurulu');

select * from finish();
rollback;
