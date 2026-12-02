# Yayın listesi (Aşama 14 için hazırlık)

Bu liste Aşama 14'te sırayla uygulanır. Ücretli adımları (Vercel Pro, Supabase Pro, alan adı) proje sahibi onaylar ve satın alır.

## 1. Hesaplar

- [ ] Supabase Pro projesi (bölge kararı KVKK görüşüne bağlı; `docs/asamalar.md`)
- [ ] E-posta sağlayıcısı seçildi (`docs/eposta-secimi.md`); alan adında SPF, DKIM, DMARC kayıtları
- [ ] Vercel Pro ekibi; GitHub deposu bağlanır
- [ ] `alisbebe.com` satın alındı; DNS Vercel'e yönlendi

## 2. Veritabanı

- [ ] `npx supabase link` ve `npx supabase db push` ile tüm migration'lar uygulanır
- [ ] pgTAP testleri yayın veritabanına karşı **çalıştırılmaz** (sahte veri yazarlar); yerelde geçmiş olmaları yeterli
- [ ] İlk Super Admin: kişi önce siteden üye olur; sonra Supabase panelindeki SQL düzenleyicide `select private.bootstrap_super_admin('kisi@alanadi');` çalıştırılır (`npm run ilk-yonetici` yalnızca yerel veritabanında çalışır). İkinci Super Admin panelden rol verilerek eklenir; ikisinde iki adımlı doğrulama açık
- [ ] Zamanlanmış görevler (`cron.job`) listede: IP silme, istek sınırı temizliği, EFT süresi ve diğerleri
- [ ] Günlük yedek açık; bir yedekten deneme projesine **geri yükleme denenir**; sonra `cron.job` listesi kontrol edilir (aşağıdaki prova notu)
- [ ] Ürün görselleri ayrıca yedeklenir: Supabase'in veritabanı yedeği yalnızca görsellerin kaydını içerir, dosyanın kendisini içermez (Supabase belgelerine göre; yayında doğrulanacak). Özgün fotoğraf saklanmadığı için görsel kaybı geri getirilemez. Görsel yedeği için betik Aşama 14'te yazılacak

## 3. Supabase Auth ayarları (panelden)

- [ ] Site adresi ve izinli yönlendirme adresleri `https://alisbebe.com`
- [ ] E-posta onayı açık; SMTP olarak Resend: sunucu `smtp.resend.com`, port 465, kullanıcı `resend`, şifre Resend anahtarı (Auth için ayrı anahtar açılması önerilir). Gönderen `MAIL_FROM` ile aynı alan adından
- [ ] Üyelik ve şifre e-postalarının Türkçe şablonları panele yüklenir (`supabase/templates/confirmation.html` ve `recovery.html`; yerel ayarlar panele kendiliğinden gitmez)
- [ ] IP başına sınırlar yükseltilir: `sign_in_sign_ups`, `token_refresh`, `token_verifications`. Bütün istekler Vercel sunucusundan geldiği için Supabase tek IP görür; kişi başına sınırı uygulama koyar
- [ ] İki adımlı doğrulama (TOTP) açık

## 4. Vercel ortam değişkenleri (yalnızca "Production")

- [ ] `SUPABASE_URL`, `SUPABASE_PUBLISHABLE_KEY`
- [ ] `SUPABASE_SECRET_KEY` (zorunlu; uygulama bu olmadan açılmaz). Hiçbir yere yazılmaz, yalnızca Vercel panelinde
- [ ] `SITE_URL=https://alisbebe.com`
- [ ] `MAIL_URL` **tanımlanmaz**: yalnızca yerel test kutusunu kabul eder, yerel olmayan adreste uygulama açılmaz
- [ ] `RESEND_API_KEY` (yalnızca gönderme izinli, alan adına sınırlı anahtar), `MAIL_FROM` (ör. `Aliş Bebe <siparis@alisbebe.com>`), `CRON_SECRET` (en az 32 karakter rastgele). Üçü yoksa uygulama açılmaz
- [ ] Vercel panelinde "Cron Jobs" altında `/api/eposta` her 5 dakikada görünüyor; bir sipariş verilip iletinin geldiği görülür
- [ ] `PAYMENT_PROVIDER` ve `FAKE_PAYMENT_SECRET` **tanımlanmaz** (sahte sağlayıcı yayında açılmaz)

## 5. Yayından hemen sonra denetim

- [ ] `npm run yayin-denetimi -- https://alisbebe.com` hiç ✗ vermiyor (güvenlik başlıkları, betik şifresi, 404, http→https; yalnızca okur)
- [ ] İşlem geçmişinde kendi IP'n doğru görünüyor (Vercel `x-forwarded-for` doğrulaması)
- [ ] Yanlış şifreyle 11 deneme: "Çok fazla deneme" çıkıyor
- [ ] Yanıt başlıklarında CSP (nonce'lu), HSTS, `nosniff` var; tarayıcı konsolunda CSP hatası yok
- [ ] Olmayan ürün adresi 404 dönüyor
- [ ] Gerçek sipariş ve iade (Aşama 14 kriteri)

## 6. Geri dönüş

- Kod: Vercel'de önceki dağıtıma "Promote" ile dönülür.
- Veritabanı: migration geri alınmaz; düzeltme yeni migration ile yapılır. Veri kaybında yedekten geri yüklenir.

## Geri yükleme provası (yerel, 03.12.2026)

Yerel veritabanının tam yedeği (`pg_dump`, 2,8 MB) alındı, boş bir deneme veritabanına (`pg_restore`) geri yüklendi, karşılaştırıldı ve deneme veritabanı silindi.

- 93 tablonun hepsi ve 25.973 satırın hepsi birebir aynı geldi (25 tablo doluydu; testler sipariş ve ürünlerini kendisi sildiği için o tablolar boştu).
- 202 fonksiyonun ve 54 RLS'li tablonun hepsi geldi.
- Gelmeyenler yalnızca zamanlanmış görev eklentisinin (`pg_cron`) kendi tabloları, kuralları ve tetikleyicisiydi: bu eklenti yalnızca ana veritabanında kurulabilir, deneme veritabanı ana veritabanı değildi. **Ders:** her geri yüklemeden sonra `select jobname, schedule from cron.job;` ile görevler kontrol edilir; eksikse migration'daki `cron.schedule` satırları yeniden çalıştırılır.
- Supabase Pro'nun kendi yedeğinden geri yükleme panelden yapılır ve yerelde denenemez; Aşama 14'te deneme projesiyle denenecek.
