import type { Metadata } from "next";
import Link from "next/link";
import { notFound } from "next/navigation";
import { CheckField, Field } from "@/components/fields";
import { PanelForm } from "@/components/panel-form";
import { requirePermission } from "@/modules/auth/access";
import { formatDate } from "@/modules/orders/labels";
import { Fact } from "@/modules/orders/parts";
import {
  closeReturn,
  createExchangeShipment,
  decideReturn,
  exchangeToRefund,
  handOverExchange,
  inspectReturn,
  receiveReturn,
} from "@/modules/returns/actions";
import { ReturnLines } from "@/modules/returns/forms";
import {
  returnKinds,
  returnReasons,
  returnStatuses,
} from "@/modules/returns/labels";
import { getReturn } from "@/modules/returns/queries";
import type { ReturnDetail } from "@/modules/returns/schema";
import { ShipmentCard } from "@/modules/shipping/panel";
import { listCarriers } from "@/modules/shipping/queries";

export const metadata: Metadata = { title: "İade" };

export default async function ReturnPage({
  params,
}: PageProps<"/yonetim/iadeler/[id]">) {
  const { permissions } = await requirePermission([
    "returns.receive",
    "returns.open",
  ]);
  const { id } = await params;
  const r = await getReturn(id);
  if (!r) notFound();

  const can = (permission: string) => permissions.includes(permission);
  const hidden = { id: r.id };
  const carriers = r.shipment ? await listCarriers() : [];
  const moving =
    r.shipment?.status === "created" || r.shipment?.status === "handed_over";

  return (
    <div className="space-y-8">
      <h1 className="font-baslik text-3xl font-bold">{r.code}</h1>
      <dl className="grid gap-4 rounded-xl bg-white p-4 sm:grid-cols-2">
        <Fact
          label="Talep"
          value={`${returnKinds[r.kind]} · ${returnReasons[r.reason]}`}
        />
        <Fact label="Durum" value={returnStatuses[r.status]} />
        <Fact label="Sipariş" value={r.order_no} />
        <Fact label="Tarih" value={formatDate(r.created_at)} />
        {r.store_pays !== null && (
          <Fact
            label="İade kargosunu ödeyen"
            value={r.store_pays ? "Mağaza" : "Müşteri"}
          />
        )}
        {r.opened_by && <Fact label="Açan" value={r.opened_by} />}
        {r.decided_by && <Fact label="Karar veren" value={r.decided_by} />}
        {r.received_by && <Fact label="Teslim alan" value={r.received_by} />}
        {r.inspected_by && <Fact label="Kontrol eden" value={r.inspected_by} />}
        {r.decision_note && <Fact label="Karar notu" value={r.decision_note} />}
        {r.note && <Fact label="Müşterinin açıklaması" value={r.note} />}
      </dl>
      {can("orders.read") && (
        <Link
          href={`/yonetim/siparisler/${r.order_id}`}
          className="inline-flex min-h-11 items-center underline underline-offset-4"
        >
          Siparişi aç: {r.order_no}
        </Link>
      )}

      <section
        aria-label="Ürünler"
        className="space-y-3 rounded-xl bg-white p-4"
      >
        <h2 className="font-baslik text-xl font-bold">Ürünler</h2>
        <ReturnLines items={r.items} />
        {r.items.some((i) => i.sellable !== null) && (
          <ul className="space-y-1 text-sm">
            {r.items.map((i) => (
              <li key={i.item + i.variant} className="break-words">
                {i.sku}: {i.sellable} satılabilir, {i.damaged} hasarlı,{" "}
                {i.disputed} tartışmalı
              </li>
            ))}
          </ul>
        )}
      </section>

      <section
        aria-label="İşlemler"
        className="space-y-4 rounded-xl bg-white p-4"
      >
        <h2 className="font-baslik text-xl font-bold">İşlemler</h2>
        {r.status === "open" && can("returns.decide") && (
          <>
            <PanelForm
              action={decideReturn}
              hidden={{ ...hidden, approve: "evet" }}
              submit="Talebi onayla"
              confirm="Talep onaylansın mı? Müşteriye iade kodu gönderilir."
            />
            <PanelForm
              action={decideReturn}
              hidden={{ ...hidden, approve: "hayir" }}
              submit="Talebi reddet"
            >
              <Field
                label="Red nedeni"
                name="note"
                required
                maxLength={500}
                hint="Müşteriye gösterilir."
              />
            </PanelForm>
          </>
        )}
        {r.status === "approved" && can("returns.receive") && (
          <PanelForm
            action={receiveReturn}
            hidden={hidden}
            submit="Paketi teslim aldım"
            confirm="Paket mağazaya geldi mi?"
          />
        )}
        {(r.status === "open" || r.status === "approved") &&
          can("returns.decide") && (
            <PanelForm
              action={closeReturn}
              hidden={hidden}
              submit="Talebi kapat"
              confirm="Talep kapatılsın mı? Ürün gelmediyse kullanın."
            />
          )}
        {r.status === "received" && can("returns.receive") && (
          <Inspection request={r} />
        )}
        {r.status === "sending" && (
          <>
            {!moving && can("shipping.write") && (
              <>
                {r.delivery_method === "shipping" && (
                  <PanelForm
                    action={createExchangeShipment}
                    hidden={hidden}
                    submit="Değişim gönderisi oluştur"
                  />
                )}
                <PanelForm
                  action={handOverExchange}
                  hidden={hidden}
                  submit="Yeni ürünü elden verdim"
                  confirm="Yeni ürün müşteriye elden verildi mi?"
                />
              </>
            )}
            {!moving && can("returns.decide") && (
              <PanelForm
                action={exchangeToRefund}
                hidden={hidden}
                submit="Değişimi para iadesine çevir"
                confirm="Değişim para iadesine çevrilsin mi? Bu işlem geri alınamaz."
              >
                <CheckField
                  label="Yeni ürün sağlam, stoğa geri eklensin"
                  name="restock"
                />
              </PanelForm>
            )}
          </>
        )}
        {r.shipment && (
          <ShipmentCard
            shipment={r.shipment}
            carriers={carriers}
            canWrite={can("shipping.write")}
            labelHref={`/yonetim/siparisler/${r.order_id}/etiket?iade=${r.id}`}
          />
        )}
        {["inspected", "done", "rejected", "cancelled"].includes(r.status) && (
          <p>Bu talepte bekleyen işlem yok.</p>
        )}
        {r.status === "inspected" && can("orders.read") && (
          <p>Para iadesi sipariş sayfasından istenir.</p>
        )}
      </section>
    </div>
  );
}

