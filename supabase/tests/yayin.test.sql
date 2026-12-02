-- Aşama 13 testleri: istek sınırı, istemci IP'si ve saklama süresi, hesap silme, eski adresler.
-- Sonunda geri alınır.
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

-- p_name: kullanıcı adı, null (ziyaretçi) veya '#servis' (gizli anahtar). p_ip: x-client-ip başlığı.
create function tests.run_as(p_name text, p_sql text, p_aal text default 'aal2', p_ip text default null)
returns text language plpgsql as $$
declare
  v_user tests.users;
  v_result text;
begin
  select * into v_user from tests.users where name = p_name;
  perform set_config('request.jwt.claims', case
    when p_name is null then '{"role":"anon"}'
    when p_name = '#servis' then '{"role":"service_role"}'
    else json_build_object('sub', v_user.id, 'role', 'authenticated', 'aal', p_aal,
      'session_id', v_user.session_id)::text end, true);
  perform set_config('request.headers', coalesce(json_build_object('x-client-ip', p_ip)::text, ''), true);
  begin
    perform set_config('role', case when p_name is null then 'anon' when p_name = '#servis' then 'service_role'
      else 'authenticated' end, true);
    execute p_sql into v_result;
    perform set_config('role', 'postgres', true);
  exception when others then
    v_result := 'HATA ' || sqlstate || ' ' || sqlerrm;
  end;
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.headers', '', true);
  return v_result;
end $$;
create function tests.uid(p_name text) returns uuid language sql as
$$ select id from tests.users where name = p_name $$;

select tests.new_user('a');
select tests.new_user('b');
select tests.new_user('c');
select tests.new_user('sa', 'super_admin');
select tests.new_user('ad', 'admin');
select tests.new_user('om', 'order_manager');

-- ===========================================================================
-- İstemci IP'si
-- ===========================================================================

create function tests.ip(p_header text) returns text language plpgsql as $$
begin
  perform set_config('request.headers', coalesce(json_build_object('x-client-ip', p_header)::text, ''), true);
  return host(private.request_ip());
end $$;

select is(tests.ip('203.0.113.7'), '203.0.113.7', 'IPv4 okunur');
select is(tests.ip(' 2001:db8::1 '), '2001:db8::1', 'IPv6 okunur, boşluk atılır');
select is(tests.ip(null), null, 'başlık yoksa IP yok');
select is(tests.ip(''), null, 'boş başlık');
select is(tests.ip('203.0.113.0/24'), null, 'ağ aralığı kabul edilmez');
select is(tests.ip('999.1.1.1'), null, 'geçersiz IP');
select is(tests.ip('1.2.3.4, 5.6.7.8'), null, 'virgüllü liste kabul edilmez');
select is(tests.ip('localhost'), null, 'ad kabul edilmez');
select is(tests.ip(repeat('1', 60)), null, 'çok uzun değer');
select set_config('request.headers', '', true);
select is(private.request_ip(), null, 'başlıklar yoksa hata vermez');

-- İşlem geçmişi IP'yi istekten alır.
select is(tests.run_as('sa', $$ select public.set_settings('{"ip_days": 60}') $$, 'aal2', '198.51.100.20'), '',
  'Super Admin ayar değiştirir');
select is((select host(ip) from public.audit_logs where action = 'settings.update' and actor_id = tests.uid('sa')
  order by created_at desc limit 1), '198.51.100.20', 'işlem geçmişine IP yazılır');
select is(tests.run_as('sa', $$ select public.set_settings('{"ip_days": 61}') $$), '', 'başlıksız da çalışır');
select is((select ip from public.audit_logs where action = 'settings.update' and after = '{"ip_days": 61}'),
  null, 'başlık yoksa IP boş kalır');

-- ===========================================================================
-- IP saklama süresi
-- ===========================================================================

