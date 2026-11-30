# Photobooth – website + iPad-app

Eigen vervanger voor Fiesta, voor de Salsa 1 (iPad Pro + LED-ring met SP105E).

```
website/
  Photobooth/            -> openbare map (komt in je webroot, wordt /Photobooth)
  photobooth-private/    -> code, instellingen, database-schema en ALLE foto's (afgeschermd)
ipad-app/
  Photobooth.xcodeproj   -> openen in Xcode op de MacBook
  Photobooth/            -> broncode (SwiftUI)
```

---

## 1. Website installeren (VPS met Apache, PHP 8.1+ en MySQL/MariaDB)

**Benodigd:** PHP 8.1 of hoger met `pdo_mysql`, `gd`, `fileinfo`, `zip` en Apache `mod_rewrite` (+ bij voorkeur `mod_headers`).

### a. Bestanden plaatsen

Zet de privé-map **naast** je webroot, niet erin. Dan kan niemand er via internet bij, ook niet als `.htaccess` ooit niet werkt:

```
/var/www/eventvrienden.nl/
├── public_html/              <- je webroot
│   └── Photobooth/           <- map "website/Photobooth"
└── photobooth-private/       <- map "website/photobooth-private"
```

`index.php` zoekt de privé-map automatisch op die plek. Ligt je webroot anders, pas dan de paden bovenin `Photobooth/index.php` aan.

