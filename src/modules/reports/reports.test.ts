import { describe, expect, it } from "vitest";
import { csvCell, csvMoney, toCsv } from "./csv";
import { allowedReports } from "./labels";
import { defaultRange, formatDay, lastMonth, parseRange } from "./range";
import { salesSections } from "./sections";

// 29 Kasım 2026 23:30 UTC: Türkiye'de 30 Kasım 02:30.
const night = new Date("2026-11-29T23:30:00Z");

describe("tarih aralığı", () => {
  it("varsayılan: Türkiye saatiyle ayın başından bugüne", () => {
    expect(defaultRange(night)).toEqual({
      from: "2026-11-01",
      to: "2026-11-30",
    });
  });

  it("geçen ay; ocakta aralığa düşer", () => {
    expect(lastMonth(night)).toEqual({ from: "2026-10-01", to: "2026-10-31" });
    expect(lastMonth(new Date("2027-01-15T12:00:00Z"))).toEqual({
      from: "2026-12-01",
      to: "2026-12-31",
    });
    expect(lastMonth(new Date("2028-03-10T12:00:00Z")).to).toBe("2028-02-29");
  });

  it("boşsa varsayılan, biri boşsa varsayılanla tamamlanır", () => {
    expect(parseRange({}, night)).toEqual({ range: defaultRange(night) });
    expect(parseRange({ bas: "2026-11-10" }, night)).toEqual({
      range: { from: "2026-11-10", to: "2026-11-30" },
    });
  });

  it("tek gün ve 366 gün geçerli, 367 gün değil", () => {
    expect(
      parseRange({ bas: "2026-03-01", bit: "2026-03-01" }),
    ).not.toHaveProperty("error");
    expect(
      parseRange({ bas: "2020-01-01", bit: "2020-12-31" }),
    ).not.toHaveProperty("error");
    expect(parseRange({ bas: "2020-01-01", bit: "2021-01-01" }).error).toMatch(
      /366/,
    );
  });

  it("ters aralık, olmayan gün ve bozuk değer reddedilir", () => {
    expect(parseRange({ bas: "2026-03-02", bit: "2026-03-01" }).error).toMatch(
      /sonra/,
    );
    expect(parseRange({ bas: "2026-02-30", bit: "2026-03-01" }).error).toMatch(
      /geçersiz/,
    );
    expect(parseRange({ bas: "2026-3-1", bit: "2026-03-01" }).error).toMatch(
      /geçersiz/,
    );
    expect(parseRange({ bas: ["2026-03-01"], bit: "x" }).error).toMatch(
      /geçersiz/,
    );
  });

  it("gün biçimi", () => {
    expect(formatDay("2020-03-01")).toBe("01.03.2020");
  });
});

describe("CSV", () => {
  it("tutar: ondalık virgül, binlik ayırıcı yok, eksi", () => {
    expect(csvMoney(109000)).toBe("1090,00");
    expect(csvMoney(5)).toBe("0,05");
    expect(csvMoney(-150)).toBe("-1,50");
    expect(csvMoney(0)).toBe("0,00");
    expect(() => csvMoney(1.5)).toThrow();
  });

  it("formül gibi başlayan metin etkisizleşir", () => {
    expect(csvCell('=HYPERLINK("x")')).toBe('"\'=HYPERLINK(""x"")"');
    expect(csvCell("+90")).toBe("'+90");
    expect(csvCell("-1")).toBe("'-1");
    expect(csvCell("@SUM")).toBe("'@SUM");
    // Sayı ve tutar hücresi metin değildir; eksi işareti korunur.
    expect(csvCell(-3)).toBe("-3");
    expect(csvCell({ tl: -150 })).toBe("-1,50");
  });

  it("ayırıcı, tırnak ve satır sonu tırnaklanır", () => {
    expect(csvCell("Tulum; mavi")).toBe('"Tulum; mavi"');
    expect(csvCell('5" ekran')).toBe('"5"" ekran"');
    expect(csvCell("a\nb")).toBe('"a\nb"');
    expect(csvCell(null)).toBe("");
  });

  it("dosya: BOM, noktalı virgül, CRLF", () => {
    expect(
      toCsv([
        ["Ürün", "Adet"],
        ["Tulum", 5],
      ]),
    ).toBe("﻿Ürün;Adet\r\nTulum;5\r\n");
  });
});

describe("rapor tabloları", () => {
  const sales = {
    orders: 3,
    subtotal: 87000,
    shipping: 20000,
    gift: 500,
    cod: 1500,
    discount: 0,
    total: 109000,
    refunds: 13000,
    other_refunds: 87000,
    net: 96000,
    excluded: { orders: 2, total: 103500 },
    by_payment: [{ key: "transfer", orders: 1, total: 52000 }],
    by_delivery: [],
    by_refund_method: [],
    vat: [{ bps: 1000, gross: 75000, vat: 6818, base: 68182 }],
    days: [{ day: "2020-03-01", orders: 1, total: 52000, refunds: 0 }],
  };

  it("özet ve etiketler; sıfır indirim eksi yazılmaz", () => {
    const [summary, , payment, , , vat, days] = salesSections(sales);
    expect(summary.rows).toContainEqual(["Net", { tl: 96000 }]);
    expect(summary.rows).toContainEqual(["Ürün iadeleri", { tl: -13000 }]);
    expect(summary.rows).toContainEqual(["İndirim", { tl: 0 }]);
    expect(payment.rows).toEqual([["Havale/EFT", 1, { tl: 52000 }]]);
    expect(vat.rows).toEqual([
      ["%10", { tl: 75000 }, { tl: 68182 }, { tl: 6818 }],
    ]);
    expect(days.rows[0][0]).toBe("01.03.2020");
  });
});

describe("rapor yetkileri", () => {
  it("rol izinlerine göre", () => {
    expect(allowedReports(["reports.orders"])).toEqual(["sales"]);
    expect(
      allowedReports([
        "costs.read",
        "reports.stock",
        "reports.products",
        "reports.orders",
      ]),
    ).toEqual(["sales", "products", "stock", "profit"]);
    expect(allowedReports(["orders.read"])).toEqual([]);
  });
});
