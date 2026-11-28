-- Aşama 11: iptal talebi, ürün iadesi, değişim ve para iadesi.

-- Süre ve oranlar mevzuata bağlıdır; hukukçu kesinleştirene kadar deneme değeridir.
insert into public.settings (key, value) values
  ('return_days', '14'), ('return_store_pays', 'true'), ('refund_shipping', 'true');

alter table public.orders add column delivered_at timestamptz;

-- ---------------------------------------------------------------------------
-- Tablolar
-- ---------------------------------------------------------------------------

create table public.cancellation_requests (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders (id) on delete restrict,
  reason text not null check (char_length(reason) between 1 and 500 and reason = btrim(reason)),
  status text not null default 'open' check (status in ('open', 'approved', 'rejected', 'closed')),
  decided_by uuid references public.profiles (id) on delete restrict,
  decision_note text check (char_length(decision_note) <= 500),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((status in ('approved', 'rejected')) = (decided_by is not null))
);
create unique index cancellation_requests_one_open on public.cancellation_requests (order_id) where status = 'open';
create index on public.cancellation_requests (order_id);
create index on public.cancellation_requests (decided_by);
create trigger cancellation_requests_touch before update on public.cancellation_requests
for each row execute function private.touch_updated_at();

create table public.return_requests (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders (id) on delete restrict,
  -- Paketin üstüne yazılan iade kodu.
  code text not null unique check (code ~ '^IA[2-9A-HJ-NP-Z]{10}$'),
  kind text not null check (kind in ('return', 'exchange', 'undelivered')),
  reason text not null check (reason in ('unwanted', 'size', 'damaged', 'wrong', 'other', 'undelivered')),
  note text check (char_length(note) <= 500),
  status text not null default 'open' check (status in
    ('open', 'approved', 'rejected', 'cancelled', 'received', 'inspected', 'sending', 'done')),
  -- Onayda belirlenir; sonra değişen ayar eski talebi etkilemez.
  store_pays boolean,
  opened_by uuid references public.profiles (id) on delete restrict,
  decided_by uuid references public.profiles (id) on delete restrict,
  decision_note text check (char_length(decision_note) <= 500),
  received_by uuid references public.profiles (id) on delete restrict,
  inspected_by uuid references public.profiles (id) on delete restrict,
  received_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((kind = 'undelivered') = (reason = 'undelivered')),
  check (kind = 'exchange' or status not in ('sending', 'done'))
);
create unique index return_requests_one_open on public.return_requests (order_id)
where status in ('open', 'approved', 'received', 'sending');
create index on public.return_requests (order_id);
create index on public.return_requests (status, created_at);
create index on public.return_requests (opened_by);
create index on public.return_requests (decided_by);
create index on public.return_requests (received_by);
create index on public.return_requests (inspected_by);
create trigger return_requests_touch before update on public.return_requests
for each row execute function private.touch_updated_at();

create table public.return_items (
  request_id uuid not null references public.return_requests (id) on delete restrict,
  order_item_id uuid not null references public.order_items (id) on delete restrict,
  -- Müşterinin elindeki varyant; değişimden sonra sipariş satırından farklı olabilir.
  variant_id uuid not null references public.product_variants (id) on delete restrict,
  quantity integer not null check (quantity between 1 and 10),
  new_variant_id uuid references public.product_variants (id) on delete restrict,
  new_state text check (new_state in ('active', 'consumed', 'released')),
  sellable_qty integer check (sellable_qty >= 0),
  damaged_qty integer check (damaged_qty >= 0),
  disputed_qty integer check (disputed_qty >= 0),
  primary key (request_id, order_item_id, variant_id),
  check (new_variant_id <> variant_id),
  check (new_state is null or new_variant_id is not null),
  check (num_nulls(sellable_qty, damaged_qty, disputed_qty) in (0, 3)),
  check (sellable_qty is null or sellable_qty + damaged_qty + disputed_qty = quantity)
);
create index on public.return_items (order_item_id);
create index on public.return_items (variant_id);
create index on public.return_items (new_variant_id);

-- IBAN yalnızca iade için istenir; iade bitince silinir.
create table public.refund_accounts (
  order_id uuid primary key references public.orders (id) on delete restrict,
  holder text not null check (char_length(holder) between 2 and 100 and holder = btrim(holder)),
  iban text not null check (private.valid_iban(iban)),
  updated_at timestamptz not null default now()
);

create table public.refunds (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders (id) on delete restrict,
  return_request_id uuid references public.return_requests (id) on delete restrict,
  attempt_id uuid references public.payment_attempts (id) on delete restrict,
  method text not null check (method in ('card', 'bank', 'cash', 'pos')),
  amount bigint not null check (amount > 0),
  status text not null default 'requested' check (status in ('requested', 'processing', 'done', 'failed', 'cancelled')),
  -- Banka işlem numarası, fiş numarası veya sağlayıcının numarası.
  reference text check (char_length(reference) between 1 and 200),
  error_code text check (char_length(error_code) <= 50),
  -- Sağlayıcıya son gönderilme ve son sorgulanma zamanı.
  sent_at timestamptz,
  checked_at timestamptz,
  requested_by uuid not null references public.profiles (id) on delete restrict,
  approved_by uuid references public.profiles (id) on delete restrict,
  done_at timestamptz,
  idempotency_key uuid not null unique,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((method = 'card') = (attempt_id is not null)),
  check ((status = 'done') = (done_at is not null)),
  check (status in ('requested', 'cancelled') or approved_by is not null),
  check (status <> 'done' or reference is not null)
);
create index on public.refunds (order_id);
create index on public.refunds (return_request_id);
create index on public.refunds (attempt_id);
create index on public.refunds (requested_by);
create index on public.refunds (approved_by);
create index on public.refunds (created_at) where status = 'processing' and method = 'card';
-- Aynı banka işlemi iki iadeye yazılamaz.
create unique index refunds_bank_reference on public.refunds (reference) where method = 'bank';
create trigger refunds_touch before update on public.refunds
for each row execute function private.touch_updated_at();

create table public.refund_events (
  id uuid primary key default gen_random_uuid(),
  seq bigint generated always as identity,
  refund_id uuid not null references public.refunds (id) on delete restrict,
  from_status text,
  to_status text not null,
  note text check (char_length(note) <= 500),
  actor_id uuid references public.profiles (id) on delete restrict,
  created_at timestamptz not null default now()
);
create index on public.refund_events (refund_id, seq);
create index on public.refund_events (actor_id);
create trigger refund_events_append_only before update or delete on public.refund_events
for each row execute function private.forbid_change();
create trigger refund_events_no_truncate before truncate on public.refund_events
for each statement execute function private.forbid_change();

-- Değişim gönderisi siparişin ilk gönderisinden ayrıdır.
alter table public.shipments add column return_request_id uuid references public.return_requests (id) on delete restrict;
drop index public.shipments_one_per_order;
create unique index shipments_one_per_order on public.shipments (order_id)
where status <> 'cancelled' and return_request_id is null;
create unique index shipments_one_per_return on public.shipments (return_request_id)
where status in ('created', 'handed_over', 'delivered') and return_request_id is not null;
create index on public.shipments (return_request_id);

alter table public.outbox_jobs drop constraint outbox_jobs_kind_check;
alter table public.outbox_jobs add constraint outbox_jobs_kind_check
check (kind in ('order_placed', 'order_status', 'cancel_rejected', 'return_status', 'refund_done', 'refund_account'));

alter table public.cancellation_requests enable row level security;
alter table public.return_requests enable row level security;
alter table public.return_items enable row level security;
alter table public.refund_accounts enable row level security;
alter table public.refunds enable row level security;
alter table public.refund_events enable row level security;
revoke all on public.cancellation_requests, public.return_requests, public.return_items, public.refund_accounts,
  public.refunds, public.refund_events from public, anon, authenticated, service_role;
revoke all on sequence public.refund_events_seq_seq from public, anon, authenticated, service_role;

update public.orders set delivered_at = updated_at where order_status = 'delivered';

-- ---------------------------------------------------------------------------
-- Hesaplar
-- ---------------------------------------------------------------------------

-- Müşterinin elindeki ürünler: satılan - gelen + değişimle gönderilen.
create function private.held_units(p_order uuid)
returns table (order_item_id uuid, variant_id uuid, quantity bigint)
language sql stable security definer set search_path = ''
as $$
  select u.item, u.variant, sum(u.qty) from (
    select i.id as item, i.variant_id as variant, i.quantity as qty
    from public.order_items i where i.order_id = p_order
    union all
    select r.order_item_id, r.variant_id, -r.quantity
    from public.return_items r join public.return_requests q on q.id = r.request_id
    where q.order_id = p_order and q.status in ('inspected', 'sending', 'done')
    union all
    select r.order_item_id, r.new_variant_id, r.quantity
    from public.return_items r join public.return_requests q on q.id = r.request_id
    where q.order_id = p_order and q.status = 'done'
  ) u group by u.item, u.variant having sum(u.qty) > 0
$$;

-- Bu sipariş için alınan para. Kapıda ödemede müşteri parayı kuryeye teslimde öder.
create function private.paid_total(o public.orders)
returns bigint
language sql stable security definer set search_path = ''
as $$
  select case o.payment_method
    when 'card' then coalesce((select sum(a.paid_amount) from public.payment_attempts a
      join public.payments y on y.id = a.payment_id
      where y.order_id = o.id and a.status in ('paid', 'review', 'refund_due')), 0)
    when 'transfer' then coalesce((select sum(t.amount) from public.bank_transfers t
      join public.payments y on y.id = t.payment_id where y.order_id = o.id and t.confirmed_at is not null), 0)
    when 'store' then coalesce((select sum(y.amount) from public.payments y
      where y.order_id = o.id and y.status = 'paid'), 0)
    when 'cod' then case when o.order_status = 'delivered' then o.total else 0 end
    else 0 end
$$;

-- Reddedilen ve vazgeçilen iade dışındakiler paradan düşülür; bekleyen de yer tutar.
create function private.refundable(o public.orders)
returns bigint
language sql stable security definer set search_path = ''
as $$
  select private.paid_total(o) - coalesce((select sum(f.amount) from public.refunds f
    where f.order_id = o.id and f.status not in ('failed', 'cancelled')), 0)::bigint
