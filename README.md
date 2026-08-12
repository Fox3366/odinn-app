# ODİN — Kurulum ve Çalıştırma Kılavuzu

İki cihazın da bir Tailscale IP adresi olur. Bunlar `100.` ile başlar
(örnek: `100.82.70.52`).

**IP'ler ÇAPRAZ yazılır. Her cihaza KARŞI tarafın IP'si girilir.**

```
   BİLGİSAYAR                              TELEFON
   ──────────                              ───────
   Betik sana IP soracak.        │         Uygulama sana IP soracak.
   Oraya TELEFONUN IP'sini yaz.  │         Oraya BİLGİSAYARIN IP'sini yaz.
```

## 1. Bir Kereye Mahsus Kurulum

Bunları sadece **ilk seferde** yaparsın. Sonraki uçuşlarda atlarsın.

### 1.A — Bilgisayara kurulacaklar

1. **Tailscale**
   - <https://tailscale.com/download> adresinden Windows sürümünü indir, kur.
   - Aç ve **hesabına giriş yap**.

2. **Python**
   - <https://www.python.org/downloads/> adresinden indir.
   - Kurulum ekranında **"Add Python to PATH"** kutusunu işaretle. (Bunu
     unutursan sonraki adım çalışmaz.)

3. **Gerekli Python paketleri**
   - Başlat menüsüne `cmd` yaz, **Komut İstemi**'ni aç.
   - Şunu yapıştır ve Enter'a bas (birkaç dakika sürer, internet ister):
     ```
     pip install MAVProxy ultralytics opencv-python numpy
     ```
   - *`mavproxy.exe bulunamadı` hatası alırsan:* MAVProxy'nin resmi Windows
     kurulumunu <https://firmware.ardupilot.org/Tools/MAVProxy/> adresinden kur.

4. **(İsteğe bağlı) QGroundControl**
   - Kuruluysa betik onu da otomatik açar. Kurulu değilse sorun olmaz.

### 1.B — Telefona kurulacaklar

1. **Tailscale** uygulamasını Play Store'dan kur ve
   **bilgisayardakiyle AYNI hesaba** giriş yap.
2. **ODİN uygulamasının APK dosyasını** kur.
   - Telefon "bilinmeyen kaynak" uyarısı verirse izin ver.
3. Uygulamayı bir kez aç ve **konum iznini "Her zaman izin ver"** olarak seç.
   - "Yalnızca uygulamayı kullanırken" seçersen, ekran kapanınca takip özelliği durur.

---

## 2. Her Uçuştan Önce — Sırayla Yap

### Adım 1 — Telemetri modülünü tak
USB kablosunu bilgisayara tak. **Betiği çalıştırmadan önce takmış ol.**

### Adım 2 — Tailscale'i her iki cihazda da aç
- Bilgisayarda: sağ alttaki saat yanındaki Tailscale simgesi **bağlı** görünmeli.
- Telefonda: Tailscale uygulamasını aç, anahtarı **açık** konuma getir.

### Adım 3 — Telefonun IP adresini öğren
Telefonda Tailscale uygulamasını aç. En üstte `100.` ile başlayan bir adres
yazar. **Bunu bir yere not et**, birazdan lazım olacak.

### Adım 4 — Bilgisayarda `Start-Muninn.bat` dosyasına çift tıkla
Siyah bir pencere açılır ve sana sırayla şunları sorar:

| Soru | Ne yapacaksın |
|---|---|
| Birden fazla COM port bulundu, seçin | Telemetri modülünün olduğu satırın **numarasını** yaz, Enter |
| Kayıtlı IP bulundu, kullanılsın mı? (E/H) | Aynı telefonsa E yaz. Telefon değiştiyse H yaz |
| Uzaktaki cihazın IP adresini girin | **TELEFONUN** IP'sini yaz (Adım 3'te not ettiğin) |

Tek bir COM port varsa hiç sormaz, kendi seçer.

Ardından **2-3 pencere daha açılır**:
- **MAVProxy Terminal** (yeşil) — İHA ile konuşan pencere
- **Video Sender Terminal** (mavi) — kamera görüntüsünü gönderen pencere
- **QGroundControl** — kuruluysa

> 🚫 **Bu pencerelerin hiçbirini kapatma!** Uçuş bitene kadar açık kalacaklar.
> Kapatırsan bağlantı kopar.(video gerekli değilse kapatabilirsin.)

### Adım 6 — Telefonda uygulamayı ayarla
1. ODİN uygulamasını aç.
2. Ekranın ortasındaki **AYARLAR** sekmesine bas.
3. **BAĞLANTI AYARLARI** bölümünde:
   - **IP ADRESİ** kutusuna → Adım 5'teki **bilgisayarın** IP'sini yaz
   - **PORT** kutusuna → `14540` yaz (zaten yazıyor)
4. **KAYDET** butonuna bas.

Bu ayar telefonda kayıtlı kalır. Bilgisayarın IP'si değişmedikçe bir daha
girmene gerek yok.

## 3. Çalışıyor mu? Nasıl Anlarsın

Telefondaki uygulamada **KOMUTLAR** sekmesine dön ve şu üç şeye bak:

| Nereye bakacaksın | Çalışıyorsa | Çalışmıyorsa |
|---|---|---|
| Ekranın **sağ üstü** | 🟢 `QGC BAĞLI` | 🔴 `BAĞLANTI YOK` |
| Video karesinin **sağ altı** | 🟢 `LIVE` | ⚪ `NO SIGNAL` |
| Video alanının **altındaki şerit** | Batarya, hız, irtifa rakamları dolu | Hepsi `--` veya `0` |

Üçü de yeşilse hazırsın. 🎉

---

## 4. Sorun Giderme

### 🔴 "BAĞLANTI YOK" yazıyor

Sırayla dene:

1. **Tailscale her iki cihazda da açık mı?** Telefondaki anahtar kapanmış olabilir.
2. **Aynı hesapla mı giriş yapılmış?** İki cihaz aynı Tailscale hesabında olmalı.
3. **IP'leri çapraz yazdın mı?** (En üstteki uyarıya tekrar bak.) Telefona
   bilgisayarın IP'si, betiğe telefonun IP'si girilir.
4. **MAVProxy penceresi hâlâ açık mı?** Kapandıysa yanlış COM port seçmişsindir —
   `Start-Muninn.bat`'ı kapatıp baştan çalıştır, farklı bir COM port seç.
5. **İHA'nın bataryası takılı ve telemetri modülünün ışığı yanıp sönüyor mu?**
6. **Windows Güvenlik Duvarı** izin sordu mu? Sorduysa **İzin Ver**'e bas.
   Yanlışlıkla engellediysen: Windows Ayarlar → Güvenlik Duvarı →
   "Uygulamaya izin ver" → `python` ve `mavproxy` için işaretle.

## Hızlı Özet (bunu ezberle yeter)

1. Telemetriyi tak
2. Tailscale'i iki cihazda da aç
3. Telefondaki `100.x.x.x` adresini not et
4. `Start-Muninn.bat` → çift tıkla → **telefonun** IP'sini yaz
5. Mavi pencerede yazan **bilgisayarın** IP'sini telefona gir → KAYDET
6. Sağ üstte 🟢 `QGC BAĞLI` görünsün


EN ÖNEMLİ ŞEY SIRAYA DİKKAT ETMEK: TELEMETRİ -> BETİK -> TELEFON -> EN SON QGC(İLK AÇARSAN PORTU TIKARÜ HİÇBİR ŞEY CALIŞMAZ)