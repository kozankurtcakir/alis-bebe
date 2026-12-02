import "server-only";
import { createServerClient } from "@supabase/ssr";
import { createClient as createSupabaseClient } from "@supabase/supabase-js";
import { cookies, headers } from "next/headers";
import { connection } from "next/server";
import { parseClientIp } from "./client-ip";
import { cookieOptions, env, isLocalUrl } from "./env";

/** İstek başlıklarından güvenilir IP; yoksa null. */
export const ipFromHeaders = (h: Headers) =>
  parseClientIp(h, {
    onVercel: process.env.VERCEL === "1",
    local: isLocalUrl(env().SITE_URL),
  });

/** Bu isteği gönderenin güvenilir IP'si; yoksa null. */
export const requestIp = async () => ipFromHeaders(await headers());

/** Veritabanı, işlem geçmişine ve sözleşme onayına IP'yi bu başlıktan yazar. */
const ipHeader = (ip: string | null): Record<string, string> =>
  ip ? { "x-client-ip": ip } : {};

/** Ziyaretçi yetkisiyle çalışır; oturum ve çerez okumaz. */
export async function createPublicClient() {
  await connection(); // Fiyat ve stok her istekte güncel okunur; derleme veritabanı istemez.
  return createSupabaseClient(
    env().SUPABASE_URL,
    env().SUPABASE_PUBLISHABLE_KEY,
    {
      auth: {
        persistSession: false,
        autoRefreshToken: false,
        detectSessionInUrl: false,
      },
    },
  );
}

/**
 * Gizli anahtarla çalışır: e-posta kuyruğu, kart bildirimi, misafir siparişi, istek sınırı
 * ve hesap silmenin ikinci adımı içindir. Anahtar yoksa null.
 */
export function createServiceClient(ip: string | null = null) {
  const key = env().SUPABASE_SECRET_KEY;
  if (!key) return null;
  return createSupabaseClient(env().SUPABASE_URL, key, {
    global: { headers: ipHeader(ip) },
    auth: {
      persistSession: false,
      autoRefreshToken: false,
      detectSessionInUrl: false,
    },
  });
}

/** Giriş yapan kişinin yetkisiyle çalışan istemci; RLS her sorguda geçerlidir. */
export async function createClient() {
  await connection(); // Oturum önceden hazırlanmaz, yalnızca gerçek istekte okunur.
  const store = await cookies();
  const ip = await requestIp();

  return createServerClient(
    env().SUPABASE_URL,
    env().SUPABASE_PUBLISHABLE_KEY,
    {
      global: { headers: ipHeader(ip) },
      cookieOptions: cookieOptions(),
      cookies: {
        getAll: () => store.getAll(),
        setAll(list) {
          try {
            for (const { name, value, options } of list) {
              store.set(name, value, options);
            }
          } catch {
            // Sayfa çizilirken çerez yazılamaz; yenilemeyi proxy.ts yapar.
          }
        },
      },
    },
  );
}

/** Oturum çerezi var mı? Geçerli olup olmadığına veritabanı karar verir. */
export const hasSessionCookie = async () =>
  (await cookies()).getAll().some((c) => c.name.startsWith("sb-"));