$$;

create function private.attempt_refundable(p_attempt uuid)
returns bigint
language sql stable security definer set search_path = ''
as $$
  select coalesce(a.paid_amount, 0) - coalesce((select sum(f.amount) from public.refunds f
    where f.attempt_id = a.id and f.status not in ('failed', 'cancelled')), 0)::bigint
  from public.payment_attempts a where a.id = p_attempt
$$;

-- Siparişte müşteride ürün kalmadı mı?
create function private.all_returned(p_order uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select not exists (select 1 from private.held_units(p_order))
    and not exists (select 1 from public.return_requests q where q.order_id = p_order and q.status = 'sending')
$$;

-- Bir ürün iadesi için ödenebilecek en çok para: gelen ürünler; sipariş tümüyle döndüyse ücretler de.
create function private.return_cap(q public.return_requests)
returns bigint
language sql stable security definer set search_path = ''
as $$
  select case when q.status <> 'inspected' then 0 else coalesce((
      select sum(i.unit_price * r.quantity) from public.return_items r
      join public.order_items i on i.id = r.order_item_id where r.request_id = q.id), 0)
    + coalesce((select o.shipping_fee + o.gift_fee + o.cod_fee from public.orders o
      where o.id = q.order_id and private.all_returned(o.id)
        -- Ücretler yalnızca son gelen iadeye eklenir.
        and not exists (select 1 from public.return_requests x where x.order_id = o.id
          and x.status = 'inspected' and (x.received_at, x.id) > (q.received_at, q.id))), 0)
    - coalesce((select sum(f.amount) from public.refunds f
      where f.return_request_id = q.id and f.status not in ('failed', 'cancelled')), 0) end::bigint
$$;

-- Önerilen tutar: tartışmalı ürün ve ayara göre kargo dışındaki ücretler girmez.
create function private.return_quote(q public.return_requests)
returns bigint
language sql stable security definer set search_path = ''
as $$
  select greatest(0, least(private.return_cap(q), private.refundable(o), coalesce((
      select sum(i.unit_price * (r.sellable_qty + r.damaged_qty)) from public.return_items r
      join public.order_items i on i.id = r.order_item_id where r.request_id = q.id), 0)
    + case when private.setting_on('refund_shipping') and private.all_returned(o.id)
        and not exists (select 1 from public.return_requests x where x.order_id = o.id
          and x.status = 'inspected' and (x.received_at, x.id) > (q.received_at, q.id))
      then o.shipping_fee else 0 end
    - coalesce((select sum(f.amount) from public.refunds f
      where f.return_request_id = q.id and f.status not in ('failed', 'cancelled')), 0)))::bigint
  from public.orders o where o.id = q.order_id
$$;

-- ---------------------------------------------------------------------------
-- İptal talebi
-- ---------------------------------------------------------------------------

create function public.request_cancellation(p_no text, p_token text, p_reason text)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  o public.orders;
  v_id uuid := private.find_order(p_no, p_token);
begin
  if v_id is null then
    raise exception 'Sipariş bulunamadı.' using errcode = 'P0002';
  end if;
  o := private.lock_order(v_id);
  if o.order_status not in ('approved', 'preparing', 'ready_for_pickup') then
    raise exception 'Bu sipariş için iptal talebi açılamaz.' using errcode = '22023';
  end if;
  if nullif(btrim(p_reason), '') is null or char_length(btrim(p_reason)) > 500 then
    raise exception 'Nedeni 1 ile 500 karakter arasında yazın.' using errcode = '22023';
  end if;
  if (select count(*) from public.cancellation_requests where order_id = o.id and status <> 'open') >= 3 then
    raise exception 'İptal talebiniz daha önce yanıtlandı. Bizimle iletişime geçin.' using errcode = '22023';
  end if;
  -- Çift tıklama ikinci talep açmaz.
  insert into public.cancellation_requests (order_id, reason) values (o.id, btrim(p_reason))
  on conflict do nothing;
end;
$$;

create function public.decide_cancellation(p_request uuid, p_approve boolean, p_note text default null)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  c public.cancellation_requests;
  o public.orders;
begin
  perform private.require_permission('orders.cancel');
  if p_approve is null or char_length(btrim(p_note)) > 500
     or (not p_approve and nullif(btrim(p_note), '') is null) then
    raise exception 'Red nedenini yazın.' using errcode = '22023';
  end if;
  select * into c from public.cancellation_requests where id = p_request;
  if not found then
    raise exception 'Talep bulunamadı.' using errcode = 'P0002';
  end if;
  o := private.lock_order(c.order_id);
  select * into c from public.cancellation_requests where id = p_request for update;
  if c.status = (case when p_approve then 'approved' else 'rejected' end) then return; end if;
  if c.status <> 'open' then
    raise exception 'Bu talep daha önce kapandı.' using errcode = '22023';
  end if;
  update public.cancellation_requests set status = case when p_approve then 'approved' else 'rejected' end,
    decided_by = (select auth.uid()), decision_note = nullif(btrim(p_note), '') where id = c.id;
  if p_approve then
    perform private.set_note('Müşterinin iptal talebi: ' || left(c.reason, 450));
    perform private.cancel_locked(o, 'customer');
  else
    insert into public.outbox_jobs (kind, payload, dedupe_key)
    values ('cancel_rejected', jsonb_build_object('order_id', o.id), 'cancel_rejected:' || c.id);
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- Ürün iadesi ve değişim: açma
-- ---------------------------------------------------------------------------

create function private.queue_return(p_request uuid)
returns void
language sql security definer set search_path = ''
as $$
  insert into public.outbox_jobs (kind, payload, dedupe_key)
  select 'return_status', jsonb_build_object('order_id', q.order_id, 'request_id', q.id, 'status', q.status),
    q.id || ':' || q.status || ':' || gen_random_uuid()
  from public.return_requests q where q.id = p_request and q.kind <> 'undelivered'
$$;

-- Değişim: aynı ürünün satışta olan, aynı fiyatlı, stoğu yeten başka varyantı.
create function private.exchange_choices(p_variant uuid, p_quantity integer)
returns setof uuid
language sql stable security definer set search_path = ''
as $$
  select n.id from public.product_variants v
  join public.product_variants n on n.product_id = v.product_id and n.id <> v.id and n.price = v.price and n.is_active
  join public.products p on p.id = v.product_id and p.status = 'published'
  join public.inventory i on i.variant_id = n.id and i.on_hand - i.reserved >= p_quantity
  where v.id = p_variant
$$;

-- Bekleyen para iadesi kalmadıysa müşterinin IBAN'ı silinir.
create function private.drop_account(p_order uuid)
returns void
language sql security definer set search_path = ''
as $$
  delete from public.refund_accounts a using public.orders o
  where a.order_id = p_order and o.id = p_order and not private.needs_refund(o)
$$;

create function private.count_returned(p_request uuid)
returns void
language sql security definer set search_path = ''
as $$
  update public.order_items i set returned_qty = returned_qty + x.qty
  from (select order_item_id, sum(quantity)::integer as qty from public.return_items
    where request_id = p_request group by 1) x
  where i.id = x.order_item_id
$$;

-- Sipariş kilitliyken talebi yazar. p: {kind, reason, note, items: [{item, variant, quantity, new_variant}]}
create function private.open_return(o public.orders, p jsonb)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_kind text := p ->> 'kind';
  v_reason text := p ->> 'reason';
  v_id uuid;
  r record;
begin
  if o.order_status <> 'delivered' then
    raise exception 'Yalnızca teslim edilen siparişte iade açılabilir.' using errcode = '22023';
  end if;
  if v_kind is null or v_kind not in ('return', 'exchange')
     or v_reason is null or v_reason not in ('unwanted', 'size', 'damaged', 'wrong', 'other')
     or char_length(btrim(p ->> 'note')) > 500
     or (v_reason = 'other' and nullif(btrim(p ->> 'note'), '') is null) then
    raise exception 'İade nedenini seçin; "Diğer" için açıklama yazın.' using errcode = '22023';
  end if;
  if jsonb_typeof(p -> 'items') is distinct from 'array' or jsonb_array_length(p -> 'items') not between 1 and 50 then
    raise exception 'En az bir ürün seçin.' using errcode = '22023';
  end if;
  if exists (select 1 from public.return_requests q where q.order_id = o.id
     and q.status in ('open', 'approved', 'received', 'sending')) then
    raise exception 'Bu sipariş için devam eden bir talep var.' using errcode = '22023';
  end if;

  insert into public.return_requests (order_id, code, kind, reason, note, opened_by)
  values (o.id, 'IA' || substr(private.new_order_no(), 3), v_kind, v_reason, nullif(btrim(p ->> 'note'), ''), (select auth.uid()))
  returning id into v_id;
  for r in
    select x ->> 'item' as item, x ->> 'variant' as variant, x ->> 'quantity' as qty, x ->> 'new_variant' as nv
    from jsonb_array_elements(p -> 'items') x
  loop
    if not pg_input_is_valid(coalesce(r.item, ''), 'uuid') or not pg_input_is_valid(coalesce(r.variant, ''), 'uuid')
       or coalesce(r.qty, '') !~ '^[1-9][0-9]?$' or (r.nv is not null and not pg_input_is_valid(r.nv, 'uuid'))
       or (v_kind = 'exchange') <> (r.nv is not null) then
      raise exception 'Ürün seçimi geçersiz.' using errcode = '22023';
    end if;
    if not exists (select 1 from private.held_units(o.id) h where h.order_item_id = r.item::uuid
       and h.variant_id = r.variant::uuid and h.quantity >= r.qty::integer) then
      raise exception 'Seçilen adet, iade edilebilecek adedi aşıyor.' using errcode = '22023';
    end if;
    if r.nv is not null and r.nv::uuid not in (
       select * from private.exchange_choices(r.variant::uuid, r.qty::integer)) then
      raise exception 'Seçilen beden veya renk değişim için uygun değil. İade açıp yeni sipariş verebilirsiniz.' using errcode = '22023';
    end if;
    begin
      insert into public.return_items (request_id, order_item_id, variant_id, quantity, new_variant_id)
      values (v_id, r.item::uuid, r.variant::uuid, r.qty::integer, r.nv::uuid);
    exception when unique_violation then
      raise exception 'Aynı ürün iki kez seçildi.' using errcode = '22023';
    end;
  end loop;
  perform private.queue_return(v_id);
  return v_id;
end;
$$;

create function public.open_my_return(p_no text, p_token text, p jsonb)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  o public.orders;
  v_id uuid := private.find_order(p_no, p_token);
begin
  if v_id is null then
    raise exception 'Sipariş bulunamadı.' using errcode = 'P0002';
  end if;
  o := private.lock_order(v_id);
  if o.order_status = 'delivered'
     and o.delivered_at + make_interval(days => private.setting_int('return_days')::integer) < now() then
    raise exception 'İade süresi doldu. Bizimle iletişime geçin.' using errcode = '22023';
  end if;
  if (select count(*) from public.return_requests where order_id = o.id) >= 20 then
    raise exception 'Çok fazla talep açıldı. Bizimle iletişime geçin.' using errcode = '22023';
  end if;
  return private.open_return(o, p);
end;
$$;

-- Personel, süre dolsa da müşteri adına açabilir.
create function public.open_return(p_order uuid, p jsonb)
returns uuid
language plpgsql security definer set search_path = ''
as $$
begin
  perform private.require_permission('returns.open');
  return private.open_return(private.lock_order(p_order), p);
end;
$$;

-- Talebi siparişiyle birlikte, her zaman önce siparişi kilitleyerek okur.
create function private.lock_return(p_request uuid)
returns public.return_requests
language plpgsql security definer set search_path = ''
as $$
declare
  q public.return_requests;
begin
  select * into q from public.return_requests where id = p_request;
  if not found then
    raise exception 'Talep bulunamadı.' using errcode = 'P0002';
  end if;
  perform private.lock_order(q.order_id);
  select * into q from public.return_requests where id = p_request for update;
  return q;
end;
$$;

-- Değişim için ayrılan stoğu bırakır veya satar. Stok satırları her zaman aynı sırayla kilitlenir.
create function private.close_exchange(q public.return_requests, p_send boolean)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  r record;
  v public.inventory;
begin
  for r in select new_variant_id as variant, sum(quantity)::integer as qty from public.return_items
    where request_id = q.id and new_state = 'active' group by 1 order by 1
  loop
    perform private.lock_inventory(r.variant);
    update public.inventory set reserved = reserved - r.qty where variant_id = r.variant returning * into v;
    if p_send then
      perform private.apply_stock(v, -r.qty, 'sale', null, gen_random_uuid(), null, q.order_id);
    end if;
  end loop;
  update public.return_items set new_state = case when p_send then 'consumed' else 'released' end
  where request_id = q.id and new_state = 'active';
end;
$$;

create function private.cancel_return(q public.return_requests)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if q.status = 'cancelled' then return; end if;
  if q.status not in ('open', 'approved') then
    raise exception 'Bu talepten artık vazgeçilemez.' using errcode = '22023';
  end if;
  perform private.close_exchange(q, false);
  update public.return_requests set status = 'cancelled' where id = q.id;
  perform private.drop_account(q.order_id);
  perform private.queue_return(q.id);
end;
$$;

create function public.cancel_my_return(p_no text, p_token text, p_request uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  q public.return_requests;
  v_order uuid := private.find_order(p_no, p_token);
begin
  if v_order is null or not exists (
     select 1 from public.return_requests x where x.id = p_request and x.order_id = v_order and x.kind <> 'undelivered') then
    raise exception 'Talep bulunamadı.' using errcode = 'P0002';
  end if;
  q := private.lock_return(p_request);
  perform private.cancel_return(q);
end;
$$;

-- Paket hiç gelmezse personel kapatır.
create function public.cancel_return(p_request uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  perform private.require_permission('returns.decide');
  perform private.cancel_return(private.lock_return(p_request));
end;
$$;

create function public.decide_return(p_request uuid, p_approve boolean, p_note text default null)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  q public.return_requests;
  r record;
  v public.inventory;
begin
  perform private.require_permission('returns.decide');
  if p_approve is null or char_length(btrim(p_note)) > 500
     or (not p_approve and nullif(btrim(p_note), '') is null) then
    raise exception 'Red nedenini yazın.' using errcode = '22023';
  end if;
  q := private.lock_return(p_request);
  if q.status = (case when p_approve then 'approved' else 'rejected' end) then return; end if;
  if q.status <> 'open' then
    raise exception 'Bu talep daha önce kapandı.' using errcode = '22023';
  end if;
  if p_approve then
    for r in select new_variant_id as variant, sum(quantity)::integer as qty from public.return_items
      where request_id = q.id and new_variant_id is not null group by 1 order by 1
    loop
      v := private.lock_inventory(r.variant);
      if v.on_hand - v.reserved < r.qty then
        raise exception 'Değişim ürününün stoğu kalmadı. Talebi reddedip iade önerin.' using errcode = '22023';
      end if;
      update public.inventory set reserved = reserved + r.qty where variant_id = r.variant;
    end loop;
    update public.return_items set new_state = 'active' where request_id = q.id and new_variant_id is not null;
  else
    perform private.drop_account(q.order_id);
  end if;
  update public.return_requests set status = case when p_approve then 'approved' else 'rejected' end,
    store_pays = case when p_approve then q.reason in ('damaged', 'wrong') or private.setting_on('return_store_pays') end,
    decided_by = (select auth.uid()), decision_note = nullif(btrim(p_note), '')
  where id = q.id;
  perform private.queue_return(q.id);
end;
$$;

create function public.receive_return(p_request uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  q public.return_requests;
begin
  perform private.require_permission('returns.receive');
  q := private.lock_return(p_request);
  if q.status = 'received' then return; end if;
  if q.status <> 'approved' then
    raise exception 'Yalnızca onaylanan iade teslim alınabilir.' using errcode = '22023';
  end if;
  update public.return_requests set status = 'received', received_at = clock_timestamp(), received_by = (select auth.uid()) where id = q.id;
  perform private.queue_return(q.id);
end;
$$;

-- p_items: [{item, variant, sellable, damaged, disputed}]; bütün satırlar yazılır. Yalnızca satılabilir stoğa girer.
create function public.inspect_return(p_request uuid, p_items jsonb, p_send boolean)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  q public.return_requests;
  r record;
  v_count integer;
begin
  perform private.require_permission('returns.receive');
  q := private.lock_return(p_request);
  if q.status <> 'received' then
    raise exception 'Bu iade kontrol beklemiyor.' using errcode = '22023';
  end if;
  if p_send is null or (p_send and q.kind <> 'exchange') or jsonb_typeof(p_items) is distinct from 'array' then
    raise exception 'Kontrol sonucu geçersiz.' using errcode = '22023';
  end if;
  if exists (select 1 from jsonb_array_elements(p_items) x where
      not pg_input_is_valid(coalesce(x ->> 'item', ''), 'uuid') or not pg_input_is_valid(coalesce(x ->> 'variant', ''), 'uuid')
      or coalesce(x ->> 'sellable', '') !~ '^[0-9]{1,2}$' or coalesce(x ->> 'damaged', '') !~ '^[0-9]{1,2}$'
      or coalesce(x ->> 'disputed', '') !~ '^[0-9]{1,2}$') then
    raise exception 'Kontrol sonucu geçersiz.' using errcode = '22023';
  end if;
  update public.return_items i set sellable_qty = (x ->> 'sellable')::integer, damaged_qty = (x ->> 'damaged')::integer,
    disputed_qty = (x ->> 'disputed')::integer
  from jsonb_array_elements(p_items) x
  where i.request_id = q.id and i.order_item_id = (x ->> 'item')::uuid and i.variant_id = (x ->> 'variant')::uuid
    and i.quantity = (x ->> 'sellable')::integer + (x ->> 'damaged')::integer + (x ->> 'disputed')::integer;
  get diagnostics v_count = row_count;
  if v_count <> jsonb_array_length(p_items)
     or exists (select 1 from public.return_items where request_id = q.id and sellable_qty is null) then
    raise exception 'Her ürünün kontrol edilen adedi, iade adedine eşit olmalı.' using errcode = '22023';
  end if;
  if p_send and exists (select 1 from public.return_items where request_id = q.id and disputed_qty > 0) then
    raise exception 'Tartışmalı ürün varken değişim gönderilemez.' using errcode = '22023';
  end if;

  -- Gelen ve gönderilecek varyantlar tek sırada kilitlenir.
  perform 1 from public.inventory where variant_id in (select variant_id from public.return_items where request_id = q.id
    union select new_variant_id from public.return_items where request_id = q.id) order by variant_id for update;
  for r in select variant_id, sum(sellable_qty)::integer as qty from public.return_items
    where request_id = q.id group by 1 having sum(sellable_qty) > 0 order by 1
  loop
    perform private.apply_stock(private.lock_inventory(r.variant_id), r.qty, 'return', null, gen_random_uuid(), null, q.order_id);
  end loop;
  perform private.close_exchange(q, p_send);
  update public.return_requests set status = case when p_send then 'sending' else 'inspected' end,
    inspected_by = (select auth.uid()) where id = q.id;
  if not p_send then perform private.count_returned(q.id); end if;
  perform private.queue_return(q.id);
end;
$$;

-- ---------------------------------------------------------------------------
-- Değişim gönderimi
-- ---------------------------------------------------------------------------

create function public.create_exchange_shipment(p_request uuid)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  q public.return_requests;
  o public.orders;
  v_id uuid;
begin
  perform private.require_permission('shipping.write');
  q := private.lock_return(p_request);
  select * into o from public.orders where id = q.order_id;
  if q.status <> 'sending' or o.delivery_method <> 'shipping' then
    raise exception 'Bu talep için gönderi oluşturulamaz.' using errcode = '22023';
  end if;
  select id into v_id from public.shipments where return_request_id = q.id and status in ('created', 'handed_over');
  if found then return v_id; end if;
  insert into public.shipments (order_id, return_request_id, our_ref)
  values (o.id, q.id, o.order_no || '-' || (select count(*) + 1 from public.shipments where order_id = o.id))
  returning id into v_id;
  insert into public.shipment_items (shipment_id, order_item_id, quantity)
  select v_id, order_item_id, sum(quantity) from public.return_items where request_id = q.id group by 1, 2;
  return v_id;
end;
$$;

create function private.finish_exchange(p_request uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  update public.return_requests set status = 'done' where id = p_request and status = 'sending';
  perform private.queue_return(p_request);
end;
$$;

-- Değişim ürünü mağazada elden verilir.
create function public.hand_over_exchange(p_request uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  q public.return_requests;
begin
  perform private.require_permission('shipping.write');
  q := private.lock_return(p_request);
  if q.status = 'done' then return; end if;
  if q.status <> 'sending' or exists (select 1 from public.shipments
     where return_request_id = q.id and status in ('created', 'handed_over')) then
    raise exception 'Değişim ürünü elden verilemez.' using errcode = '22023';
  end if;
  perform private.finish_exchange(q.id);
end;
$$;

-- Değişim tamamlanamadı: ürün bizde, müşteriye para iadesi yapılır.
create function public.exchange_to_refund(p_request uuid, p_restock boolean)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  q public.return_requests;
  r record;
begin
  perform private.require_permission('returns.decide');
  if p_restock is null then
    raise exception 'Geçersiz istek.' using errcode = '22023';
  end if;
  q := private.lock_return(p_request);
  if q.status <> 'sending' or exists (select 1 from public.shipments
     where return_request_id = q.id and status in ('created', 'handed_over')) then
    raise exception 'Bu değişim iadeye çevrilemez.' using errcode = '22023';
  end if;
  if p_restock then
    for r in select new_variant_id as variant, sum(quantity)::integer as qty from public.return_items
      where request_id = q.id group by 1 order by 1
    loop
      perform private.apply_stock(private.lock_inventory(r.variant), r.qty, 'return', null, gen_random_uuid(), null, q.order_id);
    end loop;
  end if;
  update public.return_items set new_state = 'released' where request_id = q.id;
  update public.return_requests set status = 'inspected' where id = q.id;
  perform private.count_returned(q.id);
  perform private.queue_return(q.id);
end;
$$;

-- ---------------------------------------------------------------------------
-- Para iadesi
-- ---------------------------------------------------------------------------

create function private.record_refund()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if tg_op = 'INSERT' or new.status <> old.status then
    insert into public.refund_events (refund_id, from_status, to_status, note, actor_id)
    values (new.id, case when tg_op = 'UPDATE' then old.status end, new.status,
      coalesce(new.reference, new.error_code), (select auth.uid()));
  end if;
  return null;
end;
$$;
create trigger refunds_history after insert or update on public.refunds
for each row execute function private.record_refund();

-- Panelde "para iadesi bekliyor" sayılan sipariş.
create or replace function private.needs_refund(o public.orders)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select o.payment_status = 'refund_pending'
    or exists (select 1 from public.refunds f where f.order_id = o.id and f.status in ('requested', 'processing'))
    or exists (
      select 1 from public.payment_attempts a join public.payments y on y.id = a.payment_id
      where y.order_id = o.id and (a.status = 'refund_due' or (a.status = 'review' and o.order_status <> 'pending_payment'))
        and private.attempt_refundable(a.id) > 0)
    or (o.order_status = 'returned_to_sender' and private.paid_total(o) > 0 and not exists (
      select 1 from public.refunds f where f.order_id = o.id and f.status not in ('failed', 'cancelled')))
    or exists (
      select 1 from public.return_requests q where q.order_id = o.id and q.status = 'inspected' and q.kind <> 'undelivered'
        and private.return_quote(q) > 0 and not exists (select 1 from public.refunds f
          where f.return_request_id = q.id and f.status not in ('failed', 'cancelled')))
$$;

-- Biten iadelere göre siparişin ödeme durumu. Fazladan gelen kart ödemesinin iadesi asıl ödemeyi etkilemez.
create function private.sync_refund(p_order uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  o public.orders;
  v_paid bigint;
  v_done bigint;
begin
  select * into o from public.orders where id = p_order;
  select private.paid_total(o) - case when o.order_status = 'cancelled' then 0 else coalesce((
      select sum(a.paid_amount) from public.payment_attempts a join public.payments y on y.id = a.payment_id
      where y.order_id = o.id and a.status = 'refund_due'), 0) end into v_paid;
  select coalesce(sum(f.amount), 0) into v_done from public.refunds f
  left join public.payment_attempts a on a.id = f.attempt_id
  where f.order_id = o.id and f.status = 'done'
    and (o.order_status = 'cancelled' or a.status is distinct from 'refund_due');
  if v_done = 0 then return; end if;
  perform private.set_note(null);
  update public.orders set payment_status = case when v_done >= v_paid then 'refunded'
    when o.order_status = 'cancelled' then 'refund_pending' else 'partially_refunded' end
  where id = o.id;
end;
$$;

-- Müşteri veya personel, iade için IBAN yazar.
create function private.save_account(o public.orders, p_holder text, p_iban text)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_iban text := upper(regexp_replace(p_iban, '[[:space:]]', '', 'g') collate "C");
begin
  if o.payment_method = 'card' or not (private.needs_refund(o) or exists (select 1 from public.return_requests q
     where q.order_id = o.id and q.kind = 'return' and q.status in ('open', 'approved', 'received'))) then
    raise exception 'Bu sipariş için IBAN gerekmiyor.' using errcode = '22023';
  end if;
  -- Onaylanan iadenin hesabı sonradan değişmez.
  if exists (select 1 from public.refunds f where f.order_id = o.id and f.method = 'bank' and f.status = 'processing') then
    raise exception 'İade işlemde; IBAN değiştirilemez.' using errcode = '22023';
  end if;
  if not coalesce(private.valid_iban(v_iban), false) or p_holder is null or char_length(btrim(p_holder)) not between 2 and 100 then
    raise exception 'Hesap sahibini ve geçerli bir IBAN yazın.' using errcode = '22023';
  end if;
  insert into public.refund_accounts (order_id, holder, iban) values (o.id, btrim(p_holder), v_iban)
  on conflict (order_id) do update set holder = excluded.holder, iban = excluded.iban, updated_at = now();
  -- Hesabı başkası yazdıysa müşterinin haberi olur.
  insert into public.outbox_jobs (kind, payload, dedupe_key)
  values ('refund_account', jsonb_build_object('order_id', o.id), 'refund_account:' || gen_random_uuid());
end;
$$;

create function public.set_my_refund_account(p_no text, p_token text, p_holder text, p_iban text)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_id uuid := private.find_order(p_no, p_token);
begin
  if v_id is null then
    raise exception 'Sipariş bulunamadı.' using errcode = 'P0002';
  end if;
  perform private.save_account(private.lock_order(v_id), p_holder, p_iban);
end;
$$;

create function public.set_refund_account(p_order uuid, p_holder text, p_iban text)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  perform private.require_permission('refunds.request');
  perform private.save_account(private.lock_order(p_order), p_holder, p_iban);
end;
$$;

-- Havaleyi yapacak kişi açık IBAN'ı görür; her görme işlem geçmişine yazılır.
create function public.reveal_refund_account(p_refund uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v jsonb;
begin
  perform private.require_permission('refunds.approve');
  select jsonb_build_object('holder', a.holder, 'iban', a.iban) into v
  from public.refunds f join public.refund_accounts a on a.order_id = f.order_id
  where f.id = p_refund and f.method = 'bank' and f.status = 'processing';
  if v is null then
    raise exception 'Bu iade için görülecek IBAN yok.' using errcode = 'P0002';
  end if;
  perform private.write_audit('refund_account.revealed', 'refunds', p_refund, null, null);
  return v;
end;
$$;

-- Sipariş kilitlidir; bekleyen iadeler de paradan düşer. Böylece iki istek birlikte ödeneni aşamaz.
create function public.request_refund(
  p_order uuid, p_amount bigint, p_method text, p_return uuid, p_attempt uuid, p_key uuid)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  o public.orders;
  f public.refunds;
  q public.return_requests;
  a public.payment_attempts;
begin
  perform private.require_permission('refunds.request');
  if p_key is null or p_amount is null or p_amount not between 1 and 100000000000 then
    raise exception 'Tutarı yazın.' using errcode = '22023';
  end if;
  o := private.lock_order(p_order);
  select * into f from public.refunds where idempotency_key = p_key;
  if found then
    if (f.order_id, f.amount, f.method, f.return_request_id, f.attempt_id, f.requested_by)
       is distinct from (p_order, p_amount, p_method, p_return, p_attempt, (select auth.uid())) then
      raise exception 'Bu istek başka bir işlemde kullanılmış.' using errcode = '22023';
    end if;
    return f.id;
  end if;
  if not coalesce(p_method = any (case o.payment_method when 'card' then array['card']
      when 'store' then array['cash', 'pos', 'bank'] else array['bank'] end), false)
     or (p_method = 'card') <> (p_attempt is not null) then
    raise exception 'Bu sipariş bu yolla iade edilemez.' using errcode = '22023';
  end if;
  if p_attempt is not null then
    select x.* into a from public.payment_attempts x join public.payments y on y.id = x.payment_id
    where x.id = p_attempt and y.order_id = o.id and x.status in ('paid', 'review', 'refund_due');
    if not found then
      raise exception 'Kart ödemesi bulunamadı.' using errcode = 'P0002';
    end if;
    if p_amount > private.attempt_refundable(a.id) then
      raise exception 'İade, bu kart ödemesinden kalan tutarı aşamaz.' using errcode = '22023';
    end if;
  end if;
  if p_return is not null then
    select * into q from public.return_requests where id = p_return and order_id = o.id and status = 'inspected';
    if not found or a.status is not distinct from 'refund_due' then
      raise exception 'Kontrolü biten bir iade seçin.' using errcode = '22023';
    end if;
    if p_amount > private.return_cap(q) then
      raise exception 'İade, gelen ürünlerin tutarını aşamaz.' using errcode = '22023';
    end if;
  elsif not (o.order_status in ('cancelled', 'returned_to_sender')
     or a.status is not distinct from 'refund_due'
     or (a.status is not distinct from 'review' and o.order_status <> 'pending_payment')) then
    raise exception 'Bu sipariş için ürün gelmeden para iadesi yapılamaz.' using errcode = '22023';
  end if;
  if p_amount > private.refundable(o) then
    raise exception 'İade, ödenen tutarı aşamaz.' using errcode = '22023';
  end if;
  insert into public.refunds (order_id, return_request_id, attempt_id, method, amount, requested_by, idempotency_key)
  values (o.id, p_return, p_attempt, p_method, p_amount, (select auth.uid()), p_key) returning * into f;
  return f.id;
end;
$$;

create function private.lock_refund(p_refund uuid)
returns public.refunds
language plpgsql security definer set search_path = ''
as $$
declare
  f public.refunds;
begin
  select * into f from public.refunds where id = p_refund;
  if not found then
    raise exception 'Para iadesi bulunamadı.' using errcode = 'P0002';
  end if;
  perform private.lock_order(f.order_id);
  select * into f from public.refunds where id = p_refund for update;
  return f;
end;
$$;

create function public.approve_refund(p_refund uuid)
returns text
language plpgsql security definer set search_path = ''
as $$
declare
  f public.refunds;
begin
  perform private.require_permission('refunds.approve');
  f := private.lock_refund(p_refund);
  -- Çift tıklama ikinci kez onaylamaz.
  if f.status in ('processing', 'done') then return f.method; end if;
  if f.status <> 'requested' then
    raise exception 'Bu iade daha önce kapandı.' using errcode = '22023';
  end if;
  if f.method = 'bank' and not exists (select 1 from public.refund_accounts where order_id = f.order_id) then
    raise exception 'Önce müşterinin IBAN bilgisi yazılmalı.' using errcode = '22023';
  end if;
  update public.refunds set status = 'processing', approved_by = (select auth.uid()) where id = f.id;
  return f.method;
end;
$$;

create function public.cancel_refund(p_refund uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  f public.refunds;
begin
  perform private.require_permission('refunds.approve');
  f := private.lock_refund(p_refund);
  if f.status = 'cancelled' then return; end if;
  if f.status <> 'requested' then
    raise exception 'Onaylanan iadeden vazgeçilemez.' using errcode = '22023';
  end if;
  update public.refunds set status = 'cancelled' where id = f.id;
  perform private.drop_account(f.order_id);
end;
$$;

create function private.finish_refund(f public.refunds, p_reference text)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  update public.refunds set status = 'done', done_at = now(), reference = p_reference, error_code = null where id = f.id;
  perform private.sync_refund(f.order_id);
  perform private.drop_account(f.order_id);
  insert into public.outbox_jobs (kind, payload, dedupe_key)
  values ('refund_done', jsonb_build_object('order_id', f.order_id, 'refund_id', f.id), 'refund_done:' || f.id);
end;
$$;

-- Elle yapılan havale, nakit veya POS iadesi; p_done false ise para gitmedi.
create function public.record_manual_refund(p_refund uuid, p_done boolean, p_note text)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  f public.refunds;
begin
  perform private.require_permission('refunds.approve');
  if p_done is null or nullif(btrim(p_note), '') is null or char_length(btrim(p_note)) > 50 then
    raise exception 'İşlem numarasını veya nedeni yazın (en çok 50 karakter).' using errcode = '22023';
  end if;
  f := private.lock_refund(p_refund);
  if f.method = 'card' then
    raise exception 'Kart iadesinin sonucunu ödeme kuruluşu bildirir.' using errcode = '22023';
  end if;
  if f.status = 'done' and p_done and f.reference = btrim(p_note) then return; end if;
  if f.status <> 'processing' then
    raise exception 'Bu iade işlemde değil.' using errcode = '22023';
  end if;
  if p_done then
    if f.method = 'bank' and exists (select 1 from public.refunds where method = 'bank' and reference = btrim(p_note)) then
      raise exception 'Bu banka işlemi daha önce kullanılmış.' using errcode = '22023';
    end if;
    perform private.finish_refund(f, btrim(p_note));
  else
    update public.refunds set status = 'failed', error_code = btrim(p_note) where id = f.id;
  end if;
end;
$$;

-- Sağlayıcıya gönderme sırası. send yalnızca ilk kez veya kayıt sağlayıcıda yokken 5 dakika sonra true döner;
-- aynı anda gelen ikinci istek yalnızca durum sorgular.
create function public.claim_card_refund(p_refund uuid, p_missing boolean default false)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  f public.refunds;
  a public.payment_attempts;
  v_send boolean;
begin
  f := private.lock_refund(p_refund);
  if f.method <> 'card' or f.status <> 'processing' then return null; end if;
  select * into a from public.payment_attempts where id = f.attempt_id;
  v_send := f.sent_at is null or (p_missing is true and f.sent_at < now() - interval '5 minutes');
  update public.refunds set sent_at = case when v_send then now() else sent_at end, checked_at = now() where id = f.id;
  return jsonb_build_object('id', f.id, 'amount', f.amount, 'provider', a.provider, 'attempt', a.id, 'ref', a.provider_ref, 'send', v_send);
end;
$$;

-- Sağlayıcının kesin cevabı. Cevap yoksa çağrılmaz; kayıt işlemde kalır.
create function public.record_card_refund(p_refund uuid, p_ok boolean, p_reference text, p_error text)
returns text
language plpgsql security definer set search_path = ''
as $$
declare
  f public.refunds;
begin
  f := private.lock_refund(p_refund);
  if f.method <> 'card' or p_ok is null then
    raise exception 'Geçersiz kart iadesi.' using errcode = '22023';
  end if;
  if f.status <> 'processing' then return f.status; end if;
  if p_ok then
    if nullif(btrim(p_reference), '') is null then
      raise exception 'Geçersiz kart iadesi.' using errcode = '22023';
    end if;
    perform private.finish_refund(f, left(btrim(p_reference), 200));
    return 'done';
  end if;
  update public.refunds set status = 'failed', error_code = left(coalesce(nullif(btrim(p_error), ''), 'declined'), 50) where id = f.id;
  return 'failed';
end;
$$;

-- Cevapsız kalan kart iadeleri.
create function public.stale_card_refunds()
returns setof uuid
language sql stable security definer set search_path = ''
as $$
  select id from public.refunds where method = 'card' and status = 'processing'
    and coalesce(checked_at, created_at) < now() - interval '1 minute'
  order by created_at limit 5
$$;

-- ---------------------------------------------------------------------------
-- Sipariş durumuna bağlı işler
-- ---------------------------------------------------------------------------

create function private.mark_delivered()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if new.order_status = 'delivered' and old.order_status <> 'delivered' then
    new.delivered_at := now();
  end if;
  return new;
end;
$$;
create trigger orders_delivered before update on public.orders
for each row execute function private.mark_delivered();

-- Paket çıkınca veya sipariş iptal olunca açık iptal talebi kapanır. Geri dönen pakete kontrol kaydı açılır.
create function private.follow_order()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_id uuid;
begin
  if new.order_status = old.order_status then return null; end if;
  if new.order_status in ('shipped', 'delivered', 'cancelled', 'returned_to_sender') then
    update public.cancellation_requests set status = 'closed' where order_id = new.id and status = 'open';
  end if;
  if new.order_status = 'returned_to_sender' then
    insert into public.return_requests (order_id, code, kind, reason, status, store_pays)
    values (new.id, 'IA' || substr(private.new_order_no(), 3), 'undelivered', 'undelivered', 'approved', true)
    returning id into v_id;
    insert into public.return_items (request_id, order_item_id, variant_id, quantity)
    select v_id, i.id, i.variant_id, i.quantity from public.order_items i where i.order_id = new.id;
  end if;
  return null;
end;
$$;
create trigger orders_follow after update on public.orders
for each row execute function private.follow_order();

-- ---------------------------------------------------------------------------
-- Okuma
-- ---------------------------------------------------------------------------

create function private.return_lines(p_request uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('item', r.order_item_id, 'variant', r.variant_id, 'name', i.name,
      'color', c.name, 'size', z.name, 'sku', v.sku, 'quantity', r.quantity, 'unit_price', i.unit_price,
      'new_color', nc.name, 'new_size', nz.name, 'new_sku', n.sku,
      'sellable', r.sellable_qty, 'damaged', r.damaged_qty, 'disputed', r.disputed_qty) order by i.name, v.sku), '[]'::jsonb)
  from public.return_items r
  join public.order_items i on i.id = r.order_item_id
  join public.product_variants v on v.id = r.variant_id
  join public.colors c on c.id = v.color_id
  join public.sizes z on z.id = v.size_id
  left join public.product_variants n on n.id = r.new_variant_id
  left join public.colors nc on nc.id = n.color_id
  left join public.sizes nz on nz.id = n.size_id
  where r.request_id = p_request
$$;

-- Müşteride bulunan ürünler ve her biri için değişim seçenekleri.
create function private.held_lines(p_order uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('item', h.order_item_id, 'variant', h.variant_id, 'name', i.name,
      'color', c.name, 'size', z.name, 'quantity', h.quantity, 'unit_price', i.unit_price,
      'choices', coalesce((select jsonb_agg(jsonb_build_object('id', n.id, 'color', nc.name, 'size', nz.name)
          order by nc.name, nz.sort_order, nz.name)
        from private.exchange_choices(h.variant_id, 1) e(id)
        join public.product_variants n on n.id = e.id
        join public.colors nc on nc.id = n.color_id
        join public.sizes nz on nz.id = n.size_id), '[]'::jsonb)) order by i.name, v.sku), '[]'::jsonb)
  from private.held_units(p_order) h
  join public.order_items i on i.id = h.order_item_id
  join public.product_variants v on v.id = h.variant_id
  join public.colors c on c.id = v.color_id
  join public.sizes z on z.id = v.size_id
$$;

-- Siparişin talepleri; müşteriye giden kısım.
create function private.order_returns(p_order uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'code', case when q.status <> 'open' then q.code end,
      'kind', q.kind, 'reason', q.reason, 'note', q.note, 'status', q.status, 'store_pays', q.store_pays,
      'decision_note', q.decision_note, 'created_at', q.created_at,
      -- SKU ve kontrol sonucu müşteriye verilmez.
      'items', (select jsonb_agg(x - 'sku' - 'new_sku' - 'sellable' - 'damaged' - 'disputed')
        from jsonb_array_elements(private.return_lines(q.id)) x),
      'shipment', (select jsonb_build_object('carrier', c.name, 'tracking_no', s.tracking_no,
          'url', private.tracking_url(c.url_template, s.tracking_no))
        from public.shipments s join public.carriers c on c.id = s.carrier_id
        where s.return_request_id = q.id and s.status in ('handed_over', 'delivered')))
      order by q.created_at desc, q.id), '[]'::jsonb)
  from public.return_requests q where q.order_id = p_order and q.kind <> 'undelivered'
$$;

create function private.masked_account(p_order uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object('holder', a.holder, 'iban', 'TR** **** ' || right(a.iban, 4))
  from public.refund_accounts a where a.order_id = p_order
$$;

-- Depo görevlisi de görür; müşteri bilgisi içermez.
create function public.list_returns(p_status text default null, p_query text default null, p_page integer default 1)
returns table (id uuid, code text, kind text, reason text, status text, created_at timestamptz, order_no text, units bigint)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not (private.has_permission('returns.receive') or private.has_permission('returns.open')) then
    raise exception 'Bu işlem için yetkiniz yok.' using errcode = '42501';
  end if;
  return query
  select q.id, q.code, q.kind, q.reason, q.status, q.created_at, o.order_no,
    (select sum(r.quantity) from public.return_items r where r.request_id = q.id)
  from public.return_requests q join public.orders o on o.id = q.order_id
  where (p_status is null or q.status = p_status)
    and (nullif(btrim(p_query), '') is null or q.code = upper(btrim(p_query)) or o.order_no = upper(btrim(p_query)))
  order by q.created_at desc, q.id
  limit 26 offset (least(greatest(coalesce(p_page, 1), 1), 10000) - 1) * 25;
end;
$$;

create function public.return_detail(p_request uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not (private.has_permission('returns.receive') or private.has_permission('returns.open')) then
    raise exception 'Bu işlem için yetkiniz yok.' using errcode = '42501';
  end if;
  return (
    select jsonb_build_object('id', q.id, 'code', q.code, 'kind', q.kind, 'reason', q.reason, 'note', q.note,
      'status', q.status, 'store_pays', q.store_pays, 'decision_note', q.decision_note, 'created_at', q.created_at,
      'received_at', q.received_at, 'order_id', o.id, 'order_no', o.order_no, 'delivery_method', o.delivery_method,
      'opened_by', (select p.full_name from public.profiles p where p.id = q.opened_by and q.opened_by is distinct from o.user_id),
      'decided_by', (select p.full_name from public.profiles p where p.id = q.decided_by),
      'received_by', (select p.full_name from public.profiles p where p.id = q.received_by),
      'inspected_by', (select p.full_name from public.profiles p where p.id = q.inspected_by),
      'items', private.return_lines(q.id),
      'shipment', (select jsonb_build_object('id', s.id, 'our_ref', s.our_ref, 'status', s.status,
          'carrier_id', s.carrier_id, 'carrier', c.name, 'tracking_no', s.tracking_no,
          'url', private.tracking_url(c.url_template, s.tracking_no), 'handed_over_at', s.handed_over_at, 'closed_at', s.closed_at)
        from public.shipments s left join public.carriers c on c.id = s.carrier_id
        where s.return_request_id = q.id and s.status in ('created', 'handed_over', 'delivered')))
    from public.return_requests q join public.orders o on o.id = q.order_id where q.id = p_request);
end;
$$;

-- Panel özeti: bekleyen işler.
create function public.return_summary()
returns table (cancellations bigint, open bigint, incoming bigint, received bigint, sending bigint)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not (private.has_permission('returns.receive') or private.has_permission('returns.open')) then
    raise exception 'Bu işlem için yetkiniz yok.' using errcode = '42501';
  end if;
  return query
  select (select count(*) from public.cancellation_requests c where c.status = 'open'),
    count(*) filter (where q.status = 'open'), count(*) filter (where q.status = 'approved'),
    count(*) filter (where q.status = 'received'), count(*) filter (where q.status = 'sending')
  from public.return_requests q;
end;
$$;

-- Sipariş ayrıntısının iade bölümü.
create function public.order_returns(p_order uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  o public.orders;
begin
  perform private.require_permission('orders.read');
  select * into o from public.orders where id = p_order;
  if not found then return null; end if;
  return jsonb_build_object(
    'cancellations', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'reason', c.reason, 'status', c.status,
        'note', c.decision_note, 'by', p.full_name, 'created_at', c.created_at) order by c.created_at desc, c.id)
      from public.cancellation_requests c left join public.profiles p on p.id = c.decided_by
      where c.order_id = o.id), '[]'::jsonb),
    'returns', coalesce((select jsonb_agg(jsonb_build_object('id', q.id, 'code', q.code, 'kind', q.kind, 'reason', q.reason,
        'status', q.status, 'created_at', q.created_at, 'items', private.return_lines(q.id),
        'quote', private.return_quote(q), 'cap', greatest(0, least(private.return_cap(q), private.refundable(o))))
        order by q.created_at desc, q.id)
      from public.return_requests q where q.order_id = o.id), '[]'::jsonb),
    'refunds', coalesce((select jsonb_agg(jsonb_build_object('id', f.id, 'amount', f.amount, 'method', f.method, 'status', f.status,
        'reference', f.reference, 'error_code', f.error_code, 'code', q.code, 'requested_by', r.full_name,
        'approved_by', a.full_name, 'sent_at', f.sent_at, 'created_at', f.created_at, 'done_at', f.done_at)
        order by f.created_at desc, f.id)
      from public.refunds f join public.profiles r on r.id = f.requested_by
      left join public.profiles a on a.id = f.approved_by
      left join public.return_requests q on q.id = f.return_request_id
      where f.order_id = o.id), '[]'::jsonb),
    'attempts', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'ref', a.provider_ref, 'status', a.status,
        'left', private.attempt_refundable(a.id)) order by a.created_at, a.id)
      from public.payment_attempts a join public.payments y on y.id = a.payment_id
      where y.order_id = o.id and a.status in ('paid', 'review', 'refund_due')), '[]'::jsonb),
    'paid', private.paid_total(o), 'refundable', private.refundable(o), 'account', private.masked_account(o.id),
    'cod_waiting', o.payment_method = 'cod' and o.payment_status = 'cod_due',
    'held', case when o.order_status = 'delivered' then private.held_lines(o.id) else '[]'::jsonb end,
    'can_open', o.order_status = 'delivered' and not private.all_returned(o.id) and not exists (
      select 1 from public.return_requests q where q.order_id = o.id and q.status in ('open', 'approved', 'received', 'sending')),
    'late', coalesce(o.delivered_at + make_interval(days => private.setting_int('return_days')::integer) < now(), false));
