import Link from "next/link";
import { Field, SelectField } from "@/components/fields";
import { PanelForm } from "@/components/panel-form";
import { formatPrice, priceInput } from "@/lib/money";
import { formatDate } from "@/modules/orders/labels";
import { Fact } from "@/modules/orders/parts";
import {
  approveRefund,
  cancelRefund,
  checkRefund,
  decideCancellation,
  openReturn,
  recordRefund,
  requestRefund,
  revealAccount,
  saveAccount,
} from "./actions";
import { AccountForm, ReturnForms, ReturnLines } from "./forms";
import {
  cancellationStatuses,
  refundMethods,
  refundMethodsFor,
  refundStatuses,
  returnKinds,
  returnReasons,
  returnStatuses,
} from "./labels";
import type { OrderReturns } from "./schema";

type Can = (permission: string) => boolean;

export function Cancellations({
  list,
  can,
}: {
  list: OrderReturns["cancellations"];
  can: Can;
}) {
  return (
    <ul className="space-y-4">
      {list.map((c) => (
        <li key={c.id} className="space-y-3">
          <p className="font-semibold">{cancellationStatuses[c.status]}</p>
          <p className="break-words">{c.reason}</p>
          {c.note && <p className="break-words">Cevap: {c.note}</p>}
          <p className="text-sm text-gri">
            {[formatDate(c.created_at), c.by].filter(Boolean).join(" · ")}
          </p>
          {c.status === "open" && can("orders.cancel") && (
            <>
              <PanelForm
                action={decideCancellation}
                hidden={{ id: c.id, approve: "evet" }}
                submit="İptali onayla"
                confirm="Sipariş iptal edilsin mi? Stok geri eklenir, bu işlem geri alınamaz."
              />
              <PanelForm
                action={decideCancellation}
                hidden={{ id: c.id, approve: "hayir" }}
                submit="İptali reddet"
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
        </li>
      ))}
    </ul>
  );
}

export function OrderReturnList({
  order,
  data: d,
  can,
}: {
  order: string;
  data: OrderReturns;
  can: Can;
}) {
  return (
    <>
      <ul className="space-y-4">
        {d.returns.map((r) => (
          <li key={r.id} className="space-y-2">
            <Link
              href={`/yonetim/iadeler/${r.id}`}
              className="inline-flex min-h-11 items-center font-semibold underline underline-offset-4"
            >
              {r.code}
            </Link>
            <p>
              {returnKinds[r.kind]} · {returnReasons[r.reason]} ·{" "}
              {returnStatuses[r.status]}
            </p>
            <ReturnLines items={r.items} />
          </li>
        ))}
      </ul>
      {d.can_open && can("returns.open") && (
        <>
          {d.late && (
            <p className="font-semibold text-nar">
              İade süresi doldu. Yine de müşteri adına talep açabilirsiniz.
            </p>
          )}
          <ReturnForms
            action={openReturn}
            hidden={{ id: order }}
            held={d.held}
          />
        </>
      )}
    </>
  );
}

/** Para iadesi istenebilecek kaynaklar. Üst sınırı veritabanı yeniden hesaplar. */
export function refundSources(
  d: OrderReturns,
  order: { status: string; payment: string },
) {
  const main =
    d.attempts.find((a) => a.status === "paid" && a.left > 0) ??
    d.attempts.find((a) => a.status !== "refund_due" && a.left > 0);
  const limit = (n: number) =>
    order.payment === "card" ? Math.min(n, main?.left ?? 0) : n;
  const sources = d.returns
    .filter((r) => r.status === "inspected" && r.kind !== "undelivered")
    .map((r) => ({
      key: r.id,
      label: `İade ${r.code}`,
      returnId: r.id,
      attempt: order.payment === "card" ? (main?.id ?? "") : "",
      suggested: limit(r.quote),
      max: limit(r.cap),
    }));
  const whole = ["cancelled", "returned_to_sender"].includes(order.status);
  if (order.payment === "card") {
    for (const a of d.attempts) {
      if (whole || a.status === "refund_due" || a.status === "review") {
        sources.push({
          key: a.id,
          label: `Kart ödemesi ${a.ref ?? ""}`.trim(),
          returnId: "",
          attempt: a.id,
          suggested: a.left,
          max: a.left,
        });
      }
    }
  } else if (whole) {
    sources.push({
      key: "siparis",
      label: "Sipariş",
      returnId: "",
      attempt: "",
      suggested: d.refundable,
      max: d.refundable,
    });
  }
  return sources.filter((s) => s.max > 0);
}

export function Refunds({
  order,
  data: d,
  can,
}: {
  order: { id: string; status: string; payment: string };
  data: OrderReturns;
  can: Can;
}) {
  const sources = can("refunds.request") ? refundSources(d, order) : [];
  const methods = refundMethodsFor(order.payment).map((value) => ({
    value,
    label: refundMethods[value],
  }));
  const waiting = d.refunds.some(
    (f) => f.status === "requested" || f.status === "processing",
  );
  return (
    <>
      <dl className="grid gap-4 sm:grid-cols-2">
        <Fact label="Alınan" value={formatPrice(d.paid)} />
        <Fact label="İade edilebilir" value={formatPrice(d.refundable)} />
        {d.account && (
          <Fact
            label="Müşterinin hesabı"
            value={`${d.account.holder} · ${d.account.iban}`}
          />
        )}
      </dl>
      {d.cod_waiting && (
        <p className="font-semibold text-nar">
          Kargo firması bu siparişin parasını henüz yatırmadı. Müşteri kuryeye
          ödedi; iade yapılabilir.
        </p>
      )}
      <ul className="space-y-4">
        {d.refunds.map((f) => (
          <li
            key={f.id}
            aria-label={`Para iadesi ${formatPrice(f.amount)}`}
            className="space-y-3 border-b border-gri/40 pb-4"
          >
            <p className="break-words">
              <strong>{formatPrice(f.amount)}</strong> ·{" "}
              {refundMethods[f.method]} · {refundStatuses[f.status]}
              {f.code && ` · ${f.code}`}
            </p>
            <p className="text-sm break-words text-gri">
              İsteyen: {f.requested_by}, {formatDate(f.created_at)}
              {f.approved_by && ` · Onaylayan: ${f.approved_by}`}
              {f.reference && ` · ${f.reference}`}
              {f.error_code && ` · ${f.error_code}`}
            </p>
            {can("refunds.approve") && <RefundSteps refund={f} />}
          </li>
        ))}
      </ul>
      {sources.map((s) => (
        <PanelForm
          // Öneri değişince alan da yenilenir.
          key={`${s.key} ${s.suggested} ${s.max}`}
          action={requestRefund}
          hidden={{
            id: order.id,
            return: s.returnId,
            attempt: s.attempt,
            ...(methods.length === 1 && { method: methods[0].value }),
          }}
          submit="Para iadesi iste"
          subject={s.label}
          confirm="Para iadesi onaya gönderilsin mi?"
          once
        >
          <p className="font-semibold break-words">
            {s.label}: en çok {formatPrice(s.max)}
          </p>
          {methods.length > 1 && (
            <SelectField
              label={`İade yolu (${s.label})`}
              name="method"
              empty="Seçin"
              defaultValue=""
              options={methods}
              required
            />
          )}
          <Field
            label={`İade tutarı (TL) (${s.label})`}
            name="amount"
            inputMode="decimal"
            defaultValue={priceInput(s.suggested)}
            required
            maxLength={15}
          />
        </PanelForm>
      ))}
      {order.payment !== "card" &&
        can("refunds.request") &&
        (waiting || sources.length > 0) && (
          <details>
            <summary className="min-h-11 py-2 font-semibold">
              Müşterinin IBAN bilgisini yaz
            </summary>
            <AccountForm
              action={saveAccount}
              hidden={{ id: order.id }}
              account={d.account}
            />
          </details>
        )}
    </>
  );
}

function RefundSteps({
  refund: f,
}: {
  refund: OrderReturns["refunds"][number];
}) {
  const hidden = { id: f.id };
  const subject = formatPrice(f.amount);
  if (f.status === "requested") {
    return (
      <>
        <PanelForm
          action={approveRefund}
          hidden={hidden}
          submit="Para iadesini onayla"
          subject={subject}
          confirm={
            f.method === "card"
              ? `${subject} karta iade edilsin mi? Bu işlem geri alınamaz.`
              : `${subject} iade onaylansın mı?`
          }
        />
        <PanelForm
          action={cancelRefund}
          hidden={hidden}
          submit="İsteği geri çek"
          subject={subject}
        />
      </>
    );
  }
  if (f.status !== "processing") return null;
  if (f.method === "card") {
    return (
      <PanelForm
        action={checkRefund}
        hidden={hidden}
        submit="Kart iadesini sorgula"
        subject={subject}
      />
    );
  }
  return (
    <>
      {f.method === "bank" && (
        <PanelForm
          action={revealAccount}
          hidden={hidden}
          submit="IBAN'ı göster"
          subject={subject}
        />
      )}
      <PanelForm
        action={recordRefund}
        hidden={{ ...hidden, done: "evet" }}
        submit="Para gönderildi"
        subject={subject}
        confirm={`${subject} gönderildi mi? Bu kayıt geri alınamaz.`}
      >
        <Field
          label={f.method === "bank" ? "Banka işlem numarası" : "Fiş numarası"}
          name="note"
          required
          maxLength={50}
        />
      </PanelForm>
      <PanelForm
        action={recordRefund}
        hidden={{ ...hidden, done: "hayir" }}
        submit="Para gönderilemedi"
        subject={subject}
      >
        <Field
          label="Gönderilememe nedeni"
          name="note"
          required
          maxLength={50}
        />
      </PanelForm>
    </>
  );
}
