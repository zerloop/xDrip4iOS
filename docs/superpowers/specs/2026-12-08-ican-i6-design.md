# iCan i6 (Sinocare) pasif dinleme — Tasarım

Tarih: 2026-12-08
Durum: Taslak (kısa tasarım onaylandı; builder check işlendi; tam doküman onay bekliyor)

## 1. Amaç ve neden

xDrip4iOS'a (GlucoEcoSystem fork'u) Sinocare **iCan i6** sensörü için bir CGM tipi eklenecek. Bir müşteri i6'yı iPhone'da kullanıyor ve değerleri xDrip üzerinden Loop'a vermek istiyor. Ortamda internet yok.

Bu tip, Sibionics GS1 ve Instara G1'deki gibi, **resmi iCan iOS uygulamasının açtığı Bluetooth bağlantısını pasif dinler**. xDrip sensöre komut yazmaz. Kimlik doğrulama, geçmiş istekleri ve kalibrasyon tablosu resmi uygulamada kalır. xDrip yalnızca bildirimlere abone olur ve sensörü değiştirmeyen bilgileri okur (model, seri numarası, yazılım sürümü, oturum başlangıcı).

iCan'in Instara'dan iki farkı var:
- **Şifreleme:** her bağlantının bütün şifreli paketleri, sensörün o bağlantıda gönderdiği 4 baytlık bir challenge'tan türetilen IV ile AES-128-CBC olarak şifreli. Anahtarlar üreticinin SDK'sından çıkarılmış sabit anahtarlar. xDrip her bağlantının challenge'ını yakalamak zorunda; kaçırırsa o bağlantının paketleri çözülemez.
- **Bağlantı düzeni:** resmi uygulama sürekli bağlı kalmıyor. Yaklaşık 3 dakikada bir bağlanıyor, doğruluyor, geçmişi istiyor, bir canlı okuma alıyor ve bağlantıyı kesiyor.

Glikozu sensörün kendisi hesaplıyor. Sensöre özel kalibrasyon tablosu (`correctCode`), etkinleştirme sırasında resmi uygulama tarafından yazılıyor. Bu yüzden üreticinin algoritmasını taşımak gerekmiyor.

