import type { Metadata } from "next";
import Link from "next/link";
import { CheckField, Field } from "@/components/fields";
import { PanelForm } from "@/components/panel-form";
import { deleteAccount, saveProfile } from "@/modules/account/actions";
import { getProfile } from "@/modules/account/queries";
import { formatPhone } from "@/modules/account/validation";
import { requireUser } from "@/modules/auth/access";
import { signOut } from "@/modules/auth/actions";

export const instant = false;
export const metadata: Metadata = { title: "Hesabım" };

export default async function AccountPage() {
  const access = await requireUser();
  const profile = await getProfile();

  return (
    <div className="max-w-md space-y-6">
      <h1 className="font-baslik text-3xl font-bold">Hesabım</h1>
      <p className="break-words">{access.email}</p>
      {access.isStaff && (
        <Link
          href="/yonetim"
          className="inline-flex min-h-11 items-center underline"
        >
          Yönetim paneli
        </Link>
      )}
      <PanelForm action={saveProfile} submit="Kaydet">
        <Field
          label="Ad soyad"
          name="full_name"
          defaultValue={profile.full_name}
          autoComplete="name"
          required
          minLength={2}
          maxLength={100}
        />
        <Field
          label="Cep telefonu (isteğe bağlı)"
          name="phone"
          type="tel"
          defaultValue={profile.phone ? formatPhone(profile.phone) : ""}
          autoComplete="tel"
          maxLength={30}
          hint="Örnek: 0555 000 00 00"
        />
      </PanelForm>
      <Link
        href="/sifre-yenile"
        className="inline-flex min-h-11 items-center underline"
      >
        Şifremi değiştir
      </Link>
      <form action={signOut}>
        <button className="min-h-12 underline">Çıkış yap</button>
      </form>
      {!access.isStaff && (
        <section aria-labelledby="hesap-sil" className="space-y-3">
          <h2 id="hesap-sil" className="font-baslik text-xl font-bold">
            Hesabımı sil
          </h2>
          <p>
            Adınız, telefonunuz, adresleriniz, favorileriniz ve sepetiniz
            silinir; ileti izinleriniz kapanır ve bu e-postayla bir daha giriş
            yapamazsınız. Verdiğiniz siparişlerin bilgileri yasal saklama
            süresi boyunca saklanır. Açık siparişiniz veya iadeniz varken hesap
            silinemez. Bu işlem geri alınamaz.
          </p>
          <PanelForm
            action={deleteAccount}
            submit="Hesabımı sil"
            confirm="Hesabınız kalıcı olarak silinecek. Emin misiniz?"
          >
            <CheckField
              label="Hesabımın silineceğini anladım"
              name="onay"
              required
            />
          </PanelForm>
        </section>
      )}
    </div>
  );
}
