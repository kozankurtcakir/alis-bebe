// Yayındaki sitenin güvenlik ayarlarını dışarıdan denetler. Yalnızca okur (GET);
// anahtar istemez, veri yazmaz. Yerelde üretim derlemesine karşı da çalışır.
// Kullanım: npm run yayin-denetimi -- https://alisbebe.com
const arg = process.argv[2];
if (!arg) {
  console.error("Kullanım: npm run yayin-denetimi -- https://alisbebe.com");
  process.exit(1);
}
const base = new URL(arg);
const local = ["localhost", "127.0.0.1", "[::1]"].includes(base.hostname);

const results = [];
const check = (name, ok, detail = "") => results.push({ name, ok, detail });
const get = (path) =>
  fetch(new URL(path, base), {
    redirect: "manual",
    signal: AbortSignal.timeout(15_000),
  });
const directive = (csp, name) =>
  (csp ?? "")
    .split(";")
    .map((d) => d.trim())
    .find((d) => d.startsWith(`${name} `));

async function run() {
  check(
    local ? "Adres https (yerelde gerekmez)" : "Adres https",
    base.protocol === "https:" || local,
    base.protocol,
  );

  const home = await get("/");
  const headers = home.headers;
  check("Ana sayfa açılıyor (200)", home.status === 200, String(home.status));

  const csp = headers.get("content-security-policy");
  const script = directive(csp, "script-src") ?? "";
  const nonce = /'nonce-([^']+)'/.exec(script)?.[1];
  check(
    "CSP: betikler isteğe özel şifreyle",
    Boolean(nonce),
    script || "CSP yok",
  );
  check(
    "CSP: satır içi betik ve eval kapalı",
    Boolean(script) && !/unsafe-(inline|eval)/.test(script),
    script,
  );
  check(
    "CSP: başka site çerçeveleyemez",
    directive(csp, "frame-ancestors") === "frame-ancestors 'none'",
  );
  check(
    "CSP: eklenti (object) kapalı",
    directive(csp, "object-src") === "object-src 'none'",
  );

  const html = await home.text();
  const tags = html.match(/<script\b[^>]*>/g) ?? [];
  const bare = tags.filter((t) => !nonce || !t.includes(`nonce="${nonce}"`));
  check(
    "Sayfadaki her betik şifreyi taşıyor",
    tags.length > 0 && bare.length === 0,
    `${tags.length} betik, ${bare.length} şifresiz`,
  );

  const second = await get("/");
  await second.body?.cancel();
  const again = directive(
    second.headers.get("content-security-policy"),
    "script-src",
  );
  check(
    "Her istekte yeni şifre",
    Boolean(nonce) && Boolean(again) && again !== script,
  );

  check(
    "HSTS (tarayıcı yalnızca https ile bağlanır)",
    /max-age=\d{7,}/.test(headers.get("strict-transport-security") ?? ""),
    headers.get("strict-transport-security") ?? "yok",
  );
  check("nosniff", headers.get("x-content-type-options") === "nosniff");
  check("Referrer-Policy", Boolean(headers.get("referrer-policy")));
  check(
    "Sunucu yazılımı gizli (X-Powered-By yok)",
    !headers.has("x-powered-by"),
  );
  check(
    "Sayfa önbelleğe alınmıyor",
    /no-store/.test(headers.get("cache-control") ?? ""),
    headers.get("cache-control") ?? "yok",
  );

  const missing = await get(`/urun/olmayan-urun-${Date.now()}`);
  await missing.body?.cancel();
  check("Olmayan ürün 404", missing.status === 404, String(missing.status));

  const image = await get("/gorsel/yok.webp");
  await image.body?.cancel();
  check(
    "Görsel adresinde betik çalışmaz",
    directive(image.headers.get("content-security-policy"), "default-src") ===
      "default-src 'none'",
  );

  if (!local) {
    const plain = new URL("/", base);
    plain.protocol = "http:";
    const r = await fetch(plain, {
      redirect: "manual",
      signal: AbortSignal.timeout(15_000),
    });
    await r.body?.cancel();
    const location = r.headers.get("location") ?? "";
    check(
      "http isteği https'e yönleniyor",
      r.status >= 300 && r.status < 400 && location.startsWith("https://"),
      `${r.status} ${location}`,
    );
  }
}

try {
  await run();
} catch (error) {
  check("Siteye ulaşılabiliyor", false, error.cause?.code ?? error.message);
}

for (const r of results) {
  const detail = r.ok || !r.detail ? "" : ` (${r.detail})`;
  console.log(`${r.ok ? "✓" : "✗"} ${r.name}${detail}`);
}
const failed = results.filter((r) => !r.ok).length;
console.log(
  failed ? `\n${failed} denetim geçmedi.` : "\nTüm denetimler geçti.",
);
// process.exit yerine: açık bağlantılar kapanırken çıkmak Windows'ta Node'u çökertiyor.
process.exitCode = failed ? 1 : 0;
