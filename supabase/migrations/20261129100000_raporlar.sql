-- Aşama 12: raporlar, temel/kritik ayar ayrımı ve işlem geçmişi süzgeci.
-- Tanımlar: docs/asamalar.md "Aşama 12 iş kararları".

create index on public.orders (approved_at) where approved_at is not null;
create index on public.refunds (done_at) where status = 'done';
create index on public.stock_movements (created_at);
create index on public.return_requests (created_at);

-- ---------------------------------------------------------------------------
-- Ortak parçalar
-- ---------------------------------------------------------------------------

-- Türkiye günlerini UTC aralığına çevirir; bitiş günü dahildir.
create function private.report_range(p_from date, p_to date, out starts timestamptz, out ends timestamptz)
language plpgsql immutable set search_path = ''
as $$
begin
  if p_from is null or p_to is null or p_from > p_to or p_to - p_from > 365 then
    raise exception 'Tarih aralığı geçersiz; en fazla 366 gün seçilebilir.' using errcode = '22023';
  end if;
  starts := p_from::timestamp at time zone 'Europe/Istanbul';
  ends := (p_to + 1)::timestamp at time zone 'Europe/Istanbul';
end;
$$;

-- Satışa sayılan sipariş: şu an iptal edilmiş veya kapıdan dönmüş değil.
create function private.counts_as_sale(p_status text)
returns boolean
language sql immutable set search_path = ''
as $$ select p_status not in ('cancelled', 'returned_to_sender') $$;

-- KDV dahil tutarın içindeki KDV.
create function private.vat_of(p_gross bigint, p_bps integer)
returns bigint
language sql immutable set search_path = ''
as $$ select round(p_gross::numeric * p_bps / (10000 + p_bps))::bigint $$;

-- Satış tutarından düşülen para iadesi: sayılan siparişin ürün iadesi veya değişimden çevrilen iade.
create function private.refund_is_return(f public.refunds)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.return_requests q join public.orders o on o.id = q.order_id
    where q.id = f.return_request_id and q.kind <> 'undelivered' and private.counts_as_sale(o.order_status))
$$;

-- ---------------------------------------------------------------------------
-- Satış
-- ---------------------------------------------------------------------------

