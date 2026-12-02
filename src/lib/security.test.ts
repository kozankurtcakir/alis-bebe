import { describe, expect, it, vi } from "vitest";
import { parseClientIp } from "./client-ip";
import { buildCsp, newNonce } from "./csp";
import { envSchema } from "./env";

vi.mock("server-only", () => ({}));

describe("CSP", () => {
  it("yayında satır içi betiğe ve eval'e izin vermez", () => {
    const csp = buildCsp("abc", false);
    const script = csp.split("; ").find((d) => d.startsWith("script-src"));
    expect(script).toBe("script-src 'self' 'nonce-abc' 'strict-dynamic'");
    expect(csp).toContain("object-src 'none'");
    expect(csp).toContain("frame-ancestors 'none'");
    expect(csp).toContain("form-action 'self'");
    expect(csp).toContain("base-uri 'self'");
  });

  it("geliştirmede yalnızca eval eklenir", () => {
    expect(buildCsp("abc", true)).toContain(
      "script-src 'self' 'nonce-abc' 'strict-dynamic' 'unsafe-eval'",
    );
  });

  it("şifre her seferinde farklı ve yeterince uzun", () => {
    const all = new Set(Array.from({ length: 200 }, newNonce));
    expect(all.size).toBe(200);
    for (const n of all) expect(n).toMatch(/^[A-Za-z0-9+/]{24}$/);
  });
});

describe("istemci IP'si", () => {
  const h = (xff?: string) =>
    new Headers(xff === undefined ? {} : { "x-forwarded-for": xff });
  const vercel = { onVercel: true, local: false };
  const local = { onVercel: false, local: true };
  const elsewhere = { onVercel: false, local: false };

  it("Vercel'de ilk adres alınır", () => {
    expect(parseClientIp(h("203.0.113.7"), vercel)).toBe("203.0.113.7");
    expect(parseClientIp(h(" 2001:db8::1 , 10.0.0.1"), vercel)).toBe(
      "2001:db8::1",
    );
  });

  it("bozuk veya boş başlık kabul edilmez", () => {
    for (const v of ["", "x", "999.1.1.1", "1.2.3.4/8", "<script>"]) {
      expect(parseClientIp(h(v), vercel)).toBeNull();
    }
    expect(parseClientIp(h(), vercel)).toBeNull();
  });

  it("yerelde başlık yoksa veya yerel ağsa sayılmaz", () => {
    expect(parseClientIp(h(), local)).toBeNull();
    expect(parseClientIp(h("127.0.0.1"), local)).toBeNull();
    expect(parseClientIp(h("::1"), local)).toBeNull();
    expect(parseClientIp(h("203.0.113.9"), local)).toBe("203.0.113.9");
  });

  it("başka sunucuda başlığa güvenilmez", () => {
    expect(parseClientIp(h("203.0.113.7"), elsewhere)).toBeNull();
  });
});

describe("ortam", () => {
  const base = {
    SUPABASE_URL: "https://ornek.supabase.co",
    SUPABASE_PUBLISHABLE_KEY: "k",
    SITE_URL: "https://alisbebe.com",
  };

  const live = {
    ...base,
    SUPABASE_SECRET_KEY: "s",
    RESEND_API_KEY: "re_deneme",
    MAIL_FROM: "Aliş Bebe <siparis@alisbebe.com>",
    CRON_SECRET: "x".repeat(32),
  };

  it("yayında gizli anahtar, e-posta sağlayıcısı ve görev anahtarı zorunlu", () => {
    expect(envSchema.safeParse(live).success).toBe(true);
    for (const key of [
      "SUPABASE_SECRET_KEY",
      "RESEND_API_KEY",
      "MAIL_FROM",
      "CRON_SECRET",
    ] as const) {
      const rest: Record<string, string> = { ...live };
      delete rest[key];
      expect(envSchema.safeParse(rest).success, key).toBe(false);
    }
  });

  it("e-posta ayarları denetlenir", () => {
    const bad = [
      { RESEND_API_KEY: "sk_baska" },
      { CRON_SECRET: "kisa" },
      { MAIL_URL: "https://posta.ornek.com" },
      { MAIL_FROM: "adres-degil" },
      // Başlığa satır eklenemez.
      { MAIL_FROM: "Aliş Bebe\r\nBcc: x@y.com <siparis@alisbebe.com>" },
    ];
    for (const over of bad) {
      expect(envSchema.safeParse({ ...live, ...over }).success).toBe(false);
    }
    expect(
      envSchema.safeParse({ ...live, MAIL_FROM: "siparis@alisbebe.com" })
        .success,
    ).toBe(true);
  });

  it("boş bırakılan e-posta ayarı yok sayılır; yayında yine zorunlu", () => {
    const empty = { RESEND_API_KEY: "", MAIL_FROM: "", CRON_SECRET: "" };
    const local = envSchema.safeParse({
      ...live,
      ...empty,
      SITE_URL: "http://localhost:3100",
    });
    expect(local.success).toBe(true);
    expect(local.data?.RESEND_API_KEY).toBeUndefined();
    expect(envSchema.safeParse({ ...live, ...empty }).success).toBe(false);
  });

  it("yerelde gizli anahtarsız da çalışır", () => {
    expect(
      envSchema.safeParse({ ...base, SITE_URL: "http://localhost:3000" })
        .success,
    ).toBe(true);
  });
});