end;
$$;

-- ---------------------------------------------------------------------------
-- Önceki fonksiyonlarda iade için değişen satırlar
-- ---------------------------------------------------------------------------

-- İade ayarları.
create or replace function private.valid_setting(p_key text, p jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
$function$;

-- Değişim gönderisi siparişin gönderisi sayılmaz.
create or replace function public.create_shipment(p_order uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  o public.orders;
  v_id uuid;
begin
  perform private.require_permission('shipping.write');
  o := private.lock_order(p_order);
  if o.delivery_method <> 'shipping' or o.order_status <> 'preparing' then
    raise exception 'Bu sipariş için gönderi oluşturulamaz.' using errcode = '22023';
  end if;
  select id into v_id from public.shipments where order_id = o.id and status <> 'cancelled' and return_request_id is null;
  if found then return v_id; end if;

  insert into public.shipments (order_id, our_ref)
  values (o.id, o.order_no || '-' || (select count(*) + 1 from public.shipments where order_id = o.id))
  returning id into v_id;
  insert into public.shipment_items (shipment_id, order_item_id, quantity)
  select v_id, i.id, i.quantity from public.order_items i where i.order_id = o.id;
  update public.orders set shipment_status = 'created' where id = o.id;
  return v_id;
end;
$function$;

-- Değişim gönderisi siparişin durumunu değiştirmez.
create or replace function public.advance_shipment(p_shipment uuid, p_to text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  s public.shipments;
  o public.orders;
begin
  perform private.require_permission('shipping.write');
  if p_to is null or p_to not in ('handed_over', 'delivered', 'returned', 'cancelled') then
    raise exception 'Geçersiz durum.' using errcode = '22023';
  end if;
  s := private.lock_shipment(p_shipment);
  if s.status = p_to then return; end if;
  if s.status <> (case when p_to in ('handed_over', 'cancelled') then 'created' else 'handed_over' end) then
    raise exception 'Gönderi bu duruma geçemez.' using errcode = '22023';
  end if;
  if p_to = 'handed_over' and (s.carrier_id is null or s.tracking_no is null) then
    raise exception 'Önce kargo firmasını ve takip numarasını yazın.' using errcode = '22023';
  end if;
  perform private.set_note(null);
  update public.shipments set status = p_to,
    handed_over_at = case when p_to = 'handed_over' then now() else handed_over_at end,
    closed_at = case when p_to <> 'handed_over' then now() end
  where id = s.id;
  if s.return_request_id is not null then
    if p_to = 'handed_over' then
      insert into public.outbox_jobs (kind, payload, dedupe_key)
      values ('return_status', jsonb_build_object('order_id', s.order_id, 'request_id', s.return_request_id, 'status', 'shipped'),
        'exchange_shipped:' || s.id);
    elsif p_to = 'delivered' then
      perform private.finish_exchange(s.return_request_id);
    end if;
    return;
  end if;
  update public.orders set
    shipment_status = case when p_to = 'cancelled' then 'none' else p_to end,
    order_status = case p_to when 'handed_over' then 'shipped' when 'delivered' then 'delivered'
      when 'returned' then 'returned_to_sender' else order_status end
  where id = s.order_id returning * into o;

  if o.payment_method = 'cod' and p_to = 'delivered' then
    insert into public.cod_settlements (shipment_id, expected) values (s.id, o.total);
  elsif o.payment_method = 'cod' and p_to = 'returned' then
    update public.payments set status = 'cancelled' where order_id = o.id and status = 'pending';
    update public.orders set payment_status = 'cancelled' where id = o.id;
  end if;
end;
$function$;

-- İade edilmiş siparişin ödeme durumu tahsilat kaydıyla değişmez.
create or replace function public.record_cod(p_settlement uuid, p_amount bigint, p_reference text, p_key uuid)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  c public.cod_settlements;
  r public.cod_receipts;
  v_order uuid;
  v_sum bigint;
begin
  perform private.require_permission('cod.reconcile');
  if p_key is null or p_amount is null or p_amount = 0 or abs(p_amount) > 1000000000
     or p_reference is null or char_length(btrim(p_reference)) not between 1 and 100 then
    raise exception 'Tutarı ve açıklamayı yazın.' using errcode = '22023';
  end if;
  select s.order_id into v_order from public.cod_settlements x
  join public.shipments s on s.id = x.shipment_id where x.id = p_settlement;
  if not found then
    raise exception 'Tahsilat kaydı bulunamadı.' using errcode = 'P0002';
  end if;
  perform private.lock_order(v_order);
  select * into c from public.cod_settlements where id = p_settlement for update;
  select * into r from public.cod_receipts where idempotency_key = p_key;
  if found then
    if r.settlement_id <> c.id or r.amount <> p_amount then
      raise exception 'Bu istek daha önce kullanılmış.' using errcode = '22023';
    end if;
    return c.status;
  end if;

  insert into public.cod_receipts (settlement_id, amount, reference, recorded_by, idempotency_key)
  values (c.id, p_amount, btrim(p_reference), (select auth.uid()), p_key);
  select sum(amount) into v_sum from public.cod_receipts where settlement_id = c.id;
  if v_sum < 0 then
    raise exception 'Düzeltme, kayıtlı tutarı aşamaz.' using errcode = '22023';
  end if;
  update public.cod_settlements set status = case when v_sum = 0 then 'pending' when v_sum < expected then 'short'
    when v_sum = expected then 'settled' else 'over' end
  where id = c.id returning * into c;

  perform private.set_note(btrim(p_reference));
  update public.payments set status = case when v_sum >= c.expected then 'paid' else 'pending' end,
    paid_at = case when v_sum >= c.expected then coalesce(paid_at, now()) end
  where order_id = v_order;
  update public.orders set payment_status = case when v_sum >= c.expected then 'cod_collected' else 'cod_due' end
  where id = v_order and payment_status in ('cod_due', 'cod_collected');
  return c.status;
end;
$function$;

-- Müşteri iptal, iade ve para iadesi bilgisini görür.
create or replace function public.get_order(p_no text, p_token text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select jsonb_build_object(
    'order_no', o.order_no, 'created_at', o.created_at, 'delivery_method', o.delivery_method,
    'payment_method', o.payment_method, 'order_status', o.order_status,
    'payment_status', o.payment_status, 'subtotal', o.subtotal, 'shipping_fee', o.shipping_fee,
    'gift_fee', o.gift_fee, 'cod_fee', o.cod_fee, 'total', o.total, 'gift_wrap', o.gift_wrap,
    'payment_due_at', o.payment_due_at,
    'can_cancel', o.order_status in ('pending_payment', 'awaiting_approval'),
    'can_pay', o.payment_method = 'card' and o.order_status = 'pending_payment'
      and o.payment_status in ('pending', 'failed') and o.payment_due_at > now() and private.card_open(),
    'bank', case when o.payment_method = 'transfer' and o.order_status = 'pending_payment' then
      jsonb_build_object('holder', private.setting('bank_holder') #>> '{}', 'iban', private.setting('bank_iban') #>> '{}') end,
    'pickup', case when o.delivery_method = 'pickup' then
      jsonb_build_object('address', private.setting('pickup_address') #>> '{}',
        'until', o.ready_at + make_interval(days => private.setting_int('pickup_days')::integer)) end,
    'address', (select jsonb_build_object('recipient', a.recipient, 'phone', a.phone, 'city', a.city,
        'district', a.district, 'line', a.line, 'postal_code', a.postal_code)
      from public.order_addresses a where a.order_id = o.id and a.kind = 'delivery'),
    'shipment', (select jsonb_build_object('status', s.status, 'carrier', c.name, 'tracking_no', s.tracking_no,
        'url', private.tracking_url(c.url_template, s.tracking_no), 'handed_over_at', s.handed_over_at,
        'closed_at', s.closed_at)
      from public.shipments s join public.carriers c on c.id = s.carrier_id
      where s.order_id = o.id and s.status in ('handed_over', 'delivered', 'returned') and s.return_request_id is null),
    'cancellation', (select jsonb_build_object('status', c.status, 'note', c.decision_note)
      from public.cancellation_requests c where c.order_id = o.id order by c.created_at desc, c.id limit 1),
    'can_request_cancel', o.order_status in ('approved', 'preparing', 'ready_for_pickup') and not exists (
      select 1 from public.cancellation_requests c where c.order_id = o.id and c.status = 'open'),
    'return_until', o.delivered_at + make_interval(days => private.setting_int('return_days')::integer),
    'can_return', o.order_status = 'delivered' and not private.all_returned(o.id)
      and coalesce(o.delivered_at + make_interval(days => private.setting_int('return_days')::integer) >= now(), false)
      and not exists (select 1 from public.return_requests q where q.order_id = o.id
        and q.status in ('open', 'approved', 'received', 'sending')),
    'held', case when o.order_status = 'delivered' then private.held_lines(o.id) else '[]'::jsonb end,
    'returns', private.order_returns(o.id),
    'refunds', coalesce((select jsonb_agg(jsonb_build_object('id', f.id, 'amount', f.amount, 'method', f.method,
        'status', case f.status when 'done' then 'done' else 'pending' end, 'done_at', f.done_at) order by f.created_at, f.id)
      from public.refunds f where f.order_id = o.id and f.status in ('requested', 'processing', 'done')), '[]'::jsonb),
    'account', private.masked_account(o.id),
    'needs_account', o.payment_method in ('transfer', 'cod') and not exists (
      select 1 from public.refunds f where f.order_id = o.id and f.status = 'processing')
      and (private.needs_refund(o) or exists (select 1 from public.return_requests q
        where q.order_id = o.id and q.kind = 'return' and q.status in ('open', 'approved', 'received'))),
    'items', (select jsonb_agg(jsonb_build_object('name', i.name, 'color', i.color, 'size', i.size,
        'unit_price', i.unit_price, 'quantity', i.quantity) order by i.name, i.sku)
      from public.order_items i where i.order_id = o.id))
  from public.orders o where o.id = private.find_order(p_no, p_token)
$function$;

-- Değişim gönderisi ayrı gösterilir.
create or replace function public.order_detail(p_order uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  o public.orders;
begin
  perform private.require_permission('orders.read');
  select * into o from public.orders where id = p_order;
  if not found then return null; end if;
  return jsonb_build_object(
    'id', o.id, 'order_no', o.order_no, 'created_at', o.created_at, 'is_member', o.user_id is not null,
    'contact_name', o.contact_name, 'email', o.email, 'phone', o.phone,
    'delivery_method', o.delivery_method, 'payment_method', o.payment_method,
    'order_status', o.order_status, 'payment_status', o.payment_status,
    'subtotal', o.subtotal, 'shipping_fee', o.shipping_fee, 'gift_fee', o.gift_fee,
    'cod_fee', o.cod_fee, 'total', o.total, 'gift_wrap', o.gift_wrap,
    'phone_verified', o.phone_verified_at is not null, 'payment_due_at', o.payment_due_at,
    'cancel_code', o.cancel_code,
    'pickup_until', o.ready_at + make_interval(days => private.setting_int('pickup_days')::integer),
    'flags', to_jsonb(case when o.order_status = 'awaiting_approval' then private.order_flags(o) else '{}'::text[] end),
    'items', (select jsonb_agg(jsonb_build_object('variant_id', i.variant_id, 'name', i.name, 'sku', i.sku,
        'color', i.color, 'size', i.size, 'unit_price', i.unit_price, 'quantity', i.quantity) order by i.name, i.sku)
      from public.order_items i where i.order_id = o.id),
    'addresses', (select jsonb_object_agg(a.kind, to_jsonb(a) - 'order_id' - 'kind')
      from public.order_addresses a where a.order_id = o.id),
    'collected_as', (select y.collected_as from public.payments y where y.order_id = o.id),
    'transfers', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'amount', t.amount,
        'reference', t.reference, 'matched_at', t.matched_at, 'matched_by', m.full_name,
        'confirmed_at', t.confirmed_at, 'confirmed_by', c.full_name) order by t.matched_at, t.id)
      from public.bank_transfers t join public.payments y on y.id = t.payment_id
      join public.profiles m on m.id = t.matched_by
      left join public.profiles c on c.id = t.confirmed_by
      where y.order_id = o.id), '[]'::jsonb),
    'needs_refund', private.needs_refund(o),
    'attempts', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'amount', a.amount,
        'paid_amount', a.paid_amount, 'installments', a.installments, 'status', a.status,
        'ref', a.provider_ref, 'error_code', a.error_code, 'created_at', a.created_at)
        order by a.created_at, a.id)
      from public.payment_attempts a join public.payments y on y.id = a.payment_id
      where y.order_id = o.id), '[]'::jsonb),
    'shipment', (select jsonb_build_object('id', s.id, 'our_ref', s.our_ref, 'status', s.status,
        'carrier_id', s.carrier_id, 'carrier', c.name, 'tracking_no', s.tracking_no,
        'url', private.tracking_url(c.url_template, s.tracking_no), 'handed_over_at', s.handed_over_at,
        'closed_at', s.closed_at)
      from public.shipments s left join public.carriers c on c.id = s.carrier_id
      where s.order_id = o.id and s.status <> 'cancelled' and s.return_request_id is null),
    'shipment_events', coalesce((select jsonb_agg(jsonb_build_object('seq', e.seq, 'ref', s.our_ref,
        'field', e.field, 'from', e.from_value, 'to', e.to_value, 'actor', p.full_name, 'at', e.created_at) order by e.seq)
      from public.shipment_events e join public.shipments s on s.id = e.shipment_id
      left join public.profiles p on p.id = e.actor_id where s.order_id = o.id), '[]'::jsonb),
    'cod', (select jsonb_build_object('id', x.id, 'expected', x.expected, 'status', x.status,
        'receipts', coalesce((select jsonb_agg(jsonb_build_object('seq', r.seq, 'amount', r.amount,
          'reference', r.reference, 'by', p.full_name, 'at', r.created_at) order by r.seq)
          from public.cod_receipts r join public.profiles p on p.id = r.recorded_by
          where r.settlement_id = x.id), '[]'::jsonb))
      from public.cod_settlements x join public.shipments s on s.id = x.shipment_id where s.order_id = o.id),
    'history', (select jsonb_agg(jsonb_build_object('seq', h.seq, 'field', h.field, 'from', h.from_value,
        'to', h.to_value, 'note', h.note, 'actor', p.full_name, 'at', h.created_at) order by h.seq)
      from public.order_status_history h left join public.profiles p on p.id = h.actor_id
      where h.order_id = o.id));
