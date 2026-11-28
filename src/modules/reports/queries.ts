import "server-only";
import type { z } from "zod";
import { createClient } from "@/lib/supabase";
import type { ReportKey } from "./labels";
import type { Range } from "./range";
import {
  productsSchema,
  profitSchema,
  salesSchema,
  stockSchema,
} from "./schema";
import {
  productSections,
  profitSections,
  salesSections,
  stockSections,
  type Section,
} from "./sections";

const sources = {
  sales: { fn: "report_sales", schema: salesSchema, sections: salesSections },
  products: {
    fn: "report_products",
    schema: productsSchema,
    sections: productSections,
  },
  stock: { fn: "report_stock", schema: stockSchema, sections: stockSections },
  profit: {
    fn: "report_profit",
    schema: profitSchema,
    sections: profitSections,
  },
} satisfies Record<
  ReportKey,
  {
    fn: string;
    schema: z.ZodType;
    sections: (data: never) => Section[];
  }
>;

/** Raporu veritabanında hesaplatır; izni veritabanı da denetler. */
export async function getReport(key: ReportKey, range: Range) {
  const source = sources[key];
  const supabase = await createClient();
  const { data, error } = await supabase.rpc(source.fn, {
    p_from: range.from,
    p_to: range.to,
  });
  if (error) throw new Error(`Rapor okunamadı: ${error.code}`);
  return (source.sections as (d: unknown) => Section[])(
    source.schema.parse(data),
  );
}

/** CSV indirmesini işlem geçmişine yazar. */
export async function logExport(key: ReportKey, range: Range) {
  const supabase = await createClient();
  const { error } = await supabase.rpc("log_report_export", {
    p_report: key,
    p_from: range.from,
    p_to: range.to,
  });
  if (error) throw new Error(`İndirme kaydedilemedi: ${error.code}`);
}
