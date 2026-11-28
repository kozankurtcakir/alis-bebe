import type { ReactNode } from "react";
import { TextArea } from "@/components/fields";
import { PanelForm } from "@/components/panel-form";
import { formatPrice } from "@/lib/money";
import { formatDate } from "@/modules/orders/labels";
import { Fact } from "@/modules/orders/parts";
import {
  cancelMyReturn,
  openMyReturn,
  requestCancellation,
  saveMyAccount,
} from "./actions";
import { AccountForm, ReturnForms, ReturnLines } from "./forms";
import {
  refundMethods,
  returnKinds,
  returnReasons,
  returnStatuses,
} from "./labels";
import type { CustomerReturns } from "./schema";

const Section = ({
  title,
  children,
}: {
  title: string;
  children: ReactNode;
}) => (
  <section aria-label={title} className="space-y-4 rounded-2xl bg-white p-4">
    <h2 className="font-baslik text-xl font-bold">{title}</h2>
    {children}
  </section>
);

/** Müşterinin sipariş sayfasındaki iptal, iade ve para iadesi bölümleri. */
export function CustomerReturnSections({
  order: o,
}: {
  order: CustomerReturns & { order_no: string; order_status: string };
}) {
  const hidden = { no: o.order_no };
  const closed = o.cancellation && cancelText(o.cancellation, o.order_status);
  return (
    <>
      {(closed || o.can_request_cancel) && (
        <Section title="İptal">
          {closed && <p className="break-words">{closed}</p>}
          {o.can_request_cancel && (
            <PanelForm
              action={requestCancellation}
              hidden={hidden}
              submit="İptal talebi gönder"
              confirm="Siparişinizin iptalini istiyor musunuz?"
            >
              <p>
                Siparişiniz onaylandığı için iptale mağaza karar verir. Paket
                yola çıkarsa iptal edilemez; teslim aldıktan sonra iade
                edebilirsiniz.
              </p>
              <TextArea label="Neden" name="reason" required maxLength={500} />
            </PanelForm>
          )}
        </Section>
      )}

      {(o.returns.length > 0 || o.can_return || o.return_until) && (
        <Section title="İade ve değişim">
          {o.returns.map((r) => (
            <div
              key={r.id}
              className="space-y-3 border-b border-gri/40 pb-4 last:border-0"
            >
              <dl className="grid gap-4 sm:grid-cols-2">
                <Fact
                  label="Talep"
                  value={`${returnKinds[r.kind]} · ${returnReasons[r.reason]}`}
                />
                <Fact label="Talep durumu" value={returnStatuses[r.status]} />
                {r.code && <Fact label="İade kodu" value={r.code} />}
                {r.shipment && (
                  <Fact
                    label="Değişim kargosu"
                    value={`${r.shipment.carrier} · ${r.shipment.tracking_no}`}
                  />
                )}
              </dl>
              <ReturnLines items={r.items} />
              {r.status === "approved" && (
                <p>
                  İade kodunu paketin üstüne yazın; paketi bize gönderin veya
                  mağazaya getirin. İade kargosunun ücreti{" "}
                  {r.store_pays ? "mağazaya" : "size"} aittir.
                </p>
              )}
              {r.decision_note && (
                <p className="break-words">Açıklama: {r.decision_note}</p>
              )}
              {r.shipment?.url && (
                <a
                  href={r.shipment.url}
                  target="_blank"
                  rel="noopener noreferrer"
                  className="inline-flex min-h-11 items-center underline underline-offset-4"
                >
                  Değişim kargonuzu izleyin (yeni sekmede açılır)
                </a>
              )}
              {(r.status === "open" || r.status === "approved") && (
                <PanelForm
                  action={cancelMyReturn}
                  hidden={{ ...hidden, id: r.id }}
                  submit="Talepten vazgeç"
                  confirm="Talebinizden vazgeçilsin mi?"
                />
              )}
            </div>
          ))}
          {o.return_until && (
            <p>Son iade talebi tarihi: {formatDate(o.return_until)}</p>
          )}
          {o.can_return && (
            <ReturnForms action={openMyReturn} hidden={hidden} held={o.held} />
          )}
        </Section>
      )}

      {(o.refunds.length > 0 || o.needs_account) && (
        <Section title="Para iadesi">
          <ul className="space-y-2">
            {o.refunds.map((r) => (
              <li key={r.id}>
                <strong>{formatPrice(r.amount)}</strong> ·{" "}
                {refundMethods[r.method]} ·{" "}
                {r.done_at
                  ? `ödendi, ${formatDate(r.done_at)}`
                  : "işleme alındı"}
              </li>
            ))}
          </ul>
          {o.needs_account && (
            <AccountForm
              action={saveMyAccount}
              hidden={hidden}
              account={o.account}
            />
          )}
        </Section>
      )}
    </>
  );
}

function cancelText(
  c: NonNullable<CustomerReturns["cancellation"]>,
  orderStatus: string,
) {
  if (c.status === "open") return "İptal talebiniz inceleniyor.";
  if (c.status === "rejected")
    return `İptal talebiniz kabul edilmedi. Neden: ${c.note ?? ""}`;
  if (c.status === "closed" && orderStatus !== "cancelled")
    return "Paketiniz yola çıktığı için iptal talebiniz kapandı. Teslim aldıktan sonra iade edebilirsiniz.";
  return null;
}
