-- Aşama 13: yayın hazırlığı.
-- İstek sınırı, istemci IP'si ve saklama süresi, hesap silme, eski ürün/kategori adresleri.

-- ---------------------------------------------------------------------------
-- İstemci IP'si
-- ---------------------------------------------------------------------------

-- Next sunucusu, güvendiği IP'yi "x-client-ip" başlığıyla gönderir (src/lib/client-ip.ts).
-- Doğrudan veritabanı API'sini çağıran kişi kendi kaydına başka IP yazabilir; IP bu yüzden
-- yalnızca yardımcı bilgidir, karar için kullanılmaz.
create function private.request_ip()
returns inet
language plpgsql stable set search_path = ''
as $$
declare
  v text;
begin
  v := btrim(current_setting('request.headers', true)::json ->> 'x-client-ip');
  if v is null or v = '' or char_length(v) > 45 or v !~ '^[0-9A-Fa-f:.]+$' then
    return null;
  end if;
  return host(v::inet)::inet;
exception when others then
  return null;
end;
$$;

create function private.fill_request_ip()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  new.ip := coalesce(new.ip, private.request_ip());
  return new;
end;
$$;

create trigger audit_logs_ip before insert on public.audit_logs
for each row execute function private.fill_request_ip();

alter table public.order_legal_acceptances add column ip inet;
create trigger order_acceptances_ip before insert on public.order_legal_acceptances
for each row execute function private.fill_request_ip();

-- Bu iki tablo yalnızca eklenir; tek istisna, saklama süresi dolan IP'nin silinmesidir.
create function private.only_forget_ip()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and old.ip is not null and new.ip is null
     and to_jsonb(new) - 'ip' = to_jsonb(old) - 'ip' then
    return new;
  end if;
  raise exception 'Bu kayıt değiştirilemez ve silinemez.' using errcode = '42501';
end;
$$;

drop trigger audit_logs_append_only on public.audit_logs;
create trigger audit_logs_append_only before update or delete on public.audit_logs
for each row execute function private.only_forget_ip();
drop trigger order_acceptances_append_only on public.order_legal_acceptances;
create trigger order_acceptances_append_only before update or delete on public.order_legal_acceptances
for each row execute function private.only_forget_ip();

insert into public.settings (key, value) values ('ip_days', '90');

create function private.forget_old_ips()
returns void
language sql security definer set search_path = ''
as $$
  update public.audit_logs set ip = null
  where ip is not null and created_at < now() - make_interval(days => private.setting_int('ip_days')::integer);
  update public.order_legal_acceptances set ip = null
  where ip is not null and accepted_at < now() - make_interval(days => private.setting_int('ip_days')::integer);
$$;

select cron.schedule('ip-suresi', '40 3 * * *', 'select private.forget_old_ips()');

-- ---------------------------------------------------------------------------
-- İstek sınırı
-- ---------------------------------------------------------------------------

-- Kısa sürede çok sayıda istek gelirse işlemi durdurmak için sayaç.
-- Kişi bilgisi (IP, e-posta) açık yazılmaz, özeti (sha256) yazılır. Kayıtlar bir günde silinir.
create table public.rate_limits (
  bucket text not null,
  subject text not null,
  window_start timestamptz not null,
  hits integer not null check (hits > 0),
  primary key (bucket, subject, window_start)
);
create index on public.rate_limits (window_start);
alter table public.rate_limits enable row level security;
revoke all on public.rate_limits from public, anon, authenticated, service_role;

-- p_count true: isteği sayar; sınır aşılmadıysa true.
-- p_count false: yalnızca bakar; bir istek daha sayılabilirse true (başarısız giriş gibi
-- yalnızca hatada sayılan işlemler için).
create function public.rate_limit_hit(
  p_bucket text, p_subject text, p_max integer, p_seconds integer, p_count boolean default true
)
returns boolean
language plpgsql security definer set search_path = ''
as $$
declare
  v_subject text;
  v_start timestamptz;
  v_hits integer;
