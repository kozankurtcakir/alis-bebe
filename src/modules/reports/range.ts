/** Rapor tarih aralığı. Günler Türkiye saatine göredir; bitiş günü dahildir. */

export const MAX_DAYS = 366;

const ISO = /^\d{4}-\d{2}-\d{2}$/;
const DAY = 86_400_000;

const toTime = (day: string) =>
  ISO.test(day) ? Date.parse(`${day}T00:00:00Z`) : Number.NaN;

const isDay = (day: string) => {
  const t = toTime(day);
  return !Number.isNaN(t) && new Date(t).toISOString().startsWith(day);
};

/** Türkiye'de bugünün tarihi: "2026-11-29" */
export const todayInTurkey = (now = new Date()) =>
  new Intl.DateTimeFormat("en-CA", { timeZone: "Europe/Istanbul" }).format(now);

/** Varsayılan aralık: ayın başından bugüne. */
export function defaultRange(now = new Date()) {
  const to = todayInTurkey(now);
  return { from: `${to.slice(0, 8)}01`, to };
}

/** Geçen ayın ilk ve son günü. */
export function lastMonth(now = new Date()) {
  const [y, m] = todayInTurkey(now).split("-").map(Number);
  const first = new Date(Date.UTC(y, m - 2, 1));
  const last = new Date(Date.UTC(y, m - 1, 0));
  return {
    from: first.toISOString().slice(0, 10),
    to: last.toISOString().slice(0, 10),
  };
}

export type Range = { from: string; to: string };

/** Adres satırındaki aralığı denetler; boşsa varsayılanı verir. */
export function parseRange(
  input: { bas?: unknown; bit?: unknown },
  now = new Date(),
): { range: Range; error?: string } {
  const fallback = defaultRange(now);
  const from = typeof input.bas === "string" ? input.bas : "";
  const to = typeof input.bit === "string" ? input.bit : "";
  if (!from && !to) return { range: fallback };
  const range = { from: from || fallback.from, to: to || fallback.to };
  if (!isDay(range.from) || !isDay(range.to)) {
    return { range, error: "Tarihler geçersiz." };
  }
  const days = (toTime(range.to) - toTime(range.from)) / DAY + 1;
  if (days < 1) {
    return { range, error: "Başlangıç, bitişten sonra olamaz." };
  }
  if (days > MAX_DAYS) {
    return { range, error: `En fazla ${MAX_DAYS} gün seçilebilir.` };
  }
  return { range };
}

/** "2020-03-01" → "01.03.2020" */
export const formatDay = (day: string) => day.split("-").reverse().join(".");
