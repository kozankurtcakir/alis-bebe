import { isIP } from "node:net";

type Where = { onVercel: boolean; local: boolean };

/**
 * İsteği gönderen kişinin IP adresi; güvenilemiyorsa null.
 *
 * - Vercel'de `x-forwarded-for` başlığını Vercel yazar; kişinin gönderdiği değer silinir.
 * - Bu bilgisayarda (yerel) başlık testlerin gönderdiğidir; yoksa adres yerel ağdır, sayılmaz.
 * - Başka bir sunucuda başlığa güvenilemez: null.
 */
export function parseClientIp(headers: Headers, where: Where): string | null {
  if (!where.onVercel && !where.local) return null;
  const first = headers.get("x-forwarded-for")?.split(",")[0]?.trim() ?? "";
  if (!isIP(first)) return null;
  if (where.local && ["127.0.0.1", "::1"].includes(first)) return null;
  return first;
}
