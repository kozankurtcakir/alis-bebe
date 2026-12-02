import type { NextConfig } from "next";

// Sayfaların CSP başlığını src/proxy.ts her istekte yazar. Proxy'nin çalışmadığı yollar
// (derlenmiş dosyalar, ürün görselleri, ödeme bildirimi) betik çalıştırmaz; onlara en sıkı kural.
const assetCsp = "default-src 'none'; img-src 'self'; style-src 'self'; frame-ancestors 'none'";

const nextConfig: NextConfig = {
  poweredByHeader: false,
  cacheComponents: true,
  partialPrefetching: true,
  experimental: {
    // Ürün görseli 4 MB; fazlası form alanlarının payıdır. Vercel'in sınırı 4,5 MB.
    serverActions: { bodySizeLimit: "4400kb" },
  },
  turbopack: {
    rules: {
      "*.css": {
        loaders: ["@tailwindcss/turbopack"],
        as: "*.css",
      },
    },
  },
  async headers() {
    return [
      {
        source: "/(_next/static|_next/image|gorsel|api)/:path*",
        headers: [{ key: "Content-Security-Policy", value: assetCsp }],
      },
      {
        source: "/(.*)",
        headers: [
          { key: "X-Content-Type-Options", value: "nosniff" },
          // Tarayıcı siteye iki yıl boyunca yalnızca https ile bağlanır (http'de yok sayılır).
          {
            key: "Strict-Transport-Security",
            value: "max-age=63072000",
          },
          { key: "Referrer-Policy", value: "strict-origin-when-cross-origin" },
          {
            key: "Permissions-Policy",
            value: "camera=(), microphone=(), geolocation=()",
          },
        ],
      },
    ];
  },
};

export default nextConfig;
