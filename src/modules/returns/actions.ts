"use server";

import { revalidatePath } from "next/cache";
import { after } from "next/server";
import { z } from "zod";
import type { PanelState } from "@/components/panel-form";
import { requirePermission } from "@/modules/auth/access";
import { call } from "@/modules/orders/call";
import { sendPendingEmails } from "@/modules/orders/mail";
import { orderToken } from "@/modules/orders/queries";
import { runCardRefund } from "@/modules/payments/service";
import {
  accountSchema,
  id,
  orderNo,
  parseInspection,
  parseReturn,
  refundSchema,
  requiredNote,
} from "./validation";

type Action = (state: PanelState, form: FormData) => Promise<PanelState>;

const INVALID: PanelState = { error: "Geçersiz istek." };
const failed = (error: z.ZodError): PanelState => ({
  error: [...new Set(error.issues.map((i) => i.message))].join(" "),
});
const fields = (form: FormData) => Object.fromEntries(form);

// --- Müşteri ----------------------------------------------------------------

/** Siparişe erişim hakkına veritabanı karar verir. */
async function mine(form: FormData) {
  const no = orderNo.safeParse(form.get("no"));
  return no.success ? { p_no: no.data, p_token: await orderToken() } : null;
}

export const requestCancellation: Action = async (_, form) => {
  const order = await mine(form);
  if (!order) return INVALID;
  const reason = requiredNote("İptal nedenini yazın.").safeParse(
    form.get("reason"),
  );
  if (!reason.success) return failed(reason.error);
  const { error } = await call("request_cancellation", {
    ...order,
    p_reason: reason.data,
  });
  return error ? { error } : { ok: "İptal talebiniz alındı." };
};

export const openMyReturn: Action = async (_, form) => {
  const order = await mine(form);
  if (!order) return INVALID;
  const input = parseReturn(form);
  if (!input.data) return { error: input.error };
  const { error } = await call("open_my_return", { ...order, p: input.data });
  return error ? { error } : { ok: "Talebiniz alındı." };
};

export const cancelMyReturn: Action = async (_, form) => {
  const order = await mine(form);
  const request = id.safeParse(form.get("id"));
  if (!order || !request.success) return INVALID;
  const { error } = await call("cancel_my_return", {
    ...order,
    p_request: request.data,
  });
  return error ? { error } : { ok: "Talebinizden vazgeçtiniz." };
};

export const saveMyAccount: Action = async (_, form) => {
  const order = await mine(form);
  if (!order) return INVALID;
  const input = accountSchema.safeParse(fields(form));
  if (!input.success) return failed(input.error);
  const { error } = await call("set_my_refund_account", {
    ...order,
    p_holder: input.data.holder,
    p_iban: input.data.iban,
  });
  return error ? { error } : { ok: "Hesap bilgileriniz kaydedildi." };
};

// --- Panel: iptal, iade ve değişim ------------------------------------------

const decisionSchema = z.object({
  id,
  approve: z.enum(["evet", "hayir"]).transform((v) => v === "evet"),
  note: z.string().trim().max(500, "Metin çok uzun.").default(""),
});

async function decide(form: FormData, fn: string, done: [string, string]) {
  const input = decisionSchema.safeParse(fields(form));
  if (!input.success) return failed(input.error);
  if (!input.data.approve && !input.data.note) {
    return { error: "Red nedenini yazın." };
  }
  const { error } = await call(fn, {
    p_request: input.data.id,
    p_approve: input.data.approve,
    p_note: input.data.note || null,
  });
  return error ? { error } : { ok: done[input.data.approve ? 0 : 1] };
}

export const decideCancellation: Action = async (_, form) => {
  await requirePermission("orders.cancel");
  return decide(form, "decide_cancellation", [
    "Sipariş iptal edildi.",
    "İptal talebi reddedildi.",
  ]);
};

export const decideReturn: Action = async (_, form) => {
  await requirePermission("returns.decide");
  return decide(form, "decide_return", [
    "Talep onaylandı.",
    "Talep reddedildi.",
  ]);
};

export const openReturn: Action = async (_, form) => {
  await requirePermission("returns.open");
  const order = id.safeParse(form.get("id"));
  if (!order.success) return INVALID;
  const input = parseReturn(form);
  if (!input.data) return { error: input.error };
  const { error } = await call("open_return", {
    p_order: order.data,
    p: input.data,
  });
  return error ? { error } : { ok: "Talep açıldı." };
};

/** Yalnızca talebin kimliğiyle çalışan işlemler. */
async function step(
  form: FormData,
  permission: string,
  fn: string,
  ok: string,
  args: Record<string, unknown> = {},
): Promise<PanelState> {
  await requirePermission(permission);
  const request = id.safeParse(form.get("id"));
  if (!request.success) return INVALID;
  const { error } = await call(fn, { p_request: request.data, ...args });
  return error ? { error } : { ok };
}

export const closeReturn: Action = async (_, form) =>
  step(form, "returns.decide", "cancel_return", "Talep kapatıldı.");
