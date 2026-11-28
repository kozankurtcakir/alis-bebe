-- Aşama 12 testleri: raporlar elle hesaplanan toplamlarla birebir; ayar ve işlem geçmişi yetkileri.
-- Veriler Mart 2020'ye yazılır; o aralıkta başka veri yoktur. Sonunda geri alınır.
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
select tests.new_user('sa', 'super_admin');
select tests.new_user('ad', 'admin');
select tests.new_user('om', 'order_manager');
select tests.new_user('cs', 'customer_service');
select tests.new_user('pm', 'product_manager');
select tests.new_user('sm', 'stock_manager');

-- Rapor çağrısı; hata ise metni döner.
create function tests.rep(p_as text, p_fn text, p_from text default '2020-03-01', p_to text default '2020-03-31')
returns text language sql as
$$ select tests.run_as(p_as, format('select public.%I(%L, %L)', p_fn, p_from, p_to)) $$;
create function tests.j(p_fn text, p_as text default 'sa') returns jsonb language sql as
$$ select tests.rep(p_as, p_fn)::jsonb $$;

-- Ürünler oluşturulmadan önceki stok anlık görüntüsü; stok toplamları farkla sınanır.
create table tests.before as
select tests.rep('sa', 'report_stock')::jsonb as stock, tests.rep('sa', 'report_profit')::jsonb as profit;

-- ---------------------------------------------------------------------------
-- Veri: Tulum %10 KDV (A 100 TL, B 250 TL), Tişört %20 KDV (C 120 TL), D stoksuz.
-- Maliyet: A 40 TL, B 100 TL; C ve D maliyetsiz.
-- ---------------------------------------------------------------------------

create table tests.v (name text primary key, id uuid not null, price bigint not null, vat integer not null);
create function tests.v(p_name text) returns uuid language sql as $$ select id from tests.v where name = p_name $$;
create function tests.variant(p_name text, p_product uuid, p_size text, p_price bigint, p_vat integer, p_stock integer)
returns void language plpgsql as $$
declare
  v_id uuid;
begin
  insert into public.product_variants (product_id, color_id, size_id, sku, price, is_active)
  values (p_product, (select id from public.colors where slug = 'mavi'),
    (select id from public.sizes where code = p_size),
    upper('RPR-' || substr(md5(gen_random_uuid()::text), 1, 12)), p_price, true) returning id into v_id;
  insert into tests.v values (p_name, v_id, p_price, p_vat);
  if p_stock > 0 then
    perform private.apply_stock(private.lock_inventory(v_id), p_stock, 'initial', null, gen_random_uuid());
  end if;
end $$;

do $$
declare
  tulum uuid;
  tisort uuid;
begin
  insert into public.products (name, slug, audience, gender, vat_bps)
  values ('Rapor Tulum', 't-rapor-tulum', 'baby', 'unisex', 1000) returning id into tulum;
  insert into public.products (name, slug, audience, gender, vat_bps)
  values ('Rapor Tişört', 't-rapor-tisort', 'baby', 'unisex', 2000) returning id into tisort;
  perform tests.variant('A', tulum, '3-6A', 10000, 1000, 100);
  perform tests.variant('B', tulum, '6-9A', 25000, 1000, 2);
  perform tests.variant('C', tisort, '9-12A', 12000, 2000, 5000);
  perform tests.variant('D', tisort, '12-18A', 12000, 2000, 0);
  insert into public.variant_costs (variant_id, cost) values (tests.v('A'), 4000), (tests.v('B'), 10000);
end $$;

-- Sipariş: kalemler [["A", 2], ["C", 1]] biçiminde; tutarlar fiyattan hesaplanır.
create table tests.o (name text primary key, id uuid not null);
create function tests.o(p_name text) returns uuid language sql as $$ select id from tests.o where name = p_name $$;
create function tests.ord(p_name text, p_approved timestamptz, p_status text, p_delivery text, p_payment text,
  p_ship bigint, p_gift bigint, p_cod bigint, p_items jsonb)
