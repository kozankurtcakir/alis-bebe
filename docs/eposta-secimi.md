# E-posta sağlayıcısı karşılaştırması (Aşama 14 hazırlığı, 03.12.2026)

**Karar (03.12.2026): Resend Pro.** Proje sahibi basitliği seçti. Fiyatlar Aralık 2026'da çoğunlukla üçüncü taraf kaynaklardan derlendi; seçmeden önce sağlayıcının kendi fiyat sayfasında doğrulanmalıdır.

## Ne kadar e-posta gönderilecek (tahmin)

- Ayda ~1.000 sipariş × sipariş başına ~4 ileti (alındı, onaylandı, kargoda, teslim/iptal) ≈ 4.000
- Üyelik onayı, şifre yenileme, iade iletileri ≈ 1.000
- **Toplam ≈ 5.000/ay, yoğun günde 300–500/gün.** Kampanya e-postası bu hesaba dahil değil (ileti izni metni hukukçuda).

İki yerden gönderilir: Supabase Auth (üyelik, şifre; SMTP ile) ve uygulamanın sipariş iletileri (sağlayıcının API'si veya SMTP ile). Üç aday da ikisini de destekler.

## Adaylar

| | Resend | Brevo | Amazon SES |
|---|---|---|---|
| Ücretsiz | 3.000/ay, **günde en fazla 100**: yetmez | Günde 300; iletiye "Sent with Brevo" yazısı eklenir: yetmez | Kalıcı ücretsiz kota yok (yeni hesaba kredi) |
| Bize uygun paket | Pro: **20 USD/ay** (50.000 ileti) | Starter: **9 USD/ay**'dan (5.000 ileti, günlük sınır yok); alt yazının kalkıp kalkmadığı doğrulanmalı | 1.000 ileti başına **0,10–0,16 USD** → ayda ~1 USD |
| Kurulum zorluğu | Kolay: alan adı DNS kaydı + anahtar | Kolay; hesabın gönderim için onaylanması gerekir | Zor: AWS hesabı, "sandbox"tan çıkış başvurusu, geri dönen iletileri izleme |
| Şirket / veri yeri | ABD | Fransa (AB) | ABD şirketi; bölge seçilebilir (ör. Frankfurt) |
| Not | Geliştirici dostu, Next.js ile yaygın | Pazarlama e-postası da aynı yerde yapılabilir | En ucuz; sorun çıkınca çözmek daha çok bilgi ister |

Bütçeye etkisi: onaylı altyapı bütçesi ~45–46 USD/ay. Resend +20, Brevo +9 (ve üstü), SES +~1 USD.

## KVKK notu

Üçü de veriyi (alıcı adı ve e-postası, sipariş bilgisi) Türkiye dışında işler. Bu, Supabase ve Vercel için hukukçuya sorulan "yurt dışında veri barındırma" sorusunun aynısıdır; seçilen sağlayıcının adı da hukukçuya iletilmelidir.

## Öneri

- **Basitlik öncelikse: Resend Pro.** Kurulumu en kolayı; aylık maliyet en yüksek.
- **Maliyet öncelikse: Brevo Starter**, gönderimde "Sent with Brevo" yazısının kalkıp kalkmadığına baktıktan sonra.
- **Amazon SES** en ucuzu ama başlangıç seviyesinde bakımı en zor; ileride hacim büyürse geçilebilir.

Seçimden sonra yapılacaklar: alan adına SPF, DKIM ve DMARC kayıtları (e-postanın gerçekten bizden geldiğini kanıtlayan DNS kayıtları); `src/modules/orders/mail.ts` için sağlayıcı bağlantısı; Supabase Auth SMTP ayarı; gönderen adresi (ör. `siparis@alisbebe.com`); zamanlanmış gönderim (bekleyen iletiler bir sonraki siparişi beklemesin).

## Kaynaklar

- [Resend: fiyatlandırma (resmî belge)](https://resend.com/docs/knowledge-base/what-is-resend-pricing), [Resend pricing 2026 (coss.com)](https://coss.com/blog/resend-pricing)
- [Brevo SMTP review (smtpcompared.com)](https://smtpcompared.com/reviews/brevo/), [Brevo pricing 2026 (techsifted.com)](https://techsifted.com/guides/brevo-pricing-2026/)
- [Amazon SES pricing 2026 (superdupr.com)](https://superdupr.com/blog/amazon-ses-pricing), [Amazon SES free tier 2026 (saaspricepulse.com)](https://www.saaspricepulse.com/blog/amazon-ses-pricing-per-1000-emails-2026)
