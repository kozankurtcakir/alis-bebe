import { z } from "zod";

const kurus = z.number().int();
const count = z.number().int().nonnegative();
const variant = {
  product: z.string(),
  color: z.string().nullable(),
  size: z.string().nullable(),
};

export const salesSchema = z.object({
  orders: count,
  subtotal: kurus,
  shipping: kurus,
  gift: kurus,
  cod: kurus,
  discount: kurus,
  total: kurus,
  refunds: kurus,
  other_refunds: kurus,
  net: kurus,
  excluded: z.object({ orders: count, total: kurus }),
  by_payment: z.array(
    z.object({ key: z.string(), orders: count, total: kurus }),
  ),
  by_delivery: z.array(
    z.object({ key: z.string(), orders: count, total: kurus }),
  ),
  by_refund_method: z.array(
    z.object({
      key: z.string(),
      refunds: count,
      returns: kurus,
      other: kurus,
    }),
  ),
  vat: z.array(z.object({ bps: count, gross: kurus, vat: kurus, base: kurus })),
  days: z.array(
    z.object({ day: z.string(), orders: count, total: kurus, refunds: kurus }),
  ),
});
export type Sales = z.output<typeof salesSchema>;

export const productsSchema = z.object({
  sold_qty: count,
  returned_qty: count,
  top: z.array(z.object({ ...variant, qty: count, amount: kurus })),
  returned: z.array(z.object({ ...variant, qty: count })),
  reasons: z.array(
    z.object({ reason: z.string(), requests: count, qty: count }),
  ),
});
export type Products = z.output<typeof productsSchema>;

export const stockSchema = z.object({
  variants: count,
  on_hand: count,
  reserved: count,
  critical: count,
  out: count,
  movements: z.array(
    z.object({ reason: z.string(), count, in: count, out: count }),
  ),
  slow_count: count,
  slow: z.array(z.object({ ...variant, available: count })),
});
export type Stock = z.output<typeof stockSchema>;

export const profitSchema = z.object({
  base: kurus,
  cost: kurus,
  profit: kurus,
  uncosted_base: kurus,
  uncosted_variants: count,
  stock_value: kurus,
  stock_uncosted: count,
});
export type Profit = z.output<typeof profitSchema>;