returns void language plpgsql as $$
declare
  v_id uuid;
  v_sub bigint;
begin
  select sum(v.price * (x ->> 1)::integer) into v_sub
  from jsonb_array_elements(p_items) x join tests.v v on v.name = x ->> 0;
  insert into public.orders (order_no, contact_name, email, phone, delivery_method, payment_method,
    order_status, payment_status, subtotal, shipping_fee, gift_fee, cod_fee, total, gift_wrap,
    approved_by, approved_at, payment_due_at, cancel_code, idempotency_key, created_at)
  values (private.new_order_no(), 'Deneme Kişi', 'rapor@ornek.test', '+905550000000', p_delivery, p_payment,
    p_status, case when p_status = 'cancelled' then 'cancelled' else 'paid' end,
    v_sub, p_ship, p_gift, p_cod, v_sub + p_ship + p_gift + p_cod, p_gift > 0,
    case when p_approved is not null then tests.uid('sa') end, p_approved,
    case when p_payment in ('transfer', 'card') then coalesce(p_approved, '2020-03-01') end,
    case when p_status = 'cancelled' then 'staff' end, gen_random_uuid(), coalesce(p_approved, '2020-03-15'))
  returning id into v_id;
  insert into tests.o values (p_name, v_id);
  insert into public.order_items (order_id, variant_id, name, sku, unit_price, vat_bps, quantity)
  select v_id, v.id, 'Kalem', 'SKU', v.price, v.vat, (x ->> 1)::integer
  from jsonb_array_elements(p_items) x join tests.v v on v.name = x ->> 0;
end $$;

-- Sayılan: O1, O2, O3. Dışarıda: O4 iptal, O5 kapıdan döndü, O6 Şubat, O7 Nisan, O8 onaysız.
select tests.ord('O1', '2020-03-01 10:00+00', 'delivered', 'shipping', 'transfer', 20000, 0, 0, '[["A", 2], ["C", 1]]');
-- 21:30 UTC, Türkiye'de 2 Mart 00:30.
select tests.ord('O2', '2020-03-01 21:30+00', 'delivered', 'shipping', 'cod', 0, 500, 1500, '[["B", 1]]');
select tests.ord('O3', '2020-03-02 12:00+00', 'delivered', 'pickup', 'store', 0, 0, 0, '[["A", 3]]');
select tests.ord('O4', '2020-03-03 12:00+00', 'cancelled', 'shipping', 'transfer', 20000, 0, 0, '[["B", 2]]');
select tests.ord('O5', '2020-03-04 12:00+00', 'returned_to_sender', 'shipping', 'cod', 20000, 0, 1500, '[["C", 1]]');
-- Türkiye'de 29 Şubat 23:59 ve 1 Nisan 00:00.
select tests.ord('O6', '2020-02-29 20:59+00', 'delivered', 'shipping', 'transfer', 20000, 0, 0, '[["A", 1]]');
select tests.ord('O7', '2020-03-31 21:00+00', 'delivered', 'shipping', 'transfer', 20000, 0, 0, '[["A", 1]]');
select tests.ord('O8', null, 'awaiting_approval', 'shipping', 'cod', 20000, 0, 1500, '[["A", 1]]');
update public.order_items set returned_qty = 1 where order_id = tests.o('O3');

-- İade talepleri.
create table tests.q (name text primary key, id uuid not null);
create function tests.q(p_name text) returns uuid language sql as $$ select id from tests.q where name = p_name $$;
create function tests.req(p_name text, p_order text, p_kind text, p_reason text, p_status text, p_at timestamptz,
  p_variant text default null, p_qty integer default 1)
returns void language plpgsql as $$
declare
  v_id uuid;