Doğruluk endişesi var: bildirilen MARD %17,2 (Dexcom ve Libre'nin yaklaşık iki katı). Ana Juggluco bu yüzden desteği reddetti. Değerler, kullanıcı resmi uygulamayla karşılaştırıp açıkça onaylayana kadar dışarı gitmez (Bölüm 6.5).

Sensörü kullanacak kişi ekipte değil. Doğrulama TestFlight, trace log'u ve resmi uygulamanın ekran görüntüleriyle yapılacak.

## 2. Hedefler, hedef olmayanlar, anti-hedefler

**Hedefler**
- Resmi uygulama bağlıyken iCan i6 trafiğini almak: challenge yanıtı, 19 baytlık canlı paket, `SN` geçmiş paketleri.
- Canlı paketi ve glikoz geçmiş paketlerini çözüp kalibrasyonsuz olarak xDrip'te göstermek. Resmi uygulamanın istediği geçmiş kayıtlarla kaçırılan okumaları geriye dönük doldurmak.
- Kullanıcı doğrulayıp anahtarı açınca Loop, Nightscout, Apple Health, Dexcom Share ve glikoz alarmlarını açmak.
- Bütün trafiği, özellikle çözülemeyen ve beklenmeyen paketleri, sonradan analiz edilebilecek biçimde log'a yazmak.

**Hedef olmayanlar**
- Resmi uygulama olmadan bağımsız bağlantı: kimlik doğrulama (`F3` / `F4`), geçmiş isteği (`F1`), sensör başlatma ve `correctCode` yazma. Aktif sürücü ayrı bir aşamadır.
- i3, i7, H6 ve diğer iCan aileleri. Bu sürümde tanınırlar ve log'a yazılırlar, ama değer gösterilmez (Bölüm 6.3).
- Isınma süresindeki değerler: canlı paketlerde ilk 120 dakika, geçmiş kayıtlarında ilk 30 dakika (Bölüm 6.4).
- "Original" geçmiş kayıtları (alt tip `01`: akım + sıcaklık). Glikoz içermiyorlar.
- Sibionics ya da Instara kodunu yeniden düzenlemek veya ortak bir pasif dinleme temeli çıkarmak.

**Anti-hedefler** (teknik olarak çalışsa bile başarısızlık sayılır)
- Doğrulanmamış bir değerin, kullanıcı anahtarı açmadan Loop'a, Nightscout'a, Health'e ya da Dexcom Share'e gitmesi.
- Anahtar açılınca, kapalıyken biriken eski değerlerin topluca dışarı gönderilmesi.
- Yanlış anahtarla ya da eski bir challenge ile çözülmüş bir paketin glikoz olarak kaydedilmesi.
- xDrip'in sensöre bir şey yazması ve resmi uygulamanın bağlantısını, kimlik doğrulamasını ya da sensör oturumunu bozması.
- Sibionics GS1 ya da Instara G1 davranışının değişmesi.

## 3. Kısıtlar

- **iOS bağlantısı:** arka planda bağlantı yalnızca `retrieveConnectedPeripherals(withServices:)` ve bekleyen `central.connect` ile yakalanabilir. Sibionics ve Instara'daki model aynen geçerli.
- **İnternet yok:** her şey telefonda yerel çalışmalı.
- **Lisans:** protokol kaynağı JugglucoNG'nin iCan sürücüsü (GPL-3); xDrip4iOS da GPL-3. Kod satır satır kopyalanmayacak. Protokol bilgileri (UUID'ler, paket düzeni, IV düzeni, anahtar ailesi seçimi ve anahtarlar) Swift'te bağımsız yazılacak ve kaynak belgede belirtilecek.
- **Sabit anahtarlar:** üreticinin SDK'sından çıkarılmış anahtarlar kullanılıyor. Sibionics'teki sabit RC4 anahtarıyla aynı türden bir yasal gri alan; kullanıcı bunu kabul etti.
- **i6 profili** (JugglucoNG `ICanHealthProfileResolver`): okuma aralığı 3 dakika, ısınma 30 dakika, sensör ömrü 15 gün.
- **Core Data:** model şu an v39 (Instara). iCan v40 ile gelir. Upstream v37'de; upstream birleştirmesinde model sürümleri elle uzlaştırılmalı.

## 4. Yaklaşımlar

1. **Ayrı yeni sensör tipi, Instara'yı model alarak (seçildi).** `CGMICanI6Transmitter`, Instara'nın pasif bağlantı mantığını kendi dosyasında yeniden kurar. Sibionics ve Instara dosyalarına dokunulmaz. Güvenlik kapılarına yalnızca iCan için anahtara bakan bir cevap eklenir. Bedeli: Bluetooth bağlantı kodunun bir kısmı üç yerde benzer biçimde bulunur.
2. **Ortak pasif dinleme temeli.** Üç sensörün bağlantı yakalama mantığı ortak bir sınıfa taşınır. Sibionics ve Instara cihazda henüz tam doğrulanmadığı için reddedildi; ileride ayrı iş.
3. **Aktif sürücü (JugglucoNG gibi).** xDrip sensöre kendisi bağlanır ve doğrular. Reddedildi, çünkü:
   - sensör ilk gördüğü kullanıcı kimliğini kaydediyor ve sonra başka kimlikleri reddediyor; resmi uygulamayla aynı anda çalışamaz;
   - `correctCode` tablosu üreticinin sunucusundan geliyor ve internet yok.

Yayın politikası Instara'daki gibi **C**: gözlemle başla, kullanıcı bir anahtarla açsın. Kullanıcı bunu iCan için de onayladı.

## 5. Kaynaklar

- **JugglucoNG (Naitskaut çatalı, GPL-3):**
  - `docs/ican-cgm-protocol.md`: GATT haritası, bağlantı akışı, kimlik doğrulama, geçmiş, canlı paket, kripto özeti. Üreticinin Android SDK'sına, iki `iCGM-t6` sensörün sürücü log'larına ve resmi iOS uygulamasının bir `iCGM-t3` ile yaklaşık 2 saatlik PacketLogger kaydına dayanıyor.
  - `Common/src/main/java/tk/glucodata/drivers/icanhealth/`:
    - `ICanHealthConstants.kt`: anahtarlar, anahtar ailesi seçimi, glikoz alanı çözümü.
    - `ICanHealthParser.kt`: canlı paket, `SN` geçmiş paketleri, challenge, IV düzeni.
    - `ICanHealthCrypto.kt`: AES-CBC/PKCS7.
    - `ICanHealthProfile.kt`: aile profilleri.
  - `ICanHealthLiveCbcVectorTests`: yakalanmış test vektörleri.
