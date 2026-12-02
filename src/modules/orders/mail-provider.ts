import "server-only";
import { env, isLocalUrl } from "@/lib/env";

export type MailMessage = {
  /** Kuyruktaki iletinin kimliği; aynı ileti sağlayıcıda bir kez gönderilir. */
  id: string;
  to: string;
  subject: string;
  text: string;
};

/** Bütün e-posta sağlayıcıları bu arayüzle konuşur. Gönderildiyse true; değilse ileti kuyrukta kalır. */
export interface MailProvider {
  name: string;
  send(message: MailMessage): Promise<boolean>;
}

/** Resend'in deneme adresi: ileti kabul edilir ama kimseye gitmez. */
export const RESEND_TEST_INBOX = "delivered@resend.dev";
const TIMEOUT = 10_000;

/** Bu bilgisayardaki test posta kutusu (Mailpit). */
export function mailpit(url: string, from: string): MailProvider {
  const { name, email } = splitAddress(from);
  return {
    name: "mailpit",
    async send(m) {
      try {
        const response = await fetch(new URL("/api/v1/send", url), {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({
            From: { Email: email, Name: name },
            To: [{ Email: m.to }],
            Subject: m.subject,
            Text: m.text,
          }),
          signal: AbortSignal.timeout(TIMEOUT),
        });
        return response.ok;
      } catch {
        return false;
      }
    },
  };
}

/**
 * Resend. Yerelde (test) her ileti deneme adresine gider: sahte test adreslerine
 * gönderim, alan adının itibarını bozar.
 */
export function resend(
  apiKey: string,
  from: string,
  test: boolean,
): MailProvider {
  return {
    name: "resend",
    async send(m) {
      try {
        const response = await fetch("https://api.resend.com/emails", {
          method: "POST",
          headers: {
            authorization: `Bearer ${apiKey}`,
            "content-type": "application/json",
            // Kuyruk aynı iletiyi yeniden denerse Resend ikinci kez göndermez (24 saat).
            "idempotency-key": `outbox-${m.id}`,
          },
          body: JSON.stringify({
            from,
            to: [test ? RESEND_TEST_INBOX : m.to],
            subject: m.subject,
            text: m.text,
          }),
          signal: AbortSignal.timeout(TIMEOUT),
        });
        if (!response.ok) {
          // Yalnızca durum kodu; alıcı bilgisi kayda yazılmaz.
          console.error("Resend iletiyi kabul etmedi:", response.status);
        }
        return response.ok;
      } catch {
        return false;
      }
    },
  };
}

const LOCAL_FROM = "Aliş Bebe <siparis@alisbebe.test>";

/** Ayarlı sağlayıcı: Resend anahtarı varsa Resend, yoksa yerel test kutusu, o da yoksa hiçbiri. */
export function mailProvider(
  e: Pick<
    ReturnType<typeof env>,
    "RESEND_API_KEY" | "MAIL_FROM" | "MAIL_URL" | "SITE_URL"
  > = env(),
): MailProvider | null {
  if (e.RESEND_API_KEY && e.MAIL_FROM) {
    return resend(e.RESEND_API_KEY, e.MAIL_FROM, isLocalUrl(e.SITE_URL));
  }
  if (e.MAIL_URL) return mailpit(e.MAIL_URL, e.MAIL_FROM ?? LOCAL_FROM);
  return null;
}

/** "Ad <adres>" veya yalnızca adres. */
function splitAddress(value: string) {
  const match = /^(.*?)\s*<([^<>]+)>$/.exec(value);
  return match
    ? { name: match[1], email: match[2] }
    : { name: "", email: value };
}
