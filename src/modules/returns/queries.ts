import "server-only";
import { z } from "zod";
import { createClient } from "@/lib/supabase";
import {
  returnKinds,
  returnReasons,
  returnStatuses,
  type ReturnStatus,
} from "./labels";
import { keys, orderReturnsSchema, returnDetailSchema } from "./schema";

export async function getOrderReturns(order: string) {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("order_returns", {
    p_order: order,
  });
  if (error) throw new Error(`İadeler okunamadı: ${error.code}`);
  return orderReturnsSchema.parse(data);
}

const row = z.object({
  id: z.string(),
  code: z.string(),
  kind: keys(returnKinds),
  reason: keys(returnReasons),
  status: keys(returnStatuses),
  created_at: z.string(),
  order_no: z.string(),
  units: z.number(),
});

export async function listReturns(filter: {
  status: ReturnStatus | "";
  query: string;
  page: number;
}) {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("list_returns", {
    p_status: filter.status || null,
    p_query: filter.query,
    p_page: filter.page,
  });
  if (error) throw new Error(`İadeler okunamadı: ${error.code}`);
  const rows = z.array(row).parse(data);
  return { rows: rows.slice(0, 25), hasNext: rows.length > 25 };
}

export async function getReturn(id: string) {
  if (!z.uuid().safeParse(id).success) return null;
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("return_detail", {
    p_request: id,
  });
  if (error) throw new Error(`İade okunamadı: ${error.code}`);
  return returnDetailSchema.nullable().parse(data);
}

export async function getReturnSummary() {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("return_summary").single();
  if (error) throw new Error(`İade özeti okunamadı: ${error.code}`);
  return z
    .object({
      cancellations: z.number(),
      open: z.number(),
      incoming: z.number(),
      received: z.number(),
      sending: z.number(),
    })
    .parse(data);
}