create function public.report_sales(p_from date, p_to date)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  r record;
begin
  perform private.require_permission('reports.orders');
  r := private.report_range(p_from, p_to);
  return (
    with approved as (
      select o.* from public.orders o where o.approved_at >= r.starts and o.approved_at < r.ends
    ),
    sold as (select * from approved a where private.counts_as_sale(a.order_status)),
    paid_back as (
      select f.*, private.refund_is_return(f) as is_return
      from public.refunds f where f.status = 'done' and f.done_at >= r.starts and f.done_at < r.ends
    ),
    totals as (
      select count(*) as orders, coalesce(sum(subtotal), 0) as subtotal,
        coalesce(sum(shipping_fee), 0) as shipping, coalesce(sum(gift_fee), 0) as gift,
        coalesce(sum(cod_fee), 0) as cod, coalesce(sum(discount), 0) as discount,
        coalesce(sum(total), 0) as total
      from sold
    ),
    back as (
      select coalesce(sum(amount) filter (where is_return), 0) as returns,
        coalesce(sum(amount) filter (where not is_return), 0) as other
      from paid_back
    )
    select jsonb_build_object(
      'from', p_from, 'to', p_to,
      'orders', t.orders, 'subtotal', t.subtotal, 'shipping', t.shipping, 'gift', t.gift,
      'cod', t.cod, 'discount', t.discount, 'total', t.total,
      'refunds', b.returns, 'other_refunds', b.other, 'net', t.total - b.returns,
      'excluded', (select jsonb_build_object('orders', count(*), 'total', coalesce(sum(total), 0))
        from approved a where not private.counts_as_sale(a.order_status)),
      'by_payment', coalesce((select jsonb_agg(jsonb_build_object('key', payment_method, 'orders', n, 'total', s)
          order by payment_method)
        from (select payment_method, count(*) n, sum(total) s from sold group by payment_method) x), '[]'),
      'by_delivery', coalesce((select jsonb_agg(jsonb_build_object('key', delivery_method, 'orders', n, 'total', s)
          order by delivery_method)
        from (select delivery_method, count(*) n, sum(total) s from sold group by delivery_method) x), '[]'),
      'by_refund_method', coalesce((select jsonb_agg(jsonb_build_object('key', method, 'refunds', n,
          'returns', rt, 'other', ot) order by method)
        from (select method, count(*) n, coalesce(sum(amount) filter (where is_return), 0) rt,
          coalesce(sum(amount) filter (where not is_return), 0) ot from paid_back group by method) x), '[]'),
      'vat', coalesce((select jsonb_agg(jsonb_build_object('bps', vat_bps, 'gross', g,
          'vat', private.vat_of(g, vat_bps), 'base', g - private.vat_of(g, vat_bps)) order by vat_bps)
        from (select i.vat_bps, sum(i.unit_price * (i.quantity - i.cancelled_qty))::bigint g
          from sold s join public.order_items i on i.order_id = s.id group by i.vat_bps) x), '[]'),
      'days', (select jsonb_agg(jsonb_build_object('day', d.day,
          'orders', (select count(*) from sold s where (s.approved_at at time zone 'Europe/Istanbul')::date = d.day),
          'total', (select coalesce(sum(total), 0) from sold s
            where (s.approved_at at time zone 'Europe/Istanbul')::date = d.day),
          'refunds', (select coalesce(sum(amount), 0) from paid_back f
            where f.is_return and (f.done_at at time zone 'Europe/Istanbul')::date = d.day)) order by d.day)
        from (select g::date as day from generate_series(p_from::timestamp, p_to::timestamp, interval '1 day') g) d)
    )
    from totals t cross join back b
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- Ürün
-- ---------------------------------------------------------------------------

create function public.report_products(p_from date, p_to date)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  r record;
begin
  perform private.require_permission('reports.products');
  r := private.report_range(p_from, p_to);
  return (
    with lines as (
      select i.variant_id, i.quantity - i.cancelled_qty as qty, i.unit_price * (i.quantity - i.cancelled_qty) as amount
      from public.orders o join public.order_items i on i.order_id = o.id
      where o.approved_at >= r.starts and o.approved_at < r.ends and private.counts_as_sale(o.order_status)
    ),
    returned as (
      select ri.variant_id, ri.quantity, q.reason, q.id as request_id
      from public.return_requests q join public.return_items ri on ri.request_id = q.id
      where q.created_at >= r.starts and q.created_at < r.ends
        and q.kind in ('return', 'exchange') and q.status not in ('rejected', 'cancelled')
    )
    select jsonb_build_object(
      'from', p_from, 'to', p_to,
      'sold_qty', (select coalesce(sum(qty), 0) from lines),
      'returned_qty', (select coalesce(sum(quantity), 0) from returned),
      'top', coalesce((select jsonb_agg(jsonb_build_object('product', p.name, 'color', c.name, 'size', z.name,
          'qty', x.qty, 'amount', x.amount) order by x.qty desc, x.amount desc, p.name, v.sku)
        from (select variant_id, sum(qty) qty, sum(amount) amount from lines group by variant_id
          order by sum(qty) desc, sum(amount) desc limit 50) x
        join public.product_variants v on v.id = x.variant_id
        join public.products p on p.id = v.product_id
        left join public.colors c on c.id = v.color_id
        left join public.sizes z on z.id = v.size_id), '[]'),
      'returned', coalesce((select jsonb_agg(jsonb_build_object('product', p.name, 'color', c.name, 'size', z.name,
          'qty', x.qty) order by x.qty desc, p.name, v.sku)
        from (select variant_id, sum(quantity) qty from returned group by variant_id
          order by sum(quantity) desc limit 50) x
        join public.product_variants v on v.id = x.variant_id
        join public.products p on p.id = v.product_id
        left join public.colors c on c.id = v.color_id
        left join public.sizes z on z.id = v.size_id), '[]'),
      'reasons', coalesce((select jsonb_agg(jsonb_build_object('reason', reason, 'requests', n, 'qty', q)
          order by q desc, reason)
        from (select reason, count(distinct request_id) n, sum(quantity) q from returned group by reason) x), '[]')
    )
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- Stok
-- ---------------------------------------------------------------------------

create function public.report_stock(p_from date, p_to date)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  r record;
begin
  perform private.require_permission('reports.stock');
  r := private.report_range(p_from, p_to);
  return (
    with live as (
      select i.*, p.name as product, v.sku, v.color_id, v.size_id
      from public.inventory i
      join public.product_variants v on v.id = i.variant_id
      join public.products p on p.id = v.product_id
      where v.is_active and p.status <> 'archived'
    ),
    slow as (
      select l.* from live l
      where l.on_hand > l.reserved and not exists (
        select 1 from public.stock_movements m
        where m.variant_id = l.variant_id and m.reason = 'sale'
          and m.created_at >= r.starts and m.created_at < r.ends)
    )
    select jsonb_build_object(
      'from', p_from, 'to', p_to,
      'variants', (select count(*) from live),
      'on_hand', (select coalesce(sum(on_hand), 0) from live),
      'reserved', (select coalesce(sum(reserved), 0) from live),
      'critical', (select count(*) from live where on_hand > reserved and on_hand - reserved <= critical_level),
      'out', (select count(*) from live where on_hand = reserved),
      'movements', coalesce((select jsonb_agg(jsonb_build_object('reason', reason, 'count', n,
          'in', i, 'out', o) order by reason)
        from (select m.reason, count(*) n, coalesce(sum(m.delta) filter (where m.delta > 0), 0) i,
            coalesce(-sum(m.delta) filter (where m.delta < 0), 0) o
          from public.stock_movements m where m.created_at >= r.starts and m.created_at < r.ends
          group by m.reason) x), '[]'),
      'slow_count', (select count(*) from slow),
      'slow', coalesce((select jsonb_agg(jsonb_build_object('product', s.product, 'color', c.name, 'size', z.name,
          'available', s.on_hand - s.reserved) order by s.on_hand - s.reserved desc, s.product, s.sku)
        from (select * from slow order by on_hand - reserved desc, product, sku limit 50) s
        left join public.colors c on c.id = s.color_id
        left join public.sizes z on z.id = s.size_id), '[]')
    )
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- Kâr ve stok değeri
-- ---------------------------------------------------------------------------

create function public.report_profit(p_from date, p_to date)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  r record;
begin
  perform private.require_permission('costs.read');
  r := private.report_range(p_from, p_to);
  return (
    with lines as (
      select i.variant_id, x.qty,
        x.qty * i.unit_price - private.vat_of(x.qty * i.unit_price, i.vat_bps) as base, c.cost
      from public.orders o
      join public.order_items i on i.order_id = o.id
      cross join lateral (select (i.quantity - i.cancelled_qty - i.returned_qty)::bigint as qty) x
      left join public.variant_costs c on c.variant_id = i.variant_id
      where o.approved_at >= r.starts and o.approved_at < r.ends and private.counts_as_sale(o.order_status)
        and x.qty > 0
    )
    select jsonb_build_object(
      'from', p_from, 'to', p_to,
      'base', (select coalesce(sum(base), 0) from lines where cost is not null),
      'cost', (select coalesce(sum(cost * qty), 0) from lines where cost is not null),
      'profit', (select coalesce(sum(base - cost * qty), 0) from lines where cost is not null),
      'uncosted_base', (select coalesce(sum(base), 0) from lines where cost is null),
      'uncosted_variants', (select count(distinct variant_id) from lines where cost is null),
      'stock_value', (select coalesce(sum(i.on_hand::bigint * c.cost), 0)
        from public.inventory i join public.variant_costs c on c.variant_id = i.variant_id),
      'stock_uncosted', (select count(*) from public.inventory i
        where i.on_hand > 0 and not exists (select 1 from public.variant_costs c where c.variant_id = i.variant_id))
    )
  );
end;
$$;

-- CSV indirmesi işlem geçmişine yazılır; izin rapora göre değişir.
create function public.log_report_export(p_report text, p_from date, p_to date)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if p_report is null or p_report not in ('sales', 'products', 'stock', 'profit') then
    raise exception 'Geçersiz rapor.' using errcode = '22023';
  end if;
  perform private.require_permission(case p_report
    when 'sales' then 'reports.orders' when 'products' then 'reports.products'
    when 'stock' then 'reports.stock' else 'costs.read' end);
  perform private.report_range(p_from, p_to);
  perform private.write_audit('report.export', 'reports', null, null,
    jsonb_build_object('report', p_report, 'from', p_from, 'to', p_to));
end;
$$;

-- ---------------------------------------------------------------------------
-- Ayarlar: temel ayarları Admin de değiştirir
-- ---------------------------------------------------------------------------

create function private.basic_setting_keys()
returns text[]
language sql immutable set search_path = ''
as $$ select array['holidays', 'pickup_address', 'pickup_days'] $$;

create policy "temel ayar okunur" on public.settings for select to authenticated
using ((select private.has_permission('settings.basic')) and key = any (private.basic_setting_keys()));

create or replace function public.set_settings(p jsonb)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  r record;
  v_old jsonb;
begin
  if jsonb_typeof(p) is distinct from 'object' then
    perform private.require_permission('settings.basic');
    raise exception 'Geçersiz ayar.' using errcode = '22023';
  end if;
  if exists (select 1 from jsonb_object_keys(p) k where k <> all (private.basic_setting_keys())) then
    perform private.require_permission('settings.critical');
  else
    perform private.require_permission('settings.basic');
  end if;
  perform 1 from public.settings order by key for update;
  for r in select e.key, e.value from jsonb_each(p) e order by e.key loop
    if not private.valid_setting(r.key, r.value) then
      raise exception 'Geçersiz ayar: %', r.key using errcode = '22023';
    end if;
    select s.value into v_old from public.settings s where s.key = r.key;
    if v_old is distinct from r.value then
      update public.settings set value = r.value, updated_by = (select auth.uid()), updated_at = now()
      where key = r.key;
      perform private.write_audit('settings.update', 'settings', null,
        jsonb_build_object(r.key, v_old), jsonb_build_object(r.key, r.value));
    end if;
  end loop;
  if private.setting_on('cod_enabled') and private.setting_int('cod_limit') = 0 then
    raise exception 'Kapıda ödeme için önce sınır girin.' using errcode = '22023';
  end if;
  if (private.setting('bank_iban') #>> '{}') <> '' and btrim(private.setting('bank_holder') #>> '{}') = '' then
    raise exception 'IBAN için hesap sahibini de girin.' using errcode = '22023';
  end if;
  if private.setting_on('pickup_enabled') and btrim(private.setting('pickup_address') #>> '{}') = '' then
    raise exception 'Mağazadan teslim için adres girin.' using errcode = '22023';
  end if;
  if not private.setting_on('test_mode') and private.setting_on('card_enabled')
     and (private.setting('card_provider') #>> '{}') = 'fake' then
    raise exception 'Sahte kart ödemesi açıkken deneme modu kapatılamaz.' using errcode = '22023';
  end if;
  if not private.setting_on('test_mode') and (
    exists (select 1 from (select distinct on (kind) is_draft from public.legal_documents
      order by kind, version desc) d where d.is_draft)
    or exists (select 1 from public.settings where key in ('shipping_vat_bps', 'gift_vat_bps', 'cod_vat_bps')
      and value = 'null'::jsonb)
  ) then
    raise exception 'Deneme modu, hukuki metinler ve KDV oranları tamamlanmadan kapatılamaz.' using errcode = '22023';
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- İşlem geçmişi süzgeci
-- ---------------------------------------------------------------------------

drop function public.list_audit_logs(integer);
create function public.list_audit_logs(
  p_page integer default 1, p_from date default null, p_to date default null,
  p_actor text default null, p_action text default null
)
returns table (
  id uuid, created_at timestamptz, actor_email text, action text, target text,
  before jsonb, after jsonb
)
language plpgsql stable security definer set search_path = ''
as $$
begin
  perform private.require_permission('audit.read');
  return query
    select l.id, l.created_at, a.email::text, l.action,
      case
        when l.entity = 'user' then
          (select u.email::text from auth.users u where u.id = l.entity_id)
        when l.entity in ('products', 'product_categories') then
          (select p.name from public.products p where p.id = l.entity_id)
        when l.entity in ('product_variants', 'variant_costs') then
          (select v.sku from public.product_variants v where v.id = l.entity_id)
        when l.entity = 'product_images' then coalesce(
          (select p.name from public.product_images i
           join public.products p on p.id = i.product_id where i.id = l.entity_id),
          (select p.name from public.products p
           where p.id = (coalesce(l.after, l.before) ->> 'product_id')::uuid))
        else coalesce(
          (select c.name from public.categories c where l.entity = 'categories' and c.id = l.entity_id),
          (select b.name from public.brands b where l.entity = 'brands' and b.id = l.entity_id),
          (select c.name from public.colors c where l.entity = 'colors' and c.id = l.entity_id),
          (select s.name from public.sizes s where l.entity = 'sizes' and s.id = l.entity_id),
          (select s.name from public.size_charts s where l.entity = 'size_charts' and s.id = l.entity_id),
          coalesce(l.before, l.after) ->> 'name')
      end,
      l.before, l.after
    from public.audit_logs l
    left join auth.users a on a.id = l.actor_id
    where (p_from is null or l.created_at >= p_from::timestamp at time zone 'Europe/Istanbul')
      and (p_to is null or l.created_at < (p_to + 1)::timestamp at time zone 'Europe/Istanbul')
      and (nullif(btrim(p_actor), '') is null or a.email = lower(btrim(p_actor)))
      and (nullif(p_action, '') is null or l.action = p_action)
    order by l.created_at desc, l.id
    limit 51
    offset (least(greatest(coalesce(p_page, 1), 1), 10000) - 1) * 50;
end;
$$;

-- ---------------------------------------------------------------------------
-- Erişim izinleri
-- ---------------------------------------------------------------------------

grant execute on function private.basic_setting_keys() to authenticated;

revoke all on function
  public.report_sales(date, date), public.report_products(date, date), public.report_stock(date, date),
  public.report_profit(date, date), public.log_report_export(text, date, date),
  public.list_audit_logs(integer, date, date, text, text)
from public, anon, authenticated, service_role;
grant execute on function
  public.report_sales(date, date), public.report_products(date, date), public.report_stock(date, date),
  public.report_profit(date, date), public.log_report_export(text, date, date),
  public.list_audit_logs(integer, date, date, text, text)
to authenticated;
