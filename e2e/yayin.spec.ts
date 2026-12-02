import { randomInt } from "node:crypto";
import { expect, test, type Page } from "@playwright/test";
import { newEmail, signIn, signUpAndConfirm, sql } from "./yardim";

// Aşama 13: güvenlik başlığı (CSP), istek sınırı, IP kaydı ve hesap silme.

/** Testin kendine ait, başka testlerle karışmayan IP'si (deneme için ayrılmış 198.18.0.0/15). */
const newIp = () => `198.18.${randomInt(0, 256)}.${randomInt(1, 255)}`;
const withIp = (page: Page, ip = newIp()) =>
  page.setExtraHTTPHeaders({ "x-forwarded-for": ip }).then(() => ip);

const TOO_MANY = "Çok fazla deneme yapıldı";

test("CSP: betikler yalnızca isteğe özel şifreyle çalışır", async ({
  page,
}) => {
  const violations: string[] = [];
  page.on("console", (m) => {
    if (m.type() === "error" && /Content Security Policy/.test(m.text())) {
      violations.push(m.text());
    }
  });
  const nonces = new Set<string>();
  for (const path of ["/", "/giris", "/kayit", "/sepet", "/sifremi-unuttum"]) {
    await page.goto(path);
    const response = await page.request.get(path);
    const csp = response.headers()["content-security-policy"];
    const script = csp.split("; ").find((d) => d.startsWith("script-src"));
    expect(script, path).not.toMatch(/unsafe-(inline|eval)/);
    const nonce = /'nonce-([^']+)'/.exec(script ?? "")?.[1];
    expect(nonce, path).toBeTruthy();
    nonces.add(nonce!);
    // Sunucunun gönderdiği her betik bu şifreyi taşır. Sonradan bu betiklerin eklediği
    // betikler şifresizdir; 'strict-dynamic' onlara izin verir.
    const tags = (await response.text()).match(/<script\b[^>]*>/g) ?? [];
    expect(tags.length, path).toBeGreaterThan(0);
    for (const tag of tags) expect(tag, path).toContain(`nonce="${nonce}"`);
  }
  expect(nonces.size).toBe(5); // her istekte yeni şifre

  // Betikler çalışıyor: üyelik formu tarayıcıda denetlenir (bunu betik yazar).
  await page.goto("/giris");
  await page.getByRole("button", { name: "Giriş yap" }).click();
  await expect(page.getByLabel("E-posta")).toHaveAttribute(
    "aria-invalid",
    "true",
  );
  expect(violations).toEqual([]);
});

test("hatalı şifre sınırı: aynı e-postaya 10 hatadan sonra giriş durur", async ({
  page,
}, info) => {
  test.skip(info.project.name !== "masaustu");
  const email = newEmail();
  await signUpAndConfirm(page, email);
  await page.context().clearCookies();
  for (let n = 1; n <= 10; n++) {
    await withIp(page); // Her deneme başka IP'den: yalnızca e-posta sınırı sınanır.
    await signIn(page, email, "yanlis-sifre-1");
    await expect(
      page.getByRole("alert").filter({ hasText: "E-posta veya şifre hatalı." }),
    ).toBeVisible();
  }
  await withIp(page);
  await signIn(page, email);
  await expect(
    page.getByRole("alert").filter({ hasText: TOO_MANY }),
  ).toBeVisible();
  await expect(page).toHaveURL(/\/giris/);
});

test("arama sınırı: aynı IP'den dakikada 60 arama", async ({ page }, info) => {
  test.skip(info.project.name !== "masaustu");
  test.slow();
  // Pencere dakika başında sıfırlanır; sınır dakikanın ilk yarısında sınanır.
  const second = new Date().getSeconds();
  if (second > 20) await page.waitForTimeout((61 - second) * 1000);
  const ip = await withIp(page);
  for (let n = 1; n <= 60; n++) {
    const body = await (
      await page.request.get(`/ara?q=tulum${n}`, {
        headers: { "x-forwarded-for": ip },
      })
    ).text();
    expect(body, `${n}. arama`).not.toContain(TOO_MANY);
  }
  await page.goto("/ara?q=tulum");
  await expect(
    page.getByRole("alert").filter({ hasText: TOO_MANY }),
  ).toBeVisible();
  // Başka IP etkilenmez.
  await withIp(page);
  await page.goto("/ara?q=tulum");
  await expect(page.getByText(TOO_MANY)).toHaveCount(0);
});

test("hesap silme: kişisel bilgiler silinir, giriş kapanır, IP kaydedilir", async ({
  page,
}) => {
  const email = newEmail();
  await signUpAndConfirm(page, email);
  const ip = await withIp(page);
  const id = sql(`select id from auth.users where email = '${email}'`);
  sql(`insert into public.addresses (user_id, title, recipient, phone, city, district, line, is_default)
       values ('${id}', 'Ev', 'Deneme Kişi', '+905550000001', 'Eskişehir', 'Odunpazarı', 'Deneme Mahallesi 1. Sokak No 1', true);`);

  await page.goto("/hesap");
  await page.getByRole("button", { name: "Hesabımı sil" }).click();
  // Kutu işaretlenmeden gönderilmez.
  await expect(page).toHaveURL("/hesap");
  await page.getByLabel("Hesabımın silineceğini anladım").check();
  page.once("dialog", (d) => d.accept());
  await page.getByRole("button", { name: "Hesabımı sil" }).click();
  await expect(page).toHaveURL("/giris?hesap=silindi");
  await expect(page.getByRole("status")).toContainText("Hesabınız silindi.");

  expect(
    sql(`select full_name || '|' || (deleted_at is not null) || '|' || is_active
         from public.profiles where id = '${id}'`),
  ).toBe("|true|false");
  expect(
    sql(`select count(*) from public.addresses where user_id = '${id}'`),
  ).toBe("0");
  expect(sql(`select count(*) from auth.users where email = '${email}'`)).toBe(
    "0",
  );
  expect(
    sql(`select host(ip) from public.audit_logs
         where action = 'account.deleted' and entity_id = '${id}'`),
  ).toBe(ip);

  await signIn(page, email);
  await expect(
    page.getByRole("alert").filter({ hasText: "E-posta veya şifre hatalı." }),
  ).toBeVisible();

  // Aynı e-postayla yeniden üye olunabilir; yeni hesap boş başlar.
  await signUpAndConfirm(page, email);
  expect(
    sql(`select count(*) from public.profiles p join auth.users u on u.id = p.id
         where u.email = '${email}' and p.deleted_at is null`),
  ).toBe("1");
});

test("personel hesabını buradan silemez", async ({ page }, info) => {
  test.skip(info.project.name !== "masaustu");
  const email = newEmail();
  await signUpAndConfirm(page, email);
  await expect(
    page.getByRole("heading", { name: "Hesabımı sil" }),
  ).toBeVisible();
  sql(`insert into public.user_roles (user_id, role_id)
       select u.id, r.id from auth.users u, public.roles r
       where u.email = '${email}' and r.key = 'customer_service'`);
  await page.goto("/hesap");
  await expect(
    page.getByRole("heading", { name: "Hesabım", level: 1 }),
  ).toBeVisible();
  await expect(page.getByRole("heading", { name: "Hesabımı sil" })).toHaveCount(
    0,
  );
});