end;
$function$;

-- İade e-postalarının bilgisi.
create or replace function public.claim_emails()
 RETURNS SETOF jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  j public.outbox_jobs;
  o public.orders;
begin
  for j in
    select * from public.outbox_jobs
    where status = 'pending' and run_after <= now()
    order by run_after, id limit 10 for update skip locked
  loop
    update public.outbox_jobs set attempts = attempts + 1, run_after = now() + interval '5 minutes'
    where id = j.id;
    select * into o from public.orders where id = (j.payload ->> 'order_id')::uuid;
    return next jsonb_build_object('id', j.id, 'kind', j.kind, 'status', j.payload ->> 'status',
      'email', o.email, 'name', o.contact_name, 'order_no', o.order_no, 'total', o.total,
      'payment_method', o.payment_method, 'delivery_method', o.delivery_method,
      'shipment', (select jsonb_build_object('carrier', c.name, 'tracking_no', s.tracking_no,
          'url', private.tracking_url(c.url_template, s.tracking_no))
        from public.shipments s join public.carriers c on c.id = s.carrier_id
        where s.order_id = o.id and s.status = 'handed_over'
          and s.return_request_id is not distinct from (j.payload ->> 'request_id')::uuid),
      'return', (select jsonb_build_object('code', q.code, 'kind', q.kind, 'store_pays', q.store_pays, 'note', q.decision_note)
        from public.return_requests q where q.id = (j.payload ->> 'request_id')::uuid),
      'cancel_note', (select c.decision_note from public.cancellation_requests c
        where j.kind = 'cancel_rejected' and c.order_id = o.id and c.status = 'rejected'
        order by c.updated_at desc, c.id limit 1),
      'refund', (select jsonb_build_object('amount', f.amount, 'method', f.method)
        from public.refunds f where f.id = (j.payload ->> 'refund_id')::uuid),
      'token', case when o.user_id is null then private.new_order_token(o.id) end);
  end loop;
