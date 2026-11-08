# iPad-app installeren zonder (nieuwe) Mac

GitHub bouwt de app gratis op een Mac in de cloud (met de nieuwste Xcode). Jij zet hem daarna
met Sideloadly vanaf je Windows-pc op de iPad.

## Eenmalig: GitHub
1. Maak een gratis account op github.com.
2. Klik rechtsboven op **+** › **New repository**. Naam bijv. `photobooth-app`, kies **Private**, klik **Create repository**.
3. Klik op **uploading an existing file**.
4. Pak `photobooth-ipad-app.zip` uit en sleep **de inhoud** van de map (dus `Photobooth`, `Photobooth.xcodeproj`,
   `Photobooth-Info.plist`, `.github` en de .md-bestanden) in het uploadvak. Klik **Commit changes**.
   Let op: de map `.github` moet mee, daarin staat het bouwscript.

## App bouwen (ook na elke nieuwe versie)
1. Ga in je repository naar het tabblad **Actions** › **iPad-app bouwen** › **Run workflow** › **Run workflow**.
   (Na een nieuwe upload start hij ook vanzelf.)
2. Na 5 à 10 minuten staat er een groen vinkje. Klik op de run en download onderaan bij **Artifacts**
   het bestand **Photobooth-ipa** (een zip met daarin `Photobooth.ipa`). Pak die zip uit.
3. Rood kruisje? Download dan **bouwlog** en stuur dat door.

## Eenmalig: Sideloadly op Windows
1. Installeer **iTunes en iCloud van de Apple-website** (niet de versies uit de Microsoft Store;
   heb je die, verwijder ze dan eerst). Links staan op sideloadly.io.
2. Installeer **Sideloadly** van sideloadly.io.

## App op de iPad zetten
1. Sluit de iPad met een kabel aan op de pc en tik op de iPad op **Vertrouw**.
2. Sleep `Photobooth.ipa` in Sideloadly, vul je Apple ID in en klik **Start**.
3. Op de iPad, eerste keer:
   - Instellingen › Privacy en beveiliging › **Ontwikkelaarsmodus** aan (iPad herstart).
   - Instellingen › Algemeen › **VPN en apparaatbeheer** › je Apple ID › **Vertrouw**.
4. Met een gratis Apple ID werkt de app 7 dagen. Laat Sideloadly openstaan op de pc (met de iPad op
   hetzelfde wifi-netwerk) zodat hij de app automatisch vernieuwt, of herhaal stap 2.