begin
  insert into public.return_requests (order_id, code, kind, reason, status, created_at)
  values (tests.o(p_order), 'IA' || substr(private.new_order_no(), 3), p_kind, p_reason, p_status, p_at)
  returning id into v_id;
  insert into tests.q values (p_name, v_id);
  if p_variant is not null then
    insert into public.return_items (request_id, order_item_id, variant_id, quantity)
    select v_id, i.id, i.variant_id, p_qty from public.order_items i
    where i.order_id = tests.o(p_order) and i.variant_id = tests.v(p_variant);
  end if;
end $$;
select tests.req('Q1', 'O3', 'return', 'size', 'inspected', '2020-03-08 10:00+00', 'A');
select tests.req('Q2', 'O5', 'undelivered', 'undelivered', 'inspected', '2020-03-06 10:00+00');
select tests.req('Q3', 'O1', 'exchange', 'size', 'approved', '2020-03-09 10:00+00', 'C');
select tests.req('Q4', 'O2', 'return', 'damaged', 'rejected', '2020-03-09 10:00+00', 'B');
select tests.req('Q5', 'O6', 'return', 'unwanted', 'inspected', '2020-02-28 10:00+00', 'A');

-- Para iadeleri.
create function tests.refund(p_order text, p_req text, p_method text, p_amount bigint, p_status text, p_done timestamptz)
returns void language sql as $$
  insert into public.refunds (order_id, return_request_id, method, amount, status, reference,
    requested_by, approved_by, done_at, idempotency_key)
  values (tests.o(p_order), tests.q(p_req), p_method, p_amount, p_status,
    case when p_status = 'done' then 'REF-' || gen_random_uuid() end,
    tests.uid('sa'), case when p_status <> 'requested' then tests.uid('sa') end, p_done, gen_random_uuid())
$$;
select tests.refund('O3', 'Q1', 'bank', 10000, 'done', '2020-03-10 09:00+00');      -- ürün iadesi: düşülür
select tests.refund('O4', null, 'bank', 70000, 'done', '2020-03-05 09:00+00');      -- iptal: ayrı
select tests.refund('O5', 'Q2', 'cash', 12000, 'done', '2020-03-07 09:00+00');      -- kapıdan dönen: ayrı
select tests.refund('O1', null, 'bank', 5000, 'done', '2020-03-06 09:00+00');       -- fazla ödeme: ayrı
select tests.refund('O1', 'Q3', 'bank', 1000, 'requested', null);                   -- ödenmedi: yok
select tests.refund('O3', 'Q1', 'bank', 2000, 'done', '2020-03-31 21:00+00');       -- 1 Nisan: yok
select tests.refund('O3', 'Q1', 'bank', 3000, 'done', '2020-03-31 20:59:59+00');    -- 31 Mart 23:59:59: düşülür

-- Stok hareketleri (Mart 2020).
-- Satış ve iade hareketi siparişe bağlıdır.
create function tests.move(p_variant text, p_delta integer, p_reason text, p_at timestamptz, p_order text default null)
returns void language sql as $$
  insert into public.stock_movements (variant_id, delta, on_hand_after, reason, idempotency_key, created_at, order_id)
  values (tests.v(p_variant), p_delta, 0, p_reason, gen_random_uuid(), p_at, tests.o(p_order))
$$;
select tests.move('A', -2, 'sale', '2020-03-05 10:00+00', 'O1');
select tests.move('B', -1, 'sale', '2020-03-06 10:00+00', 'O2');
select tests.move('A', 1, 'return', '2020-03-10 10:00+00', 'O3');
select tests.move('C', -1, 'damage', '2020-03-11 10:00+00');
select tests.move('C', 10, 'purchase', '2020-03-12 10:00+00');
select tests.move('C', -4, 'sale', '2020-04-01 10:00+00', 'O1');    -- aralık dışı

-- ---------------------------------------------------------------------------
-- Satış raporu (elle hesap)
-- Sayılan: O1 520 TL (200+120 ürün, 200 kargo), O2 270 TL (250 ürün, 5 hediye, 15 kapıda), O3 300 TL.
-- ---------------------------------------------------------------------------