end;
$function$;

-- İptal talebi bekleyen siparişler.
create or replace function public.list_orders(p_status text DEFAULT NULL::text, p_query text DEFAULT NULL::text, p_page integer DEFAULT 1)
 RETURNS TABLE(id uuid, order_no text, created_at timestamp with time zone, contact_name text, order_status text, payment_status text, payment_method text, delivery_method text, total bigint, flags text[], overdue boolean)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  perform private.require_permission('orders.read');
  return query
  select o.id, o.order_no, o.created_at, o.contact_name, o.order_status, o.payment_status,
    o.payment_method, o.delivery_method, o.total,
    case when o.order_status = 'awaiting_approval' then private.order_flags(o) else '{}'::text[] end,
    coalesce(o.order_status = 'ready_for_pickup'
      and o.ready_at + make_interval(days => private.setting_int('pickup_days')::integer) < now(), false)
  from public.orders o
  where (p_status is null or o.order_status = p_status or (p_status = 'refund' and private.needs_refund(o))
      or (p_status = 'cod' and private.cod_open(o.id))
      or (p_status = 'cancel_request' and exists (select 1 from public.cancellation_requests c
        where c.order_id = o.id and c.status = 'open')))
    and (nullif(btrim(p_query), '') is null
      or o.order_no = upper(btrim(p_query)) or o.phone = btrim(p_query) or o.email = lower(btrim(p_query))
      or strpos(private.fold_tr(o.contact_name), private.fold_tr(btrim(p_query))) > 0)
  order by o.created_at desc, o.id
  limit 26 offset (least(greatest(coalesce(p_page, 1), 1), 10000) - 1) * 25;
