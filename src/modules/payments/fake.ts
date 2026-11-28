import { createHmac, timingSafeEqual } from "node:crypto";
import { z } from "zod";
import type {
  PaymentEvent,
  PaymentProvider,
  PaymentStart,
  RefundInput,
  RefundResult,
} from "./provider";

/*
 * Yalnızca bu bilgisayardaki denemeler için. Gerçek para hareketi ve kart bilgisi yoktur.
 * Bekleyen denemeler bellekte durur; sunucu yeniden başlayınca silinir.
 * Para iadesinde tutarın kuruşu sonucu seçer: 13 cevap kaybolur, 14 reddedilir, 15 istek hiç ulaşmaz.
 */

export const SIGNATURE_HEADER = "x-sahte-imza";

type Pending = PaymentStart & { event?: PaymentEvent };
const store = globalThis as typeof globalThis & {
  sahteOdemeler?: Map<string, Pending>;
  sahteIadeler?: Map<string, RefundResult>;
};
const refunds = (store.sahteIadeler ??= new Map<string, RefundResult>());
const pending = (store.sahteOdemeler ??= new Map<string, Pending>());

export const sign = (secret: string, text: string) =>
  createHmac("sha256", secret).update(text).digest("hex");

function matches(secret: string, text: string, signature: string | null) {
  const expected = Buffer.from(sign(secret, text));
  const given = Buffer.from(signature ?? "");
  return expected.length === given.length && timingSafeEqual(expected, given);
}

const eventSchema = z.strictObject({
  event: z.string().min(1).max(200),
  attempt: z.uuid(),
  ref: z.string().min(1).max(200),
  status: z.enum(["paid", "failed"]),
  amount: z.number().int().min(0).nullable(),
  currency: z.string().max(10).nullable(),
  code: z.string().max(50).nullable(),
});

const refOf = (attempt: string) => `S-${attempt}`;
const pageText = (attempt: string) => `sayfa.${attempt}`;

export function fakeProvider(secret: string, siteUrl: string) {
  return {
    name: "fake",

    async start(input: PaymentStart) {
      pending.set(input.attempt, input);
      const url = new URL(`/sahte-odeme/${input.attempt}`, siteUrl);
      url.searchParams.set("imza", sign(secret, pageText(input.attempt)));
      return { ref: refOf(input.attempt), url: url.href };
    },

    async query(attempt: string) {
      return pending.get(attempt)?.event ?? null;
    },

    async refund({ id, amount }: RefundInput) {
      const kurus = amount % 100;
      if (kurus === 15) throw new Error("istek ulaşmadı");
      const known = refunds.get(id);
      if (known) return known;
      const result: RefundResult =
        kurus === 14
          ? { status: "failed", code: "reddedildi" }
          : { status: "done", ref: `SI-${id}` };
      refunds.set(id, result);
      if (kurus === 13) throw new Error("cevap kayboldu");
      return result;
    },

    async queryRefund(id: string) {
      return refunds.get(id) ?? "missing";
    },

    verify(headers: Headers, body: string) {
      if (!matches(secret, body, headers.get(SIGNATURE_HEADER))) return null;
      try {
        return eventSchema.safeParse(JSON.parse(body)).data ?? null;
      } catch {
        return null;
      }
    },

    /** Sahte banka sayfası; adresteki imza yanlışsa veya deneme yoksa null. */
    page(attempt: string, signature: string | null) {
      return matches(secret, pageText(attempt), signature)
        ? (pending.get(attempt) ?? null)
        : null;
    },

    /** Sahte bankanın kararı. İlk karar geçerlidir. */
    decide(attempt: string, status: "paid" | "failed", amount?: number) {
      const item = pending.get(attempt);
      if (!item) return null;
      return (item.event ??= {
        event: `olay-${attempt}`,
        attempt,
        ref: refOf(attempt),
        status,
        amount: status === "paid" ? (amount ?? item.amount) : null,
        currency: status === "paid" ? "TRY" : null,
        code: status === "failed" ? "reddedildi" : null,
      });
    },

    /** Bildirimi gerçek sağlayıcı gibi imzalayıp gönderir. */
    async notify(event: PaymentEvent, webhookUrl: string) {
      const body = JSON.stringify(event);
      await fetch(webhookUrl, {
        method: "POST",
        headers: {
          "content-type": "application/json",
          [SIGNATURE_HEADER]: sign(secret, body),
        },
        body,
        signal: AbortSignal.timeout(10_000),
      });
    },
  } satisfies PaymentProvider & Record<string, unknown>;
}