select is(tests.j('report_sales') ->> 'orders', '3', 'satış: 3 sipariş');
select is(tests.j('report_sales') ->> 'subtotal', '87000', 'ürün toplamı 870,00');
select is(tests.j('report_sales') ->> 'shipping', '20000', 'kargo 200,00');
select is(tests.j('report_sales') ->> 'gift', '500', 'hediye 5,00');
select is(tests.j('report_sales') ->> 'cod', '1500', 'kapıda ödeme 15,00');
select is(tests.j('report_sales') ->> 'total', '109000', 'toplam 1.090,00');
select is(tests.j('report_sales') -> 'excluded', '{"orders": 2, "total": 103500}'::jsonb, 'iptal ve dönen ayrı: 700 + 335');
select is(tests.j('report_sales') ->> 'refunds', '13000', 'düşülen iade: 100 + 30');
select is(tests.j('report_sales') ->> 'other_refunds', '87000', 'ayrı iade: 700 + 120 + 50');
select is(tests.j('report_sales') ->> 'net', '96000', 'net 960,00');
select is(tests.j('report_sales') -> 'by_payment',
  '[{"key": "cod", "orders": 1, "total": 27000}, {"key": "store", "orders": 1, "total": 30000},
    {"key": "transfer", "orders": 1, "total": 52000}]'::jsonb, 'ödeme yöntemine göre');
select is(tests.j('report_sales') -> 'by_delivery',
  '[{"key": "pickup", "orders": 1, "total": 30000}, {"key": "shipping", "orders": 2, "total": 79000}]'::jsonb,
  'teslim şekline göre');
select is(tests.j('report_sales') -> 'by_refund_method',
  '[{"key": "bank", "refunds": 4, "returns": 13000, "other": 75000},
    {"key": "cash", "refunds": 1, "returns": 0, "other": 12000}]'::jsonb, 'iade yöntemine göre');
-- %10: 750 TL içinde 68,18 KDV; %20: 120 TL içinde 20 KDV.
select is(tests.j('report_sales') -> 'vat',
  '[{"bps": 1000, "gross": 75000, "vat": 6818, "base": 68182},
    {"bps": 2000, "gross": 12000, "vat": 2000, "base": 10000}]'::jsonb, 'KDV oranına göre');
select is(jsonb_array_length(tests.j('report_sales') -> 'days'), 31, 'mart 31 gün');
select is(tests.j('report_sales') -> 'days' -> 0, '{"day": "2020-03-01", "orders": 1, "total": 52000, "refunds": 0}'::jsonb,
  '1 Mart: yalnızca O1');
select is(tests.j('report_sales') -> 'days' -> 1, '{"day": "2020-03-02", "orders": 2, "total": 57000, "refunds": 0}'::jsonb,
  '2 Mart: Türkiye saatiyle O2 ve O3');
select is(tests.j('report_sales') -> 'days' -> 9, '{"day": "2020-03-10", "orders": 0, "total": 0, "refunds": 10000}'::jsonb,
  '10 Mart: iade');
select is(tests.j('report_sales') -> 'days' -> 30, '{"day": "2020-03-31", "orders": 0, "total": 0, "refunds": 3000}'::jsonb,
  '31 Mart 23:59:59 iadesi dahil');
select is((select sum((d ->> 'total')::bigint) from jsonb_array_elements(tests.j('report_sales') -> 'days') d), 109000::numeric,
  'günlerin toplamı genel toplama eşit');
select is(tests.rep('sa', 'report_sales', '2020-03-02', '2020-03-02')::jsonb ->> 'total', '57000', 'tek gün');
select is(tests.rep('sa', 'report_sales', '2020-02-29', '2020-02-29')::jsonb ->> 'total', '30000', '29 Şubat: O6');
select is(tests.rep('sa', 'report_sales', '2020-04-01', '2020-04-01')::jsonb ->> 'refunds', '2000', '1 Nisan iadesi');

-- ---------------------------------------------------------------------------
-- Ürün raporu
-- ---------------------------------------------------------------------------