end;
$function$;

-- İptal edilen siparişin havalesi de onaylanır (iade için); iadesi başlayan sipariş canlanmaz.
create or replace function public.confirm_transfer(p_transfer uuid, p_accept_over boolean default false)
returns text
language plpgsql security definer set search_path = ''
as $$
declare
  o public.orders;
  t public.bank_transfers;
  v_sum bigint;
  v_order uuid;
  v_status text;
  v_refunding boolean;
begin
  perform private.require_permission('transfers.confirm');
  select y.order_id into v_order from public.bank_transfers x
  join public.payments y on y.id = x.payment_id where x.id = p_transfer;
  if v_order is null then
    raise exception 'Havale bulunamadı.' using errcode = 'P0002';
  end if;
  o := private.lock_order(v_order);
  select * into t from public.bank_transfers where id = p_transfer for update;
  if private.setting_on('transfer_two_person') and t.matched_by = (select auth.uid()) then
    raise exception 'Eşleştiren kişi onaylayamaz.' using errcode = '42501';
  end if;
  v_refunding := exists (select 1 from public.refunds where order_id = o.id and status not in ('failed', 'cancelled'));
  if o.order_status not in ('pending_payment', 'cancelled')
     or (o.order_status = 'cancelled' and t.confirmed_at is not null
       and (o.cancel_code is distinct from 'expired' or v_refunding)) then
    -- Aynı onay yeniden geldiyse ikinci kez işlenmez.
    if t.confirmed_at is not null then return o.payment_status; end if;
    raise exception 'Bu siparişin havalesi onaylanamaz.' using errcode = '22023';
  end if;
  if t.confirmed_at is null then
    update public.bank_transfers set confirmed_by = (select auth.uid()), confirmed_at = now() where id = t.id;
  end if;
  select sum(x.amount) into v_sum from public.bank_transfers x
  where x.payment_id = t.payment_id and x.confirmed_at is not null;
  perform private.set_note(null);

  if (v_sum = o.total or (v_sum > o.total and p_accept_over is true))
     and (o.order_status = 'pending_payment'
       or (o.cancel_code = 'expired' and not v_refunding and private.reserve_order(o.id))) then
    update public.payments set status = 'paid', paid_at = now() where id = t.payment_id;
    update public.orders set payment_status = 'paid', order_status = 'awaiting_approval', cancel_code = null
    where id = o.id;
    return 'paid';
  end if;
  v_status := case when o.order_status = 'cancelled' then 'refund_pending' else 'review' end;
  update public.orders set payment_status = v_status where id = o.id;
  return v_status;