select is(tests.run_as('sa', $$ select public.set_settings('{"ip_days": 6}') $$), 'HATA 22023 Geçersiz ayar: ip_days', 'en az 7 gün');
select is(tests.run_as('sa', $$ select public.set_settings('{"ip_days": 731}') $$), 'HATA 22023 Geçersiz ayar: ip_days', 'en fazla 730 gün');
select is(tests.run_as('sa', $$ select public.set_settings('{"ip_days": "90"}') $$), 'HATA 22023 Geçersiz ayar: ip_days', 'metin kabul edilmez');
select is(tests.run_as('ad', $$ select public.set_settings('{"ip_days": 30}') $$) like 'HATA 42501%', true,
  'Admin saklama süresini değiştiremez');
select is(tests.run_as('sa', $$ select public.set_settings('{"ip_days": 90}') $$), '', '90 gün');

insert into public.audit_logs (action, entity, ip, created_at) values
  ('test.eski', 'test', '192.0.2.1', now() - interval '91 days'),
  ('test.yeni', 'test', '192.0.2.2', now() - interval '89 days');

select throws_ok($$ update public.audit_logs set action = 'x' where action = 'test.eski' $$, '42501', null,
  'işlem geçmişi değiştirilemez');
select throws_ok($$ update public.audit_logs set ip = '192.0.2.9' where action = 'test.eski' $$, '42501', null,
  'IP başka değere çevrilemez');
select throws_ok($$ update public.audit_logs set ip = null, action = 'x' where action = 'test.eski' $$, '42501', null,
  'IP silinirken başka alan değişemez');
select throws_ok($$ delete from public.audit_logs where action = 'test.eski' $$, '42501', null,
  'işlem geçmişi silinemez');

select private.forget_old_ips();
select is((select ip from public.audit_logs where action = 'test.eski'), null, 'süresi dolan IP silinir');
select is((select host(ip) from public.audit_logs where action = 'test.yeni'), '192.0.2.2', 'süresi dolmayan IP kalır');
select is((select count(*) from public.audit_logs where action in ('test.eski', 'test.yeni')), 2::bigint,
  'kayıtların kendisi kalır');

select is((select count(*) from cron.job where jobname = 'ip-suresi' and active), 1::bigint, 'IP temizliği zamanlanmış');
select is((select count(*) from cron.job where jobname = 'istek-siniri-temizligi' and active), 1::bigint,
  'sayaç temizliği zamanlanmış');

-- ===========================================================================
-- İstek sınırı
-- ===========================================================================

create function tests.hit(p_bucket text, p_subject text, p_max integer, p_count boolean default true)
returns text language sql as
$$ select tests.run_as('#servis', format('select public.rate_limit_hit(%L, %L, %s, 3600, %L)',
  p_bucket, p_subject, p_max, p_count)) $$;

select is(tests.hit('deneme', '203.0.113.1', 3), 'true', '1. istek');
select is(tests.hit('deneme', '203.0.113.1', 3), 'true', '2. istek');
select is(tests.hit('deneme', '203.0.113.1', 3), 'true', '3. istek sınırda');
select is(tests.hit('deneme', '203.0.113.1', 3), 'false', '4. istek durur');
select is(tests.hit('deneme', '203.0.113.2', 3), 'true', 'başka IP etkilenmez');
select is(tests.hit('baska', '203.0.113.1', 3), 'true', 'başka işlem etkilenmez');

-- Yalnızca bakma: sayaç artmaz.
select is(tests.hit('giris_hata', 'Kisi@Ornek.test', 2, false), 'true', 'hiç hata yokken bakılır');
select is(tests.hit('giris_hata', 'kisi@ornek.test', 2), 'true', '1. hata');
select is(tests.hit('giris_hata', 'KISI@ornek.test', 2, false), 'true', 'bir hata hakkı daha var; büyük harf aynı kişi');
select is(tests.hit('giris_hata', 'kisi@ornek.test', 2), 'true', '2. hata');
select is(tests.hit('giris_hata', 'kisi@ornek.test', 2, false), 'false', 'sınır dolunca bakış da durur');
select is(tests.hit('giris_hata', 'kisi@ornek.test', 2, false), 'false', 'bakış sayacı artırmaz');
select is((select hits from public.rate_limits where bucket = 'giris_hata'), 2, 'iki hata sayıldı');

