# Aşamalar

Her aşamada ortak kriter: testler geçer, kritik güvenlik bulgusu kalmaz, gösterim yapılır, proje sahibi onaylar.

| # | Aşama | Bitti sayılması için | Durum |
|---|---|---|---|
| 0 | Kararlar, şema, taslaklar | Sorular 1–6 yanıtlı; şema ve taslaklar onaylı | Tamam (24.11.2026); taslaklar taslak olarak onaylandı, ileride geliştirilecek |
| 1 | Kurulum | Temiz kurulum çalışır; testler geçer; depoda gizli anahtar yok | Tamam (24.11.2026); GitHub gönderimi ve CI başarılı |
| 2 | Kimlik ve yetki | Her rol için izin/red testi; yetki yükseltme başarısız | Tamam (24.11.2026); proje sahibi denedi ve onayladı |
| 3 | Katalog paneli | Yinelenen SKU ve sahte görsel reddedilir | Tamam (24.11.2026); proje sahibi onayladı |
| 4 | Stok | 50 eşzamanlı istekte stok eksiye düşmez; hareket toplamı stoğa eşit | Tamam (24.11.2026); proje sahibi onayladı |
| 5 | Excel | Hatalı dosya veri değiştirmez; baştaki sıfır korunur | Tamam (25.11.2026); proje sahibi onayladı |
| 6 | Mağaza | "İ/ı" araması doğru; WCAG 2.2 AA; mobil LCP ≤ 2,5 sn hedefi | Tamam (25.11.2026); proje sahibi onayladı |
| 7 | Üyelik ve sepet | Sepet birleşir; başkasının verisine erişim reddedilir | Tamam (25.11.2026); proje sahibi onayladı |
| 8 | Sipariş, EFT, kapıda ödeme, mağazadan teslim | Geçerli ve yasak tüm durum geçişleri testli | Tamam (25.11.2026); proje sahibi onayladı |
| 9 | Kart ödemesi | Başarılı, red, tekrar, gecikme, sahte bildirim testli | Tamam (25.11.2026); proje sahibi onayladı. Yalnızca sahte sağlayıcıyla denendi |
| 10 | Kargo | Çift gönderi yok; manuel yol çalışır | Tamam (26.11.2026); proje sahibi onayladı. Firma bağlantısı yok, yalnızca manuel yol |
| 11 | İptal ve iade | İade ödeneni aşamaz; çift iade yok | Tamam (29.11.2026); otomatik testler geçti. Proje sahibi elle denemeden devam edilmesini istedi. Kart iadesi yalnızca sahte sağlayıcıyla denendi |
| 12 | Raporlar ve ayarlar | Elle hesaplanan toplamla birebir | Tamam (29.11.2026); proje sahibi onayladı. Toplamlar Mart 2020 deneme verisiyle elle hesaplanan değerlere birebir eşit |
| 13a | Yayın hazırlığı: kod | Güvenlik incelemesi; CSP, istek sınırı, IP, hesap silme, 404 ve yönlendirme testli | Tamam (03.12.2026); proje sahibi onayladı |
| 13b | Yayın hazırlığı: uzman kontrolü | Hukukçu ve mali müşavir kontrolü tamam; kritik bulgu yok | Bekliyor (proje sahibi yürütür) |
| 14 | Yayın | Geri yükleme testi; gerçek sipariş ve iade başarılı | Hazırlık sürüyor (03.12.2026): e-posta karşılaştırması, yerel geri yükleme provası, yayın denetimi betiği. Yayının kendisi 13b, e-posta seçimi ve ücretli hesapları bekliyor |

## Aşama 8 iş kararları (25.11.2026)

