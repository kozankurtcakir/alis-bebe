import { z } from "zod";
import {
  cancellationStatuses,
  refundMethods,
  refundStatuses,
  returnKinds,
  returnReasons,
  returnStatuses,
} from "./labels";

export const keys = <T extends Record<string, string>>(o: T) =>
  z.enum(Object.keys(o) as [keyof T & string, ...(keyof T & string)[]]);

const text = z.string().nullable();

export const lineSchema = z.object({
  item: z.string(),
  variant: z.string(),
  name: z.string(),
  color: text,
  size: text,
  quantity: z.number(),
  unit_price: z.number(),
  new_color: text,
  new_size: text,
});
export const staffLine = lineSchema.extend({
  sku: z.string(),
  new_sku: text,
  sellable: z.number().nullable(),
  damaged: z.number().nullable(),
  disputed: z.number().nullable(),
});
export type StaffLine = z.infer<typeof staffLine>;

const held = z.object({
  item: z.string(),
  variant: z.string(),
  name: z.string(),
  color: text,
  size: text,
  quantity: z.number(),
  unit_price: z.number(),
  choices: z.array(z.object({ id: z.string(), color: text, size: text })),
});
export type Held = z.infer<typeof held>;

const account = z.object({ holder: z.string(), iban: z.string() }).nullable();
const tracking = z
  .object({ carrier: z.string(), tracking_no: z.string(), url: text })
  .nullable();

/** Müşterinin sipariş sayfasındaki iade alanları. */
export const customerReturns = {
  cancellation: z
    .object({ status: keys(cancellationStatuses), note: text })
    .nullable(),
  can_request_cancel: z.boolean(),
  can_return: z.boolean(),
  return_until: text,
  held: z.array(held),
  returns: z.array(
    z.object({
      id: z.string(),
      code: text,
      kind: keys(returnKinds),
      reason: keys(returnReasons),
      status: keys(returnStatuses),
      store_pays: z.boolean().nullable(),
      decision_note: text,
      created_at: z.string(),
      items: z.array(lineSchema),
      shipment: tracking,
    }),
  ),
  refunds: z.array(
    z.object({
      id: z.string(),
      amount: z.number(),
      method: keys(refundMethods),
      status: z.enum(["pending", "done"]),
      done_at: text,
    }),
  ),
  account,
  needs_account: z.boolean(),
};
export type CustomerReturns = z.infer<z.ZodObject<typeof customerReturns>>;

/** Panelde siparişin iade bölümü. */
export const orderReturnsSchema = z.object({
  cancellations: z.array(
    z.object({
      id: z.string(),
      reason: z.string(),
      status: keys(cancellationStatuses),
      note: text,
      by: text,
      created_at: z.string(),
    }),
  ),
  returns: z.array(
    z.object({
      id: z.string(),
      code: z.string(),
      kind: keys(returnKinds),
      reason: keys(returnReasons),
      status: keys(returnStatuses),
      created_at: z.string(),
      items: z.array(staffLine),
      quote: z.number(),
      cap: z.number(),
    }),
  ),
  refunds: z.array(
    z.object({
      id: z.string(),
      amount: z.number(),
      method: keys(refundMethods),
      status: keys(refundStatuses),
      reference: text,
      error_code: text,
      code: text,
      requested_by: z.string(),
      approved_by: text,
      created_at: z.string(),
      done_at: text,
    }),
  ),
  attempts: z.array(
    z.object({
      id: z.string(),
      ref: text,
      status: z.string(),
      left: z.number(),
    }),
  ),
  paid: z.number(),
  refundable: z.number(),
  account,
  cod_waiting: z.boolean(),
  held: z.array(held),
  can_open: z.boolean(),
  late: z.boolean(),
});
export type OrderReturns = z.infer<typeof orderReturnsSchema>;

export const returnDetailSchema = z.object({
  id: z.string(),
  code: z.string(),
  kind: keys(returnKinds),
  reason: keys(returnReasons),
  note: text,
  status: keys(returnStatuses),
  store_pays: z.boolean().nullable(),
  decision_note: text,
  created_at: z.string(),
  received_at: text,
  order_id: z.string(),
  order_no: z.string(),
  delivery_method: z.string(),
  opened_by: text,
  decided_by: text,
  received_by: text,
  inspected_by: text,
  items: z.array(staffLine),
  shipment: z
    .object({
      id: z.string(),
      our_ref: z.string(),
      status: z.enum([
        "created",
        "handed_over",
        "delivered",
        "returned",
        "cancelled",
      ]),
      carrier_id: text,
      carrier: text,
      tracking_no: text,
    })
    .nullable(),
});
export type ReturnDetail = z.infer<typeof returnDetailSchema>;
