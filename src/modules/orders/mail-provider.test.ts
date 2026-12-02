import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
const mocks = vi.hoisted(() => ({
  env: vi.fn(),
  sendPendingEmails: vi.fn(),
}));
vi.mock("@/lib/env", async (original) => ({
  ...(await original<typeof import("@/lib/env")>()),
  env: mocks.env,
}));
vi.mock("./mail", () => ({
  MAIL_BATCH: 10,
  sendPendingEmails: mocks.sendPendingEmails,
}));

const { mailpit, mailProvider, resend, RESEND_TEST_INBOX } =
  await import("./mail-provider");
const { GET } = await import("@/app/api/eposta/route");

const message = {
  id: "11111111-2222-3333-4444-555555555555",
  to: "musteri@ornek.com",
  subject: "Siparişiniz alındı",
  text: "Merhaba",
};

let fetchMock: ReturnType<typeof vi.fn>;
beforeEach(() => {
  fetchMock = vi.fn(async () => new Response("{}", { status: 200 }));
  vi.stubGlobal("fetch", fetchMock);
});
afterEach(() => {
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

const sentRequest = () => {
  const [url, init] = fetchMock.mock.calls[0] as [string | URL, RequestInit];
  return {
    url: String(url),
    headers: new Headers(init.headers),
    body: JSON.parse(String(init.body)),
  };
};

describe("Resend", () => {
  const from = "Aliş Bebe <siparis@alisbebe.com>";

  it("iletiyi anahtar ve tekrar anahtarıyla gönderir", async () => {
    expect(await resend("re_anahtar", from, false).send(message)).toBe(true);
    const { url, headers, body } = sentRequest();
    expect(url).toBe("https://api.resend.com/emails");
    expect(headers.get("authorization")).toBe("Bearer re_anahtar");
    expect(headers.get("idempotency-key")).toBe(`outbox-${message.id}`);
    expect(body).toEqual({
      from,
      to: ["musteri@ornek.com"],
      subject: "Siparişiniz alındı",
      text: "Merhaba",
    });
  });

  it("aynı ileti yeniden denenince aynı tekrar anahtarını kullanır", async () => {
    const provider = resend("re_anahtar", from, false);
    await provider.send(message);
    await provider.send(message);
    const keys = fetchMock.mock.calls.map(([, init]) =>
      new Headers((init as RequestInit).headers).get("idempotency-key"),
    );
    expect(keys).toHaveLength(2);
    expect(new Set(keys).size).toBe(1);
  });

  it("yerelde her ileti deneme adresine gider", async () => {
    await resend("re_anahtar", from, true).send(message);
    expect(sentRequest().body.to).toEqual([RESEND_TEST_INBOX]);
  });

  it("reddedilen ileti kuyrukta kalır; kayda alıcı yazılmaz", async () => {
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    fetchMock.mockResolvedValueOnce(new Response("{}", { status: 429 }));
    expect(await resend("re_anahtar", from, false).send(message)).toBe(false);
    expect(log).toHaveBeenCalledWith(expect.any(String), 429);
    expect(JSON.stringify(log.mock.calls)).not.toContain(message.to);
  });

  it("bağlantı kurulamazsa ileti kuyrukta kalır", async () => {
    fetchMock.mockRejectedValueOnce(new TypeError("fetch failed"));
    expect(await resend("re_anahtar", from, false).send(message)).toBe(false);
  });
});

describe("yerel test kutusu", () => {
  it("Mailpit biçiminde gönderir", async () => {
    await mailpit("http://127.0.0.1:54324", "Aliş Bebe <a@b.test>").send(
      message,
    );
    const { url, body } = sentRequest();
    expect(url).toBe("http://127.0.0.1:54324/api/v1/send");
    expect(body.From).toEqual({ Email: "a@b.test", Name: "Aliş Bebe" });
    expect(body.To).toEqual([{ Email: "musteri@ornek.com" }]);
  });
});

describe("sağlayıcı seçimi", () => {
  const local = "http://localhost:3000";

  it("Resend anahtarı varsa Resend; yerelde deneme adresine", async () => {
    const p = mailProvider({
      RESEND_API_KEY: "re_anahtar",
      MAIL_FROM: "a@alisbebe.com",
      MAIL_URL: "http://127.0.0.1:54324",
      SITE_URL: local,
    });
    expect(p?.name).toBe("resend");
    await p?.send(message);
    expect(sentRequest().body.to).toEqual([RESEND_TEST_INBOX]);
  });

  it("yayında gerçek alıcıya gider", async () => {
    await mailProvider({
      RESEND_API_KEY: "re_anahtar",
      MAIL_FROM: "a@alisbebe.com",
      SITE_URL: "https://alisbebe.com",
    })?.send(message);
    expect(sentRequest().body.to).toEqual([message.to]);
  });

  it("yalnızca test kutusu varsa o, hiçbiri yoksa gönderim yok", () => {
    expect(
      mailProvider({ MAIL_URL: "http://127.0.0.1:54324", SITE_URL: local })
        ?.name,
    ).toBe("mailpit");
    expect(mailProvider({ SITE_URL: local })).toBeNull();
  });
});

describe("zamanlanmış gönderim adresi", () => {
  const secret = "g".repeat(40);
  const call = (authorization?: string) =>
    GET(
      new Request("http://localhost/api/eposta", {
        headers: authorization ? { authorization } : {},
      }),
    );

  beforeEach(() => {
    mocks.sendPendingEmails.mockReset();
    mocks.env.mockReturnValue({ CRON_SECRET: secret });
  });

  it("anahtar ayarlı değilse adres yok sayılır", async () => {
    mocks.env.mockReturnValue({});
    expect((await call(`Bearer ${secret}`)).status).toBe(404);
    expect(mocks.sendPendingEmails).not.toHaveBeenCalled();
  });

  it("anahtarsız veya yanlış anahtarla gönderim yapılmaz", async () => {
    for (const auth of [
      undefined,
      "Bearer yanlis",
      secret,
      `Bearer ${secret}x`,
    ]) {
      expect((await call(auth)).status, String(auth)).toBe(401);
    }
    expect(mocks.sendPendingEmails).not.toHaveBeenCalled();
  });

  it("kuyruk boşalana kadar tur atar", async () => {
    mocks.sendPendingEmails
      .mockResolvedValueOnce(10)
      .mockResolvedValueOnce(10)
      .mockResolvedValueOnce(3);
    const response = await call(`Bearer ${secret}`);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ processed: 23 });
    expect(mocks.sendPendingEmails).toHaveBeenCalledTimes(3);
  });

  it("kuyruk hiç boşalmasa da en fazla 10 tur", async () => {
    mocks.sendPendingEmails.mockResolvedValue(10);
    expect(await (await call(`Bearer ${secret}`)).json()).toEqual({
      processed: 100,
    });
    expect(mocks.sendPendingEmails).toHaveBeenCalledTimes(10);
  });
});
