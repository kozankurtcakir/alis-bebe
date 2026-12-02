# Yayın listesi (Aşama 14 için hazırlık)

Bu liste Aşama 14'te sırayla uygulanır. Ücretli adımları (Vercel Pro, Supabase Pro, alan adı) proje sahibi onaylar ve satın alır.

## 1. Hesaplar

- [ ] Supabase Pro projesi (bölge kararı KVKK görüşüne bağlı; `docs/asamalar.md`)
- [ ] Vercel Pro ekibi; GitHub deposu bağlanır
- [ ] `alisbebe.com` satın alındı; DNS Vercel'e yönlendi

## 2. Veritabanı

- [ ] `npx supabase link` ve `npx supabase db push` ile tüm migration'lar uygulanır
- [ ] pgTAP testleri yayın veritabanına karşı **çalıştırılmaz** (sahte veri yazarlar); yerelde geçmiş olmaları yeterli
- [ ] İlk Super Admin komutla oluşturulur; ikinci Super Admin eklenir; ikisinde iki adımlı doğrulama açık
- [ ] Zamanlanmış görevler (`cron.job`) listede: IP silme, istek sınırı temizliği, EFT süresi ve diğerleri
- [ ] Günlük yedek açık; bir yedekten deneme projesine **geri yükleme denenir**

## 3. Supabase Auth ayarları (panelden)

- [ ] Site adresi ve izinli yönlendirme adresleri `https://alisbebe.com`
- [ ] E-posta onayı açık; SMTP (e-posta sağlayıcısı) bağlı
- [ ] IP başına sınırlar yükseltilir: `sign_in_sign_ups`, `token_refresh`, `token_verifications`. Bütün istekler Vercel sunucusundan geldiği için Supabase tek IP görür; kişi başına sınırı uygulama koyar
- [ ] İki adımlı doğrulama (TOTP) açık

## 4. Vercel ortam değişkenleri (yalnızca "Production")

- [ ] `SUPABASE_URL`, `SUPABASE_PUBLISHABLE_KEY`
- [ ] `SUPABASE_SECRET_KEY` (zorunlu; uygulama bu olmadan açılmaz). Hiçbir yere yazılmaz, yalnızca Vercel panelinde
- [ ] `SITE_URL=https://alisbebe.com`, `MAIL_URL`
- [ ] `PAYMENT_PROVIDER` ve `FAKE_PAYMENT_SECRET` **tanımlanmaz** (sahte sağlayıcı yayında açılmaz)

## 5. Yayından hemen sonra denetim

- [ ] İşlem geçmişinde kendi IP'n doğru görünüyor (Vercel `x-forwarded-for` doğrulaması)
- [ ] Yanlış şifreyle 11 deneme: "Çok fazla deneme" çıkıyor
- [ ] Yanıt başlıklarında CSP (nonce'lu), HSTS, `nosniff` var; tarayıcı konsolunda CSP hatası yok
- [ ] Olmayan ürün adresi 404 dönüyor
- [ ] Gerçek sipariş ve iade (Aşama 14 kriteri)

## 6. Geri dönüş

- Kod: Vercel'de önceki dağıtıma "Promote" ile dönülür.
- Veritabanı: migration geri alınmaz; düzeltme yeni migration ile yapılır. Veri kaybında yedekten geri yüklenir.
