import type { Metadata } from "next";
import Link from "next/link";
import { z } from "zod";
import { Field } from "@/components/fields";
import { formatPrice } from "@/lib/money";
import { requirePermission } from "@/modules/auth/access";
import type { Cell } from "@/modules/reports/csv";
import {
  allowedReports,
  reportKeys,
  reportPermissions,
  reports,
} from "@/modules/reports/labels";
import { getReport } from "@/modules/reports/queries";
import {
  defaultRange,
  formatDay,
  lastMonth,
  parseRange,
  type Range,
} from "@/modules/reports/range";
import type { Section } from "@/modules/reports/sections";

export const metadata: Metadata = { title: "Raporlar" };

const keySchema = z.enum(reportKeys).optional().catch(undefined);

export default async function ReportsPage({
  searchParams,
}: PageProps<"/yonetim/raporlar">) {
  const { permissions } = await requirePermission(reportPermissions);
  const params = await searchParams;
  const allowed = allowedReports(permissions);
  const wanted = keySchema.parse(params.rapor);
  const key = wanted && allowed.includes(wanted) ? wanted : allowed[0];
  const { range, error } = parseRange(params);
  const sections = error ? [] : await getReport(key, range);
  const link = (k: string, r: Range) =>
    `?${new URLSearchParams({ rapor: k, bas: r.from, bit: r.to })}`;

  return (
    <div className="space-y-6">
      <h1 className="font-baslik text-3xl font-bold">Raporlar</h1>

      <nav aria-label="Rapor türü">
        <ul className="flex flex-wrap gap-2">
          {allowed.map((k) => (
            <li key={k}>
              <Link
                href={link(k, range)}
                aria-current={k === key ? "page" : undefined}
                className="inline-flex min-h-11 items-center rounded-xl border border-petrol px-4 font-semibold hover:bg-nane aria-[current=page]:bg-petrol aria-[current=page]:text-white"
              >
                {reports[k].label}
              </Link>
            </li>
          ))}
        </ul>
      </nav>

      <form className="grid items-end gap-3 sm:grid-cols-[1fr_1fr_auto]">
        <input type="hidden" name="rapor" value={key} />
        <Field
          label="Başlangıç"
          name="bas"
          type="date"
          defaultValue={range.from}
          required
        />
        <Field
          label="Bitiş"
          name="bit"
          type="date"
          defaultValue={range.to}
          required
        />
        <button className="min-h-11 rounded-xl border border-petrol px-4 font-semibold hover:bg-nane">
          Göster
        </button>
      </form>
      <p className="flex flex-wrap gap-x-4">
        <Link href={link(key, defaultRange())} className="underline">
          Bu ay
        </Link>
        <Link href={link(key, lastMonth())} className="underline">
          Geçen ay
        </Link>
      </p>

      {error ? (
        <p role="alert" className="font-semibold text-nar">
          {error}
        </p>
      ) : (
        <>
          <div className="flex flex-wrap items-center justify-between gap-3">
            <h2 className="font-baslik text-2xl font-bold">
              {reports[key].label}: {formatDay(range.from)} –{" "}
              {formatDay(range.to)}
            </h2>
            <a
              href={`/yonetim/raporlar/indir${link(key, range)}`}
              download
              className="inline-flex min-h-11 items-center rounded-xl bg-hardal px-4 font-semibold text-petrol"
            >
              CSV indir
            </a>
          </div>
          {sections.map((s) => (
            <ReportTable key={s.title} section={s} />
          ))}
        </>
      )}
    </div>
  );
}

const isNumber = (cell: Cell) => typeof cell !== "string" && cell !== null;

function show(cell: Cell) {
  if (cell === null) return "—";
  if (typeof cell === "number") return cell.toLocaleString("tr-TR");
  if (typeof cell === "object") return formatPrice(cell.tl);
  return cell;
}

function ReportTable({ section }: { section: Section }) {
  return (
    <section aria-label={section.title} className="space-y-2">
      <h3 className="font-baslik text-xl font-bold">{section.title}</h3>
      {section.note && <p className="text-sm text-gri">{section.note}</p>}
      {section.rows.length === 0 ? (
        <p>Kayıt yok.</p>
      ) : (
        // Dar ekranda yana kayar; klavyeyle de kaydırılabilsin diye odaklanabilir.
        <div
          role="region"
          aria-label={`${section.title} tablosu`}
          tabIndex={0}
          className="overflow-x-auto rounded-xl bg-white"
        >
          <table className="w-full border-collapse text-left">
            <thead>
              <tr className="border-b border-gri/40">
                {section.head.map((h, i) => (
                  <th
                    key={h}
                    scope="col"
                    className={`p-3 ${i > 0 && isNumber(section.rows[0][i]) ? "text-right" : ""}`}
                  >
                    {h}
                  </th>
                ))}
              </tr>
            </thead>
            <tbody>
              {section.rows.map((row, r) => (
                <tr key={r} className="border-b border-gri/20 last:border-0">
                  {row.map((cell, i) =>
                    i === 0 ? (
                      <th key={i} scope="row" className="p-3 font-normal">
                        {show(cell)}
                      </th>
                    ) : (
                      <td
                        key={i}
                        className={`p-3 whitespace-nowrap ${isNumber(cell) ? "text-right tabular-nums" : ""}`}
                      >
                        {show(cell)}
                      </td>
                    ),
                  )}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </section>
  );
}
