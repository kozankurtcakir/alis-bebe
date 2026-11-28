import type { Metadata } from "next";
import Link from "next/link";
import { z } from "zod";
import { Field, SelectField } from "@/components/fields";
import { requirePermission } from "@/modules/auth/access";
import { formatDate } from "@/modules/orders/labels";
import {
  returnKinds,
  returnReasons,
  returnStatuses,
  type ReturnStatus,
} from "@/modules/returns/labels";
import { listReturns } from "@/modules/returns/queries";

export const metadata: Metadata = { title: "İadeler" };

const statuses = Object.keys(returnStatuses) as ReturnStatus[];
const filterSchema = z.object({
  ara: z.string().max(100).catch(""),
  durum: z.enum(["", ...statuses]).catch(""),
  sayfa: z.coerce.number().int().min(1).max(10_000).catch(1),
});

export default async function ReturnsPage({
  searchParams,
}: PageProps<"/yonetim/iadeler">) {
  await requirePermission(["returns.receive", "returns.open"]);
  const { ara, durum, sayfa } = filterSchema.parse(await searchParams);
  const { rows, hasNext } = await listReturns({
    status: durum,
    query: ara,
    page: sayfa,
  });
  const pageLink = (page: number) =>
    `?${new URLSearchParams({ ara, durum, sayfa: String(page) })}`;

  return (
    <div className="space-y-6">
      <h1 className="font-baslik text-3xl font-bold">İadeler</h1>
      <form className="grid items-end gap-3 sm:grid-cols-[1fr_auto_auto]">
        <Field
          label="İade kodu veya sipariş no"
          name="ara"
          type="search"
          defaultValue={ara}
          maxLength={100}
        />
        <SelectField
          label="Durum"
          name="durum"
          empty="Hepsi"
          options={statuses.map((value) => ({
            value,
            label: returnStatuses[value],
          }))}
          defaultValue={durum}
        />
        <button className="min-h-11 rounded-xl border border-petrol px-4 font-semibold hover:bg-nane">
          Ara
        </button>
      </form>
      {rows.length === 0 && <p>İade bulunamadı.</p>}
      <ul className="divide-y divide-gri/40 border-y border-gri/40">
        {rows.map((r) => (
          <li key={r.id} aria-label={r.code} className="py-3">
            <Link
              href={`/yonetim/iadeler/${r.id}`}
              className="inline-flex min-h-11 items-center font-semibold underline underline-offset-4"
            >
              {r.code}
            </Link>
            <p className="break-words">
              {r.order_no} · {r.units} adet · {formatDate(r.created_at)}
            </p>
            <p className="text-sm text-gri">
              {returnKinds[r.kind]} · {returnReasons[r.reason]} ·{" "}
              {returnStatuses[r.status]}
            </p>
          </li>
        ))}
      </ul>
      <nav aria-label="Sayfalar" className="flex justify-between">
        {sayfa > 1 ? (
          <Link href={pageLink(sayfa - 1)} className="underline">
            Önceki
          </Link>
        ) : (
          <span />
        )}
        {hasNext && (
          <Link href={pageLink(sayfa + 1)} className="underline">
            Sonraki
          </Link>
        )}
      </nav>
    </div>
  );
}