select is((select count(*) from public.rate_limits where subject like '%@%' or subject like '203.%'), 0::bigint,
  'IP ve e-posta açık yazılmaz');
select is((select bool_and(subject ~ '^[0-9a-f]{64}$') from public.rate_limits), true, 'yalnızca özet yazılır');

select is(tests.hit('Büyük', 'x', 3), 'HATA 22023 Geçersiz istek.', 'işlem adı denetlenir');
select is(tests.hit('deneme', '', 3), 'HATA 22023 Geçersiz istek.', 'boş kişi reddedilir');
select is(tests.hit('deneme', repeat('x', 321), 3), 'HATA 22023 Geçersiz istek.', 'çok uzun kişi reddedilir');
select is(tests.hit('deneme', 'x', 0), 'HATA 22023 Geçersiz istek.', 'sınır en az 1');
select is(tests.run_as('#servis', $$ select public.rate_limit_hit('deneme', 'x', 3, 0) $$), 'HATA 22023 Geçersiz istek.',
  'süre en az 1 saniye');
select is(tests.run_as('#servis', $$ select public.rate_limit_hit('deneme', 'x', 3, 86401) $$), 'HATA 22023 Geçersiz istek.',
  'süre en fazla bir gün');

select is(tests.run_as(null, $$ select public.rate_limit_hit('deneme', 'y', 3, 60) $$) like 'HATA 42501%', true,
  'ziyaretçi sayacı çağıramaz');
select is(tests.run_as('a', $$ select public.rate_limit_hit('deneme', 'y', 3, 60) $$) like 'HATA 42501%', true,
  'üye sayacı çağıramaz; başkasının IP sınırını dolduramaz');
select is(tests.run_as('sa', $$ select count(*) from public.rate_limits $$) like 'HATA 42501%', true,
  'personel de sayaç tablosunu okuyamaz');

-- Eski pencere temizlenir.
insert into public.rate_limits values ('deneme', repeat('a', 64), now() - interval '2 days', 1);
select lives_ok((select command from cron.job where jobname = 'istek-siniri-temizligi'), 'temizlik çalışır');
select is((select count(*) from public.rate_limits where window_start < now() - interval '1 day'), 0::bigint,
  'bir günden eski sayaç silinir');
select isnt((select count(*) from public.rate_limits), 0::bigint, 'güncel sayaç kalır');

-- Misafir siparişi veritabanı API'sinden doğrudan verilemez.
select is(tests.run_as(null, $$ select public.place_order(null, '{}') $$) like 'HATA 42501%', true,
  'ziyaretçi sipariş fonksiyonunu doğrudan çağıramaz');
select is(tests.run_as('#servis', $$ select public.place_order(null, '{}') $$), 'HATA 22023 Geçersiz istek.',
  'sunucu (gizli anahtar) çağırabilir');

-- ===========================================================================
-- Hesap silme
-- ===========================================================================

insert into public.addresses (user_id, title, recipient, phone, city, district, line, is_default)
values (tests.uid('a'), 'Ev', 'Deneme Kişi', '+905550000001', 'Eskişehir', 'Odunpazarı', 'Deneme Mahallesi 1. Sokak No 1', true);
insert into public.carts (user_id) values (tests.uid('a'));
update public.profiles set full_name = 'Ayşe Deneme', phone = '+905550000001' where id = tests.uid('a');
insert into public.consents (user_id, kind, granted, source) values
  (tests.uid('a'), 'email_marketing', true, 'account'),
  (tests.uid('a'), 'sms_marketing', true, 'account'),
  (tests.uid('a'), 'sms_marketing', false, 'account');

