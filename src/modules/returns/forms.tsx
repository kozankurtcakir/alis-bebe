import { Field, SelectField, TextArea } from "@/components/fields";
import { PanelForm, type PanelState } from "@/components/panel-form";
import { reasonOptions } from "./labels";
import type { Held } from "./schema";

type Action = (state: PanelState, form: FormData) => Promise<PanelState>;

const variantName = (v: { color: string | null; size: string | null }) =>
  [v.color, v.size].filter(Boolean).join(" · ");

const counts = (max: number) =>
  Array.from({ length: max + 1 }, (_, n) => ({
    value: String(n),
    label: String(n),
  }));

/** İade ve değişim ayrı formlardır; müşteri ve personel aynı formu kullanır. */
export function ReturnForms({
  action,
  hidden,
  held,
}: {
  action: Action;
  hidden: Record<string, string>;
  held: Held[];
}) {
  const swappable = held.filter((h) => h.choices.length > 0);
  const forms = [
    { kind: "return", title: "Ürün iade et", items: held },
    { kind: "exchange", title: "Beden veya renk değiştir", items: swappable },
  ].filter((f) => f.items.length > 0);

  return forms.map((f) => (
    <details key={f.kind} className="rounded-xl border border-gri/40 p-3">
      <summary className="min-h-11 py-2 font-semibold">{f.title}</summary>
      <PanelForm
        action={action}
        hidden={{ ...hidden, kind: f.kind }}
        submit={f.kind === "return" ? "İade talebi aç" : "Değişim talebi aç"}
      >
        {f.items.map((h) => {
          const key = `${h.item}:${h.variant}`;
          const name = `${h.name} ${variantName(h)}`.trim();
          return (
            <div key={key} className="space-y-2 border-b border-gri/40 pb-3">
              <p className="font-semibold break-words">{name}</p>
              <SelectField
                label={`Adet: ${name}`}
                name={`qty:${key}`}
                defaultValue="0"
                options={counts(h.quantity)}
              />
              {f.kind === "exchange" && (
                <SelectField
                  label={`Yeni seçim: ${name}`}
                  name={`new:${key}`}
                  empty="Seçin"
                  defaultValue=""
                  options={h.choices.map((c) => ({
                    value: c.id,
                    label: variantName(c),
                  }))}
                />
              )}
            </div>
          );
        })}
        <SelectField
          label="Neden"
          name="reason"
          empty="Seçin"
          defaultValue=""
          options={reasonOptions}
          required
        />
        <TextArea
          label="Açıklama"
          name="note"
          maxLength={500}
          hint="“Diğer” seçildiyse zorunlu."
        />
      </PanelForm>
    </details>
  ));
}

export const ReturnLines = ({
  items,
}: {
  items: {
    name: string;
    color: string | null;
    size: string | null;
    quantity: number;
    new_color: string | null;
    new_size: string | null;
    sku?: string;
    new_sku?: string | null;
  }[];
}) => (
  <ul className="space-y-1">
    {items.map((i, n) => (
      <li key={n} className="break-words">
        {i.quantity} × {i.name} (
        {[variantName(i), i.sku].filter(Boolean).join(" · ")})
        {i.new_size !== null &&
          ` → ${[variantName({ color: i.new_color, size: i.new_size }), i.new_sku].filter(Boolean).join(" · ")}`}
      </li>
    ))}
  </ul>
);

export function AccountForm({
  action,
  hidden,
  account,
}: {
  action: Action;
  hidden: Record<string, string>;
  account: { holder: string; iban: string } | null;
}) {
  return (
    <PanelForm
      action={action}
      hidden={hidden}
      submit={account ? "Hesabı değiştir" : "Hesabı kaydet"}
      resetOnOk
    >
      {account && (
        <p className="break-words">
          Kayıtlı hesap: {account.holder} · {account.iban}
        </p>
      )}
      <Field label="Hesap sahibi" name="holder" required maxLength={100} />
      <Field
        label="IBAN"
        name="iban"
        required
        maxLength={40}
        hint="Yalnızca para iadesi için kullanılır, iade bitince silinir."
      />
    </PanelForm>
  );
}