begin
  if p_bucket is null or p_bucket !~ '^[a-z][a-z_]{1,39}$'
     or p_subject is null or p_subject = '' or char_length(p_subject) > 320
     or p_max is null or p_max not between 1 and 100000
     or p_seconds is null or p_seconds not between 1 and 86400 or p_count is null then
    raise exception 'Geçersiz istek.' using errcode = '22023';
  end if;
  v_subject := encode(sha256(convert_to(lower(p_subject), 'UTF8')), 'hex');
  v_start := to_timestamp(floor(extract(epoch from now()) / p_seconds) * p_seconds);
  if p_count then
    insert into public.rate_limits as r (bucket, subject, window_start, hits)
    values (p_bucket, v_subject, v_start, 1)
    on conflict (bucket, subject, window_start) do update set hits = r.hits + 1
    returning r.hits into v_hits;
    return v_hits <= p_max;
  end if;
  select r.hits into v_hits from public.rate_limits r
  where r.bucket = p_bucket and r.subject = v_subject and r.window_start = v_start;
  return coalesce(v_hits, 0) < p_max;
end;
$$;

select cron.schedule('istek-siniri-temizligi', '17 * * * *',
  $$delete from public.rate_limits where window_start < now() - interval '1 day'$$);

-- Misafir siparişi yalnızca Next sunucusundan gelir: sunucu önce IP sınırına bakar, sonra
-- gizli anahtarla çağırır. Böylece sınır, veritabanı API'si doğrudan çağrılarak aşılamaz.
-- Üye siparişi üyenin kendi oturumuyla gelir; ödenmemiş sipariş sınırı (max_unpaid) geçerlidir.
revoke execute on function public.place_order(text, jsonb) from anon;
grant execute on function public.place_order(text, jsonb) to service_role;

-- ---------------------------------------------------------------------------
-- Ayar doğrulaması: ip_days eklendi
-- ---------------------------------------------------------------------------

create or replace function private.valid_setting(p_key text, p jsonb)
returns boolean
language plpgsql stable security definer set search_path = ''
as $$
declare
  t text := p #>> '{}';
  k text := jsonb_typeof(p);
  n bigint := case when k = 'number' and t ~ '^[0-9]{1,12}$' then t::bigint end;
