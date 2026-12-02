import {
  catalogActionKeys,
  catalogActionLabel,
} from "@/modules/catalog/labels";

export const roleLabels = {
  super_admin: "Super Admin",
  admin: "Admin",
  product_manager: "Ürün Yöneticisi",
  stock_manager: "Stok Yöneticisi",
  order_manager: "Sipariş Yöneticisi",
  customer_service: "Müşteri Hizmetleri",
} as const;

export type StaffRole = keyof typeof roleLabels;

export const staffRoles = Object.keys(roleLabels) as StaffRole[];

/** Yalnızca Super Admin'in (roles.manage) yönetebildiği roller. */
export const adminRoles: readonly string[] = ["super_admin", "admin"];

export const roleLabel = (key: string) => roleLabels[key as StaffRole] ?? key;

const actionLabels: Record<string, string> = {
  "role.assign": "Rol verildi",
  "role.revoke": "Rol kaldırıldı",
  "role.bootstrap": "İlk Super Admin oluşturuldu",
  "user.activate": "Hesap açıldı",
  "user.deactivate": "Hesap kapatıldı",
  "stock.critical_level": "Kritik stok seviyesi değişti",
  "import.apply": "Excel dosyası uygulandı",
  "mfa.reset": "İki adımlı doğrulama sıfırlandı",
  "settings.update": "Ayar değişti",
  "report.export": "Rapor indirildi",
  "refund_account.revealed": "İade IBAN'ı gösterildi",
  "account.deleted": "Üye hesabını sildi",
};

export const actionLabel = (key: string) =>
  actionLabels[key] ?? catalogActionLabel(key) ?? key;

/** İşlem geçmişi süzgecinin seçenekleri, ada göre sıralı. */
export const auditActionOptions = [
  ...Object.keys(actionLabels),
  ...catalogActionKeys,
]
  .map((value) => ({ value, label: actionLabel(value) }))
  .sort((a, b) => a.label.localeCompare(b.label, "tr"));