create function tests.order(p_user text, p_status text, p_payment text) returns uuid language sql as $$
  insert into public.orders (user_id, order_no, contact_name, email, phone, delivery_method, payment_method,
    order_status, payment_status, subtotal, shipping_fee, gift_fee, cod_fee, total, gift_wrap,
    payment_due_at, cancel_code, idempotency_key)
  values (tests.uid(p_user), private.new_order_no(), 'Deneme Kişi', p_user || '@pgtap.test', '+905550000001',
    'shipping', 'transfer', p_status, p_payment, 10000, 0, 0, 0, 10000, false, now(),
    case when p_status = 'cancelled' then 'staff' end, gen_random_uuid())
  returning id
$$;
create table tests.o (name text primary key, id uuid);
insert into tests.o values ('teslim', tests.order('a', 'delivered', 'paid'));
insert into tests.o values ('iptal', tests.order('a', 'cancelled', 'cancelled'));
insert into tests.o values ('acik', tests.order('b', 'approved', 'paid'));

select is(tests.run_as(null, $$ select public.delete_my_account() $$) like 'HATA 42501%', true,
  'ziyaretçi hesap silemez');
select is(tests.run_as('om', $$ select public.delete_my_account() $$),
  'HATA 22023 Personel hesabı buradan silinemez. Önce rolleriniz kaldırılmalı.', 'personel hesabı silinemez');
select is(tests.run_as('b', $$ select public.delete_my_account() $$, 'aal1'),
  'HATA 22023 Açık siparişiniz, iadeniz veya para iadeniz varken hesabınız silinemez.', 'açık sipariş varken silinemez');
select is((select is_active from public.profiles where id = tests.uid('b')), true, 'reddedilen hesap etkilenmez');

-- Teslim edilmiş ama iadesi açık sipariş de engeldir.
insert into tests.o values ('iadeli', tests.order('c', 'delivered', 'paid'));
insert into public.return_requests (order_id, code, kind, reason)
values ((select id from tests.o where name = 'iadeli'), 'IA2345678923', 'return', 'size');
select is(tests.run_as('c', $$ select public.delete_my_account() $$, 'aal1'),
  'HATA 22023 Açık siparişiniz, iadeniz veya para iadeniz varken hesabınız silinemez.', 'açık iade varken silinemez');
update public.return_requests set status = 'rejected' where code = 'IA2345678923';
select is(tests.run_as('c', $$ select public.delete_my_account() $$, 'aal1'), '', 'iade kapanınca silinir');

select is(tests.run_as('a', $$ select public.delete_my_account() $$, 'aal1', '198.51.100.30'), '',
  'teslim edilmiş ve iptal siparişi olan üye hesabını siler');
select results_eq(
  $$ select full_name, phone, is_active, deleted_at is not null from public.profiles where id = tests.uid('a') $$,
  $$ values (''::text, null::text, false, true) $$, 'ad ve telefon silinir, hesap kapanır');
select is((select count(*) from public.addresses where user_id = tests.uid('a')), 0::bigint, 'adresler silinir');
select is((select count(*) from public.carts where user_id = tests.uid('a')), 0::bigint, 'sepet silinir');
select results_eq(
  $$ select kind, granted from (select distinct on (kind) kind, granted from public.consents
     where user_id = tests.uid('a') order by kind, seq desc) x order by kind $$,
  $$ values ('email_marketing'::text, false), ('sms_marketing', false) $$, 'açık ileti izni kapatılır');
select is((select count(*) from public.consents where user_id = tests.uid('a')), 4::bigint,
  'izin geçmişi kalır; yalnızca açık izin için kapatma eklenir');
select is((select count(*) from public.orders where user_id = tests.uid('a')), 2::bigint,
  'siparişler yasal süre için kalır');
