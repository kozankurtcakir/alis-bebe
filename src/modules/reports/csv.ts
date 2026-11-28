/**
 * Türkçe Excel'in doğrudan açtığı CSV: noktalı virgül ayırıcı, ondalık virgül, UTF-8 BOM.
 * Metin hücresi "=", "+", "-", "@" ile başlarsa formül sayılmasın diye başına ' eklenir.
 */

export type Cell = string | number | { tl: number } | null;

/** Kuruş → "1090,00"; binlik ayırıcı yok. */
export function csvMoney(kurus: number) {
  if (!Number.isSafeInteger(kurus)) {
    throw new RangeError("Tutar kuruş cinsinden tam sayı olmalıdır.");
  }
  const abs = Math.abs(kurus);
  const text = `${Math.trunc(abs / 100)},${String(abs % 100).padStart(2, "0")}`;
  return kurus < 0 ? `-${text}` : text;
}

const quote = (text: string) =>
  /[;"\r\n]/.test(text) || text !== text.trim()
    ? `"${text.replaceAll('"', '""')}"`
    : text;

export function csvCell(cell: Cell) {
  if (cell === null) return "";
  if (typeof cell === "number") return String(cell);
  if (typeof cell === "object") return csvMoney(cell.tl);
  return quote(/^[=+\-@\t\r]/.test(cell) ? `'${cell}` : cell);
}

export const toCsv = (rows: Cell[][]) =>
  `﻿${rows.map((row) => row.map(csvCell).join(";")).join("\r\n")}\r\n`;