> Kan het alleen binnen de webroot? Dat werkt ook: `photobooth-private/.htaccess` blokkeert dan alles (getest: config, code, schema en foto's geven 403). De variant buiten de webroot blijft veiliger.

Rechten: de webserver moet in `photobooth-private/storage` kunnen schrijven.

```bash
chown -R www-data:www-data /var/www/eventvrienden.nl/photobooth-private/storage
chmod -R 750 /var/www/eventvrienden.nl/photobooth-private
```

Apache moet `.htaccess` lezen in de map `Photobooth` (`AllowOverride All`, of minimaal `FileInfo Options Indexes`).

### b. Database

```sql
CREATE DATABASE photobooth CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER 'photobooth'@'localhost' IDENTIFIED BY 'een-sterk-wachtwoord';
GRANT ALL ON photobooth.* TO 'photobooth'@'localhost';
```

### c. Configuratie

```bash
cd photobooth-private
cp config.sample.php config.php
php -r "echo bin2hex(random_bytes(32)), PHP_EOL;"   # -> app_key
```

Vul in `config.php` het database-wachtwoord en de `app_key` in.

### d. Installeren

Open **https://www.eventvrienden.nl/Photobooth** en vul de `app_key`, je naam, e-mailadres en wachtwoord in. Daarmee worden de tabellen en je beheerdersaccount aangemaakt. Dit kan maar één keer.

### e. Uploadlimiet

Foto-uploads van de iPad zijn een paar MB per sessie, maar een startscherm-video kan tot 200 MB zijn. `.user.ini` zet de limieten (werkt met PHP-FPM). Gebruik je mod_php, zet dan in je PHP-config: `upload_max_filesize = 200M` en `post_max_size = 210M`.

---

## 2. Wat de website doet

| Onderdeel | Waar |
|---|---|
| Beheer (inloggen) | `/Photobooth/admin` |
| Event aanmaken met klant, datum, tijden, locatie, status | Events › Nieuw event |
| **Soorten opnames**: Foto, GIF, Boomerang, Video (alleen digitaal via QR en galerij) | Event › Fotobooth › Soorten opnames |
| Startscherm (foto of **mp4-video**), aftellen, printen, QR, camera-spiegeling | Event › Fotobooth |
| Loopje van de ring kiezen (favorieten op naam), kleurenloop, flitskleur/-sterkte/-duur | Event › LED-ring |
| Kleuren, logo, lettertype (voor voorstel, galerij en downloadpagina) | Event › Branding |
| Achtergronden, overlays (PNG), fonts, voorbeeldfoto's | Event › Bestanden |
| **Layout-editor**: 2x6, 2x2x6, 4x6 (staand/liggend), fotovakken slepen/schalen, teksten met `{event}` en `{date}` | Event › Layout |
| **Printje uploaden**: bestaand ontwerp (PNG/JPG) uploaden; formaat wordt herkend en doorzichtige gaten worden fotovakken | Event › Layout › Layout bewerken |
| **Tekst op de print** aan/uit (staat standaard uit voor nieuwe events, aan te zetten in Instellingen) | Layout-editor › Tekst en vakken |
| **Sjablonen**: layout + achtergrond/overlay/fonts bewaren voor volgende events | Layout-editor › Sjablonen, of bij Nieuw event |
| Voorstel-link voor de klant (met voorbeeldprint en startscherm) | Event › Delen |
| Online galerij + zip-download, mail-knop naar de klant | Event › Delen |
| QR-downloadpagina per sessie | `/Photobooth/s/…` |
| iPad-sleutels | iPads |

**Beveiliging, kort:**
- Alle foto's en bestanden staan buiten de openbare map en zijn alleen via ondertekende links op te halen. Een vervalste link geeft 403.
- Alle links zijn willekeurig (32 tekens) en niet te raden. Voorstel- en galerij-links kun je vernieuwen.
- Wachtwoorden worden gehasht. Na 8 foute inlogpogingen per IP volgt 15 minuten blokkade.
- Elk formulier heeft CSRF-bescherming.
- Uploads worden op inhoud gecontroleerd. Een PHP-bestand vermomd als PNG wordt geweigerd.
- Elke iPad heeft een eigen sleutel die je los kunt intrekken. Op de server staat alleen een hash.

**Printformaten (300 dpi):**
- **2x6:** je ontwerpt één strip van 600 × 1800 px. De app zet hem twee keer op een 4x6 vel, dat in het midden gesneden wordt.
- **2x2x6:** je ontwerpt het hele vel van 1200 × 1800 px met twee (verschillende) strips. Dit wordt ook gesneden. Met de knop "Linker strip naar rechts kopiëren" maak je ze snel gelijk.
- **4x6:** 1200 × 1800 (staand) of 1800 × 1200 (liggend), zonder snijden.

---

## 3. iPad-app bouwen (MacBook)

1. Installeer **Xcode** (gratis, Mac App Store). Gebruik versie 16 of nieuwer.
2. Open `ipad-app/Photobooth.xcodeproj`.
3. Kies links het project › target **Photobooth** › **Signing & Capabilities**:
   - **Team:** voeg je Apple ID toe (Xcode › Settings › Accounts) en kies je "Personal Team".
   - **Bundle Identifier:** verander `nl.eventvrienden.photobooth` in iets unieks, bijvoorbeeld `nl.eventvrienden.photobooth.jouwnaam` (verplicht bij een gratis account).
4. Sluit de iPad aan met een kabel, kies hem bovenin als bestemming en druk op **▶ Run**.
5. Eerste keer op de iPad: *Instellingen › Privacy en beveiliging › Ontwikkelaarsmodus* aanzetten, en *Instellingen › Algemeen › VPN en apparaatbeheer* › je Apple ID vertrouwen.

Met een **gratis account** werkt de app 7 dagen. Daarna aansluiten en opnieuw op Run drukken; je instellingen blijven bewaard. Met een **betaald account** (€99/jaar) is de app een jaar geldig. Je hoeft dan alleen het Team te wisselen; er verandert niets aan de code.

Minimaal **iPadOS 17**.

### Eerste keer instellen op de iPad

Open het beheer: **houd linksboven 2 seconden ingedrukt**. De standaard-pincode is **1234**; wijzig die meteen.

1. **Server:** adres `https://www.eventvrienden.nl/Photobooth`. Maak op de website onder *iPads* een sleutel aan en plak die hier. Druk daarna op *Opslaan en verbinding testen*.
2. **Event kiezen:** het event met alle bestanden wordt gedownload en lokaal bewaard. Op locatie heb je geen internet nodig.
3. **LED-ring:** de app werkt met een losse **SP105E** én met de **SP107E-module die in de Salsa zit**. Kies bij *Type controller* het juiste type (bij een naam met "105" of "107" gebeurt dat vanzelf).
   - Sluit eerst de Magic-LED app af.
   - Kies *Zoek controller* en tik op de controller.
   - Salsa-module niet te zien? Open dan even Fiesta (die maakt verbinding), ga terug naar de photobooth-app, tik op *Zoek controller*: hij staat er dan bij als "verbonden met een andere app". Koppel hem en sluit Fiesta daarna helemaal af. Onder *Technische gegevens van de controller* zie je wat de module aanbiedt; stuur dat door als iets niet werkt.
   - Stel bij *Strip instellen* éénmalig het aantal LEDs, het type (voor RGBW meestal *SK6812 RGBW*) en de kleurvolgorde in. Kloppen de kleuren niet, kies dan een andere volgorde.
   - Test *Flits*.
   - **Verlichting van een event aanpassen kan op twee plekken:** op de website (Event › LED-ring) of op de iPad zelf (Beheer › *LED-ring van dit event instellen*). Op de iPad zie je elke wijziging meteen op de ring en wordt hij automatisch online opgeslagen. Pas je iets aan op de website, dan neemt de photobooth dat binnen ongeveer 5 seconden vanzelf over (ook layout en startscherm); tijdens een lopende sessie wacht hij tot die klaar is.
   - Open *Loopjes bekijken en benoemen*. Blader met de pijltjes door alle 201 ingebouwde loopjes (de ring speelt ze direct af) en geef de mooie een naam. Die favorieten verschijnen op de website bij LED-ring › Loopje, en de naam staat op de voorstelpagina.
4. **Camera:**
   - Zet *Flits aan tijdens afstellen* aan.
   - Witbalans: zet *Automatisch* uit en stel de kleurtemperatuur in.
   - Belichting: kies *Handmatig*, sluitertijd 1/125 en stel de ISO in. Maak een testfoto.
   - Deze instellingen horen bij de iPad, niet bij het event.
5. **Printers:** kies per soort de juiste wachtrij van de WCM Plus AirPrint-server en maak een testprint.
   - Strips: 4x6 met 2-inch snijden.
   - 4x6: zonder snijden.
6. **Begeleide toegang** (Instellingen › Toegankelijkheid) aanzetten, zodat gasten de app niet kunnen verlaten.

### Hoe een sessie loopt

1. Op het startscherm (foto of video) loopt het licht op de ring. De gast tikt ergens op het scherm. Titel en startknop kun je per event uitzetten als ze al in je startvideo zitten.
2. Per foto: aftellen (ring in de aftelkleur), daarna flits. De ring gaat vol aan, de foto wordt halverwege de flitsduur gemaakt en het scherm wordt wit als extra licht.
3. De strip wordt opgebouwd met exact dezelfde layout als op de website, en meteen lokaal bewaard en op de achtergrond geüpload. Valt de wifi weg, dan blijft hij in de wachtrij tot er weer internet is.
4. Het resultaatscherm toont de foto met de knoppen **Print** en **QR** (en eventueel **Opnieuw**). Print stuurt de print naar de printer; QR toont de code waarmee gasten hun foto downloaden. De downloadpagina toont "je foto komt eraan" tot de upload binnen is.
5. **GIF, Boomerang en Video** (als ze aan staan kiezen gasten na het tikken): na het aftellen staat de ring als lamp aan. GIF maakt een reeks beelden, boomerang neemt een paar seconden op en speelt die heen en weer, video neemt op tot de ingestelde tijd of tot de gast op Stop drukt. Het resultaat toont alleen de knop QR (niet printbaar). Bij de eerste video met geluid vraagt de iPad om toestemming voor de microfoon.
6. Het resultaat blijft staan zolang iemand het scherm aanraakt. Na 10 seconden zonder aanraking vraagt de booth **"Ben je er nog?"** met Ja/Nee en een aftelling van 10 seconden; bij Nee of zonder antwoord gaat hij terug naar het startscherm. Beide tijden stel je per event in (Fotobooth › Resultaatscherm). Tijdens het printen komt de vraag nooit.

Alle foto's staan ook als back-up op de iPad: Bestanden-app › Op mijn iPad › Photobooth.

---

## 4. Eerst testen (nog niet met de echte hardware getest)

De website is volledig getest op Apache + MariaDB. De app is gecontroleerd met een Swift-compiler (0 fouten) en de LED-commando's en data-uitwisseling zijn getest. Wat alleen op de echte hardware kan:

- **SP105E:** het protocol komt uit een reverse-engineered project. Werkt kleur wel maar flits niet, probeer dan bij Flitskleur "Wit 2" of "RGB wit". Helderheid gaat in stappen 0–6, dus de flits is precies zo fel als de controller toelaat.
- **Flits-timing:** als de foto's donker zijn of de flits mislopen, verhoog de flitsduur op de website (bijv. 800–1000 ms).
- **Printen:** of het snijden goed gaat, hangt af van hoe de wachtrijen op de WCM Plus staan ingesteld.

---

## 5. Later uitbreiden

Zeg het maar als je iets weg wilt of erbij wilt. Ideeën die er nu nog niet in zitten:
- GIF/boomerang
- Groen scherm
- Props/stickers
- E-mail of sms vanaf de iPad
- Een statistiekenpagina
- Het per event uitzetten van onderdelen op de voorstelpagina

## Deelstation (losse iPad)
Elke iPad met iPadOS 17 of nieuwer (iPad 6e generatie / 2018 en nieuwer, alle Air-, mini- en Pro-modellen vanaf 2018) kan als deelstation dienen.
1. Installeer dezelfde Photobooth-app, vul in het beheer de verbinding in (maak op de website een apart apparaat aan, bijv. "Deelstation 1") en kies het event.
2. Beheer › **Gebruik van deze iPad** › **Deelstation**. Camera en LED-ring gaan dan uit.
3. Gasten zien alle foto's van het event (nieuwste bovenaan, elke 5 seconden bijgewerkt), tikken hun foto aan en kunnen hem downloaden via de QR-code en/of printen.
4. Wat er mag stel je per event in op de website: event › **Delen** › **Deelstation**: QR aan/uit, printen aan/uit, aantal exemplaren per keer en maximaal aantal prints per foto. Het maximum aantal prints van het event telt mee.
5. Printer: elke iPad heeft zijn eigen printerkeuze (Beheer › Printers). Dat kan de WCM Plus zijn, of de printer die met een kabel aan de
   DSLR-laptop zit: *Printer van DSLR-laptop…* (zet in de DSLR-app bij Printer "Printer delen met iPads" aan).
6. Staand toont het deelstation een foto net als het resultaatscherm: foto in het midden, QR-code en knoppen rechts.

## Diagnose op afstand
De app stuurt elke minuut (en meteen bij een nieuwe storing) zijn status naar de website: event, printer (bereikbaar of niet),
laatste print, uploads, camera, LED-ring, batterij, vrije opslag, storingen en de nieuwe regels uit het logboek.
Op de website: **Apparaten** › klik op een apparaat. Daar staan de storingen, de status, het logboek (live, met filters)
en de knop **Volledig logboek opvragen**. Met E-mail › Storingsmeldingen krijg je ernstige storingen ook per mail.