select is(tests.j('report_products') ->> 'sold_qty', '7', 'satılan 7 adet: A 5, B 1, C 1');
select is(tests.j('report_products') -> 'top',
  '[{"product": "Rapor Tulum", "color": "Mavi", "size": "3-6 Ay", "qty": 5, "amount": 50000},
    {"product": "Rapor Tulum", "color": "Mavi", "size": "6-9 Ay", "qty": 1, "amount": 25000},
    {"product": "Rapor Tişört", "color": "Mavi", "size": "9-12 Ay", "qty": 1, "amount": 12000}]'::jsonb,
  'en çok satanlar; eşit adette tutar büyük önce');
select is(tests.j('report_products') ->> 'returned_qty', '2', 'iade ve değişim 2 adet; red, dönen ve şubat yok');
select is(tests.j('report_products') -> 'returned',
  '[{"product": "Rapor Tişört", "color": "Mavi", "size": "9-12 Ay", "qty": 1},
    {"product": "Rapor Tulum", "color": "Mavi", "size": "3-6 Ay", "qty": 1}]'::jsonb, 'iade edilenler');
select is(tests.j('report_products') -> 'reasons', '[{"reason": "size", "requests": 2, "qty": 2}]'::jsonb, 'iade nedenleri');

-- ---------------------------------------------------------------------------
-- Stok raporu: anlık değerler farkla, hareketler birebir
-- ---------------------------------------------------------------------------

create function tests.diff(p_key text) returns bigint language sql as
$$ select (tests.j('report_stock') ->> p_key)::bigint - ((select stock from tests.before) ->> p_key)::bigint $$;
select is(tests.diff('variants'), 4::bigint, 'dört yeni varyant');
select is(tests.diff('on_hand'), 5102::bigint, 'stok 100 + 2 + 5000');
select is(tests.diff('critical'), 1::bigint, 'B kritik (2 ≤ 3)');
select is(tests.diff('out'), 1::bigint, 'D tükendi');
select is(tests.diff('slow_count'), 1::bigint, 'mart içinde yalnızca C satılmadı');
select ok(tests.j('report_stock') -> 'slow' @> '[{"product": "Rapor Tişört", "size": "9-12 Ay", "available": 5000}]',
  'C satılmayanlarda');
select ok(not (tests.j('report_stock') -> 'slow' @> '[{"product": "Rapor Tulum"}]'), 'A ve B satılanlarda');
select is(tests.j('report_stock') -> 'movements',
  '[{"reason": "damage", "count": 1, "in": 0, "out": 1}, {"reason": "purchase", "count": 1, "in": 10, "out": 0},
    {"reason": "return", "count": 1, "in": 1, "out": 0}, {"reason": "sale", "count": 2, "in": 0, "out": 3}]'::jsonb,
  'hareketler nedene göre; nisan yok');

-- ---------------------------------------------------------------------------
-- Kâr: O1 A 2 adet, O2 B 1, O3 A 3 − 1 iade = 2. C maliyetsiz.
-- KDV hariç: 181,82 + 227,27 + 181,82 = 590,91; maliyet 80 + 100 + 80 = 260.
-- ---------------------------------------------------------------------------

select is(tests.j('report_profit') ->> 'base', '59091', 'KDV hariç satış 590,91');
select is(tests.j('report_profit') ->> 'cost', '26000', 'maliyet 260,00');
select is(tests.j('report_profit') ->> 'profit', '33091', 'brüt kâr 330,91');
select is(tests.j('report_profit') ->> 'uncosted_base', '10000', 'maliyetsiz satış 100,00');
select is(tests.j('report_profit') ->> 'uncosted_variants', '1', 'maliyetsiz 1 varyant');
select is((tests.j('report_profit') ->> 'stock_value')::bigint - ((select profit from tests.before) ->> 'stock_value')::bigint,
  420000::bigint, 'stok değeri 100 × 40 + 2 × 100');
