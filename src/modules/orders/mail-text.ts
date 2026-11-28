import { z } from "zod";
import { formatPrice } from "@/lib/money";

export const jobSchema = z.object({
  id: z.string(),
  kind: z.enum([
    "order_placed",
    "order_status",
    "cancel_rejected",
    "return_status",
    "refund_done",
    "refund_account",
  ]),
  status: z.string().nullable(),
  email: z.string(),
  name: z.string(),
  order_no: z.string(),
  total: z.number(),
  payment_method: z.string(),
  delivery_method: z.string(),
  token: z.string().nullable(),
  shipment: z
    .object({
      carrier: z.string(),
      tracking_no: z.string(),
      url: z.string().nullable(),
    })
    .nullable(),
  return: z
    .object({
      code: z.string(),
      kind: z.string(),
      store_pays: z.boolean().nullable(),
      note: z.string().nullable(),
    })
    .nullish(),
  cancel_note: z.string().nullish(),
  refund: z.object({ amount: z.number(), method: z.string() }).nullish(),
});
type Job = z.infer<typeof jobSchema>;

const statusTexts: Record<string, string> = {
  awaiting_approval: "Ödemeniz alındı. Siparişiniz onay bekliyor.",
  approved: "Siparişiniz onaylandı.",
  ready_for_pickup: "Siparişiniz mağazada hazır.",
  shipped: "Siparişiniz kargoya verildi.",
  delivered: "Siparişiniz teslim edildi.",
  cancelled: "Siparişiniz iptal edildi.",
};

const placedTexts: Record<string, string> = {
  card: "Siparişinizi aldık. Ödemeyi tamamlamadıysanız sipariş sayfanızdan devam edebilirsiniz.",
  transfer:
    "Siparişinizi aldık. Ödeme bilgileri ve son ödeme tarihi sipariş sayfanızda.",
  cod: "Siparişinizi aldık. Onay için sizi arayabiliriz; ödemeyi kapıda yaparsınız.",
  store:
    "Siparişinizi aldık. Hazır olunca haber vereceğiz; ödemeyi mağazada yaparsınız.",
};

const trackingText = (s: {
  carrier: string;
  tracking_no: string;
  url: string | null;
}) =>
  [
    `Kargo firması: ${s.carrier}`,
    `Takip numarası: ${s.tracking_no}`,
    ...(s.url ? [`Kargonuzu izleyin: ${s.url}`] : []),
  ].join("\n");

function returnText(job: Job) {
  const r = job.return;
  if (!r) return null;
  const name = r.kind === "exchange" ? "Değişim" : "İade";
  const reason = r.note ? ` Neden: ${r.note}` : "";
  const texts: Record<string, string> = {
    open: `${name} talebinizi aldık. İnceleyip size haber vereceğiz.`,
    approved: [
      `${name} talebiniz onaylandı. İade kodunuz: ${r.code}`,
      "Kodu paketin üstüne yazın; paketi bize gönderin veya mağazaya getirin.",
      `İade kargosunun ücreti ${r.store_pays ? "mağazamıza" : "size"} aittir.`,
    ].join("\n"),
    rejected: `${name} talebiniz kabul edilmedi.${reason}`,
    cancelled: `${name} talebiniz kapatıldı.`,
    received: "Gönderdiğiniz paket mağazamıza ulaştı. Ürünü kontrol ediyoruz.",
    inspected:
      "Ürünün kontrolü bitti. Para iadenizin durumunu sipariş sayfanızda görebilirsiniz.",
    sending: "Ürünün kontrolü bitti. Yeni ürününüzü hazırlıyoruz.",
    shipped: "Değişim ürününüz kargoya verildi.",
    done: "Değişiminiz tamamlandı.",
  };
  return texts[job.status ?? ""] ?? null;
}

function bodyText(job: Job) {
  switch (job.kind) {
    case "order_placed":
      return placedTexts[job.payment_method];
    case "cancel_rejected":
      return `İptal talebiniz kabul edilmedi.${job.cancel_note ? ` Neden: ${job.cancel_note}` : ""}`;
    case "refund_account":
      return "Para iadeniz için banka hesabı kaydedildi. Bunu siz yapmadıysanız hemen bize ulaşın.";
    case "return_status":
      return returnText(job);
    case "refund_done":
      return (
        job.refund &&
        `${formatPrice(job.refund.amount)} iadeniz yapıldı.${
          job.refund.method === "card"
            ? " Kartınıza yansıma süresi bankanıza bağlıdır."
            : ""
        }`
      );
    default:
      return statusTexts[job.status ?? ""];
  }
}

/** İleti metni. Haber verilmeyen durumda null. */
export function composeMail(job: Job, siteUrl: string) {
  const text = bodyText(job);
  if (!text) return null;

  const link = new URL(`/siparis/${job.order_no}`, siteUrl);
  if (job.token) {
    link.pathname += "/ac";
    link.searchParams.set("kod", job.token);
  }
  return {
    subject: `Aliş Bebe siparişi ${job.order_no}`,
    text: [
      `Merhaba ${job.name},`,
      text,
      ...(job.status === "shipped" && job.shipment
        ? [trackingText(job.shipment)]
        : []),
      `Sipariş numarası: ${job.order_no}\nToplam: ${formatPrice(job.total)}`,
      `Siparişinizi görün: ${link}`,
      job.token
        ? "Bu bağlantı siparişinizi açar; başkalarıyla paylaşmayın."
        : "Görmek için hesabınıza giriş yapmanız gerekir.",
    ].join("\n\n"),
  };
}