begin
  if p_key in ('test_mode', 'transfer_two_person', 'card_enabled', 'cod_enabled', 'cod_card', 'phone_check', 'pickup_enabled', 'pickup_pay',
      'return_store_pays', 'refund_shipping') then
    return coalesce(k = 'boolean', false);
  elsif p_key in ('shipping_fee', 'free_shipping_from', 'gift_fee', 'cod_fee', 'cod_limit') then
    return coalesce(n between 0 and 100000000, false);
  elsif p_key in ('shipping_vat_bps', 'gift_vat_bps', 'cod_vat_bps') then
    return coalesce(k = 'null' or n between 0 and 10000, false);
  elsif p_key in ('transfer_days', 'pickup_days') then
    return coalesce(n between 1 and 30, false);
  elsif p_key = 'return_days' then
    return coalesce(n between 1 and 365, false);
  elsif p_key = 'card_minutes' then
    return coalesce(n between 5 and 120, false);
  elsif p_key = 'max_unpaid' then
    return coalesce(n between 1 and 20, false);
  elsif p_key = 'link_days' then
    return coalesce(n between 1 and 365, false);
  elsif p_key = 'ip_days' then
    return coalesce(n between 7 and 730, false);
  elsif p_key in ('bank_holder', 'pickup_address') then
    return coalesce(k = 'string' and char_length(t) <= 200, false);
  elsif p_key = 'bank_iban' then
    return coalesce(k = 'string' and (t = '' or private.valid_iban(t)), false);
  elsif p_key = 'holidays' then
    if k is distinct from 'array' then return false; end if;
    return jsonb_array_length(p) <= 60 and not exists (
      select 1 from jsonb_array_elements(p) d
      where jsonb_typeof(d) <> 'string' or (d #>> '{}') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
        or not pg_input_is_valid(d #>> '{}', 'date'));
  end if;
  return false;
end;
$$;

-- ---------------------------------------------------------------------------
-- Hesap silme
-- ---------------------------------------------------------------------------

-- Hesap satırı kalır (siparişler ona bağlı), kişisel bilgiler silinir. Siparişlerdeki ad,
-- e-posta, telefon ve adres yasal saklama süresi boyunca kalır; süre hukukçuyla belirlenecek.
-- Giriş bilgisi (e-posta, şifre) ikinci adımda Supabase Auth'tan silinir (src/modules/account).
alter table public.profiles add column deleted_at timestamptz;

create function public.delete_my_account()
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_user uuid := private.require_session();
begin
  perform 1 from public.profiles where id = v_user for update;
  if exists (
    select 1 from public.user_roles ur join public.roles r on r.id = ur.role_id
    where ur.user_id = v_user and r.key <> 'customer'
  ) then
    raise exception 'Personel hesabı buradan silinemez. Önce rolleriniz kaldırılmalı.' using errcode = '22023';
  end if;
  if exists (
    select 1 from public.orders o
    where o.user_id = v_user and (
      o.order_status not in ('delivered', 'cancelled', 'returned_to_sender')
      or o.payment_status in ('pending', 'review', 'cod_due', 'refund_pending')
      or exists (select 1 from public.cancellation_requests c where c.order_id = o.id and c.status = 'open')
      or exists (select 1 from public.return_requests r where r.order_id = o.id
        and r.status in ('open', 'approved', 'received', 'inspected', 'sending'))
      or exists (select 1 from public.refunds f where f.order_id = o.id
        and f.status in ('requested', 'processing', 'failed')))
  ) then
    raise exception 'Açık siparişiniz, iadeniz veya para iadeniz varken hesabınız silinemez.' using errcode = '22023';
  end if;

  delete from public.carts where user_id = v_user;
  delete from public.favorites where user_id = v_user;
  delete from public.addresses where user_id = v_user;
  delete from public.refund_accounts where order_id in (select id from public.orders where user_id = v_user);
  -- İzin geçmişi kanıt olarak kalır; açık izinler kapatılır.
  insert into public.consents (user_id, kind, granted, source)
  select v_user, c.kind, false, 'account'
  from (select distinct on (kind) kind, granted from public.consents
        where user_id = v_user order by kind, seq desc) c
  where c.granted;
  update public.profiles set full_name = '', phone = null, is_active = false, deleted_at = now()
  where id = v_user;
  perform private.write_audit('account.deleted', 'profile', v_user, null, null);
end;
$$;

-- ---------------------------------------------------------------------------
-- Eski ürün ve kategori adresleri
-- ---------------------------------------------------------------------------

create table public.slug_redirects (
  kind text not null check (kind in ('product', 'category')),
  old_slug text not null,
  target_id uuid not null,
  created_at timestamptz not null default now(),
  primary key (kind, old_slug)
);
create index on public.slug_redirects (target_id);
alter table public.slug_redirects enable row level security;
revoke all on public.slug_redirects from public, anon, authenticated, service_role;

create function private.remember_old_slug()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if new.slug is distinct from old.slug then
    insert into public.slug_redirects (kind, old_slug, target_id)
    values (tg_argv[0], old.slug, old.id)
    on conflict (kind, old_slug) do update set target_id = excluded.target_id, created_at = now();
    -- Adres başka kayda verildiyse eski yönlendirme biter.
    delete from public.slug_redirects where kind = tg_argv[0] and old_slug = new.slug;
  end if;
  return new;
end;
$$;

create trigger products_old_slug after update of slug on public.products
for each row execute function private.remember_old_slug('product');
create trigger categories_old_slug after update of slug on public.categories
for each row execute function private.remember_old_slug('category');

-- Adresin bugünkü karşılığı: aynı adres (açık), yeni adres (taşındı) veya null (yok).
-- Yalnızca mağazada görünen kayıtlar için cevap verir.
create function public.shop_resolve(p_kind text, p_slug text)
returns text
language sql stable security definer set search_path = ''
as $$
  select case p_kind
    when 'product' then coalesce(
      (select p.slug from public.products p where p.slug = p_slug and p.status = 'published'),
      (select p.slug from public.slug_redirects r join public.products p on p.id = r.target_id
       where r.kind = 'product' and r.old_slug = p_slug and p.status = 'published'))
    when 'category' then coalesce(
      (select t.slug from private.shop_category_tree() t where t.slug = p_slug),
      (select t.slug from public.slug_redirects r join private.shop_category_tree() t on t.id = r.target_id
       where r.kind = 'category' and r.old_slug = p_slug))
  end
$$;

-- ---------------------------------------------------------------------------
-- Erişim izinleri
-- ---------------------------------------------------------------------------

revoke all on function
  private.request_ip(), private.fill_request_ip(), private.only_forget_ip(), private.forget_old_ips(),
  private.remember_old_slug(),
  public.rate_limit_hit(text, text, integer, integer, boolean),
  public.delete_my_account(),
  public.shop_resolve(text, text)
from public, anon, authenticated, service_role;
grant execute on function public.rate_limit_hit(text, text, integer, integer, boolean) to service_role;
grant execute on function public.delete_my_account() to authenticated;
grant execute on function public.shop_resolve(text, text) to anon, authenticated;
