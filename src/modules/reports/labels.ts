export const reports = {
  sales: { label: "Satış", permission: "reports.orders", file: "satis" },
  products: { label: "Ürün", permission: "reports.products", file: "urun" },
  stock: { label: "Stok", permission: "reports.stock", file: "stok" },
  profit: {
    label: "Kâr ve stok değeri",
    permission: "costs.read",
    file: "kar",
  },
} as const;

export type ReportKey = keyof typeof reports;
export const reportKeys = Object.keys(reports) as ReportKey[];

/** Kişinin görebildiği raporlar, menü sırasıyla. */
export const allowedReports = (permissions: readonly string[]) =>
  reportKeys.filter((key) => permissions.includes(reports[key].permission));

export const reportPermissions = reportKeys.map(
  (key) => reports[key].permission,
);
