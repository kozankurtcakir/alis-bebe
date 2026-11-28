import { z } from "zod";
import { parsePrice } from "@/lib/money";
import { ORDER_NO } from "@/modules/orders/order-no";

const INVALID = "Geçersiz istek.";

export const id = z.uuid(INVALID);
export const orderNo = z.string(INVALID).regex(ORDER_NO, INVALID);

const optional = z
  .string(INVALID)
  .trim()
  .max(500, "Açıklama çok uzun.")
  .transform((v) => v || null);

export const requiredNote = (message: string, max = 500) =>
  z.string(INVALID).trim().min(1, message).max(max, "Metin çok uzun.");

const open = z
  .object({
    kind: z.enum(["return", "exchange"], INVALID),
    reason: z.enum(
      ["unwanted", "size", "damaged", "wrong", "other"],
      "Nedeni seçin.",
    ),
    note: optional,
  })
  .refine((v) => v.reason !== "other" || v.note, {
    message: "Nedeni açıklamaya yazın.",
  });

const quantity = z.string(INVALID).regex(/^\d{1,2}$/, INVALID);
const UUID = "[0-9a-f-]{36}";
const FIELD = new RegExp(`^qty:(${UUID}):(${UUID})$`);

/** Talep formu. Adet, süre ve stok kuralı veritabanınındır. */
export function parseReturn(form: FormData) {
  const head = open.safeParse(Object.fromEntries(form));
  if (!head.success) {
    return {
      error: [...new Set(head.error.issues.map((i) => i.message))].join(" "),
    };
  }
  const items = [];
  for (const [name, value] of form) {
    const m = FIELD.exec(name);
    if (!m) continue;
    const qty = quantity.safeParse(value);
    if (!qty.success) return { error: INVALID };
    if (Number(qty.data) === 0) continue;
    const item = { item: m[1], variant: m[2], quantity: Number(qty.data) };
    if (head.data.kind === "return") {
      items.push(item);
      continue;
    }
    const choice = id.safeParse(form.get(`new:${m[1]}:${m[2]}`));
    if (!choice.success) return { error: "Yeni beden veya rengi seçin." };
    items.push({ ...item, new_variant: choice.data });
  }
  if (items.length === 0) return { error: "En az bir ürünün adedini seçin." };
  return { data: { ...head.data, items } };
}

const CHECK = new RegExp(`^sellable:(${UUID}):(${UUID})$`);

/** Kontrol formu: her satırda satılabilir, hasarlı ve tartışmalı adet. */
export function parseInspection(form: FormData) {
  const items = [];
  for (const [name] of form) {
    const m = CHECK.exec(name);
    if (!m) continue;
    const read = (key: string) =>
      quantity.safeParse(form.get(`${key}:${m[1]}:${m[2]}`)).data;
    const [sellable, damaged, disputed] = [
      read("sellable"),
      read("damaged"),
      read("disputed"),
    ];
    if (!sellable || !damaged || !disputed) {
      return { error: "Bütün adetleri yazın." };
    }
    items.push({ item: m[1], variant: m[2], sellable, damaged, disputed });
  }
  return items.length > 0 ? { data: items } : { error: INVALID };
}

export const accountSchema = z.object({
  holder: z
    .string(INVALID)
    .trim()
    .min(2, "Hesap sahibini yazın.")
    .max(100, "Hesap sahibi çok uzun."),
  iban: z
    .string(INVALID)
    .transform((v) => v.replace(/\s/g, "").toUpperCase())
    .pipe(
      z
        .string()
        .regex(/^TR\d{24}$/, "IBAN, TR ile başlayan 26 karakter olmalı."),
    ),
});

export const refundSchema = z.object({
  id,
  key: id,
  return: z.union([z.literal("").transform(() => null), id], INVALID),
  attempt: z.union([z.literal("").transform(() => null), id], INVALID),
  method: z.enum(["card", "bank", "cash", "pos"], "İade yolunu seçin."),
  amount: z.string(INVALID).transform((v, ctx) => {
    const kurus = parsePrice(v);
    if (kurus !== null) return kurus;
    ctx.addIssue("Tutarı şöyle yazın: 249,90");
    return z.NEVER;
  }),
});
