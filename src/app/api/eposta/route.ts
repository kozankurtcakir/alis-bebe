import { createHash, timingSafeEqual } from "node:crypto";
import { env } from "@/lib/env";
import { MAIL_BATCH, sendPendingEmails } from "@/modules/orders/mail";

/** Bir çağrıda en fazla bu kadar tur (10 × 10 ileti); kalan sonraki çağrıya kalır. */
const MAX_ROUNDS = 10;

/**
 * Vercel'in zamanlanmış görevi (vercel.json) bekleyen e-postaları buradan gönderir.
 * Vercel, CRON_SECRET'ı "Authorization: Bearer …" başlığıyla yollar; başka kimse çağıramaz.
 */
export async function GET(request: Request) {
  // Başlık önce okunur: Next bu adresi derlemede önceden çizmez, her istekte çalıştırır.
  const given = request.headers.get("authorization") ?? "";
  const secret = env().CRON_SECRET;
  if (!secret) return new Response(null, { status: 404 });
  if (!sameSecret(given, `Bearer ${secret}`)) {
    return new Response(null, { status: 401 });
  }

  let sent = 0;
  for (let round = 0; round < MAX_ROUNDS; round++) {
    const n = await sendPendingEmails();
    sent += n;
    if (n < MAIL_BATCH) break;
  }
  return Response.json({ processed: sent });
}

/** Sabit sürede karşılaştırır; uzunluk farkı da süreden anlaşılmaz. */
function sameSecret(a: string, b: string) {
  const hash = (s: string) => createHash("sha256").update(s).digest();
  return timingSafeEqual(hash(a), hash(b));
}
