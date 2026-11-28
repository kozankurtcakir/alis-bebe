import { describe, expect, it } from "vitest";
import { composeMail, jobSchema } from "@/modules/orders/mail-text";
import { refundMethodsFor } from "./labels";
import {
  accountSchema,
  parseInspection,
  parseReturn,
  refundSchema,
} from "./validation";

const A = "11111111-1111-4111-8111-111111111111";
const B = "22222222-2222-4222-8222-222222222222";
const C = "33333333-3333-4333-8333-333333333333";

function form(values: Record<string, string>) {
  const f = new FormData();
  for (const [k, v] of Object.entries(values)) f.append(k, v);
  return f;
}
const base = {
  kind: "return",
  reason: "size",
  note: "",
  [`qty:${A}:${B}`]: "2",
};

describe("parseReturn", () => {
  it("iade talebini çevirir", () => {
    expect(parseReturn(form(base)).data).toEqual({
      kind: "return",
      reason: "size",
      note: null,
      items: [{ item: A, variant: B, quantity: 2 }],
    });
  });

  it("sıfır adetli ürünü ve iadede yeni seçimi atar", () => {
    const { data } = parseReturn(
      form({ ...base, [`qty:${C}:${B}`]: "0", [`new:${A}:${B}`]: C }),
    );
    expect(data?.items).toEqual([{ item: A, variant: B, quantity: 2 }]);
  });

  it("değişimde yeni ürünü zorunlu tutar", () => {
    const swap = { ...base, kind: "exchange" };
    expect(parseReturn(form(swap)).error).toContain("Yeni beden");
    expect(
      parseReturn(form({ ...swap, [`new:${A}:${B}`]: C })).data?.items,
    ).toEqual([{ item: A, variant: B, quantity: 2, new_variant: C }]);
  });

  it.each([
    [{ ...base, [`qty:${A}:${B}`]: "0" }],
    [{ ...base, [`qty:${A}:${B}`]: "-1" }],
    [{ ...base, [`qty:${A}:${B}`]: "1.5" }],
    [{ ...base, kind: "undelivered" }],
    [{ ...base, reason: "undelivered" }],
    [{ ...base, reason: "" }],
    [{ ...base, reason: "other", note: "  " }],
    [{ ...base, note: "x".repeat(501) }],
    [{ kind: "return", reason: "size", note: "" }],
    [{ kind: "return", reason: "size", note: "", "qty:a:b": "1" }],
  ])("geçersiz talebi reddeder %#", (values) => {
    const result = parseReturn(form(values as Record<string, string>));
    expect(result.data).toBeUndefined();
    expect(result.error).toBeTruthy();
  });
});

describe("parseInspection", () => {
  const row = {
    [`sellable:${A}:${B}`]: "1",
    [`damaged:${A}:${B}`]: "0",
    [`disputed:${A}:${B}`]: "1",
  };
  it("üç adedi okur", () => {
    expect(parseInspection(form(row)).data).toEqual([
      { item: A, variant: B, sellable: "1", damaged: "0", disputed: "1" },
    ]);
  });
  it.each(["", "-1", "a", "100"])("geçersiz adedi reddeder: %s", (v) => {
    expect(
      parseInspection(form({ ...row, [`damaged:${A}:${B}`]: v })).error,
    ).toBeTruthy();
  });
  it("boş formu reddeder", () => {
    expect(parseInspection(form({})).error).toBeTruthy();
  });
});

describe("hesap ve para iadesi", () => {
  it("IBAN boşluklarını atar", () => {
    expect(
      accountSchema.parse({
        holder: " Deneme ",
        iban: "tr33 0006 1005 1978 6457 8413 26",
      }),
    ).toEqual({ holder: "Deneme", iban: "TR330006100519786457841326" });
  });
  it.each(["", "DE330006100519786457841326", "TR33"])(
    "IBAN değil: %s",
    (iban) => {
      expect(accountSchema.safeParse({ holder: "Deneme", iban }).success).toBe(
        false,
      );
    },
  );
  it("tutarı kuruşa, boş kaynağı null'a çevirir", () => {
    expect(
      refundSchema.parse({
        id: A,
        key: B,
        return: "",
        attempt: C,
        method: "card",
        amount: "100,13",
      }),
    ).toMatchObject({ return: null, attempt: C, amount: 10013 });
  });
  it.each(["-1", "100.13", "abc", ""])("geçersiz tutar: %s", (amount) => {
    expect(
      refundSchema.safeParse({
        id: A,
        key: B,
        return: "",
        attempt: "",
        method: "bank",
        amount,
      }).success,
    ).toBe(false);
  });
  it("iade yolunu ödeme yöntemi belirler", () => {
    expect(refundMethodsFor("card")).toEqual(["card"]);
    expect(refundMethodsFor("store")).toEqual(["cash", "pos", "bank"]);
    expect(refundMethodsFor("transfer")).toEqual(["bank"]);
    expect(refundMethodsFor("cod")).toEqual(["bank"]);
  });
});

describe("iade iletileri", () => {
  const job = (over: object) =>
    composeMail(
      jobSchema.parse({
        id: "1",
        kind: "return_status",
        status: "approved",
        email: "m@ornek.test",
        name: "Deneme",
        order_no: "AB2222222222",
        total: 30000,
        payment_method: "transfer",
        delivery_method: "shipping",
        token: null,
        shipment: null,
        return: {
          code: "IA2222222222",
          kind: "return",
          store_pays: false,
          note: null,
        },
        cancel_note: null,
        refund: null,
        ...over,
      }),
      "http://localhost:3000",
    )?.text;
  const exchange = {
    code: "IA2222222222",
    kind: "exchange",
    store_pays: true,
    note: null,
  };

  it("onayda kodu ve kargoyu ödeyeni yazar", () => {
    expect(job({})).toContain("IA2222222222");
    expect(job({})).toContain("ücreti size aittir");
    expect(job({ return: exchange })).toContain("ücreti mağazamıza aittir");
  });
  it("redde nedeni yazar", () => {
    const text = job({
      status: "rejected",
      return: { ...exchange, note: "Kullanılmış" },
    });
    expect(text).toContain(
      "Değişim talebiniz kabul edilmedi. Neden: Kullanılmış",
    );
    expect(text).not.toContain("IA2222222222");
  });
  it("değişim kargosunda takip numarasını yazar", () => {
    const shipment = {
      carrier: "Deneme Kargo",
      tracking_no: "ABC12345",
      url: null,
    };
    expect(job({ status: "shipped", return: exchange, shipment })).toContain(
      "ABC12345",
    );
  });
  it("iptal reddi ve para iadesi", () => {
    expect(
      job({ kind: "cancel_rejected", status: null, cancel_note: "Yola çıktı" }),
    ).toContain("Neden: Yola çıktı");
    const refund = { amount: 10013, method: "card" };
    expect(job({ kind: "refund_done", status: null, refund })).toContain(
      "100,13",
    );
    expect(job({ kind: "refund_done", status: null, refund })).toContain(
      "bankanıza",
    );
    expect(
      job({
        kind: "refund_done",
        status: null,
        refund: { ...refund, method: "cash" },
      }),
    ).not.toContain("bankanıza");
  });
  it("hesap kaydında uyarır", () => {
    expect(job({ kind: "refund_account", status: null })).toContain(
      "siz yapmadıysanız",
    );
  });
  it.each(["open", "received", "inspected", "sending", "done", "cancelled"])(
    "durum iletisi: %s",
    (status) => {
      expect(job({ status })).toBeTruthy();
    },
  );
});
