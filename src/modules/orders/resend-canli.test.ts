import { describe, expect, it, vi } from "vitest";

// Gerçek Resend'e istek atar; yalnızca elle istenince çalışır (ücretsiz pakette günlük sınır var):
//   PowerShell: $env:RESEND_CANLI="1"; npx vitest run src/modules/orders/resend-canli.test.ts
// İnternete ara sunucu (proxy) üzerinden çıkılıyorsa önce: $env:NODE_USE_ENV_PROXY="1"
// Anahtar .env.local'den okunur, ekrana yazılmaz. İleti yalnızca Resend'in deneme adresine gider.
vi.mock("server-only", () => ({}));

const live = process.env.RESEND_CANLI === "1";
if (live) process.loadEnvFile(".env.local");
const { resend } = await import("./mail-provider");

describe.skipIf(!live)("Resend canlı deneme (yalnızca deneme adresine)", () => {
  const key = process.env.RESEND_API_KEY ?? "";
  const from = process.env.MAIL_FROM ?? "";

  it("ileti gider; aynı ileti yeniden denenince ikinci kez gönderilmez", async () => {
    expect(key.startsWith("re_"), ".env.local'de RESEND_API_KEY yok").toBe(
      true,
    );
    expect(from, ".env.local'de MAIL_FROM yok").not.toBe("");
    // test = true: alıcı ne olursa olsun ileti delivered@resend.dev'e gider.
    const provider = resend(key, from, true);
    const message = {
      id: crypto.randomUUID(),
      to: "kimse@ornek.test",
      subject: "Aliş Bebe canlı deneme",
      text: `Bu bir deneme iletisidir (${new Date().toISOString()}).`,
    };
    expect(await provider.send(message)).toBe(true);
    // Aynı tekrar anahtarı: Resend ilk gönderimin cevabını döner, yeni ileti göndermez.
    // Doğrulama: Resend panelinde (Emails) bu denemeden yalnızca bir ileti görünür.
    expect(await provider.send(message)).toBe(true);
  });

  it("yanlış anahtarla ileti gitmez ve kuyrukta kalır", async () => {
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    const sent = await resend("re_yanlis_anahtar", from, true).send({
      id: crypto.randomUUID(),
      to: "kimse@ornek.test",
      subject: "Gitmemeli",
      text: "Gitmemeli",
    });
    expect(sent).toBe(false);
    expect(log).toHaveBeenCalledWith(expect.any(String), 401);
  });
});
