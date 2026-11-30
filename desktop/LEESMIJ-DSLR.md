# Photobooth DSLR (Windows en Mac)

De computer-versie van de photobooth voor events met een spiegelreflex- of systeemcamera.
Werkt met dezelfde website, events, layouts, QR-codes, galerij en printer als de iPad-app.

## Installeren
- **Windows:** download op GitHub › Actions › "DSLR-app bouwen" › artifact **Photobooth-DSLR-Windows**,
  pak uit en start `Photobooth-DSLR-Setup-….exe`. Krijg je "Windows heeft uw pc beschermd": *Meer info › Toch uitvoeren*.
- **Mac:** artifact **Photobooth-DSLR-Mac**, open de `.dmg` (arm64 = Apple-chip, x64 = Intel) en sleep de app naar Programma's.
  Eerste keer openen: rechtsklik op de app › *Open* › *Open* (de app is niet door Apple ondertekend).

## Eerste keer instellen
Beheer openen: houd linksboven (of rechtsboven) **1,5 seconde** ingedrukt of tik er **5×** snel. Pincode standaard **1234**.
1. **Code:** vul de photobooth-code in (website › Apparaten › Code maken). Een code werkt op één apparaat tegelijk;
   haal hem eerst weg (Beheer › Code › Code verwijderen) voordat je hem op een andere computer gebruikt.
   Zonder code draait de app als **demo**: alles uitproberen, maar niet printen, delen of uploaden.
   Account of code aanvragen: bram01vd@outlook.com.
2. **Event:** kies het event (DSLR-events staan bovenaan, met 📷).
3. **Camera:**
   - *Webcam / HDMI-capturekaart:* werkt meteen.
   - *DSLR via digiCamControl* (Windows): installeer het gratis digiCamControl, camera met USB, en zet in digiCamControl
     bij Instellingen › Webserver **"Use web server"** aan.
   - *DSLR via gPhoto2* (Mac): installeer met `brew install gphoto2`, camera met USB.
   - Tip: live-beeld via een capturekaart (vloeiend) en de foto zelf via de DSLR (scherp) kan ook.
4. **Printer:** *Netwerk* (WCM Plus, zelfde snelle methode als de iPad) of *printer van deze computer* (DNP met USB).
5. **LED en flits:** flitser van de camera, of de LED-ring (Bluetooth, SP105E/SP107E).

6. **Knop en geluid:** koppel de USB-startknop (bijv. de grote rode knop): *Knop koppelen* en druk op de knop. Kies geluiden bij het starten,
   bij elke foto en bij het resultaat (ingebouwd of een eigen mp3/wav).
7. **Live-beeld altijd aan** (Camera): gasten zien zichzelf al op het startscherm; met de knop start meteen het aftellen. Alleen foto's.
8. **Printer delen met iPads** (Printer): zet aan en de printer van deze laptop (bijv. DNP met USB) is bereikbaar voor iPads op hetzelfde wifi.
   Op de iPad: Beheer › Printers › *Printer van DSLR-laptop…*. Windows: sta in de firewall-melding **privénetwerken** toe
   (en zet het wifi-netwerk op Privé). De laptop moet aan blijven en de DSLR-app open.

Diagnose op afstand: de app stuurt elke minuut zijn status, storingen en logboek naar de website (Apparaten › klik op de laptop).

Afsluiten: knop **⏻ Afsluiten** rechtsboven in het beheer (2× klikken), of **Ctrl+Shift+Q** (Mac: **Cmd+Shift+Q**). Een draadloze knop/buzzer die als Spatie of Enter werkt, start ook een sessie.

## Bekend in deze eerste versie
- Alleen foto's (strips/4x6). GIF, boomerang en video volgen.
- digiCamControl en gPhoto2 zijn nog niet met een echte camera getest; het logboek (Beheer › Overig) laat per stap zien wat er gebeurt.
