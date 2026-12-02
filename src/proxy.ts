import { createServerClient } from "@supabase/ssr";
import { NextResponse, type NextRequest } from "next/server";
import { buildCsp, newNonce } from "@/lib/csp";
import { cookieOptions, env } from "@/lib/env";
import { ipFromHeaders, SEARCH_LIMITED, withinLimit } from "@/lib/rate-limit";

/**
 * Her sayfa isteğinde çalışır: güvenlik başlığını (CSP) bu isteğe özel şifreyle yazar
 * ve süresi dolan oturumu yeniler. Yetki kararı burada değil, sunucuda ve veritabanında verilir.
 */
export async function proxy(request: NextRequest) {
  const nonce = newNonce();
  const csp = buildCsp(nonce, process.env.NODE_ENV === "development");
  // Next, sayfayı çizerken şifreyi istekteki başlıktan okur ve kendi betiklerine ekler.
  const headers = new Headers(request.headers);
  headers.set("x-nonce", nonce);
  headers.set("Content-Security-Policy", csp);
  headers.delete(SEARCH_LIMITED);
  // Arama sayfası kendi içinde değil burada sayılır: sayfa çizimi bir istekte birden çok kez
  // çalışabilir, proxy bir kez çalışır.
  if (await searchLimited(request)) headers.set(SEARCH_LIMITED, "1");
  const next = () => NextResponse.next({ request: { headers } });

  let response = next();
  const supabase = createServerClient(
    env().SUPABASE_URL,
    env().SUPABASE_PUBLISHABLE_KEY,
    {
      cookieOptions: cookieOptions(),
      cookies: {
        getAll: () => request.cookies.getAll(),
        setAll(list) {
          for (const { name, value } of list) request.cookies.set(name, value);
          headers.set("cookie", request.cookies.toString());
          response = next();
          for (const { name, value, options } of list) {
            response.cookies.set(name, value, options);
          }
        },
      },
    },
  );
  await supabase.auth.getClaims();

  const shop = await resolveShopPath(request, supabase);
  if (shop.status === "moved") {
    response = withCookies(NextResponse.redirect(shop.url, 301), response);
  } else if (shop.status === "missing") {
    // Var olmayan iç adrese yönlenir: Next "bulunamadı" sayfasını 404 koduyla çizer.
    response = withCookies(
      NextResponse.rewrite(new URL("/_bulunamadi", request.url), {
        request: { headers },
      }),
      response,
    );
  }

  response.headers.set("Content-Security-Policy", csp);
  response.headers.set("Cache-Control", "private, no-store");
  return response;
}

/** Arama (?q=) IP başına sınırlıdır; önceden yükleme (prefetch) sayılmaz. */
async function searchLimited(request: NextRequest) {
  if (request.nextUrl.pathname !== "/ara") return false;
  if (!request.nextUrl.searchParams.get("q")?.trim()) return false;
  if (request.headers.has("next-router-prefetch")) return false;
  return !(await withinLimit("search_ip", ipFromHeaders(request.headers)));
}

const SHOP_PATH = /^\/(urun|kategori)\/([^/]+)\/?$/;

/**
 * Ürün ve kategori adresi mağazada var mı? Sayfa akarak çizildiği için "bulunamadı" kodu (404)
 * sayfanın içinden verilemez; bu yüzden burada sorulur. Adres değiştiyse yeni adrese gider.
 */
async function resolveShopPath(
  request: NextRequest,
  supabase: ReturnType<typeof createServerClient>,
): Promise<{ status: "ok" | "missing" } | { status: "moved"; url: URL }> {
  const match = SHOP_PATH.exec(request.nextUrl.pathname);
  if (!match) return { status: "ok" };
  let slug: string;
  try {
    slug = decodeURIComponent(match[2]);
  } catch {
    return { status: "missing" };
  }
  const { data, error } = await supabase.rpc("shop_resolve", {
    p_kind: match[1] === "urun" ? "product" : "category",
    p_slug: slug,
  });
  // Soru yanıtlanamazsa sayfa her zamanki gibi çizilir.
  if (error || (data !== null && typeof data !== "string")) {
    return { status: "ok" };
  }
  if (data === null) return { status: "missing" };
  if (data === slug) return { status: "ok" };
  const url = request.nextUrl.clone();
  url.pathname = `/${match[1]}/${encodeURIComponent(data)}`;
  return { status: "moved", url };
}

/** Yenilenen oturum çerezi yeni cevapta da gider. */
function withCookies(target: NextResponse, source: NextResponse) {
  for (const cookie of source.cookies.getAll()) target.cookies.set(cookie);
  return target;
}

export const config = {
  // Sayfalar. Derlenmiş dosyalar, ürün görselleri ve ödeme bildirimi betik çalıştırmaz.
  matcher: [
    "/((?!_next/static|_next/image|gorsel/|api/|icon\\.svg|favicon\\.ico).*)",
  ],
};
