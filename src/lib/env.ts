import "server-only";
import { z } from "zod";

/** Adres bu bilgisayarı mı gösteriyor? */
export const isLocalUrl = (url: string) =>
  ["127.0.0.1", "localhost"].includes(new URL(url).hostname);
const isLocal = isLocalUrl;

/** Boş bırakılan değer "yok" sayılır (testler .env.local'deki değeri böyle kapatır). */
const unlessEmpty = <T extends z.ZodType>(schema: T) =>
  z.preprocess((v) => (v === "" ? undefined : v), schema.optional());

export const envSchema = z
  .object({
    SUPABASE_URL: z.url(),
    SUPABASE_PUBLISHABLE_KEY: z.string().min(1),
    SITE_URL: z.url(),
    // E-posta kuyruğu için; yoksa ileti gönderilmez, kuyrukta bekler.
    SUPABASE_SECRET_KEY: z.string().min(1).optional(),
    // Yalnızca bu bilgisayardaki test posta kutusu.
    MAIL_URL: z.url().refine(isLocal).optional(),
    // Resend (e-posta sağlayıcısı). Yalnızca sunucuda; yerelde iletiler deneme adresine gider.
    RESEND_API_KEY: unlessEmpty(z.string().startsWith("re_")),
    // Gönderen: "Aliş Bebe <siparis@alisbebe.com>" veya yalnızca adres.
    MAIL_FROM: unlessEmpty(
      z
        .string()
        .regex(
          /^([^<>\r\n]+ <[^\s<>@]+@[^\s<>@]+\.[^\s<>@]+>|[^\s<>@]+@[^\s<>@]+\.[^\s<>@]+)$/,
        ),
    ),
    // Zamanlanmış e-posta gönderimini çağıran Vercel görevinin anahtarı.
    CRON_SECRET: unlessEmpty(z.string().min(32)),
    // Seçili ödeme sağlayıcısı; yoksa kart ödemesi kapalıdır.
    PAYMENT_PROVIDER: z.enum(["fake"]).optional(),
    FAKE_PAYMENT_SECRET: z.string().min(32).optional(),
  })
  .refine((v) => v.PAYMENT_PROVIDER !== "fake" || isLocal(v.SITE_URL), {
    message: "Sahte ödeme sağlayıcısı yalnızca yerelde çalışır.",
  })
  // Yayında misafir siparişi, istek sınırı ve e-posta kuyruğu gizli anahtarla çalışır.
  .refine((v) => isLocal(v.SITE_URL) || !!v.SUPABASE_SECRET_KEY, {
    message: "Yayında SUPABASE_SECRET_KEY zorunludur.",
  })
  .refine((v) => !v.RESEND_API_KEY || !!v.MAIL_FROM, {
    message: "RESEND_API_KEY ile MAIL_FROM da verilmelidir.",
  })
  // Yayında e-posta sessizce durmasın: sağlayıcı ve zamanlanmış gönderim zorunlu.
  .refine(
    (v) => isLocal(v.SITE_URL) || (!!v.RESEND_API_KEY && !!v.CRON_SECRET),
    { message: "Yayında RESEND_API_KEY, MAIL_FROM ve CRON_SECRET zorunludur." },
  );

let cached: z.infer<typeof envSchema> | undefined;

/** Ortam değişkenleri. İlk kullanımda doğrulanır; böylece derleme anahtarsız da çalışır. */
export function env() {
  return (cached ??= envSchema.parse(process.env));
}

/** Oturum çerezi tarayıcıdaki betiklere kapalıdır. */
export function cookieOptions() {
  return {
    httpOnly: true,
    sameSite: "lax" as const,
    secure: env().SITE_URL.startsWith("https://"),
    path: "/",
  };
}
