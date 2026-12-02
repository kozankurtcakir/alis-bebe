import "server-only";
import { createServiceClient } from "./supabase";

export { ipFromHeaders, requestIp } from "./supabase";

/**
 * İşlem başına sınırlar (Aşama 13'te onaylanan başlangıç değerleri). Pencere sabittir:
 * süre dolunca sayaç sıfırlanır. Değiştirmek için bu tablo güncellenir.
 */
export const LIMITS = {
  login_ip: { max: 30, seconds: 15 * 60 },
  login_fail: { max: 10, seconds: 15 * 60 }, // e-posta başına, yalnızca hatalı şifre sayılır
  mfa_fail: { max: 10, seconds: 15 * 60 }, // kullanıcı başına, yalnızca hatalı kod sayılır
  signup_ip: { max: 10, seconds: 60 * 60 },
  reset_ip: { max: 10, seconds: 60 * 60 },
  reset_email: { max: 3, seconds: 60 * 60 },
  order_ip: { max: 5, seconds: 10 * 60 },
  cart_ip: { max: 20, seconds: 60 * 60 }, // yeni misafir sepeti
  search_ip: { max: 60, seconds: 60 },
  webhook_fail: { max: 30, seconds: 60 }, // imzası tutmayan ödeme bildirimi
} as const;

export type LimitName = keyof typeof LIMITS;

export const TOO_MANY =
  "Çok fazla deneme yapıldı. Lütfen biraz sonra yeniden deneyin.";

/** Proxy aramayı durdurduğunda sayfaya bu başlıkla söyler. */
export const SEARCH_LIMITED = "x-arama-siniri";

/**
 * Sayacı artırır (veya `count: false` ile yalnızca bakar). Sınır aşıldıysa false.
 * Kişi (IP, e-posta) yoksa veya sayaç çalışmıyorsa işlem durdurulmaz; site açık kalır.
 */
export async function withinLimit(
  name: LimitName,
  subject: string | null,
  { count = true }: { count?: boolean } = {},
): Promise<boolean> {
  if (!subject) return true;
  const service = createServiceClient();
  if (!service) return true;
  const { max, seconds } = LIMITS[name];
  const { data, error } = await service.rpc("rate_limit_hit", {
    p_bucket: name,
    p_subject: subject,
    p_max: max,
    p_seconds: seconds,
    p_count: count,
  });
  if (error) {
    console.error("İstek sınırına bakılamadı:", error.code, error.message);
    return true;
  }
  return data !== false;
}