1. Siparişi Super Admin, Admin ve Order Manager onaylar. EFT'de tek kişi yeterli.
2. EFT 2 iş günü bekler; sonra sipariş iptal olur, stok serbest kalır.
3. Kapıda ödeme (limit, ek ücret, kuryeye kart) ve telefon doğrulaması ayarlanabilir; değerler yayına yakın belirlenir.
4. Kargo 200 TL; ara toplam 1.000 TL ve üzeriyse ücretsiz, hediye paketi hesaba katılmaz. Ayarlanabilir.
5. Değişim, kısmi iade, mağazadan teslim ve taksit ilk sürümde var.
6. İsteyen müşteriye sipariş başına 5 TL'ye hediye paketi. Kupon, kampanya ve yorum kapsam dışı.
7. Mağazadan teslimde kargo ücreti yok; EFT veya mağazada ödeme (nakit/POS). Tahsilat yazılmadan teslim edilmez. 7 gün sonra panelde uyarı, iptali personel yapar.
8. Fatura bireysel veya kurumsal (unvan, vergi dairesi, vergi no). T.C. kimlik no istenmez.
9. Siparişte e-posta zorunlu; misafirin gizli bağlantısı da oraya gider.

## Aşama 9 iş kararları (25.11.2026)

1. Sahte sağlayıcıyla başlandı; yalnızca bu bilgisayarda çalışır, deneme modu kapatılırsa açılamaz.
2. Kart siparişinde stok 30 dakika ayrılır; ayarlanabilir.
3. Yalnızca tek çekim; taksit altyapısı hazır, teklifler gelene kadar kapalı.
4. "Kartımı hatırla" ilk sürümde yok.
5. Çift ödeme kendiliğinden iade edilmez; panelde uyarı çıkar, iade Aşama 11'de.

## Aşama 10 iş kararları (25.11.2026)

1. Şimdilik yalnızca manuel yol; firma API'si seçildikten sonra eklenecek. Firma listesi boş başlar, panelden eklenir.
2. Bölünmüş gönderi ilk sürümde yok; tablolar hazır.
3. "Kargoya verildi" için takip numarası zorunlu; yanlış numara kargodayken düzeltilebilir.
4. İlçe, 81 ilin listesinden seçilir.
5. Firma API'sine kadar A6 adres etiketi basılır.
6. Kapıda ödeme parası sipariş başına elle yazılır; yalnızca Super Admin ve Admin.

## Aşama 11 iş kararları (26.11.2026)

1. Onaydan önce müşteri siparişi doğrudan iptal eder. "Onaylandı" ve "Hazırlanıyor" durumunda iptal talebi açar, personel karar verir. Talep açıkken paket kargoya verilirse talep kendiliğinden kapanır, müşteriye iade yolu gösterilir.
2. Ürün iadesi ve değişim yalnızca teslim edilmiş siparişte; üye ve misafir ürün, adet ve neden seçer, personel karar verir. Onaylanan talebe paketin üstüne yazılacak iade kodu (`IA…`) verilir.
3. Depo paketi teslim alır ve ürünleri kontrol eder; müşteri bilgisini görmez. Satılabilir ürün stoğa ters kayıtla döner.
4. Talebe Super Admin, Admin ve Order Manager karar verir; Customer Service talep açar ama karar veremez. Para iadesini Super Admin, Admin ve Order Manager ister; yalnızca Super Admin ve Admin onaylar. İade tutarı ödenen tutarı aşamaz; aynı iade ve aynı banka işlemi iki kez yazılamaz.
5. Kart siparişi karta, havale/EFT siparişi müşterinin verdiği IBAN'a, mağazada ödenen sipariş nakit, POS veya havaleyle iade edilir. IBAN iade bitince silinir; panelde maskeli görünür.
6. Kapıya dönen (teslim edilemeyen) paket kendiliğinden iade kaydı açar.
7. İade süresi 14 gün; iade kargosunu mağaza öder (kusurlu veya yanlış üründe her zaman); sipariş tamamen dönerse kargo ücreti de önerilir. Üçü de ayarlanabilir, mevzuata bağlı olduğu için hukukçu kesinleştirene kadar deneme değeridir.

## Aşama 12 iş kararları (29.11.2026)