select results_eq(
  $$ select action, entity, entity_id, host(ip) from public.audit_logs where action = 'account.deleted' and actor_id = tests.uid('a') $$,
  $$ values ('account.deleted'::text, 'profile'::text, tests.uid('a'), '198.51.100.30'::text) $$, 'işlem geçmişine yazılır');
select is(tests.run_as('a', $$ select public.delete_my_account() $$, 'aal1') like 'HATA 42501%', true,
  'silinen hesabın oturumu artık çalışmaz');
select is(tests.run_as('a', $$ select count(*) from public.my_orders(1) $$, 'aal1'), '0',
  'silinen hesap siparişlerini göremez');

-- ===========================================================================
-- Eski ürün ve kategori adresleri
-- ===========================================================================

create function tests.resolve(p_kind text, p_slug text) returns text language sql as
$$ select tests.run_as(null, format('select public.shop_resolve(%L, %L)', p_kind, p_slug)) $$;

insert into public.categories (name, slug) values ('Deneme Kat', 'deneme-kat');
insert into public.products (name, slug, description, product_type, audience, material, gender, vat_bps, status)
select 'Deneme', 'deneme-eski', 'Açıklama', 'clothing', 'baby', 'Pamuk', 'unisex', 1000, 'draft';

select is(tests.resolve('product', 'deneme-eski'), null, 'taslak ürün görünmez');
update public.products set status = 'published' where slug = 'deneme-eski';
select is(tests.resolve('product', 'deneme-eski'), 'deneme-eski', 'yayındaki ürün kendi adresinde');
update public.products set slug = 'deneme-yeni' where slug = 'deneme-eski';
select is(tests.resolve('product', 'deneme-eski'), 'deneme-yeni', 'eski adres yeni adrese gider');
update public.products set slug = 'deneme-son' where slug = 'deneme-yeni';
select is(tests.resolve('product', 'deneme-eski'), 'deneme-son', 'iki kez değişse de en yeni adrese gider');
select is(tests.resolve('product', 'deneme-yeni'), 'deneme-son', 'aradaki adres de gider');
select is(tests.resolve('product', 'yok-boyle-urun'), null, 'olmayan adres');
update public.products set status = 'draft' where slug = 'deneme-son';
select is(tests.resolve('product', 'deneme-eski'), null, 'yayından kalkan ürünün eski adresi de görünmez');
update public.products set status = 'published' where slug = 'deneme-son';

-- Eski adres başka ürüne verilirse o ürün açılır.
insert into public.products (name, slug, description, product_type, audience, material, gender, vat_bps, status)
select 'Başka', 'baska', 'Açıklama', 'clothing', 'baby', 'Pamuk', 'unisex', 1000, 'published';
update public.products set slug = 'deneme-eski' where slug = 'baska';
select is(tests.resolve('product', 'deneme-eski'), 'deneme-eski', 'adresi alan ürün açılır');
select is((select count(*) from public.slug_redirects where kind = 'product' and old_slug = 'deneme-eski'), 0::bigint,
  'eski yönlendirme silinir');
select is(tests.resolve('product', 'baska'), 'deneme-eski', 'ikinci ürünün eski adresi de çalışır');

select is(tests.resolve('category', 'deneme-kat'), 'deneme-kat', 'görünen kategori');
update public.categories set slug = 'deneme-kat-2' where slug = 'deneme-kat';
select is(tests.resolve('category', 'deneme-kat'), 'deneme-kat-2', 'kategorinin eski adresi yeni adrese gider');
update public.categories set is_active = false where slug = 'deneme-kat-2';
select is(tests.resolve('category', 'deneme-kat'), null, 'pasif kategori görünmez');
select is(tests.resolve('product', 'deneme-kat-2'), null, 'tür karışmaz');
select is(tests.resolve('baska', 'deneme-son'), null, 'bilinmeyen tür');

select is(tests.run_as(null, $$ select count(*) from public.slug_redirects $$) like 'HATA 42501%', true,
  'ziyaretçi yönlendirme tablosunu okuyamaz');

select * from finish();
rollback;
