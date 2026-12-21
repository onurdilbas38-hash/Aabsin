# Aabsin

Private ÖPNV-App für das iPhone (iOS 26): Verbindungen, Live-Abfahrten, Reisebegleitung mit Live-Aktivität und Widgets.

## Einrichtung ohne Mac

### 1. Code prüfen lassen

1. Auf GitHub ein **öffentliches** Repository `Aabsin` anlegen. Transitous erlaubt nur Projekte mit offenem Quellcode.
2. Den **Inhalt** dieses Ordners hochladen (Add file > Upload files), auch den Ordner `.github`.
3. Unter **Actions** startet „1 Code prüfen“ von selbst. Grün heißt: Die App lässt sich bauen. Bei Rot stehen die Fehler in der Zusammenfassung des Laufs.

Fehlt `.github` nach dem Hochladen: Add file > Create new file, als Namen `.github/workflows/1-pruefen.yml` eingeben und den Text der Datei einfügen. Für `2-testflight.yml` genauso.

### 2. App bei Apple anlegen

1. [developer.apple.com](https://developer.apple.com/account/resources/identifiers/list): unter Identifiers zwei App IDs (Typ App, Explicit) anlegen:
   - `de.onurdilbas.aabsin`
   - `de.onurdilbas.aabsin.widgets`

   Zusätzliche Capabilities sind nicht nötig.
2. [App Store Connect](https://appstoreconnect.apple.com/apps): Apps > + > Neue App, iOS, Sprache Deutsch, Bundle-ID `de.onurdilbas.aabsin`, SKU `aabsin`. Ist der Name „Aabsin“ vergeben, nimm einen Zusatz. Auf dem iPhone heißt die App trotzdem Aabsin.
3. App Store Connect: Benutzer und Zugriff > Integrationen > App Store Connect API > Teamschlüssel mit der Rolle **Admin** erzeugen. Die `.p8`-Datei lässt sich nur einmal laden.

### 3. Zugangsdaten in GitHub hinterlegen

Im Repository: Settings > Secrets and variables > Actions > New repository secret.

| Name | Inhalt |
| --- | --- |
| `TEAM_ID` | Team-ID aus dem Entwicklerkonto (Membership details) |
| `ASC_KEY_ID` | Schlüssel-ID |
| `ASC_ISSUER_ID` | Issuer-ID, steht über der Schlüsselliste |
| `ASC_KEY_P8` | ganzer Text der `.p8`-Datei, mit BEGIN- und END-Zeile |

Die `.p8`-Datei gehört nur in die Secrets, **nie** ins Repository.

### 4. Aufs iPhone

1. Actions > „2 An TestFlight senden“ > Run workflow.
2. App Store Connect > Aabsin > TestFlight: interne Gruppe anlegen und dich selbst hinzufügen.
3. Auf dem iPhone die App TestFlight öffnen und Aabsin installieren.

Ein TestFlight-Build läuft nach 90 Tagen ab. Vorher „2 An TestFlight senden“ einfach neu starten.

## Wie die Begleitung arbeitet

Während einer Reise nutzt Aabsin den Standort im Hintergrund. Dadurch bleibt die App wach, holt jede Minute Echtzeitdaten und aktualisiert Live-Aktivität und Hinweise direkt auf dem iPhone. Ein eigener Server ist nicht nötig. Wird die App im App-Umschalter beendet, stoppen die Live-Daten; bereits geplante Hinweise kommen noch.

## Daten

Zugdaten und Aufzüge der Deutschen Bahn (optional, eigener Schlüssel): DB OpenBoards und FaSta, CC BY 4.0. Aufzüge und Rolltreppen: [VRR](https://www.opendata-oepnv.de/ht/de/organisation/verkehrsverbuende/vrr/openvrr/api), CC BY 4.0.

Fahrplan- und Echtzeitdaten: [Transitous](https://transitous.org/sources/). Ergänzende Echtzeitdaten in NRW: Fahrplanauskünfte des [VRR](https://www.vrr.de) über den [OpenService](https://www.opendata-oepnv.de/ht/de/organisation/verkehrsverbuende/vrr/openvrr/api), alle Angaben ohne Gewähr. Ortsdaten: © [OpenStreetMap](https://www.openstreetmap.org/copyright)-Mitwirkende.

Code: MIT-Lizenz.
