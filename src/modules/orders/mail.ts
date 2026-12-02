import "server-only";
import { z } from "zod";
import { env } from "@/lib/env";
import { createServiceClient } from "@/lib/supabase";
import { composeMail, jobSchema } from "./mail-text";
import { mailProvider } from "./mail-provider";

/** claim_emails bir seferde en fazla bu kadar ileti verir. */
export const MAIL_BATCH = 10;

/**
 * Bekleyen iletileri gönderir; işlemden sonra `after` ile ve zamanlanmış görevle çağrılır.
 * Hata siparişi etkilemez: ileti kuyrukta kalır, 5 dakika sonra yeniden denenir.
 * Kuyruktan alınan ileti sayısını döner.
 */
export async function sendPendingEmails(): Promise<number> {
  const supabase = createServiceClient();
  const provider = mailProvider();
  if (!supabase || !provider) return 0;
  try {
    const { data, error } = await supabase.rpc("claim_emails");
    if (error) throw new Error(error.code);
    const jobs = z.array(jobSchema).parse(data);
    for (const job of jobs) {
      const mail = composeMail(job, env().SITE_URL);
      const sent = mail
        ? await provider.send({ id: job.id, to: job.email, ...mail })
        : true;
      await supabase.rpc("finish_email", { p_id: job.id, p_sent: sent });
    }
    return jobs.length;
  } catch (error) {
    console.error("E-posta kuyruğu işlenemedi:", (error as Error).message);
    return 0;
  }
}