function Inspection({ request: r }: { request: ReturnDetail }) {
  return (
    <PanelForm
      action={inspectReturn}
      hidden={{ id: r.id }}
      submit="Kontrolü kaydet"
      confirm="Kontrol kaydedilsin mi? Satılabilir ürünler stoğa eklenir, bu işlem geri alınamaz."
    >
      <p>Her satırda üç adedin toplamı, gelen adede eşit olmalı.</p>
      {r.items.map((i) => {
        const key = `${i.item}:${i.variant}`;
        const fields = [
          ["sellable", "Satılabilir", i.quantity],
          ["damaged", "Hasarlı", 0],
          ["disputed", "Tartışmalı", 0],
        ] as const;
        return (
          <div key={key} className="space-y-2 border-b border-gri/40 pb-3">
            <p className="font-semibold break-words">
              {i.quantity} × {i.name} · {i.color} · {i.size} · {i.sku}
            </p>
            <div className="grid gap-3 sm:grid-cols-3">
              {fields.map(([name, label, value]) => (
                <Field
                  key={name}
                  label={`${label} (${i.sku})`}
                  name={`${name}:${key}`}
                  defaultValue={value}
                  inputMode="numeric"
                  required
                  maxLength={2}
                />
              ))}
            </div>
          </div>
        );
      })}
      {r.kind === "exchange" && (
        <CheckField
          label="Yeni ürün gönderilecek (işaretsizse para iadesine dönüşür)"
          name="send"
          defaultChecked
        />
      )}
    </PanelForm>
  );
}