1. Satış, onay tarihine yazılır; gün sınırı Türkiye saatidir. Sayılan sipariş: onay tarihi aralıkta olan ve şu an iptal edilmiş veya kapıdan dönmüş olmayan sipariş. Onaydan sonra iptal edilen ya da dönen siparişler ayrı satırda gösterilir, toplama girmez.
2. Para iadesi, ödendiği güne yazılır. Sayılan siparişlerin ürün iadeleri net tutardan düşülür; iptal, kapıdan dönme ve fazla ödeme iadeleri ayrı satırda gösterilir, düşülmez (o siparişler zaten satışa girmedi veya fazla para satış değildi).
3. KDV tablosu yalnızca satılan ürünleri oranına göre ayırır; KDV, oran başına toplam üzerinden yuvarlanır. Kargo, hediye paketi ve kapıda ödeme ücretleri ayrı gösterilir. Bilgi amaçlıdır, mali müşavirin yerini tutmaz.
4. Kâr = KDV hariç ürün satışı − maliyet × adet; iade edilen adet düşülür. Maliyet, varyantın bugünkü maliyetidir (geçmiş maliyet saklanmıyor) ve KDV hariç girildiği varsayılır. Maliyeti olmayan ürünler kâra girmez, ayrıca sayılır. Yalnızca `costs.read` (SA, Admin).
5. Raporlar her açılışta canlı hesaplanır; aralık en fazla 366 gün. Kişisel veri içermez. CSV olarak indirilebilir; her indirme işlem geçmişine yazılır.
6. Admin temel ayarları değiştirir: resmî tatiller, mağaza adresi ve mağazada bekleme süresi. Geri kalan ayarlar yalnızca Super Admin'dedir.
7. İşlem geçmişi tarih aralığı, yapan kişinin e-postası ve işlem türüyle süzülür.

## Aşama 13 iş kararları (29.11.2026)

1. Güvenlik başlığı (CSP) her isteğe özel şifreyle (nonce) yazılır; satır içi betiğe izin yoktur. Bunun için her sayfa istek anında çizilir; yerel ölçümde hız farkı görülmedi.
2. İstemci IP'si işlem geçmişine ve sözleşme onayına yazılır, 90 gün sonra silinir (`ip_days`, 7–730 gün, Super Admin).
3. Hesap silme şimdi kuruldu: kişisel bilgi silinir, siparişler yasal süre boyunca kalır. Açık sipariş veya talep varken silinemez.
4. Aşama 13 ikiye ayrıldı: 13a kod (testlerle kapanır), 13b uzman kontrolü (proje sahibi yürütür).
5. İstek sınırı başlangıç değerleri: misafir siparişi 10 dakikada 5, yeni sepet saatte 20, arama dakikada 60 (IP başına). Diğerleri `docs/kurallar.md` bölüm 8'de.

## Proje sahibinin paralel işleri

- [x] Node.js 24.22.3'e güncellendi (03.12.2026)

- [ ] Kişisel bakım: hukukçuyla ürün güvenliği ve kozmetik mevzuatı. Netleşene kadar sistem bu ürünleri yayınlamaz.
- [ ] Mali müşavir: ürün türlerine göre KDV oranları (panelde hazır oran yok)
- [ ] Hukukçu: üstü çizili "eski fiyat" kuralı (indirimden önceki 30 günün en düşük fiyatı). Netleşene kadar panelde eski fiyat girilmemeli.
- [ ] Hukukçu: ticari ileti izni metni, KVKK aydınlatma metni, üyelik sözleşmesi. Gelene kadar sitedeki metinler taslaktır ve ileti gönderilmez.
- [ ] TÜRKPATENT marka araması, ardından `alisbebe.com` satın alma
- [ ] Hukukçu: yurt dışında veri barındırma (KVKK m.9), ETBİS, İYS, ürün güvenliği, cayma/iade
- [ ] Mali müşavir: şirket türü, e-Arşiv, KDV, TCKN, kapıda ödeme belgesi
- [ ] iyzico ve PayTR teklifi: komisyon, vade, kısmi iade, taksit, sabit IP
- [ ] Kargo teklifleri: API, test ortamı, kapıda tahsilat, iade kodu, sabit IP
- [ ] Ürün fotoğrafları: açık zemin, 4:5 oran
- [ ] Hukukçu: hesap silmede siparişte kalan kişisel bilginin saklama süresi; IP saklama süresi (şimdilik 90 gün)
- [ ] Hukukçu ve mali müşavir: Aşama 13b kontrolü (`docs/guvenlik-incelemesi.md` ve hukuki metinler)
- [x] E-posta sağlayıcısı seçimi: Resend Pro (03.12.2026)
- [x] Resend ücretsiz hesabı açıldı, anahtar `.env.local`'de; canlı deneme geçti (03.12.2026)
- [ ] Resend: yayında Pro'ya geçiş (önce ücretsiz paket; yayında Pro'ya geçiş, ~20 USD/ay) ve alan adı doğrulaması (SPF, DKIM, DMARC). Hesap açılınca anahtar `.env.local`'e yazılıp bir kez denenir (iletiler yerelde `delivered@resend.dev`'e gider)
- [ ] Yayından önce `docs/yayin.md` listesi (Vercel Pro ve Supabase Pro ücretlidir; satın almayı proje sahibi yapar)