end;
$$;

-- ---------------------------------------------------------------------------
-- Yetkiler
-- ---------------------------------------------------------------------------

revoke all on function
  private.held_units(uuid),
  private.paid_total(public.orders),
  private.refundable(public.orders),
  private.attempt_refundable(uuid),
  private.all_returned(uuid),
  private.return_cap(public.return_requests),
  private.return_quote(public.return_requests),
  public.request_cancellation(text, text, text),
  public.decide_cancellation(uuid, boolean, text),
  private.queue_return(uuid),
  private.exchange_choices(uuid, integer),
  private.drop_account(uuid),
  private.count_returned(uuid),
  private.open_return(public.orders, jsonb),
  public.open_my_return(text, text, jsonb),
  public.open_return(uuid, jsonb),
  private.lock_return(uuid),
  private.close_exchange(public.return_requests, boolean),
  private.cancel_return(public.return_requests),
  public.cancel_my_return(text, text, uuid),
  public.cancel_return(uuid),
  public.decide_return(uuid, boolean, text),
  public.receive_return(uuid),
  public.inspect_return(uuid, jsonb, boolean),
  public.create_exchange_shipment(uuid),
  private.finish_exchange(uuid),
  public.hand_over_exchange(uuid),
  public.exchange_to_refund(uuid, boolean),
  private.record_refund(),
  private.sync_refund(uuid),
  private.save_account(public.orders, text, text),
  public.set_my_refund_account(text, text, text, text),
  public.set_refund_account(uuid, text, text),
  public.reveal_refund_account(uuid),
  public.request_refund(uuid, bigint, text, uuid, uuid, uuid),
  private.lock_refund(uuid),
  public.approve_refund(uuid),
  public.cancel_refund(uuid),
  private.finish_refund(public.refunds, text),
  public.record_manual_refund(uuid, boolean, text),
  public.claim_card_refund(uuid, boolean),
  public.record_card_refund(uuid, boolean, text, text),
  public.stale_card_refunds(),
  private.mark_delivered(),
  private.follow_order(),
  private.return_lines(uuid),
  private.held_lines(uuid),
  private.order_returns(uuid),
  private.masked_account(uuid),
  public.list_returns(text, text, integer),
  public.return_detail(uuid),
  public.return_summary(),
  public.order_returns(uuid)