- **Juggluco issue #448:** doğruluk endişesi ve desteğin reddi.
- **AndroidAPS uyumluluk tablosu:** iCan yalnızca değiştirilmiş üretici uygulaması ya da xDrip+ / Juggluco üzerinden destekleniyor.
- **Bu repodaki Instara G1 tasarımı ve kodu** (`xDrip/BluetoothTransmitter/CGM/Instara/G1/`): pasif bağlantı, oturum katmanı, doğrulama anahtarı, kapılar ve log için şablon.

## 6. Tasarım

### 6.1 Yeni ve değişen dosyalar

**Yeni**
- `xDrip/BluetoothTransmitter/CGM/ICan/I6/ICanI6Protocol.swift`: saf fonksiyonlar.
  - challenge ayıklama, IV oluşturma;
  - AES-128-CBC/PKCS7 çözme (CommonCrypto);
  - canlı paket ve `SN` geçmiş paketi ayrıştırma;
  - anahtar ailesi seçimi, glikoz alanı çözümü;
  - log satırı biçimi.
- `xDrip/Constants/ConstantsICanI6.swift`: UUID'ler, anahtarlar, i6 profili, gözetleyici süreleri, değer aralığı.
- `xDrip/BluetoothTransmitter/CGM/ICan/I6/ICanI6Session.swift`: saf oturum katmanı.
  - geçerli challenge;
  - sıra numarası → zaman eşlemesi;
  - tekrar ayıklama, yeni oturum tespiti, ısınma filtresi;
  - Codable, eski durumları tolere eden (`decodeIfPresent`) kalıcı durum.
- `xDrip/BluetoothTransmitter/CGM/ICan/I6/CGMICanI6Transmitter.swift`: pasif verici. Instara'daki yazma engeli, geri çekilme, bekleyen bağlantı, gözetleyici ve LINK-OWNER log'u.
- Core Data v40: `ICanI6` varlığı, `ICanI6+CoreDataClass/Properties`, `ICanI6+BluetoothPeripheral.swift`.
- Testler: `ICanI6ProtocolTests`, `ICanI6SessionTests`, `CGMICanI6TransmitterTests`, `ICanI6TypePolicyTests`, `ICanI6SafetyGateTests`, `ICanI6WiringTests`.