export const receiveReturn: Action = async (_, form) =>
  step(form, "returns.receive", "receive_return", "Teslim alındı.");
export const createExchangeShipment: Action = async (_, form) =>
  step(
    form,
    "shipping.write",
    "create_exchange_shipment",
    "Gönderi oluşturuldu.",
  );
export const handOverExchange: Action = async (_, form) =>
  step(form, "shipping.write", "hand_over_exchange", "Değişim tamamlandı.");
export const exchangeToRefund: Action = async (_, form) =>
  step(
    form,
    "returns.decide",
    "exchange_to_refund",
    "Değişim, para iadesine çevrildi.",
    { p_restock: form.get("restock") === "on" },
  );

export const inspectReturn: Action = async (_, form) => {
  await requirePermission("returns.receive");
  const request = id.safeParse(form.get("id"));
  const items = parseInspection(form);
  if (!request.success) return INVALID;
  if (!items.data) return { error: items.error };
  const { error } = await call("inspect_return", {
    p_request: request.data,
    p_items: items.data,
    p_send: form.get("send") === "on",
  });
  return error ? { error } : { ok: "Kontrol kaydedildi." };
};

// --- Panel: para iadesi -----------------------------------------------------

export const saveAccount: Action = async (_, form) => {
  await requirePermission("refunds.request");
  const order = id.safeParse(form.get("id"));
  const input = accountSchema.safeParse(fields(form));
  if (!order.success) return INVALID;
  if (!input.success) return failed(input.error);
  const { error } = await call("set_refund_account", {
    p_order: order.data,
    p_holder: input.data.holder,
    p_iban: input.data.iban,
  });
  return error ? { error } : { ok: "Hesap bilgisi kaydedildi." };
};

export const requestRefund: Action = async (_, form) => {
  await requirePermission("refunds.request");
  const input = refundSchema.safeParse(fields(form));
  if (!input.success) return failed(input.error);
  const { error } = await call("request_refund", {
    p_order: input.data.id,
    p_amount: input.data.amount,
    p_method: input.data.method,
    p_return: input.data.return,
    p_attempt: input.data.attempt,
    p_key: input.data.key,
  });
  return error ? { error } : { ok: "Para iadesi onaya gönderildi." };
};

const cardResults = {
  done: { ok: "Para karta iade edildi." },
  failed: { error: "Ödeme kuruluşu iadeyi reddetti." },
  waiting: {
    ok: "Ödeme kuruluşundan kesin cevap gelmedi. Sonuç sorgulanacak; yeniden iade istemeyin.",
  },
} as const;

export const approveRefund: Action = async (_, form) => {
  await requirePermission("refunds.approve");
  const refund = id.safeParse(form.get("id"));
  if (!refund.success) return INVALID;
  const { data, error } = await call("approve_refund", {
    p_refund: refund.data,
  });
  if (error !== null) return { error };
  if (data !== "card") return { ok: "Onaylandı. Şimdi parayı gönderin." };
  return cardResults[await runCardRefund(refund.data)];
};

/** Cevabı gelmeyen kart iadesini sorar. */
export const checkRefund: Action = async (_, form) => {
  await requirePermission("refunds.approve");
  const refund = id.safeParse(form.get("id"));
  if (!refund.success) return INVALID;
  const result = await runCardRefund(refund.data);
  after(sendPendingEmails);
  revalidatePath("/", "layout");
  return cardResults[result];
};

export const cancelRefund: Action = async (_, form) => {
  await requirePermission("refunds.approve");
  const refund = id.safeParse(form.get("id"));
  if (!refund.success) return INVALID;
  const { error } = await call("cancel_refund", { p_refund: refund.data });
  return error ? { error } : { ok: "Vazgeçildi." };
};

export const recordRefund: Action = async (_, form) => {
  await requirePermission("refunds.approve");
  const refund = id.safeParse(form.get("id"));
  const note = requiredNote(
    "İşlem numarasını veya nedeni yazın.",
    50,
  ).safeParse(form.get("note"));
  if (!refund.success) return INVALID;
  if (!note.success) return failed(note.error);
  const done = form.get("done") === "evet";
  const { error } = await call("record_manual_refund", {
    p_refund: refund.data,
    p_done: done,
    p_note: note.data,
  });
  if (error !== null) return { error };
  return { ok: done ? "Para iadesi kaydedildi." : "Gönderilemedi yazıldı." };
};

/** Açık IBAN yalnızca bu yanıtta görünür; her görme işlem geçmişine yazılır. */
export const revealAccount: Action = async (_, form) => {
  await requirePermission("refunds.approve");
  const refund = id.safeParse(form.get("id"));
  if (!refund.success) return INVALID;
  const { data, error } = await call("reveal_refund_account", {
    p_refund: refund.data,
  });
  if (error !== null) return { error };
  const account = z
    .object({ holder: z.string(), iban: z.string() })
    .parse(data);
  return {
    ok: `${account.holder} · ${account.iban.replace(/(.{4})(?=.)/g, "$1 ")}`,
  };
};
