import { expect, test } from "@playwright/test";

test("ana sayfa Türkçe açılır ve yatay taşmaz", async ({ page }) => {
  const errors: string[] = [];
  page.on("console", (m) => m.type() === "error" && errors.push(m.text()));
  page.on("pageerror", (e) => errors.push(e.message));

  await page.goto("/");

  await expect(page.locator("html")).toHaveAttribute("lang", "tr");
  await expect(page.getByRole("heading", { level: 1 })).toBeVisible();
  const overflow = await page.evaluate(
    () => document.documentElement.scrollWidth - window.innerWidth,
  );
  expect(overflow).toBeLessThanOrEqual(0);
  expect(errors).toEqual([]);
});

test("güvenlik başlıkları gönderilir", async ({ request }) => {
  const headers = (await request.get("/")).headers();

  expect(headers["content-security-policy"]).toContain(
    "frame-ancestors 'none'",
  );
  expect(headers["x-content-type-options"]).toBe("nosniff");
  expect(headers["strict-transport-security"]).toBe("max-age=63072000");
  expect(headers["x-powered-by"]).toBeUndefined();

  // Proxy'nin çalışmadığı yollar (görsel, derlenmiş dosya) betik çalıştırmaz.
  const image = (await request.get("/gorsel/yok.webp")).headers();
  expect(image["content-security-policy"]).toContain("default-src 'none'");
});