## Teknik borçlar

- Windows'ta Node 24.0–24.15, çok sayıda kısa bağlantıda iz bırakmadan çöküyor (nodejs/node#63620, kod 0xC0000409; 24.16'da düzeltildi, Linux'ta yok). 25.11.2026'da sunucu ve test süreci bu yüzden düştü; proje kodu içermeyen denemede de 3 turda 2 kez çöktü. Aşağıdaki "tarayıcı testleri ara sıra düşüyor" kaydının çökme kısmının nedeni de büyük olasılıkla budur. **03.12.2026: Node 24.22.3'e geçildi; ilk tam turda sunucu çökmedi, 108 tarayıcı testinin hepsi geçti.** Birkaç turda daha temiz geçerse bu ve aşağıdaki çökme kayıtları kapatılacak.
- Gerçek kart sağlayıcısı seçilince: kendi test ortamında deneme, zamanlanmış ödeme sorgusu, CSP'de sağlayıcı adresleri, sağlayıcının bildirim biçimine göre boyut denetimi, süresi dolan ödeme sayfasının yenilenmesi (şimdilik açık denemenin sayfa adresi hiç yenilenmez). Bir günden eski sonuçsuz deneme kendiliğinden sorgulanmaz.
- Sahte sağlayıcının denemeleri bellektedir; sunucu yeniden başlarsa açık deneme sonuçlanmaz.
- Sipariş e-postaları işlemden hemen sonra ve yayında Vercel görevinin her 5 dakikadaki çağrısıyla (`/api/eposta`) gönderilir; zamanlanmış görev yerelde çalışmaz, yalnızca adresi birim testiyle denendi. Resend bağlantısı 03.12.2026'da gerçek hesapla deneme adresine denendi (`RESEND_CANLI=1` ile elle çalışan test): ileti kabul edildi, yanlış anahtar reddedildi; aynı ileti iki kez gönderildiği hâlde proje sahibi Resend panelinde tek ileti gördü (tekrar anahtarı çalışıyor). Alan adıyla (`siparis@alisbebe.com`) gönderim alan adı doğrulanınca denenecek. Tarayıcı testleri .env.local'de anahtar olsa da yerel test kutusunu kullanır. İletiler düz metindir.
- Deneme modu; sözleşmeler taslakken veya kargo, hediye paketi ve kapıda ödeme KDV oranları girilmeden kapanmaz (hukukçu ve mali müşavir bekleniyor).
- Aynı sekmede ikinci sipariş testi, istek anahtarı sayfadan verilmeden önceki kodda da geçiyordu; yani o değişiklik önlemdir, gösterilmiş bir hatanın düzeltmesi değildir.
- Tarayıcı testleri yoğun bilgisayarda ara sıra düşüyor (25.11.2026: 5 saniye sınırı iki kez, test sürecinin çökmesi bir kez). Testler tek başına geçiyor; kesin neden bulunmadı. Çöken test temizliğini yapamaz, sahte ürünü kalır.
- Süresi dolan misafir sepetleri, yeni misafir sepeti açıldıkça 100'er silinir.
- Sepet birleşirken 50 çeşidi aşan misafir ürünleri eklenmez.
- Sepete 10 adede kadar ekleyerek düşük stok tahmin edilebilir; bilerek kabul edildi.
- İlçe listesi iki açık kaynaktan karşılaştırıldı (973 ilçe, aynı); resmî kaynakla yayından önce bir kez daha karşılaştırılacak. Yeni ilçe migration ile eklenir. Listede olmayan ilçeyle kayıtlı eski adres düzenlenmeden siparişte kullanılamaz.
- Firma bağlantısı yok: durum kendiliğinden güncellenmez, etikette firma barkodu yok. Toplu etiket ve toplu "kargoya verildi" yok.
- Kargo firmasının kestiği hizmet bedeli ayrı yazılmıyor; tutar eksik gelirse uyarı kalır. Nasıl yatırdığı firma seçilince netleşecek.
- 29.11.2026'da tam tarayıcı turunda test sunucusu "50 eşzamanlı aynı bildirim" testi sırasında iz bırakmadan kapandı, sonraki 13 test bağlanamadı; sipariş testleri tek başına yeniden çalıştırılınca hepsi geçti. Node 24.15 hatasıyla uyumlu. 03.12.2026'da aynısı yeniden oldu (aynı test, sonraki 21 test bağlanamadı); sipariş ve yayın testleri tek başına çalıştırılınca 54'ü de geçti. Node 24.16'ya geçince bu kaydın kapanıp kapanmadığına bakılacak.
- Satıştan yeni kalkan ürünün bağlantısı ekrandayken başlayan önceden yükleme (prefetch) 404 alır ve tarayıcı konsoluna hata yazar; kullanıcıya görünmez, tıklayınca 404 sayfası açılır. 03.12.2026'da tarayıcıda yeniden üretildi; 404'ü Next'in kendisi verir, proxy değil. Sepet testi artık ürünü kaldırmadan önce önceden yüklemenin bitmesini bekler.
- Panelde sayfa yenilenmeden geçişte yeni sayfa başlığı biraz geç geliyor; erişilebilirlik taraması bu anı yakalayınca test düşüyordu (29.11.2026). Testler artık taramadan önce yeni başlığı bekliyor.
- 26.11.2026'da bir tam turda test sunucusu kapandı (kayıt bulunamadı, neden kanıtlanmadı; Node hatasıyla uyumlu). Sonraki tam turlar temiz geçti.
- Arama sözcük başına bakar, yazım hatasını düzeltmez: "zıbınlar", adı "zıbın" olan ürünü bulmaz.
- Aynı ürünü iki kişi aynı anda düzenlerse son kaydeden geçerli olur; önceki değer işlem geçmişinde kalır.
- Depoya yükleme yetkisi olan personel, paneli atlayıp WebP diye işaretlenmiş başka içerik yükleyebilir; site bunu yalnızca görsel olarak sunar (`nosniff`).
- ESLint 9 destek dışı; Next eklentileri ESLint 10'u destekleyince yükseltilecek (yalnızca geliştirme aracı).
- `icon.svg` geçicidir; logo kararıyla değişecek.
- GitHub deposu şimdilik herkese açık (proje sahibi 24.11.2026'da bilerek kabul etti); mümkün olunca özel yapılacak.
- Yerel Supabase portları `0.0.0.0` üzerinde açılıyor; Docker'ın gelen bağlantı izni kapatılmadan ortak ağda çalıştırılmaz.
- Misafir yine farklı IP'lerden çok sayıda sipariş açıp stok ayırtabilir; IP sınırı bunu yalnızca yavaşlatır.
- IP yalnızca yardımcı bilgidir: üye, veritabanını doğrudan çağırırsa kendi kaydına başka IP yazabilir.
- Sepet ve arama, Supabase'e doğrudan istekle sınırsız çağrılabilir (stoğu etkilemez).
- İstek sınırı sabit pencerelidir; pencere sınırında kısa süre iki katı istek geçebilir. Sayaç çalışmazsa sınır uygulanmaz.
- İstek sınırı değerleri kodda (`src/lib/rate-limit.ts`); değiştirmek yeni sürüm ister, panelden değişmez.
- Hesap silmenin ikinci adımı (Supabase Auth'tan silme) başarısız olursa e-posta orada kalır; sunucu kaydına yazılır, elle silinir.
- Bulunamadı (404) sayfasında mağaza üst menüsü yok.
- HSTS `includeSubDomains` olmadan; alan adının tüm alt adresleri HTTPS olunca eklenecek.
- Yayında doğrulanacak: Vercel'in `x-forwarded-for` başlığı ve Supabase Auth IP sınırlarının yükseltilmesi (`docs/yayin.md`).
