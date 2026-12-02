# Güvenlik incelemesi (Aşama 13a, 29.11.2026)

Bu inceleme kodu yazan tarafından yapıldı; bağımsız bir sızma testi (pentest) yerine geçmez. Yayından sonra bağımsız inceleme önerilir.

## Bakılanlar ve sonuç

| Konu | Nasıl bakıldı | Sonuç |
|---|---|---|
| Depoda gizli bilgi | Git geçmişinin tamamında anahtar ve şifre araması | Yok. Yalnızca `.env.example` izlenir; testlerdeki "gardirop123" sahte deneme şifresidir |
| Gizli anahtarın tarayıcıya sızması | `createServiceClient` ve `SUPABASE_SECRET_KEY` kullanımları; istemci bileşenleri | Yalnızca sunucu dosyalarında (`server-only`) |
| XSS | `dangerouslySetInnerHTML` araması; CSP | Kullanılmıyor. CSP satır içi betiğe izin vermez (isteğe özel şifre) |
| SQL injection | Veri erişimi | Yalnızca supabase-js ve parametreli PostgreSQL fonksiyonları; elle birleştirilen sorgu yok |
| Sunucu işlemlerinde yetki | Her `"use server"` işlemi | Hepsi oturum/yetki denetler ya da veritabanı fonksiyonu yetkiyi kendisi denetler |
| RLS | Tüm tablolarda `relrowsecurity` | Kapalı tablo yok; ziyaretçinin hiçbir tabloya doğrudan izni yok |
| Güvenlik tanımlı fonksiyonlar | `search_path` sabitlenmemiş `security definer` araması | 0 |
| Yetki listesi | pgTAP: her rolün çağırabildiği fonksiyonlar listeyle birebir | Geçti |
| Görsel yükleme | Depo kuralları | Yalnızca WebP, en fazla 4 MB; yanıt `nosniff` ve kısıtlı CSP ile sunulur |
| Bağımlılıklar | `npm audit` | 0 açık |
| Kaba kuvvet ve istismar | İstek sınırları (`docs/kurallar.md` bölüm 8) | Giriş, üyelik, şifre yenileme, iki adımlı kod, sipariş, sepet, arama, ödeme bildirimi sınırlı; testli |
| Misafir siparişi | `place_order` izinleri | Ziyaretçi doğrudan çağıramaz; yalnızca sunucu, IP sınırından sonra |
| Güvenlik başlıkları | Tarayıcı testi | CSP, HSTS, `nosniff`, `Referrer-Policy`, `Permissions-Policy`, `frame-ancestors 'none'` |
| Kişisel veri | IP saklama, hesap silme | IP 90 gün sonra silinir; hesap silinince kişisel bilgi silinir, siparişler kalır |

## Kalan riskler (bilerek kabul edilenler)

Ayrıntı `docs/asamalar.md` "Teknik borçlar" bölümündedir. Kısaca:

- IP yalnızca yardımcı bilgidir; üye kendi kaydına başka IP yazabilir.
- Sepet ve arama Supabase'e doğrudan istekle sınırsız çağrılabilir (stoğu etkilemez).
- Sabit pencereli sınır, pencere sınırında kısa süre iki katı isteğe izin verir; sayaç çalışmazsa sınır uygulanmaz (site açık kalsın diye).
- Farklı IP'lerden gelen misafir siparişleri stok ayırtabilir; yönetici onayı ve süre dolunca serbest kalma bunu sınırlar.
- Gerçek ödeme sağlayıcısı ve kargo firması bağlanmadı; onların güvenliği o aşamada ayrıca incelenecek.

## Kritik bulgu

Yok.