from public, anon, authenticated, service_role;
grant execute on function
  public.request_cancellation(text, text, text),
  public.open_my_return(text, text, jsonb),
  public.cancel_my_return(text, text, uuid),
  public.set_my_refund_account(text, text, text, text)
to anon, authenticated;
grant execute on function
  public.decide_cancellation(uuid, boolean, text),
  public.open_return(uuid, jsonb),
  public.cancel_return(uuid),
  public.decide_return(uuid, boolean, text),
  public.receive_return(uuid),
  public.inspect_return(uuid, jsonb, boolean),
  public.create_exchange_shipment(uuid),
  public.hand_over_exchange(uuid),
  public.exchange_to_refund(uuid, boolean),
  public.set_refund_account(uuid, text, text),
  public.reveal_refund_account(uuid),
  public.request_refund(uuid, bigint, text, uuid, uuid, uuid),
  public.approve_refund(uuid),
  public.cancel_refund(uuid),
  public.record_manual_refund(uuid, boolean, text),
  public.list_returns(text, text, integer),
  public.return_detail(uuid),
  public.return_summary(),
  public.order_returns(uuid)
to authenticated;
grant execute on function
  public.claim_card_refund(uuid, boolean),
  public.record_card_refund(uuid, boolean, text, text),
  public.stale_card_refunds()
to service_role;