select is((tests.j('report_profit') ->> 'stock_uncosted')::bigint - ((select profit from tests.before) ->> 'stock_uncosted')::bigint,
  1::bigint, 'stoğu olup maliyeti olmayan: C');

-- ---------------------------------------------------------------------------
-- Yetki ve aralık
-- ---------------------------------------------------------------------------

select is(left(tests.rep(u, 'report_sales'), 1), '{', 'satış raporu: ' || u) from unnest(array['sa', 'ad', 'om']) u;
select is(left(tests.rep(u, 'report_sales'), 10), 'HATA 42501', 'satış raporu yok: ' || u) from unnest(array['pm', 'sm', 'cs']) u;
select is(left(tests.rep(u, 'report_products'), 1), '{', 'ürün raporu: ' || u) from unnest(array['sa', 'ad', 'pm']) u;
select is(left(tests.rep(u, 'report_products'), 10), 'HATA 42501', 'ürün raporu yok: ' || u) from unnest(array['sm', 'om', 'cs']) u;
select is(left(tests.rep(u, 'report_stock'), 1), '{', 'stok raporu: ' || u) from unnest(array['sa', 'ad', 'sm']) u;
select is(left(tests.rep(u, 'report_stock'), 10), 'HATA 42501', 'stok raporu yok: ' || u) from unnest(array['pm', 'om', 'cs']) u;
select is(left(tests.rep(u, 'report_profit'), 1), '{', 'kâr raporu: ' || u) from unnest(array['sa', 'ad']) u;
select is(left(tests.rep(u, 'report_profit'), 10), 'HATA 42501', 'kâr raporu yok: ' || u) from unnest(array['pm', 'sm', 'om', 'cs']) u;
select is(left(tests.run_as('a', $$ select public.report_sales('2020-03-01', '2020-03-31') $$), 10), 'HATA 42501', 'müşteri göremez');
select is(left(tests.run_as(null, $$ select public.report_sales('2020-03-01', '2020-03-31') $$), 10), 'HATA 42501', 'ziyaretçi göremez');
select is(left(tests.run_as('sa', $$ select public.report_sales('2020-03-01', '2020-03-31') $$, 'aal1'), 10), 'HATA 42501',
  'iki adımlı doğrulama olmadan görülmez');
select is(left(tests.rep('sa', 'report_sales', '2020-03-02', '2020-03-01'), 10), 'HATA 22023', 'ters aralık');
select is(left(tests.rep('sa', 'report_sales', '2020-01-01', '2021-01-01'), 10), 'HATA 22023', '367 gün');
select is(left(tests.rep('sa', 'report_sales', '2020-01-01', '2020-12-31'), 1), '{', '366 gün olur');
select is(left(tests.rep('sa', 'report_sales', null, '2020-12-31'), 10), 'HATA 22023', 'boş tarih');

-- CSV indirme kaydı
select is(tests.run_as('om', $$ select public.log_report_export('sales', '2020-03-01', '2020-03-31') $$), '', 'indirme kaydı');
select is(left(tests.run_as('om', $$ select public.log_report_export('profit', '2020-03-01', '2020-03-31') $$), 10),
  'HATA 42501', 'yetkisiz rapor indirilemez');
select is(left(tests.run_as('sa', $$ select public.log_report_export('musteri', '2020-03-01', '2020-03-31') $$), 10),
  'HATA 22023', 'bilinmeyen rapor');
select is(left(tests.run_as('sa', $$ select public.log_report_export('sales', '2020-03-31', '2020-03-01') $$), 10),
  'HATA 22023', 'indirmede de aralık denetlenir');
select is((select after from public.audit_logs where action = 'report.export' and actor_id = tests.uid('om')),
  '{"report": "sales", "from": "2020-03-01", "to": "2020-03-31"}'::jsonb, 'kayıt rapor ve aralığı içerir');

-- ---------------------------------------------------------------------------
-- Ayarlar: Admin yalnızca temel ayarları görür ve değiştirir
-- ---------------------------------------------------------------------------

