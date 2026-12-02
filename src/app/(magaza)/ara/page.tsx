import type { Metadata } from "next";
import { headers } from "next/headers";
import { SEARCH_LIMITED, TOO_MANY } from "@/lib/rate-limit";
import { ProductList } from "@/modules/shop/list";
import { parseFilter, parseQuery } from "@/modules/shop/params";

export const instant = false;

export async function generateMetadata({
  searchParams,
}: PageProps<"/ara">): Promise<Metadata> {
  const query = parseQuery(await searchParams);
  return { title: query ? `“${query}” araması` : "Tüm ürünler" };
}

export default async function SearchPage({ searchParams }: PageProps<"/ara">) {
  const raw = await searchParams;
  const query = parseQuery(raw);
  // Arama IP başına dakikada sınırlıdır; sayımı src/proxy.ts yapar.
  const allowed = !(await headers()).has(SEARCH_LIMITED);

  return (
    <div className="mx-auto max-w-6xl space-y-6 px-4 py-6">
      <h1 className="font-baslik text-4xl font-bold break-words">
        {query ? `“${query}” için sonuçlar` : "Tüm ürünler"}
      </h1>
      {allowed ? (
        <ProductList
          path="/ara"
          query={query || undefined}
          filter={parseFilter(raw)}
        />
      ) : (
        <p role="alert" className="rounded-xl bg-white p-4">
          {TOO_MANY}
        </p>
      )}
    </div>
  );
}
