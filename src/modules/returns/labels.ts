export const returnKinds = {
  return: "İade",
  exchange: "Değişim",
  undelivered: "Geri dönen paket",
} as const;

export const returnReasons = {
  unwanted: "Vazgeçtim",
  size: "Beden uymadı",
  damaged: "Kusurlu veya hasarlı",
  wrong: "Yanlış ürün geldi",
  other: "Diğer",
  undelivered: "Teslim edilemedi",
} as const;

/** Müşterinin seçebildiği nedenler. */
export const reasonOptions = (
  ["unwanted", "size", "damaged", "wrong", "other"] as const
).map((value) => ({ value, label: returnReasons[value] }));

export const returnStatuses = {
  open: "Karar bekliyor",
  approved: "Onaylandı, ürün bekleniyor",
  rejected: "Kabul edilmedi",
  cancelled: "Vazgeçildi",
  received: "Teslim alındı, kontrol bekliyor",
  inspected: "Kontrol bitti",
  sending: "Yeni ürün gönderilecek",
  done: "Değişim tamamlandı",
} as const;
export type ReturnStatus = keyof typeof returnStatuses;

export const cancellationStatuses = {
  open: "Karar bekliyor",
  approved: "Onaylandı",
  rejected: "Kabul edilmedi",
  closed: "Kapandı",
} as const;

export const refundStatuses = {
  requested: "Onay bekliyor",
  processing: "İşlemde",
  done: "Ödendi",
  failed: "Başarısız",
  cancelled: "Vazgeçildi",
} as const;

export const refundMethods = {
  card: "Karta iade",
  bank: "Havale/EFT",
  cash: "Nakit",
  pos: "Mağaza POS'u",
} as const;
export type RefundMethod = keyof typeof refundMethods;

/** Siparişin ödeme yöntemine göre iade yolları. Kuralı veritabanı uygular. */
export const refundMethodsFor = (payment: string): RefundMethod[] =>
  payment === "card"
    ? ["card"]
    : payment === "store"
      ? ["cash", "pos", "bank"]
      : ["bank"];
