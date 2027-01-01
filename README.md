# Funkblick

Zeigt auf dem iPhone, was das Modem über den Empfang weiß: Band, Frequenz, Funkzelle, Signalwerte und eine Statistik über die Zeit. Normale Apps bekommen von iOS nur „LTE“ oder „5G“.

| | iOS für jede App | Funkblick |
|---|---|---|
| LTE, 5G NSA, 5G SA | ja | ja |
| Band, Frequenz, Kanalbreite | nein | ja |
| Zellnummer, Sendemast, TAC, PCI | nein | ja |
| RSRP, RSRQ, SINR | nein | ja, bei Qualcomm-Modems |
| Nachbarzellen | nein | ja, soweit das Modem sie meldet |
| Verlauf, Statistik, Karte, Export als CSV | nein | ja |

iPhones mit Modems von Intel oder Apple (C1) melden die Stärke nur in Prozent vom besten Wert.

## So funktioniert es

iOS schreibt die Meldungen des Modems in sein Systemprotokoll. Funkblick verbindet sich über [LocalDevVPN](https://apps.apple.com/app/localdevvpn/id6755608044) mit dem eigenen iPhone, genau wie RouteSim, und liest dieses Protokoll live mit. Ein Computer ist nicht nötig.

Ohne WLAN müssen die mobilen Daten zum Verbinden kurz aus sein, danach können sie wieder an. Funkblick sagt, wann.

Voraussetzungen:

1. iOS 27 oder neuer (für das Koppeln ohne Computer) und eingeschalteter Entwicklermodus
2. die kostenlose App LocalDevVPN
3. [Apples Protokoll-Profil „Baseband“](https://developer.apple.com/bug-reporting/profiles-and-logs/?name=baseband). Ohne das Profil verbirgt iOS die Inhalte. Es läuft nach etwa einer Woche ab und muss dann neu geladen werden.

Die App führt durch alle Schritte (Tab „Verbindung“).

## Stand

Kern, Oberfläche und Bau werden bei jedem Push geprüft, die Oberfläche im iPhone-Simulator von Xcode. Der Simulator hat kein Modem, dort laufen nachgebaute Meldungen durch denselben Code. Auf einem echten iPhone klappt das Live-Mitlesen von Band, Frequenz und Funkzelle. Je nach Modell fehlen noch das 5G-Band bei 5G NSA oder die Signalwerte. Fehlt etwas, hilft „Verbindung › Diagnose“ (enthält weder Orte noch Funkzellen oder Telefonnummern).

## Datenschutz

Alles bleibt auf dem iPhone. Aus Protokollzeilen wird nur der Teil mit Zellen und Empfang gelesen. Achtung bei der CSV-Datei: Funkzellen und Orte verraten, wo du warst.

## Installieren

Die IPA ist nicht signiert. Sie lässt sich mit SideStore, AltStore, LiveContainer oder Sideloadly installieren. Die neueste Version, die alle Tests bestanden hat, liegt unter [Releases](https://github.com/timd823/mobilfunk/releases).

## Aufbau

- `Packages/FunkCore`: Meldungen lesen, Zustand, Statistik (läuft auch unter Linux: `swift test`)
- `Funkblick`: App, `FunkblickWidget`: Kopplungscode in der Dynamic Island
- `native/rs_log.rs`: liest das Protokoll, als Ergänzung zu idevice
- `scripts/test-simulator.sh`: Bedientest im Simulator mit Bildern

## Danke an

- [idevice](https://github.com/jkcoxson/idevice) für die Verbindung zum iPhone
- [CellGuard](https://cellguard.seemoo.de) (SEEMOO, TU Darmstadt) für das Wissen, wo und in welchem Format iOS die Modem-Meldungen ablegt
- [libqmi](https://gitlab.freedesktop.org/mobile-broadband/libqmi) für die Beschreibung der QMI-Felder