select is(tests.run_as('ad', $$ select string_agg(key, ',' order by key) from public.settings $$),
  'holidays,pickup_address,pickup_days', 'Admin yalnızca temel ayarları okur');
select ok(tests.run_as('sa', $$ select count(*) from public.settings $$)::integer > 3, 'Super Admin hepsini okur');
select is(tests.run_as(u, $$ select count(*) from public.settings $$), '0', 'ayar okunmaz: ' || u)
from unnest(array['om', 'cs', 'pm', 'sm', 'a']) u;
select is(tests.run_as('ad', $$ select public.set_settings('{"pickup_days": 29, "pickup_address": "Rapor Testi Adresi"}') $$), '',
  'Admin temel ayarı değiştirir');
select is((select value from public.settings where key = 'pickup_days'), '29'::jsonb, 'yazıldı');
select is((select count(*) from public.audit_logs where action = 'settings.update' and actor_id = tests.uid('ad')), 2::bigint,
  'iki değişiklik işlem geçmişinde');
select is(left(tests.run_as('ad', $$ select public.set_settings('{"shipping_fee": 1}') $$), 10), 'HATA 42501',
  'Admin kargo ücretini değiştiremez');
select is(left(tests.run_as('ad', $$ select public.set_settings('{"pickup_days": 28, "gift_fee": 1}') $$), 10), 'HATA 42501',
  'temel ayarın yanına kritik ayar eklenemez');
select is((select value from public.settings where key = 'pickup_days'), '29'::jsonb, 'reddedilen istek hiçbir şeyi değiştirmez');
select is(left(tests.run_as('om', $$ select public.set_settings('{"pickup_days": 28}') $$), 10), 'HATA 42501',
  'Order Manager ayar değiştiremez');
select is(left(tests.run_as('ad', $$ select public.set_settings('[]') $$), 10), 'HATA 22023', 'geçersiz biçim');
select is(left(tests.run_as('om', $$ select public.set_settings('[]') $$), 10), 'HATA 42501', 'yetkisize biçim bilgisi verilmez');
select is(left(tests.run_as('ad', $$ select public.set_settings('{"pickup_days": 0}') $$), 10), 'HATA 22023',
  'temel ayar da doğrulanır');
select is(tests.run_as('sa', $$ select public.set_settings('{"pickup_days": 27, "gift_fee": 601}') $$), '',
  'Super Admin her ayarı değiştirir');

-- ---------------------------------------------------------------------------
-- İşlem geçmişi süzgeci
-- ---------------------------------------------------------------------------

select is(tests.run_as('sa', $$ select count(*) from public.list_audit_logs(1, null, null, 'om@pgtap.test', 'report.export') $$),
  '1', 'işlem türüne göre');
select is(tests.run_as('sa', $$ select count(*) from public.list_audit_logs(1, null, null, ' AD@pgtap.test ', 'settings.update') $$),
  '2', 'kişi e-postasına göre; büyük harf ve boşluk önemsiz');
select is(tests.run_as('sa', $$ select count(*) from public.list_audit_logs(1, null, null, 'ad@pgtap.test', 'report.export') $$),
  '0', 'kişi ve tür birlikte');
select is(tests.run_as('sa', $$ select count(*) from public.list_audit_logs(1, '2020-01-01', '2020-01-02', 'ad@pgtap.test', null) $$),
  '0', 'tarih aralığına göre');
select is(tests.run_as('sa', format($$ select count(*) from public.list_audit_logs(1, %L, %L, 'ad@pgtap.test', null) $$,
  (now() at time zone 'Europe/Istanbul')::date, (now() at time zone 'Europe/Istanbul')::date)), '2', 'bugün');
select is(left(tests.run_as('om', $$ select count(*) from public.list_audit_logs() $$), 10), 'HATA 42501',
  'işlem geçmişi yalnızca SA ve Admin');

select * from finish();
rollback;
