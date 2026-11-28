import type { NextRequest } from "next/server";
import { z } from "zod";
import { requirePermission } from "@/modules/auth/access";
import { toCsv, type Cell } from "@/modules/reports/csv";
import { reportKeys, reports } from "@/modules/reports/labels";
import { getReport, logExport } from "@/modules/reports/queries";
import { formatDay, parseRange } from "@/modules/reports/range";

const keySchema = z.enum(reportKeys);

export async function GET(request: NextRequest) {
  const params = Object.fromEntries(request.nextUrl.searchParams);
  const key = keySchema.safeParse(params.rapor);
  const { range, error } = parseRange(params);
  // Boş aralık varsayılana düşer; indirmede aralık açıkça verilmelidir.
  if (!key.success || error || !params.bas || !params.bit) {
    return new Response(null, { status: 400 });
  }
  const report = reports[key.data];
  await requirePermission(report.permission);

  // Önce kayıt: yazılamazsa dosya verilmez.
  await logExport(key.data, range);
  const sections = await getReport(key.data, range);
  const rows: Cell[][] = [
    [`Aliş Bebe – ${report.label} raporu`],
    ["Tarih aralığı", formatDay(range.from), formatDay(range.to)],
  ];
  for (const s of sections) {
    rows.push([], [s.title]);
    if (s.note) rows.push([s.note]);
    rows.push(s.head, ...s.rows);
  }

  return new Response(toCsv(rows), {
    headers: {
      "Content-Type": "text/csv; charset=utf-8",
      "Content-Disposition": `attachment; filename="${report.file}-${range.from}-${range.to}.csv"`,
      "Cache-Control": "private, no-store",
      "X-Content-Type-Options": "nosniff",
    },
  });
}