**Değişen** (Instara'yı ekleyen değişikliklerin aynı yerleri)
- `CGMTransmitter.swift`: yeni tip `icanI6 = "iCan i6"`, anahtarı okuyan dinamik kapılar.
- `UserDefaults.swift`: anahtar, sensöre bağlama ve tek yazıcı `setICanI6Verified(_:sensorID:reason:)`.
- `BackupService`: dışlanan anahtarlar.
- `LoopManager`: kaynak adı ve beklenen aralık.
- `RootApplicationCoordinator`: `NoCalibrator`, anahtar için KVO, geri yükleme kontrolü.
- `BluetoothPeripheralManager`: cihaz silinince anahtarın kapanması.
- `BluetoothPeripheralDetailState`: tanılama satırları, anahtar ve onay penceresi.
- Metinler ve tr.lproj, `AlertKind`, `OnlineHelp`, `Trace`, `TroubleshootingLog`.

### 6.2 Bağlantı (pasif)

- **Servis ve karakteristikler:**
  - CGM servisi `0x181F`:
    - `0x2AA7` notify: canlı paket ve `SN` geçmiş paketleri;
    - `0x2AAC` indicate: challenge yanıtı `06 F3 01 <4 B>` ve diğer üretici yanıtları;
    - `0x2A52` indicate: geçmiş isteği sonuçları; yalnızca log.
  - Device Information `0x180A`.
- **Abonelik:** xDrip bu üç karakteristiğe abone olur (yalnızca CCCD). iOS, resmi uygulama da abone olduğunda bildirimleri her iki uygulamaya da dağıtır.
- **Bağlantıyı açık tutmak** (*tasarımcı kararı, kullanıcı onayladı*): Instara'daki gibi xDrip, resmi uygulama bağlantıyı kesse bile bekleyen bir `central.connect` tutar.
  - Sonuç: fiziksel bağlantı resmi uygulamanın 3 dakikalık döngüleri arasında da açık kalabilir.
  - Faydası: xDrip resmi uygulamanın her bağlantısının en başında zaten abone olmuş olur ve hiçbir challenge'ı kaçırmaz.
  - Riski: resmi uygulamanın ya da sensörün sürekli bağlantıya nasıl tepki vereceği bilinmiyor.
  - Gözlem: LINK-OWNER, bağlantı açılma/kapanma zamanları ve her döngüde challenge alınıp alınmadığı log'a yazılır.
  - Geri dönüş planı: sorun görülürse sonraki sürümde, canlı paketi aldıktan sonra bağlantıyı bırakma moduna geçilir. Bu sürümde yalnızca log var.
- **Okumalar:** xDrip her bağlantı kurulduğunda bir kez okur:
  - Device Information: model (`0x2A24`), seri numarası (`0x2A25`), yazılım sürümü (`0x2A28`);
  - CGM durumu `0x2AA9` (oturumun o anki dakikası, Bölüm 6.4) ve oturum başlangıcı `0x2AAA` (yalnızca log).

  Okumalar sensörün durumunu değiştirmez. Üreticiye özel karakteristikler (notlardaki `0x0028`, `0x002A`, `0x002C` handle'ları) kullanılmaz: JugglucoNG de modeli ve seriyi yalnızca Device Information'dan okuyor ve CoreBluetooth handle vermiyor.
- **Sensör değişimi:** Instara'daki bilinen sınır geçerli. Verici saklanan cihaz tanımlayıcısını kabul eder; yeni sensörde kullanıcı cihazı xDrip'te silip yeniden ekler. Test talimatında yazılır.

### 6.3 Paket işleme

**Model kontrolü**
- Değer üretimi yalnızca model i6 olarak tanındığında açılır. Eşleme JugglucoNG `ICanHealthProfileResolver`'daki gibi Device Information model + seri + yazılım sürümünün birleşik metni üzerinden, aynı kural sırasıyla yapılır; i6 kuralı `i6pro`, `i6s`, `i6`, `t6`. Daha önceki kuralların (i7, H6, H3) öncelikli olduğu korunur.
- Sensör kimliği: Device Information seri numarasından JugglucoNG `canonicalSensorId` kuralıyla türetilen kimlik. Doğrulama anahtarı buna bağlanır.
- Model başka bir aileyse ya da hiç okunamadıysa, paketler yine çözülmeye çalışılır ve log'a yazılır, ama glikoz kaydedilmez. Cihaz ekranında "Desteklenmeyen model: …" görünür.

**Anahtar ailesi**
- JugglucoNG `resolveBundledKeyFamily` kuralı uygulanır:
  - seçici, seri numarasının 10–12. karakterleri (hex);
  - seri numarasından alınamazsa yazılım sürümünden alınır;
  - `0x04…0x07` ise **NEW** ailesi, değilse **OLD**.
- Kullanılan aile, glikoz anahtarı (`DEFAULT_{OLD,NEW}_GLUCOSE_AES_KEY_ASCII`) ve seçiciyi veren kaynak log'a yazılır.
- **Yedek deneme** (*tasarımcı kararı*): seçilen aileyle canlı paket doğrulamayı geçemezse diğer aile de denenir. Diğer aile geçerse bu, oturum boyunca kullanılır ve `ICAN-KEYFAMILY-FALLBACK` olarak log'a yazılır. Doğrulama kuralları sıkı olduğu için (aşağıda) yanlış aileyle geçmek pratikte imkânsız.

**Challenge**
- `0x2AAC` üzerinden gelen 7 baytlık `06 F3 01 <c0 c1 c2 c3>` yanıtı geçerli challenge'ı günceller.
- IV: 16 bayt sıfır; `c0..c3` sırasıyla 1, 6, 10 ve 15. konumlara yazılır.
- Yeni bir challenge bir önceki bağlantının challenge'ının yerini alır. Bağlantı kopunca geçerli challenge silinir; böylece eski bir challenge yeni bağlantının paketlerine uygulanmaz.
- Diğer `0x2AAC` yanıtları (`1C F4 01` kabul, `1C F4 02 …` ret ve diğerleri) yalnızca log'a yazılır. Ret, resmi uygulamanın doğrulamasının başarısız olduğunu gösterir; xDrip değer üretmeye çalışmaz.

**Canlı paket** (`0x2AA7`, tam 19 bayt, `<seq u16 LE> 02 <16 B>`)
1. Geçerli challenge yoksa paket ham hex olarak log'a yazılır (`ICAN-NO-CHALLENGE`) ve atılır.
2. 16 bayt glikoz anahtarı ve IV ile AES-128-CBC/PKCS7 çözülür.
3. **Doğrulama** (hepsi zorunlu; biri tutmazsa `ICAN-DECRYPT-REJECT` ve atılır):
   - PKCS7 dolgusu geçerli ve kalan içerik tam 13 bayt;
   - `içerik[0] == 0x0D`;
   - içerikteki sıra numarası (`içerik[4..5]` LE) dış başlıktaki sıra numarasına eşit.
4. Glikoz alanı `içerik[2..3]`: `low | ((high & 0x0F) << 8)`, mmol/L'nin yüzde biri.
   - JugglucoNG bazı cihazlarda üst 4 biti de değere katan bir "direct" kodlama tanımlıyor ve bunu kutu seri numarasından seçiyor. Gerçek glikoz değerleri 40,95 mmol/L'nin altında kaldığı için iki kodlama aynı sonucu verir; xDrip her zaman 12 bitlik maskeyi kullanır.
   - Üst 4 bit (`nibble`) yalnızca log'a yazılır.
   - Durum baytı (`içerik[1]`, çalışırken `0x80`) log'a yazılır.
5. Isınma filtresi ve değer aralığı (Bölüm 6.4) uygulanır.

**Geçmiş paketi** (`0x2AA7`, `53 4E <size-3> 2A 52 <subtype> <ciphertext> <trailer>`)
- Yalnızca `subtype 02` (glikoz) işlenir. `01` (original) log'a yazılır ve atılır.
- Builder, ciphertext ve trailer sınırlarını JugglucoNG `parseSnHistoryBatch`'ten birebir çıkarır.
- Çözme: aynı challenge ve aynı glikoz anahtarı.
- Düz metin `55 <baseSeq u16 LE> <2 B kayıtlar…> AA` olmalı. Değilse `ICAN-HISTORY-REJECT` log'a yazılır ve paket atılır.
- Kayıt *i*'nin sıra numarası: `baseSeq + 3·i`. Builder bunu JugglucoNG'deki sıra ilerletmeyle karşılaştırıp doğrular.
- Geçmiş kayıtlarında ısınma karıştırması yok (notlar §4.2), ama ısınma filtresi yine uygulanır.

**Bilinmeyen paketler**
- Her bilinmeyen boyut ya da önek ham hex olarak log'a yazılır.

### 6.4 Glikoz kayıtları

- **Zaman damgası:**
  - Canlı okuma, alındığı an damgalanır. Resmi uygulama canlı paketi "bir sonraki 3 dakikalık sınırda" alıyor, yani gecikme çok küçük.
  - Sıra numarası oturum başlangıcından bu yana geçen dakikadır. Geçmiş kaydı bir **çapaya** göre konumlandırılır: `çapaZaman − (çapaSeq − seq) × 60 sn`.
  - Çapa, öncelik sırasıyla: en son geçerli canlı okumanın (seq, alınma zamanı) çifti; yoksa `0x2AA9` okumasındaki oturum dakikası ve okunduğu an. Çapa kalıcı durumda saklanır ve oturum boyunca geçerlidir.
  - `0x2AAA` oturum başlangıcı zaman hesabında **kullanılmaz**: notlara göre uygulamanın yazdığı yerel saat, gerçek başlangıçtan saatlerce sapabiliyor ve saat dilimi baytı sabit. Yalnızca log'a yazılır.
  - Çapa yoksa geçmiş paketi bekletilir ve ilk çapa oluşunca işlenir; bağlantı koparsa bekleyen paket log'a yazılıp atılır.
  - Geçmişten hesaplanan zaman, aynı sıra numarasıyla var olan bir okumayla 2 dakikadan fazla çelişirse CLOCK-MISMATCH yazılır ve var olan okuma korunur.
- **Tekrar ayıklama:** aynı sıra numarasına sahip ikinci okuma kaydedilmez.
- **Isınma** (*tasarımcı kararı; builder check sonrası sıkılaştırıldı*):
  - Isınma sırasında canlı değer üreticinin bir tablosuyla ayrıca karıştırılıyor ve karışık değer bütün çözme doğrulamalarını geçip makul bir sayı gibi görünebiliyor. JugglucoNG i6 için karıştırmanın 30. dakikada bittiğini varsayıyor, ama bu yalnızca i3'te (seq 18–117) doğrulanmış; diğer ailelerin varsayılanı 120.
  - Bu yüzden: `seq < 120` olan **canlı** okumalar kaydedilmez.
  - **Geçmiş** kayıtları karıştırılmıyor (notlar §4.2): `seq ≥ 30` olan geçmiş kayıtları kaydedilir. Resmi uygulama her döngüde geçmişi istediği için 30–120 arasındaki değerler yaklaşık 3 dakika gecikmeyle yine gelir.
  - 30–120 arasında, aynı sıra numaralı canlı ve geçmiş değerleri log'a yazılır (`ICAN-WARMUP-COMPARE live=… history=…`). Eşitlerse sonraki sürümde canlı sınır 30'a indirilebilir.
  - Cihaz ekranı "Isınıyor, kalan ~N dk" gösterir (30 dakikaya göre).
- **Değer aralığı** (*tasarımcı kararı*, Instara düzeni):
  - ham değer `0`: atılır;
  - 2,2 mmol/L altı: 40 mg/dL'ye (LOW) kırpılır;
  - 25,0 mmol/L üstü: 450 mg/dL'ye (HIGH) kırpılır.

  Sınırlar i6 kullanım kılavuzundaki ölçüm aralığıyla doğrulanacak; builder kılavuzdan farklı bir aralık bulursa onu kullanır ve belgeye yazar. Dönüşüm: `mg/dL = mmol/L × 18,0182`.
- **Yeni oturum tespiti:** Instara'dan basitleştirilmiş kural; iCan'de aralık sabit ve sıra numarası dakika cinsinden.
  - sıra numarası 30'dan fazla geri giderse ya da Device Information seri numarası değişirse yeni oturum adayı oluşur;
  - sonraki geçerli canlı okuma aynı yeni düzeni doğrularsa yeni oturum kabul edilir; tek bir hatalı paket oturum açmaz;
  - yeni oturum doğrulama anahtarını kapatır (Bölüm 6.5).
- **Sensör ömrü:** 15 gün. Başlangıç çapadan türetilir: `çapaZaman − çapaSeq × 60 sn`. Sensör süresi alarmı bunu kullanır.
- **Trend:** xDrip'in kendi hesabı kullanılır.

### 6.5 Doğrulama anahtarı ve güvenlik kapıları

Instara G1 ile birebir aynı davranış ve uygulama; yalnızca adlar değişir.

- **Anahtar:** "Değerleri doğruladım — Loop ve paylaşımı aç", varsayılan kapalı. Açarken onay penceresi çıkar: "Bu sensörün değerlerini resmi iCan uygulamasıyla karşılaştırdım ve tutarlı buldum. Değerler Loop'ta insülin dozlamasında kullanılacak. Yeni sensörde bu onay sıfırlanır."
- **Kapalıyken:**
  - Loop / OS-AID paylaşımı, Nightscout BG yüklemesi, HealthKit ve Dexcom Share kapalı;
  - değere dayalı alarmlar kapalı;
  - veri gelmiyor, sensör süresi ve Loop durdu alarmları açık.
- **Tek yazıcı:** `UserDefaults.icanI6ExportVerified` ve sensöre bağlama yalnızca `setICanI6Verified(_:sensorID:reason:)` ile değişir. Sensör kimliği seri numarasıdır.
- **Biriken değerler:** dışa aktarma imleçleri yalnızca kapalıdan açığa geçişte ve yalnızca iCan aktif ana kaynakken ilerletilir (Instara düzeltmesi).
- **Kendiliğinden kapanma nedenleri:**
  - yeni sensör;
  - sensör uyuşmazlığı (seri numarası değişti);
  - cihaz silindi;
  - geri yüklemede uyuşmazlık;
  - kullanıcı.
- **KVO:** anahtar KVO ile gözlenebilir. Değişince `loopManager?.share()` ve `shareMetadata()` çağrılır; kapanınca Loop verisi temizlenir.
- **Yedekleme:** anahtar ve bağlı sensör kimliği yedeğe alınmaz.
- **Loop beklenen aralığı:** 180 sn.
- **Log:** her değişim `ICAN-VERIFY on/off`, neden ve sensör kimliğiyle trace'e yazılır.
- **Ekleme uyarısı:** cihaz eklenirken tek seferlik "deneysel" uyarısı gösterilir.
- **BG ayarı:** `BgPostProcessingManager`'daki Sibionics istisnası iCan'e yayılmaz; kalibrasyon yok.

### 6.6 Tanılama ve log

- **Her bağlantı:**
  - açılma ve kapanma zamanı, LINK-OWNER;
  - okunan model, seri ve yazılım sürümü;
  - anahtar ailesi ve seçicinin kaynağı;
  - challenge alındı mı;
  - canlı paket alındı mı ve çözüldü mü.
- **Döngü özeti** (her bağlantı kapanışında bir satır): `ICAN-CYCLE challenge=yes live=ok history=N records`. Bağlantıyı açık tutma kararının etkisi buradan izlenir.
- **Her canlı okuma:** sıra numarası, ham alan, nibble, durum baytı, mmol/L, mg/dL, zaman damgası, anahtarın durumu.
- **Reddedilen paketler:** ham hex ve ret nedeni.
- **Cihaz ekranı:**
  - model ve aile;
  - seri numarası, yazılım sürümü;
  - oturum başlangıcı ve sensör yaşı;
  - son sıra numarası, son ham değer;
  - son challenge zamanı;
  - çözme başarısı (son 20 paketteki oran);
  - ısınma durumu.
- **Sorun raporu:** iCan kategorisini içerir.

### 6.7 Test

- **Protocol:**
  - IV düzeni;
  - challenge ayıklama;
  - JugglucoNG `ICanHealthLiveCbcVectorTests` vektörleri:
    - resmi iPhone uygulamasının kaydından üç gerçek canlı paket (`iCGM-t3`, NEW ailesi; seq 18, 30, 117). CBC, IV düzeni ve doğrulama yolunu gerçek trafikle sınar. Bu değerler ısınma karışık olduğu için test yalnızca yapıyı ve ham alanı doğrular; xDrip bunları kaydetmez.
    - `iCGM-t6` vektörü (OLD ailesi, challenge `F1 18 6B D2`, beklenen düz metin `0D 80 0D 02 48 03 01 00 00 00 00 00 00 03 03 03`). Bu ciphertext, JugglucoNG'nin log'daki bloğu aynı anahtarla yeniden şifrelemesiyle elde edilmiş; glikoz değerinin çözümünü sınar.
  - yanlış anahtar, yanlış challenge, yanlış uzunluk ve iç/dış sıra numarası uyuşmazlığının reddedilmesi;
  - anahtar ailesi seçimi: seri numarasından, yazılım sürümünden, ikisi de yokken;
  - `SN` geçmiş paketi çözümü ve bozuk paketin reddedilmesi. Vektör `ICanHealthParserTests` / `ICanHealthParserExtraTests`'ten alınır; orada gerçek bir vektör yoksa test, bilinen anahtar ve challenge ile builder'ın ürettiği bir vektörü kullanır ve bu testte açıkça belirtilir;
  - 12 bitlik maske.
- **Session:**
  - zaman damgası (canlıya göre, oturum başlangıcına göre, hiçbiri yokken atma);
  - tekrar ayıklama;
  - ısınma filtresi: canlıda seq 117 atılır, 120 kaydedilir; geçmişte seq 27 atılır, 30 kaydedilir; 30–120 arası karşılaştırma log'u;
  - çapa: canlıdan, `0x2AA9`'dan, çapa yokken geçmişin bekletilmesi;
  - değer aralığı kırpma ve atma;
  - iki paketle onaylanan yeni oturum;
  - tek hatalı paketin oturum açmaması;
  - bağlantı kopunca challenge'ın silinmesi;
  - eski kalıcı durumun çözülebilmesi.
- **Transmitter:**
  - yazmaların engellenmesi;
  - geri çekilme ve bekleyen bağlantı (Instara testlerine paralel);
  - desteklenmeyen modelde değer üretilmemesi;
  - yedek anahtar ailesi.
- **Kapılar:** Instara'nın güvenlik kapısı testlerinin iCan karşılıkları.
- **Bozulmama:** mevcut Sibionics ve Instara testleri değişmeden geçmeli.

## 7. Kullanıcının verdiği kararlar

- iCan eklenecek; müşteri i6'yı iPhone'da kullanıyor.
- Yöntem pasif dinleme. xDrip sensöre yazmaz.
- Yayın politikası C ve doğrulama anahtarı, Instara'daki gibi.
- Kısa tasarım onaylandı:
  - ayrı tip;
  - challenge yakalayarak canlı paket ve geçmiş çözümü;
  - ısınma değerlerinin atlanması;
  - anahtar ailesinin seri / yazılım sürümünden seçilmesi;
  - bağlantının açık tutulup log'lanması.

**Tasarımcının kararları** (bu dokümanla onaya sunuluyor):
- yalnızca i6'da değer üretilmesi;
- canlıda 120, geçmişte 30 dakikalık ısınma sınırı;
- geçmişin canlı okuma ya da `0x2AA9` çapasına göre zamanlanması, `0x2AAA`'nın zaman için kullanılmaması;
- yedek anahtar ailesi denemesi;
- sıkı çözme doğrulaması;
- değer aralığı;
- basitleştirilmiş yeni oturum kuralı;
- sensör kimliği olarak Device Information serisinden türetilen kimlik;
- Loop beklenen aralığı 180 sn.

## 8. Builder'a bırakılanlar

- `SN` paketinin ciphertext/trailer sınırları ve kayıt sıra numarası ilerlemesi; JugglucoNG `parseSnHistoryBatch`'ten.
- `0x2AA9` oturum dakikasının ayrıştırılması (JugglucoNG `parseTimeOffset`) ve `0x2AAA`'nın log için ayrıştırılması (`parseSessionStartTime`).
- `canonicalSensorId` kuralının JugglucoNG `ICanHealthConstants`'ten çıkarılması.
- Test vektörlerinin JugglucoNG testlerinden alınması.
- i6 ölçüm aralığının kılavuzdan doğrulanması.
- Metinler: Instara düzeni. Kod içindeki varsayılan metinler Türkçe, tr.lproj'a da eklenir; en.lproj'a eklenmez.

## 9. Bu aşamanın çıktısı ve sonraki adımlar

İlk TestFlight sürümünden beklenenler:
- pasif dinlemenin iOS'ta i6 ile çalıştığı ve her döngüde challenge'ın yakalandığı;
- bağlantıyı açık tutmanın resmi uygulamayı ya da sensörü bozmadığı;
- xDrip değerlerinin resmi uygulamayla birebir örtüştüğü. İkisi de sensörün hesapladığı değeri gösterdiği için fark beklenmiyor; fark varsa çözümde hata vardır.

Değerler tutarsa kullanıcı anahtarı açar. Tutmazsa log'lardaki ham paketlerle düzeltilir.

Sonraki olası işler:
- bağlantıyı bırakma modu (gerekirse);
- i3 desteği (ısınma karıştırma tablosuyla);
- üç sensör için ortak pasif dinleme temeli.

## 10. Kullanıcıdan / müşteriden alınacak bilgiler

- Sensörün tam modeli (kutudaki yazı: i6, i6 Pro, i6s…) ve resmi iCan uygulamasının sürümü.
- iPhone modeli ve iOS sürümü.
- Karşılaştırma için resmi uygulamadan ekran görüntüleri ve aynı zamanların xDrip sorun raporu.
- İlk günlerde resmi uygulamada bağlantı sorunu, uyarı ya da pil uyarısı görülürse bildirmesi (bağlantıyı açık tutma riski).
