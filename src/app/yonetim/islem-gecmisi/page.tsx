import type { Metadata } from "next";
import Link from "next/link";
import { z } from "zod";
import { Field, SelectField } from "@/components/fields";
import { createClient } from "@/lib/supabase";
import { requirePermission } from "@/modules/auth/access";
import { describeChange } from "@/modules/catalog/labels";
import { reportKeys, reports } from "@/modules/reports/labels";
import { formatDay } from "@/modules/reports/range";
import {
  actionLabel,
  auditActionOptions,
  roleLabel,
} from "@/modules/staff/labels";

export const metadata: Metadata = { title: "İşlem geçmişi" };

const PAGE_SIZE = 50;
const filterSchema = z.object({
  sayfa: z.coerce.number().int().min(1).max(10_000).catch(1),
  bas: z.iso.date().catch(""),
  bit: z.iso.date().catch(""),
  kisi: z.string().trim().max(254).catch(""),
  islem: z.string().max(64).catch(""),
});
const exportSchema = z.object({
  report: z.enum(reportKeys),
  from: z.string(),
  to: z.string(),
});
const change = z.record(z.string(), z.unknown()).nullable();
const logsSchema = z.array(
  z.object({
    id: z.string(),
    created_at: z.string(),
    actor_email: z.string().nullable(),
    action: z.string(),
    target: z.string().nullable(),
    before: change,
    after: change,
  }),
);

const dateFormat = new Intl.DateTimeFormat("tr-TR", {
  dateStyle: "medium",
  timeStyle: "short",
  timeZone: "Europe/Istanbul",
});

export default async function AuditPage({
  searchParams,
}: PageProps<"/yonetim/islem-gecmisi">) {
  await requirePermission("audit.read");
  const {
    sayfa: page,
    bas,
    bit,
    kisi,
    islem,
  } = filterSchema.parse(await searchParams);

  const supabase = await createClient();
  const { data, error } = await supabase.rpc("list_audit_logs", {
    p_page: page,
    p_from: bas || undefined,
    p_to: bit || undefined,
    p_actor: kisi || undefined,
    p_action: islem || undefined,
  });
  if (error) throw new Error(`İşlem geçmişi okunamadı: ${error.code}`);
  const rows = logsSchema.parse(data);
  const logs = rows.slice(0, PAGE_SIZE);
  const pageLink = (n: number) =>
    `?${new URLSearchParams({ bas, bit, kisi, islem, sayfa: String(n) })}`;

  return (
    <div className="space-y-6">
      <h1 className="font-baslik text-3xl font-bold">İşlem geçmişi</h1>
      <form className="grid items-end gap-3 sm:grid-cols-2">
        <Field label="Başlangıç" name="bas" type="date" defaultValue={bas} />
        <Field label="Bitiş" name="bit" type="date" defaultValue={bit} />
        <Field
          label="Yapan kişinin e-postası"
          name="kisi"
          type="email"
          defaultValue={kisi}
          maxLength={254}
        />
        <SelectField
          label="İşlem"
          name="islem"
          empty="Hepsi"
          options={auditActionOptions}
          defaultValue={islem}
        />
        <button className="min-h-11 rounded-xl border border-petrol px-4 font-semibold hover:bg-nane sm:col-span-2 sm:justify-self-start">
          Süz
        </button>
      </form>
      {logs.length === 0 && <p>Kayıt yok.</p>}
      <ol className="divide-y divide-gri/40">
        {logs.map((log) => {
          const role = log.after?.role ?? log.before?.role;
          return (
            <li key={log.id} className="space-y-1 py-4">
              <p className="font-semibold">
                {actionLabel(log.action)}
                {typeof role === "string" && `: ${roleLabel(role)}`}
              </p>
              <p className="break-words">
                {log.target ?? "—"}
                <span className="text-gri">
                  {" "}
                  · yapan: {log.actor_email ?? "sistem"}
                </span>
              </p>
              {log.action === "report.export" && (
                <ExportLine after={log.after} />
              )}
              {describeChange(log.before, log.after).map((line) => (
                <p key={line} className="text-sm break-words">
                  {line}
                </p>
              ))}
              <time dateTime={log.created_at} className="text-sm text-gri">
                {dateFormat.format(new Date(log.created_at))}
              </time>
            </li>
          );
        })}
      </ol>
      <nav aria-label="Sayfalar" className="flex justify-between">
        {page > 1 ? (
          <Link href={pageLink(page - 1)} className="underline">
            Daha yeni
          </Link>
        ) : (
          <span />
        )}
        {rows.length > PAGE_SIZE && (
          <Link href={pageLink(page + 1)} className="underline">
            Daha eski
          </Link>
        )}
      </nav>
    </div>
  );
}

function ExportLine({ after }: { after: Record<string, unknown> | null }) {
  const e = exportSchema.safeParse(after);
  if (!e.success) return null;
  return (
    <p className="text-sm">
      {reports[e.data.report].label} raporu · {formatDay(e.data.from)} –{" "}
      {formatDay(e.data.to)}
    </p>
  );
}
