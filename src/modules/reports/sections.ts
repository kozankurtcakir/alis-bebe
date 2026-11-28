/**
 * Raporların tabloları. Ekran ve CSV aynı tanımı kullanır; ikisi farklı rakam gösteremez.
 */
import { deliveryMethods, paymentMethods } from "@/modules/orders/labels";
import { refundMethods, returnReasons } from "@/modules/returns/labels";
import { reasonLabel } from "@/modules/stock/labels";
import type { Cell } from "./csv";
import { formatDay } from "./range";
import type { Products, Profit, Sales, Stock } from "./schema";

export type Section = {
  title: string;
  note?: string;
  head: string[];
  rows: Cell[][];
};

const tl = (kurus: number) => ({ tl: kurus });
/** Düşülen tutar; sıfırsa "-0" yazılmaz. */
const minus = (kurus: number) => tl(kurus === 0 ? 0 : -kurus);
const label = (map: Record<string, string>, key: string) => map[key] ?? key;
const vatRate = (bps: number) =>
  `%${(bps / 100).toLocaleString("tr-TR", { maximumFractionDigits: 2 })}`;
const summary = (title: string, rows: Cell[][], note?: string): Section => ({
  title,
  note,
  head: ["Kalem", "Değer"],
  rows,
});

export function salesSections(s: Sales): Section[] {
  return [
    summary(
      "Özet",
      [
        ["Sipariş", s.orders],
        ["Ürün tutarı", tl(s.subtotal)],
        ["Kargo", tl(s.shipping)],
        ["Hediye paketi", tl(s.gift)],
        ["Kapıda ödeme ücreti", tl(s.cod)],
        ["İndirim", minus(s.discount)],
        ["Toplam", tl(s.total)],
        ["Ürün iadeleri", minus(s.refunds)],
        ["Net", tl(s.net)],
      ],
      "Satış onay tarihine, para iadesi ödendiği güne yazılır. İptal edilen ve mağazaya dönen siparişler satışa girmez.",
    ),
    summary("Satışa girmeyenler", [
      ["Onaydan sonra iptal edilen veya dönen sipariş", s.excluded.orders],
      ["Bu siparişlerin tutarı", tl(s.excluded.total)],
      [
        "İptal, dönen paket ve fazla ödeme iadeleri (netten düşülmedi)",
        tl(s.other_refunds),
      ],
    ]),
    {
      title: "Ödeme yöntemine göre",
      head: ["Yöntem", "Sipariş", "Tutar"],
      rows: s.by_payment.map((r) => [
        label(paymentMethods, r.key),
        r.orders,
        tl(r.total),
      ]),
    },
    {
      title: "Teslim şekline göre",
      head: ["Teslim", "Sipariş", "Tutar"],
      rows: s.by_delivery.map((r) => [
        label(deliveryMethods, r.key),
        r.orders,
        tl(r.total),
      ]),
    },
    {
      title: "Ödenen para iadeleri",
      head: ["Yöntem", "İade", "Ürün iadesi", "Diğer"],
      rows: s.by_refund_method.map((r) => [
        label(refundMethods, r.key),
        r.refunds,
        tl(r.returns),
        tl(r.other),
      ]),
    },
    {
      title: "KDV oranına göre ürün satışı",
      note: "Bilgi amaçlıdır; iadeler düşülmemiştir. Kargo, hediye paketi ve kapıda ödeme ücretleri dahil değildir. Resmî beyan için mali müşavire danışın.",
      head: ["Oran", "KDV dahil", "Matrah", "KDV"],
      rows: s.vat.map((r) => [
        vatRate(r.bps),
        tl(r.gross),
        tl(r.base),
        tl(r.vat),
      ]),
    },
    {
      title: "Günlük",
      head: ["Gün", "Sipariş", "Tutar", "Ürün iadesi"],
      rows: s.days.map((d) => [
        formatDay(d.day),
        d.orders,
        tl(d.total),
        tl(d.refunds),
      ]),
    },
  ];
}

const variantCells = (r: {
  product: string;
  color: string | null;
  size: string | null;
}): Cell[] => [r.product, r.color, r.size];

export function productSections(p: Products): Section[] {
  return [
    summary("Özet", [
      ["Satılan adet", p.sold_qty],
      ["İade ve değişim istenen adet", p.returned_qty],
    ]),
    {
      title: "En çok satanlar",
      note: "Onaylanan siparişler; ilk 50.",
      head: ["Ürün", "Renk", "Beden", "Adet", "Tutar"],
      rows: p.top.map((r) => [...variantCells(r), r.qty, tl(r.amount)]),
    },
    {
      title: "En çok iade edilenler",
      note: "Reddedilen ve vazgeçilen talepler hariç; talep tarihine göre, ilk 50.",
      head: ["Ürün", "Renk", "Beden", "Adet"],
      rows: p.returned.map((r) => [...variantCells(r), r.qty]),
    },
    {
      title: "İade nedenleri",
      head: ["Neden", "Talep", "Adet"],
      rows: p.reasons.map((r) => [
        label(returnReasons, r.reason),
        r.requests,
        r.qty,
      ]),
    },
  ];
}

export function stockSections(s: Stock): Section[] {
  return [
    summary(
      "Bugünkü durum",
      [
        ["Satıştaki varyant", s.variants],
        ["Stok", s.on_hand],
        ["Siparişe ayrılmış", s.reserved],
        ["Satılabilir", s.on_hand - s.reserved],
        ["Kritik seviyede", s.critical],
        ["Tükenen", s.out],
      ],
      "Tarih aralığından bağımsızdır; şu anki stoğu gösterir.",
    ),
    {
      title: "Stok hareketleri",
      head: ["Neden", "Hareket", "Giriş", "Çıkış"],
      rows: s.movements.map((m) => [
        reasonLabel(m.reason),
        m.count,
        m.in,
        m.out,
      ]),
    },
    {
      title: `Bu aralıkta satılmayanlar (${s.slow_count})`,
      note: "Satılabilir stoğu olup aralıkta hiç satılmayan varyantlar; en çok stoklu ilk 50.",
      head: ["Ürün", "Renk", "Beden", "Satılabilir"],
      rows: s.slow.map((r) => [...variantCells(r), r.available]),
    },
  ];
}

export function profitSections(p: Profit): Section[] {
  return [
    summary(
      "Brüt kâr",
      [
        ["KDV hariç satış", tl(p.base)],
        ["Maliyet", minus(p.cost)],
        ["Brüt kâr", tl(p.profit)],
      ],
      "Maliyeti girilmiş ürünler; iade edilen adetler düşülür. Maliyet, ürünün bugünkü maliyetidir ve KDV hariç girildiği varsayılır.",
    ),
    summary("Maliyeti girilmemiş", [
      ["KDV hariç satış", tl(p.uncosted_base)],
      ["Varyant", p.uncosted_variants],
    ]),
    summary(
      "Stok değeri",
      [
        ["Maliyetle stok değeri", tl(p.stock_value)],
        ["Stoğu olup maliyeti girilmemiş varyant", p.stock_uncosted],
      ],
      "Tarih aralığından bağımsızdır; şu anki stoğu gösterir.",
    ),
  ];
}
