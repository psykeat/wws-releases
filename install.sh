#!/usr/bin/env bash
# WWS installieren, aktualisieren oder deinstallieren (Linux mit systemd, x86_64 oder aarch64):
#
#   curl -fsSL https://releases.kassier.eu/install.sh | sudo bash
#   curl -fsSL https://releases.kassier.eu/install.sh | sudo WWS_DEINSTALLIEREN=1 bash     (oder: sudo wws-deinstallieren)
#
# Erster Lauf, geführt: prüft den Rechner (systemd, glibc, Speicher, Platte, Ports, Uhr, Verbindung zur Bezugsquelle),
# fragt nur, wie WWS erreichbar sein soll (eigene Domain mit Caddy, Cloudflare-Tunnel oder Probebetrieb auf diesem
# Rechner) und prüft jede Eingabe (ungültig: Erklärung und neue Frage, höchstens dreimal). Erst nach der Zusammenfassung
# „Folgendes wird eingerichtet … Fortfahren?“ ändert es etwas; Strg+C davor lässt alles, wie es war. Dann legt es
# Dienstbenutzer, /srv/wws/<instanz>, Umgebung (mit neuem ERP_SECRET_KEY) und systemd-Dienst an, richtet Caddy oder den
# Tunnel ein, startet WWS hinter 127.0.0.1:<port>, prüft sich selbst (Dienst, /health lokal und über die Adresse,
# Zertifikat, Tunnel) und gibt einen Einrichtungslink aus (`erp setup link`). Administrator, Firma, Dateiablage,
# Sicherung und Updates richtet der Assistent im Browser ein. Neuer Link: `sudo wws-einrichtung`.
#
# Jeder weitere Lauf erkennt die Instanz, bietet an, den Zugang zu behalten oder zu ändern, und aktualisiert auf die
# angegebene oder neueste Version des Kanals (ADR-086 §3): Vorabprüfung `erp update plan` (Dauer, Platz für die
# Sicherungen je Mandant), Dienst stoppen, umschalten, starten. Mandanten migrieren danach im Hintergrund; gewartet
# wird ohne feste Frist, solange der Dienst läuft und `/ready` oder die Dateien Fortschritt zeigen. Startet die neue
# Version nicht, geht der Dienst auf die vorherige zurück, wenn `erp update rollback` es erlaubt (verträgliche
# Migrationen oder Sicherung ohne Schreibvorgang seither). Die Umgebung und die Daten bleiben unverändert. Ein
# abgebrochener Lauf mit neuem Zugang wird beim nächsten Lauf mit derselben Wahl fortgesetzt (install.wahl ohne
# install.fertig).
#
# Protokoll ohne Geheimnisse: /var/log/wws-install.log (Einrichtungslink, Passwort und Token nur im Terminal).
# Rückfall auf die vorherige Version von Hand: WWS_ROLLBACK=1 (zeigt je Mandant, was geschieht, und führt es aus).
#
# Einstellungen als Umgebung (unbeaufsichtigt, `sudo -E bash install.sh`) oder Abfrage über das Terminal:
#   WWS_ZUGANG       Wie WWS erreichbar ist (erster Lauf; später nur, wenn gesetzt: wechselt Zugang und Adresse)
#                    domain  eigene Domain, das Skript installiert Caddy (Zertifikat von Let's Encrypt)
#                    tunnel  Cloudflare-Tunnel mit WWS_TUNNEL_TOKEN
#                    lokal   Probebetrieb unter http://localhost:<port>, ohne Zertifikat
#                    proxy   eigener Reverse Proxy mit TLS vor 127.0.0.1:<port>, das Skript richtet nichts ein
#                    Ohne WWS_ZUGANG: mit WWS_TUNNEL_TOKEN tunnel, mit WWS_URL http://localhost… lokal, mit anderer
#                    WWS_URL proxy (Verhalten bis 2026.12.1), sonst Abfrage.
#   WWS_URL          Adresse, z. B. wws.firma.de oder https://wws.firma.de (domain, tunnel, proxy)
#   WWS_TUNNEL_TOKEN Token eines Cloudflare-Tunnels im Konto des Kunden (tunnel; jeder Lauf): installiert cloudflared
#                    aus der Paketquelle von Cloudflare (Debian/Ubuntu) als Dienst und prüft die Verbindung.
#                    Hostname und Ziel http://127.0.0.1:<port> stehen im Cloudflare-Dashboard.
#   WWS_DNS_PRUEFUNG aus: nicht prüfen, ob die Domain auf diesen Rechner zeigt (domain)
#   WWS_JA=1         ohne Rückfrage fortfahren (die Zusammenfassung wird trotzdem ausgegeben)
#   WWS_S3_ENDPOINT, WWS_S3_BUCKET, WWS_S3_REGION, WWS_S3_ACCESS_KEY_ID, WWS_S3_SECRET_ACCESS_KEY
#                    optional (erster Lauf): Dateiablage in einem S3-kompatiblen Speicher, steht dann fest in der
#                    Umgebung. Sonst wählt der Einrichtungsassistent die Ablage (auf dem Server oder S3).
#   WWS_ADMIN_EMAIL  nur für Versionen ohne Einrichtungsassistent (bis 2026.12.1): erster Administrator
#   WWS_LICENSE_FILE Lizenzdatei (optional, jeder Lauf): wird geprüft und nach <daten>/lizenz.json übernommen
#   WWS_VERSION      Version, Vorgabe: neueste des Kanals
#   WWS_KANAL        stabil (Vorgabe) oder frueh; bleibt in /srv/wws/<instanz>/update.conf (ADR-086 §11)
#   WWS_UPDATE_TIMER on|off: Update im Wartungsfenster (wws-update-timer@<instanz>.timer), Vorgabe aus; bleibt gespeichert
#   WWS_UPDATE_FENSTER Uhrzeit des Wartungsfensters, Vorgabe 03:30
#   WWS_DEPLOY_STALL Sekunden ohne Fortschritt, nach denen das Warten endet (Vorgabe 1800); der Dienst läuft weiter
#   WWS_FORCE=1      Update trotz beanstandeter Vorabprüfung (nur mit Nachtsicherung)
#   WWS_INSTANCE     Instanzname, Vorgabe: prod
#   WWS_PORT         lokaler Port, Vorgabe: 8080 (nur erster Lauf; danach gilt ERP_BIND aus der Umgebung)
#   WWS_RELEASES     Adressen des Versionsverzeichnisses, Leerzeichen getrennt, der Reihe nach versucht (Vorgabe:
#                    https://releases.kassier.eu https://psykeat.github.io/wws-releases); weitere Spiegel nennt das signierte index.json (ADR-086 §15, §18)
#   WWS_ARCHIVE      lokales Release-Archiv statt Download (Rechner ohne Internet); daneben SHA256SUMS,
#                    SHA256SUMS.sig, release-schluessel.pem und release-schluessel.pem.sig
#   WWS_WURZEL_PEM   anderer Wurzelschlüssel (PEM-Datei) für eigene oder Probe-Verzeichnisse
#   WWS_AUSLOESER    Auslöser fürs Update-Protokoll in master.db (gesetzt vom Helfer des Webclients
#                    `webclient:<E-Mail>`; sonst `timer` bzw. `install.sh`)
#   WWS_INSTALL_LOG  Protokolldatei, Vorgabe /var/log/wws-install.log
#
# Deinstallieren (WWS_DEINSTALLIEREN=1 oder Argument --deinstallieren): zeigt Instanzen, Dienste, Caddy-Seite und
# Tunnel, entfernt Dienste und Units der Instanz; Daten bleiben, außer sie werden nach Hinweis auf die
# Aufbewahrungsfristen, nach einer Abschlusssicherung und mit dem eingetippten Instanznamen gelöscht. Gemeinsame Teile
# (Units, /usr/local/lib/wws, journald-Konfiguration) erst, wenn keine Instanz mehr läuft, Benutzer wws erst, wenn
# keine Daten mehr da sind; Caddy-Seite und Tunnel nur, wenn install.sh sie angelegt hat; Pakete nur auf Nachfrage.
#   WWS_DATEN_LOESCHEN=<instanz>  Daten unbeaufsichtigt löschen (ersetzt das Eintippen des Namens)
#   WWS_ABSCHLUSS    datei (Vorgabe: Archiv unter /var/backups/wws) | sicherung (eingerichtete wws-backup) | vorhanden
#   WWS_PAKETE_ENTFERNEN  Pakete, die unbeaufsichtigt mit entfernt werden (z. B. "caddy cloudflared")
#
# Geführtes Update im Webclient (ADR-086 §12): install.sh richtet wws-update@<instanz>.path ein. Der Server schreibt
# nur den Auftrag data/update/auftrag.json; wws-update@.service (root, /usr/local/lib/wws/wws-update.sh) führt ihn
# mit diesem Skript aus.
#
# Die Bausteine ohne Seiteneffekte prüft deploy/tests/install-funktionen.sh (lädt dieses Skript mit
# WWS_INSTALL_NUR_FUNKTIONEN=1 und kehrt vor dem ersten Eingriff zurück).
# shellcheck disable=SC1111,SC2016,SC2329 # deutsche Anführungszeichen; Umgebung im Kindprozess; Prüfer und Traps indirekt gerufen
set -euo pipefail

SKRIPT_QUELLE=https://releases.kassier.eu/install.sh
LOGDATEI="${WWS_INSTALL_LOG:-/var/log/wws-install.log}"

# --- Ausgabe und Rückfragen ----------------------------------------------------------------------------------------
if [ -t 1 ]; then
  FETT=$'\033[1m' GRUEN=$'\033[32m' ROT=$'\033[31m' GELB=$'\033[33m' AUS=$'\033[0m'
else
  FETT="" GRUEN="" ROT="" GELB="" AUS=""
fi
SCHRITT=0
SCHRITTE=0
SCHRITT_TITEL=""
PROTOKOLL=""
schritt() {
  SCHRITT=$((SCHRITT + 1))
  SCHRITT_TITEL="$*"
  printf '\n%s[%s/%s] %s%s\n' "$FETT" "$SCHRITT" "$SCHRITTE" "$*" "$AUS"
}
ok() { printf '  %s✓%s %s\n' "$GRUEN" "$AUS" "$*"; }
say() { printf '  %s\n' "$*"; }
hinweis() { # hinweis "Was" ["Abhilfe" …]; leere Zeilen entfallen
  printf '  %s!%s %s\n' "$GELB" "$AUS" "$1"
  shift
  local z
  for z in "$@"; do [ -n "$z" ] && printf '    %s\n' "$z"; done
  return 0
}
fehler() { # fehler "Was" ["Abhilfe" …], ohne Abbruch
  printf '  %s✗ %s%s\n' "$ROT" "$1" "$AUS" >&2
  shift
  local z
  for z in "$@"; do [ -n "$z" ] && printf '    %s\n' "$z" >&2; done
  return 0
}
die() {
  fehler "$@"
  [ -n "$PROTOKOLL" ] && printf '    Protokoll: %s\n' "$LOGDATEI" >&2
  exit 1
}
# terminal: Rückfragen möglich (nicht im Timer, nicht im Helfer des Webclients, nicht ohne Terminal)
terminal() { [ -z "${WWS_AUTO:-}" ] && [ -z "${WWS_AUSLOESER:-}" ] && { : < /dev/tty; } 2>/dev/null; }
# frage VAR "Frage" prüfer "Erklärung" [vorgabe] [geheim]: Der Prüfer gibt den normierten Wert aus oder scheitert;
# ungültig → Erklärung und neue Frage, höchstens dreimal. Ein vorgegebener Wert (Umgebung) zählt als erster Versuch.
frage() {
  local _f_var="$1" _f_prompt="$2" _f_pruef="$3" _f_erkl="$4" _f_def="${5:-}" _f_geheim="${6:-}" _f_val="${!1:-}" _f_norm _f
  for _f in 1 2 3; do
    if [ -z "$_f_val" ]; then
      terminal || die "$_f_var fehlt (kein Terminal für die Abfrage)" "Unbeaufsichtigt: $_f_var=… vor dem Aufruf setzen"
      if [ -n "$_f_geheim" ]; then
        read -r -s -p "  $_f_prompt: " _f_val < /dev/tty || die "Keine Eingabe"
        printf '\n'
      else
        read -r -p "  $_f_prompt${_f_def:+ [$_f_def]}: " _f_val < /dev/tty || die "Keine Eingabe"
      fi
      _f_val="${_f_val:-$_f_def}"
    fi
    if [ -n "$_f_val" ] && _f_norm="$("$_f_pruef" "$_f_val")"; then
      printf -v "$_f_var" '%s' "$_f_norm"
      return 0
    fi
    if [ -n "$_f_geheim" ]; then fehler "Eingabe ungültig" "$_f_erkl"; else fehler "„$_f_val“ ist ungültig" "$_f_erkl"; fi
    terminal || exit 1
    _f_val=""
  done
  die "Dreimal ungültig; abgebrochen"
}
# ja "Frage" [J|N]: Rückfrage mit Vorgabe (ohne Terminal gilt die Vorgabe)
ja() {
  local _j="" _j_vorgabe="${2:-N}"
  if terminal; then
    if [ "$_j_vorgabe" = J ]; then read -r -p "  $1 [J/n]: " _j < /dev/tty || _j=n; else read -r -p "  $1 [j/N]: " _j < /dev/tty || _j=n; fi
  fi
  _j="${_j:-$_j_vorgabe}"
  case "$_j" in j | J | ja | Ja | y | Y) return 0 ;; *) return 1 ;; esac
}
# auswahl VAR "Frage" anzahl [vorgabe]: Ziffer 1…anzahl, höchstens dreimal
auswahl() {
  local _a_var="$1" _a_prompt="$2" _a_n="$3" _a_def="${4:-}" _a_w _a
  terminal || die "Auswahl „$_a_prompt“ braucht ein Terminal"
  for _a in 1 2 3; do
    read -r -p "  $_a_prompt${_a_def:+ [$_a_def]}: " _a_w < /dev/tty || die "Keine Auswahl"
    _a_w="${_a_w:-$_a_def}"
    case "$_a_w" in [1-9]) if [ "$_a_w" -le "$_a_n" ]; then printf -v "$_a_var" '%s' "$_a_w"; return 0; fi ;; esac
    say "Bitte eine Zahl von 1 bis $_a_n eingeben."
  done
  die "Keine gültige Auswahl; abgebrochen"
}

# --- Bausteine ohne Seiteneffekte (getestet) -----------------------------------------------------------------------
# version_ge <ist> <mindestens>: Haupt- und Nebennummer vergleichen (glibc 2.35, OpenSSL 3.0)
version_ge() {
  local a1 a2 b1 b2
  IFS=. read -r a1 a2 _ <<<"$1.0"
  IFS=. read -r b1 b2 _ <<<"$2.0"
  case "$a1.$a2.$b1.$b2" in *[!0-9.]* | .* | *..*) return 1 ;; esac
  [ "$a1" -gt "$b1" ] || { [ "$a1" -eq "$b1" ] && [ "$a2" -ge "$b2" ]; }
}
# ist_wsl [datei]: Windows-Subsystem für Linux (Kernelkennung enthält „microsoft“)
ist_wsl() { grep -qi microsoft "${1:-/proc/version}" 2>/dev/null; }
# domain_gueltig <name>: Rechnername mit mindestens einem Punkt und Buchstaben-Endung, nur Kleinbuchstaben
domain_gueltig() {
  local re='^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+([a-z]{2,63}|xn--[a-z0-9-]{1,59})$'
  [ "${#1}" -le 253 ] && [[ "$1" =~ $re ]]
}
# adresse <zugang> <eingabe> [port]: normierte öffentliche Adresse ausgeben; Rückgabe 1 bei ungültiger Eingabe
adresse() {
  local z="$1" a="${2:-}" port="${3:-8080}" host
  a="${a%/}"
  case "$z" in
    lokal) printf 'http://localhost:%s\n' "$port" ;;
    proxy)
      case "$a" in
        https://?* | http://localhost | http://localhost:[0-9]* | http://127.0.0.1 | http://127.0.0.1:[0-9]*) printf '%s\n' "$a" ;;
        *) return 1 ;;
      esac
      ;;
    domain | tunnel)
      host="$(printf '%s' "${a#https://}" | tr '[:upper:]' '[:lower:]')"
      domain_gueltig "$host" || return 1
      printf 'https://%s\n' "$host"
      ;;
    *) return 1 ;;
  esac
}
pruef_domain() { adresse domain "$1"; }
pruef_proxy() { adresse proxy "$1"; }
pruef_email() { case "$1" in *" "* | *@*@* | @* | *@) return 1 ;; *@*.*) printf '%s\n' "$1" ;; *) return 1 ;; esac; }
pruef_text() { [ -n "$1" ] && printf '%s\n' "$1"; }
# host_aus <adresse>: Rechnername ohne Schema, Port und Pfad
host_aus() { local h="${1#*://}"; h="${h%%/*}"; printf '%s\n' "${h%%:*}"; }
# prozess_aus_ss <zeile aus `ss -ltnpH`>: Programmname des lauschenden Prozesses, „?“ ohne Angabe
prozess_aus_ss() {
  local p
  p="$(printf '%s' "$1" | sed -n 's/.*users:(("\([^"]*\)".*/\1/p')"
  printf '%s\n' "${p:-?}"
}
# dns_passt "<adressen der domain>" "<adressen dieses rechners>": alle Einträge zeigen hierher (Let's Encrypt
# fragt auch einen falschen AAAA-Eintrag ab)
dns_passt() {
  local a eigene
  eigene=" $(printf '%s' "$2" | tr '\n' ' ') "
  [ -n "$(printf '%s' "$1" | tr -d ' \n')" ] || return 1
  for a in $1; do
    case "$eigene" in *" $a "*) ;; *) return 1 ;; esac
  done
  return 0
}
# dns_abhilfe <host> "<adressen der domain>" <ipv4> <ipv6>: welche Einträge fehlen oder falsch sind
dns_abhilfe() {
  local host="$1" dns v4="$3" v6="$4" a
  dns=" $(printf '%s' "$2" | tr '\n' ' ') "
  if [ -n "$v4" ]; then
    case "$dns" in *" $v4 "*) ;; *) printf 'A-Eintrag anlegen:     %s → %s\n' "$host" "$v4" ;; esac
  fi
  if [ -n "$v6" ]; then
    case "$dns" in *" $v6 "*) ;; *) printf 'AAAA-Eintrag anlegen:  %s → %s (oder keinen AAAA-Eintrag)\n' "$host" "$v6" ;; esac
  fi
  for a in $dns; do
    [ "$a" = "$v4" ] || [ "$a" = "$v6" ] || printf 'Eintrag entfernen:     %s → %s (anderer Rechner)\n' "$host" "$a"
  done
}
# einrichtung_abgeschlossen <json von `erp setup status`>
einrichtung_abgeschlossen() { printf '%s' "$1" | tr -d ' \n\t\r' | grep -q '"abgeschlossen":true'; }
# einrichtung_link <ausgabe von `erp setup link`>: die Zeile mit der Einrichtungsadresse
einrichtung_link() { printf '%s\n' "$1" | grep -E '^https?://[^ ]+/einrichtung#[^ ]+$' | tail -n 1; }
# tunnel_token <eingabe>: Token aus dem kopierten Befehl des Dashboards („… service install eyJ…“); muss sich zu
# JSON mit Konto (a), Tunnel (t) und Geheimnis (s) entschlüsseln lassen
tunnel_token() {
  local t="${1##* }" j pad
  case "$t" in eyJ?*) ;; *) return 1 ;; esac
  pad="$(printf '%*s' $(( (4 - ${#t} % 4) % 4 )) '' | tr ' ' '=')"
  j="$(printf '%s%s' "$t" "$pad" | tr '_-' '/+' | base64 -d 2>/dev/null | tr -d ' \n')" || return 1
  case "$j" in *'"a":"'*) ;; *) return 1 ;; esac
  case "$j" in *'"t":"'*) ;; *) return 1 ;; esac
  case "$j" in *'"s":"'*) printf '%s\n' "$t" ;; *) return 1 ;; esac
}
# tunnel_ursache <http-code> <host> <port>: verständliche Ursache, wenn die Adresse über den Tunnel nicht antwortet
tunnel_ursache() {
  case "$1" in
    000) printf '%s\n' "$2 ist nicht auflösbar oder nicht erreichbar." \
      "Im Cloudflare-Dashboard beim Tunnel unter „Public Hostname“ (bzw. „Published application routes“)" \
      "$2 anlegen: Dienst HTTP, URL 127.0.0.1:$3. Den DNS-Eintrag legt Cloudflare dabei selbst an." ;;
    530 | 1033) printf '%s\n' "Cloudflare kennt $2, findet aber keinen verbundenen Tunnel dafür." \
      "Der Hostname gehört zu einem anderen Tunnel, oder dieser Tunnel ist nicht verbunden (Token prüfen)." ;;
    502 | 503 | 504) printf '%s\n' "Der Tunnel ist verbunden, erreicht WWS aber nicht." \
      "Im Dashboard muss $2 auf den Dienst HTTP mit URL 127.0.0.1:$3 zeigen (nicht https, richtiger Port)." ;;
    403) printf '%s\n' "Cloudflare Access schützt $2. Für die Anmeldung im Browser gewollt;" \
      "Shops und Apps, die WWS direkt ansprechen, brauchen dann ein Service-Token." ;;
    404) printf '%s\n' "$2 antwortet, aber nicht mit WWS. Im Dashboard den Pfad leer lassen und auf 127.0.0.1:$3 zeigen." ;;
    *) printf '%s\n' "$2 antwortet mit HTTP $1. Einstellung des Hostnamens im Cloudflare-Dashboard prüfen." ;;
  esac
}
# wsl_systemd_einschalten [datei]: [boot] systemd=true in /etc/wsl.conf, ohne andere Einträge zu ändern
wsl_systemd_einschalten() {
  local f="${1:-/etc/wsl.conf}" neu
  neu="$(mktemp)"
  if grep -qE '^[[:space:]]*systemd[[:space:]]*=' "$f" 2>/dev/null; then
    awk '/^[[:space:]]*systemd[[:space:]]*=/ { print "systemd=true"; next } { print }' "$f" > "$neu"
  elif grep -qE '^[[:space:]]*\[boot\]' "$f" 2>/dev/null; then
    awk '{ print } /^[[:space:]]*\[boot\]/ { print "systemd=true" }' "$f" > "$neu"
  else
    { [ -s "$f" ] && cat "$f" && printf '\n'; printf '[boot]\nsystemd=true\n'; } > "$neu"
  fi
  cat "$neu" > "$f"
  rm -f "$neu"
}
# env_setzen <datei> <schlüssel> <wert>: Zeile ersetzen oder anhängen (Rechte der Datei bleiben)
env_setzen() {
  local neu
  neu="$(mktemp)"
  if grep -q "^$2=" "$1"; then
    awk -v k="$2" -v v="$3" 'index($0, k "=") == 1 { print k "=" v; next } { print }' "$1" > "$neu"
  else
    { cat "$1"; printf '%s=%s\n' "$2" "$3"; } > "$neu"
  fi
  cat "$neu" > "$1"
  rm -f "$neu"
}
# wahl_lesen <datei> <schlüssel>: gespeicherte Wahl (install.wahl)
wahl_lesen() { sed -n "s/^$2=//p" "$1" 2>/dev/null | tail -n 1; }

# Caddy (Weg „eigene Domain“): eine Datei je Instanz unter /etc/caddy/wws/, die Caddyfile bindet sie ein
CADDY_MARKE="# WWS: von install.sh verwaltet"
# Fingerabdruck des Signierschlüssels der Paketquelle von Caddy (dl.cloudsmith.io/public/caddy/stable/gpg.key)
CADDY_SCHLUESSEL=65760C51EDEA2017CEA2CA15155B6D79CA56EA34
# Vorgabe des Caddy-Pakets, falls install.sh die Caddyfile zurückgeben muss und keine Sicherung hat
CADDY_VORGABE=':80 {
	root * /usr/share/caddy
	file_server
}'
# caddy_site <instanz> <host> <port> <umleitung 1|0>: Seite für WWS
caddy_site() {
  local site="$2"
  [ "$4" = 0 ] && site="https://$2"
  printf '%s, Instanz %s; wird von install.sh mit WWS_ZUGANG=domain neu geschrieben\n' "$CADDY_MARKE" "$1"
  printf '%s {\n\tencode zstd gzip\n\treverse_proxy 127.0.0.1:%s\n}\n' "$site" "$3"
}
# caddy_haupt <umleitung 1|0>: Caddyfile, die die Seiten aus /etc/caddy/wws/ einbindet
caddy_haupt() {
  printf '%s\n# Eigene Seiten darunter ergänzen; WWS-Seiten liegen in /etc/caddy/wws/.\n' "$CADDY_MARKE"
  if [ "$1" = 0 ]; then
    printf '{\n\t# Port 80 gehört einem anderen Programm: keine Umleitung von http://, Zertifikat über TLS-ALPN auf 443\n'
    printf '\tauto_https disable_redirects\n}\n'
  fi
  printf 'import /etc/caddy/wws/*.caddyfile\n'
}
# caddy_eigen <caddyfile>: fehlt, ist die Vorgabe des Pakets oder gehört install.sh → darf ersetzt werden
caddy_eigen() { [ ! -s "$1" ] || grep -qF "$CADDY_MARKE" "$1" || grep -q 'root \* /usr/share/caddy' "$1"; }
# caddy_import_entfernen <caddyfile>: die von install.sh angehängten Zeilen aus einer fremden Caddyfile nehmen
caddy_import_entfernen() {
  local neu
  neu="$(mktemp)"
  awk -v m="$CADDY_MARKE" '$0 == m || $0 == "import /etc/caddy/wws/*.caddyfile" { next } { print }' "$1" > "$neu"
  cat "$neu" > "$1"
  rm -f "$neu"
}

# Kleine Befehle für root in /usr/local/bin
einrichtung_befehl() {
  cat <<'SKRIPT'
#!/usr/bin/env bash
# Neuen Einrichtungslink für WWS erzeugen (ersetzt den vorherigen, gültig 24 Stunden), angelegt von install.sh.
#   sudo wws-einrichtung [instanz]
# Läuft der Dienst, erzeugt er den Link über seinen Ops-Port; sonst öffnet erp master.db selbst.
set -euo pipefail
INSTANCE="${1:-${WWS_INSTANCE:-prod}}"
case "$INSTANCE" in *[!a-z0-9-]* | "") echo "Instanz: nur a-z, 0-9 und -" >&2; exit 2 ;; esac
ROOT="/srv/wws/$INSTANCE"
[ "$(id -u)" = 0 ] || { echo "Bitte mit sudo aufrufen: sudo wws-einrichtung" >&2; exit 1; }
[ -x "$ROOT/current/erp" ] && [ -f "$ROOT/env" ] || { echo "Keine WWS-Instanz unter $ROOT" >&2; exit 1; }
if ! grep -aq 'erp setup link' "$ROOT/current/erp"; then
  echo "Diese WWS-Version hat noch keinen Einrichtungsassistenten. Aktualisieren:" >&2
  echo "  curl -fsSL https://releases.kassier.eu/install.sh | sudo bash" >&2
  exit 1
fi
RC=0
OUT="$(cd "$ROOT" && runuser -u wws -- bash -c 'set -a; . "$1"; set +a; RUST_LOG=error exec "$2" setup link' \
  _ "$ROOT/env" "$ROOT/current/erp")" || RC=$?
URL="$(printf '%s\n' "$OUT" | grep -E '^https?://[^ ]+/einrichtung#[^ ]+$' | tail -n 1 || true)"
if [ "$RC" = 3 ]; then
  echo "Die Einrichtung ist abgeschlossen. Anmelden unter $(sed -n 's/^ERP_PUBLIC_URL=//p' "$ROOT/env" | tail -n 1)"
  exit 0
fi
[ "$RC" = 0 ] && [ -n "$URL" ] || { printf '%s\n' "$OUT" >&2; echo "Einrichtungslink nicht erzeugt" >&2; exit 1; }
printf '\n  Im Browser öffnen und WWS einrichten:\n\n      %s\n\n' "$URL"
printf '  Der Link gilt 24 Stunden und ersetzt den vorherigen.\n\n'
SKRIPT
}
deinstallieren_befehl() {
  cat <<'SKRIPT'
#!/bin/sh
# WWS geführt deinstallieren (Daten bleiben, außer Sie löschen sie ausdrücklich), angelegt von install.sh.
#   sudo wws-deinstallieren
[ "$(id -u)" = 0 ] || { echo "Bitte mit sudo aufrufen: sudo wws-deinstallieren" >&2; exit 1; }
if [ -x /usr/local/lib/wws/install.sh ] && grep -q -- '--deinstallieren' /usr/local/lib/wws/install.sh; then
  exec /usr/local/lib/wws/install.sh --deinstallieren "$@"
fi
curl -fsSL https://releases.kassier.eu/install.sh | WWS_DEINSTALLIEREN=1 bash -s -- --deinstallieren "$@"
SKRIPT
}

if [ "${WWS_INSTALL_NUR_FUNKTIONEN:-}" = 1 ]; then
  # shellcheck disable=SC2317 # bei `bash install.sh` endet das Skript hier über exit
  return 0 2>/dev/null || exit 0
fi

# --- Einstellungen -------------------------------------------------------------------------------------------------
[ "${1:-}" = --deinstallieren ] && WWS_DEINSTALLIEREN=1
RELEASES="${WWS_RELEASES:-https://releases.kassier.eu https://psykeat.github.io/wws-releases}"
# Öffentlicher Wurzelschlüssel des Versionsverzeichnisses (wie release::WURZEL_SCHLUESSEL); er signiert den
# Release-Schlüssel, der index.json und SHA256SUMS signiert.
WURZEL_PEM="-----BEGIN PUBLIC KEY-----
MCowBQYDK2VwAyEAgXRP+HieFAq/AQjCm6S5VGraAOLObjbEpfoUHabq4m8=
-----END PUBLIC KEY-----"
INSTANCE="${WWS_INSTANCE:-prod}"
PORT="${WWS_PORT:-8080}"
ROOT="/srv/wws/$INSTANCE"
STALL="${WWS_DEPLOY_STALL:-1800}"
MARKEN=/var/lib/wws # was install.sh selbst angelegt hat: pakete (je Zeile ein Paket), tunnel (Instanz)
# Gespeicherte Update-Einstellungen der Instanz (Kanal, Timer); Umgebung überschreibt
if [ -f "$ROOT/update.conf" ]; then
  SAVED_KANAL="$(sed -n 's/^KANAL=//p' "$ROOT/update.conf" | tail -n 1)"
  SAVED_TIMER="$(sed -n 's/^TIMER=//p' "$ROOT/update.conf" | tail -n 1)"
  SAVED_FENSTER="$(sed -n 's/^FENSTER=//p' "$ROOT/update.conf" | tail -n 1)"
fi
KANAL="${WWS_KANAL:-${SAVED_KANAL:-stabil}}"
TIMER="${WWS_UPDATE_TIMER:-${SAVED_TIMER:-off}}"
FENSTER="${WWS_UPDATE_FENSTER:-${SAVED_FENSTER:-03:30}}"
case "$KANAL" in stabil | frueh) ;; *) die "WWS_KANAL: stabil oder frueh" ;; esac
case "$TIMER" in on | off) ;; *) die "WWS_UPDATE_TIMER: on oder off" ;; esac
case "$FENSTER" in [0-2][0-9]:[0-5][0-9]) ;; *) die "WWS_UPDATE_FENSTER: HH:MM" ;; esac
case "$INSTANCE" in *[!a-z0-9-]* | "") die "WWS_INSTANCE: nur a-z, 0-9 und -" ;; esac
case "$PORT" in *[!0-9]* | "") die "WWS_PORT: nur Ziffern" ;; esac

[ "$(id -u)" = 0 ] || die "Bitte als root ausführen" "curl -fsSL $SKRIPT_QUELLE | sudo bash"
[ "$(uname -s)" = Linux ] || die "Nur Linux wird unterstützt" "Ubuntu 22.04 oder Debian 12 und neuer; unter Windows in WSL mit Ubuntu"

# --- Protokoll, Abbruch, Aufräumen ---------------------------------------------------------------------------------
# Alles, was im Terminal erscheint, auch ins Protokoll (ohne Farben); Geheimnisse gehen nur an fd 3 (Terminal).
install -d -m 755 "$(dirname "$LOGDATEI")"
touch "$LOGDATEI"
chmod 600 "$LOGDATEI"
printf '\n===== %s  install.sh%s, Instanz %s\n' "$(date '+%F %T %z')" "${WWS_DEINSTALLIEREN:+ --deinstallieren}" "$INSTANCE" >> "$LOGDATEI"
exec 3>&1
exec > >(tee /dev/fd/3 | sed -u "s/$(printf '\033')\[[0-9;]*m//g" >> "$LOGDATEI") 2>&1
TEE_PID=$!
PROTOKOLL=1
nur_terminal() { cat >&3; printf '  [%s nur im Terminal, nicht protokolliert]\n' "$1" >> "$LOGDATEI"; }
WORK="$(mktemp -d)"
BESTAETIGT=""
DIENST_GESTOPPT=""
aufraeumen() {
  rm -rf "$WORK"
  exec 1>&3 2>&3
  wait "$TEE_PID" 2>/dev/null || true
}
abbruch() {
  trap - INT TERM
  printf '\n'
  if [ -z "$BESTAETIGT" ]; then
    fehler "Abgebrochen; nichts geändert"
  else
    if [ -n "$DIENST_GESTOPPT" ] && [ -x "$ROOT/current/erp" ]; then start_service 2>/dev/null && say "Dienst wws@$INSTANCE wieder gestartet"; fi
    fehler "Abgebrochen in Schritt „$SCHRITT_TITEL“" \
      "Erneut ausführen, das Skript setzt mit derselben Wahl fort: curl -fsSL $SKRIPT_QUELLE | sudo bash" \
      "Protokoll: $LOGDATEI"
  fi
  exit 130
}
trap aufraeumen EXIT
trap abbruch INT TERM
trap 'fehler "Unerwarteter Fehler in Zeile $LINENO (Exit $?)" "Protokoll: $LOGDATEI" "Erneut ausführen setzt fort; sonst den Support mit dem Protokoll verständigen"' ERR

# Befehl von erp als Dienstbenutzer mit der Umgebung der Instanz (Geheimnisse nicht auf der Kommandozeile)
erp_as_wws() { # erp_as_wws <binary> <argumente…>
  local bin="$1"; shift
  (cd "$ROOT" && runuser -u wws -- bash -c 'set -a; . "$1"; set +a; bin="$2"; shift 2; exec "$bin" "$@"' \
    _ "$ROOT/env" "$bin" "$@")
}
# Socket-Aktivierung nur mit einem erp, das den Socket von systemd übernimmt (ältere Fassungen binden selbst)
socket_capable() { grep -aq LISTEN_FDS "$1/erp"; }
# Einrichtungsassistent im Browser (`erp setup link|status`, ab der Version nach 2026.12.1). Ältere Fassungen
# starten bei unbekanntem Befehl den Server, darum nicht aufrufen, sondern am Text der Aufrufhilfe erkennen.
einrichtung_moeglich() { grep -aq 'erp setup link' "$1/erp"; }
use_socket() { # use_socket <release>
  if [ -f /etc/systemd/system/wws@.socket ] && socket_capable "$1"; then
    install -d "/etc/systemd/system/wws@$INSTANCE.socket.d"
    printf '[Socket]\nListenStream=%s\n' "$BIND" > "/etc/systemd/system/wws@$INSTANCE.socket.d/listen.conf"
    systemctl daemon-reload
    systemctl enable --quiet "wws@$INSTANCE.socket"
    SOCKET=1
  else
    systemctl disable --now --quiet "wws@$INSTANCE.socket" 2>/dev/null || true
    SOCKET=""
  fi
}
stop_service() {
  systemctl stop "wws@$INSTANCE.socket" "wws@$INSTANCE" 2>/dev/null || systemctl stop "wws@$INSTANCE" 2>/dev/null || true
  DIENST_GESTOPPT=1
}
start_service() {
  [ -n "${SOCKET:-}" ] && systemctl start "wws@$INSTANCE.socket"
  systemctl restart "wws@$INSTANCE"
  DIENST_GESTOPPT=""
}
# Pakete über apt; einmal pro Lauf die Paketlisten auffrischen
APT_FRISCH=""
apt_installieren() { # apt_installieren <paket…>
  command -v apt-get >/dev/null || return 1
  [ -n "$APT_FRISCH" ] || { apt-get update -qq >/dev/null 2>&1 || true; APT_FRISCH=1; }
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq -o Dpkg::Options::=--force-confold "$@" >/dev/null 2>&1
}
paket_merken() { install -d -m 755 "$MARKEN"; grep -qx "$1" "$MARKEN/pakete" 2>/dev/null || printf '%s\n' "$1" >> "$MARKEN/pakete"; }
paket_da() { dpkg -s "$1" >/dev/null 2>&1; }
# aktive Instanzen (mit Umgebung, nicht deinstalliert)
instanzen() {
  local d
  for d in /srv/wws/*/; do
    [ -f "$d/env" ] && [ ! -f "$d/DEINSTALLIERT" ] && basename "$d"
  done
  return 0
}
# vorhandener_zugang: gespeicherte Wahl, sonst aus dem System ableiten
vorhandener_zugang() {
  local z url
  z="$(wahl_lesen "$ROOT/install.wahl" ZUGANG)"
  [ -n "$z" ] && { printf '%s\n' "$z"; return 0; }
  url="$(sed -n 's/^ERP_PUBLIC_URL=//p' "$ROOT/env" 2>/dev/null | tail -n 1)"
  case "$url" in
    http://localhost* | http://127.0.0.1*) echo lokal ;;
    *) if [ -f "/etc/caddy/wws/$INSTANCE.caddyfile" ]; then echo domain
       elif [ "$(cat "$MARKEN/tunnel" 2>/dev/null)" = "$INSTANCE" ]; then echo tunnel
       else echo proxy; fi ;;
  esac
}
zugang_text() {
  case "$1" in
    domain) echo "eigene Domain mit Caddy" ;;
    tunnel) echo "Cloudflare-Tunnel" ;;
    lokal) echo "Probebetrieb auf diesem Rechner" ;;
    proxy) echo "eigener Reverse Proxy" ;;
    *) echo "unbekannt" ;;
  esac
}

# --- Deinstallieren --------------------------------------------------------------------------------------------------
# Wiederholbar: Jeder Teil prüft, ob es ihn noch gibt. Daten bleiben, außer sie werden ausdrücklich gelöscht.
units_der_instanz() { # units_der_instanz <instanz>: vorhandene Units (aktiviert oder laufend)
  local i="$1" u f
  for u in "wws@$i.socket" "wws@$i.service" "wws-update@$i.path" "wws-update-timer@$i.timer"; do
    if systemctl is-enabled --quiet "$u" 2>/dev/null || systemctl is-active --quiet "$u" 2>/dev/null; then echo "$u"; fi
  done
  for f in /etc/systemd/system/wws-bridge*@.service; do
    [ -f "$f" ] || continue
    u="$(basename "$f" .service)$i.service"
    if systemctl is-enabled --quiet "$u" 2>/dev/null || systemctl is-active --quiet "$u" 2>/dev/null; then echo "$u"; fi
  done
  return 0
}
ABSCHLUSS_DATEI=""
abschluss_datei() { # abschluss_datei <instanz> <zielordner>: Archiv der Instanz (ohne Programmstände) samt Bridge-Umgebung
  local i="$1" ziel="$2" datei bedarf frei teile
  datei="$ziel/wws-$i-$(date -u +%Y%m%dT%H%M%SZ).tar.gz"
  install -d -m 700 "$ziel" || { fehler "Ordner $ziel nicht anlegbar"; return 1; }
  bedarf="$(du -sk --exclude=releases "/srv/wws/$i" 2>/dev/null | awk '{ print $1 }')"
  frei="$(df -Pk "$ziel" | awk 'NR == 2 { print $4 }')"
  if [ "${bedarf:-0}" -gt "${frei:-0}" ]; then
    fehler "Zu wenig Platz in $ziel: nötig $(( ${bedarf:-0} / 1024 )) MB, frei $(( ${frei:-0} / 1024 )) MB"
    return 1
  fi
  teile=("$i")
  [ -f "/srv/wws/bridges/$i.env" ] && teile+=("bridges/$i.env")
  say "Schreibe Abschlusssicherung nach $datei …"
  if ! (umask 077 && tar -C /srv/wws -czf "$datei" --exclude="$i/releases" "${teile[@]}"); then
    rm -f "$datei"
    fehler "Abschlusssicherung fehlgeschlagen"
    return 1
  fi
  tar -tzf "$datei" >/dev/null 2>&1 || { fehler "Abschlusssicherung nicht lesbar"; return 1; }
  ABSCHLUSS_DATEI="$datei"
  ok "Abschlusssicherung $datei ($(du -h "$datei" | cut -f1)), nur für root lesbar"
}
deinstallation() {
  local alle=() i u daten=behalten abschluss="" pakete="" rest="" nachher_leer z
  SCHRITTE=4
  schritt "Bestand aufnehmen"
  for i in /srv/wws/*/; do [ -f "$i/env" ] && alle+=("$(basename "$i")"); done
  if [ "${#alle[@]}" = 0 ]; then
    say "Keine WWS-Instanz unter /srv/wws gefunden; entfernt werden nur Reste."
    INSTANCE=""
  else
    for i in "${alle[@]}"; do
      z="Instanz $i: /srv/wws/$i, Version $(basename "$(readlink "/srv/wws/$i/current" 2>/dev/null || echo ?)")"
      z="$z, Daten $(du -sh "/srv/wws/$i/data" 2>/dev/null | cut -f1 || echo 0)"
      if [ -f "/srv/wws/$i/DEINSTALLIERT" ]; then z="$z (deinstalliert, Daten behalten)"
      elif systemctl is-active --quiet "wws@$i" 2>/dev/null; then z="$z, Dienst läuft"; fi
      say "$z"
    done
    if [ -n "${WWS_INSTANCE:-}" ]; then
      INSTANCE="$WWS_INSTANCE"
    elif [ "${#alle[@]}" = 1 ]; then
      INSTANCE="${alle[0]}"
    else
      INSTANCE=""
      pruef_instanz() { local x; for x in "${alle[@]}"; do [ "$x" = "$1" ] && { printf '%s\n' "$1"; return 0; }; done; return 1; }
      frage INSTANCE "Welche Instanz deinstallieren (${alle[*]})" pruef_instanz "Einen der genannten Namen eingeben"
    fi
    [ -d "/srv/wws/$INSTANCE" ] || die "Keine Instanz $INSTANCE unter /srv/wws"
  fi
  ROOT="/srv/wws/$INSTANCE"
  if [ -n "$INSTANCE" ]; then
    say ""
    say "Zur Instanz $INSTANCE gehören:"
    for u in $(units_der_instanz "$INSTANCE"); do say "  Dienst $u"; done
    if [ -f "/etc/caddy/wws/$INSTANCE.caddyfile" ] && grep -qF "$CADDY_MARKE" "/etc/caddy/wws/$INSTANCE.caddyfile"; then
      say "  Caddy-Seite /etc/caddy/wws/$INSTANCE.caddyfile (von install.sh)"
    fi
    if [ "$(cat "$MARKEN/tunnel" 2>/dev/null || true)" = "$INSTANCE" ]; then say "  Cloudflare-Tunnel (von install.sh eingerichtet)"
    elif [ -f /etc/systemd/system/cloudflared.service ]; then say "  Cloudflare-Tunnel vorhanden, nicht von install.sh für $INSTANCE: bleibt"; fi
    [ -f "/srv/wws/bridges/$INSTANCE.env" ] && say "  Bridge-Umgebung /srv/wws/bridges/$INSTANCE.env"
    say "  Daten und Umgebung unter $ROOT ($(du -sh "$ROOT" 2>/dev/null | cut -f1))"
  fi
  for i in $(instanzen); do [ "$i" = "$INSTANCE" ] || rest="$rest $i"; done
  [ -n "$rest" ] && say "Weitere Instanzen bleiben:$rest"

  schritt "Auswahl"
  if [ -n "$INSTANCE" ]; then
    if [ -n "${WWS_DATEN_LOESCHEN:-}" ]; then
      [ "$WWS_DATEN_LOESCHEN" = "$INSTANCE" ] || die "WWS_DATEN_LOESCHEN nennt nicht die Instanz $INSTANCE; nichts geändert"
      daten=loeschen
    elif terminal; then
      cat <<EOF
  Was soll mit den Daten von $INSTANCE geschehen?

    1  Behalten (Vorgabe): Programm und Dienste werden entfernt, Daten und Umgebung bleiben unter $ROOT.
       Eine erneute Installation mit demselben Instanznamen übernimmt sie.
    2  Löschen: Datenbanken, Umgebung (mit ERP_SECRET_KEY) und Sicherungskopien dieser Instanz.

EOF
      auswahl z "Auswahl" 2 1
      [ "$z" = 2 ] && daten=loeschen
    fi
    if [ "$daten" = loeschen ]; then
      cat <<EOF

  ${FETT}Aufbewahrungsfristen beachten.${AUS} Bücher, Belege und Rechnungen sind aufzubewahren, in Österreich 7 Jahre
  (BAO § 132), in Deutschland 8 bzw. 10 Jahre (AO § 147, GoBD), in der Schweiz 10 Jahre (OR Art. 958f), jeweils ab
  Ende des Jahres. Ob die Daten gelöscht werden dürfen, entscheiden Sie; WWS löscht nichts von sich aus.
  Für die Datenrückgabe je Mandant gibt es zusätzlich: erp tenant data-return --tenant <id> --file <archiv.zip>

EOF
      abschluss="${WWS_ABSCHLUSS:-}"
      if [ -z "$abschluss" ] && terminal; then
        say "Vor dem Löschen eine Abschlusssicherung:"
        say "  1  Als Datei unter /var/backups/wws (Vorgabe; danach auf einen externen Datenträger kopieren)"
        if systemctl cat wws-backup.service >/dev/null 2>&1; then
          say "  2  Über die eingerichtete Sicherung (wws-backup) an deren Ziel"
        else
          say "  2  (keine eingerichtete Sicherung gefunden)"
        fi
        say "  3  Ich habe bereits eine aktuelle Sicherung bzw. einen Export"
        auswahl z "Auswahl" 3 1
        case "$z" in 1) abschluss=datei ;; 2) abschluss=sicherung ;; 3) abschluss=vorhanden ;; esac
      fi
      abschluss="${abschluss:-datei}"
      case "$abschluss" in
        datei) ;;
        sicherung) systemctl cat wws-backup.service >/dev/null 2>&1 || die "Keine eingerichtete Sicherung (wws-backup.service); nichts geändert" "Abschlusssicherung als Datei wählen" ;;
        vorhanden) ja "Wirklich ohne neue Abschlusssicherung löschen?" N || [ "${WWS_ABSCHLUSS:-}" = vorhanden ] || die "Abgebrochen; nichts geändert" ;;
        *) die "WWS_ABSCHLUSS: datei, sicherung oder vorhanden" ;;
      esac
      if [ -z "${WWS_DATEN_LOESCHEN:-}" ]; then
        pruef_name() { [ "$1" = "$INSTANCE" ] && printf '%s\n' "$1"; }
        # shellcheck disable=SC2034 # frage setzt den Wert
        LOESCH_NAME=""
        frage LOESCH_NAME "Zum Löschen den Instanznamen „$INSTANCE“ eintippen" pruef_name \
          "Genau „$INSTANCE“ eintippen; Strg+C bricht ab, ohne etwas zu ändern"
      fi
    fi
  fi
  # Pakete, die install.sh installiert hat, nur auf Nachfrage und nur, wenn keine Instanz übrig bleibt
  if [ -z "$rest" ] && [ -s "$MARKEN/pakete" ]; then
    while read -r z; do
      paket_da "$z" || continue
      if [ "$z" = caddy ] && [ -f /etc/caddy/Caddyfile ] && ! caddy_eigen /etc/caddy/Caddyfile; then
        hinweis "Caddy bleibt: /etc/caddy/Caddyfile enthält weitere Seiten"
        continue
      fi
      case " ${WWS_PAKETE_ENTFERNEN:-} " in *" $z "*) pakete="$pakete $z"; continue ;; esac
      if terminal && ja "Paket $z (von install.sh installiert) ebenfalls entfernen?" N; then pakete="$pakete $z"; fi
    done < "$MARKEN/pakete"
  fi
  printf '\n  %sFolgendes wird entfernt:%s\n' "$FETT" "$AUS"
  if [ -n "$INSTANCE" ]; then
    say "• Dienste und Units der Instanz $INSTANCE"
    [ -f "/etc/caddy/wws/$INSTANCE.caddyfile" ] && say "• Caddy-Seite der Instanz"
    [ "$(cat "$MARKEN/tunnel" 2>/dev/null || true)" = "$INSTANCE" ] && say "• Cloudflare-Tunnel (cloudflared service uninstall)"
    if [ "$daten" = loeschen ]; then
      say "• ${FETT}Daten und Umgebung unter $ROOT${AUS}, vorher Abschlusssicherung ($abschluss)"
    else
      say "• Daten bleiben unter $ROOT"
    fi
  fi
  [ -z "$rest" ] && say "• Gemeinsame Teile: Vorlagen der Dienste, /usr/local/lib/wws, wws-einrichtung, wws-deinstallieren"
  [ -n "$pakete" ] && say "• Pakete:$pakete"
  say "Protokoll: $LOGDATEI"
  if terminal && [ -z "${WWS_JA:-}" ]; then
    ja "Fortfahren?" N || { say "Abgebrochen; nichts geändert"; exit 0; }
  elif [ -z "${WWS_JA:-}" ]; then
    die "Ohne Terminal nur mit WWS_JA=1; nichts geändert"
  fi
  BESTAETIGT=1

  schritt "Entfernen"
  if [ -n "$INSTANCE" ]; then
    if [ "$daten" = loeschen ] && [ "$abschluss" = sicherung ]; then
      # Die Sicherung lässt den Server die Kopie schreiben (Turso sperrt die Dateien), darum vor dem Stoppen
      say "Abschlusssicherung über wws-backup …"
      systemctl start --wait wws-backup.service || die "Abschlusssicherung fehlgeschlagen; nichts gelöscht" "Protokoll: journalctl -u wws-backup -n 50"
      ok "Abschlusssicherung über wws-backup abgeschlossen"
    fi
    stop_service
    if [ "$daten" = loeschen ] && [ "$abschluss" = datei ]; then
      if ! abschluss_datei "$INSTANCE" /var/backups/wws; then
        if terminal; then
          ZIELORDNER=""
          pruef_ordner() { case "$1" in /*) printf '%s\n' "${1%/}" ;; *) return 1 ;; esac; }
          frage ZIELORDNER "Anderer Ordner für die Abschlusssicherung (z. B. /mnt/usb)" pruef_ordner "Absoluten Pfad angeben"
          abschluss_datei "$INSTANCE" "$ZIELORDNER" || { start_service || true; die "Keine Abschlusssicherung; nichts gelöscht, Dienst läuft wieder"; }
        else
          start_service || true
          die "Keine Abschlusssicherung; nichts gelöscht, Dienst läuft wieder"
        fi
      fi
    fi
    for u in $(units_der_instanz "$INSTANCE"); do systemctl disable --now --quiet "$u" 2>/dev/null || true; done
    systemctl stop "wws-update-geplant-$INSTANCE.timer" 2>/dev/null || true
    rm -rf "/etc/systemd/system/wws@$INSTANCE.socket.d" "/etc/systemd/system/wws-update-timer@$INSTANCE.timer.d"
    ok "Dienste der Instanz $INSTANCE entfernt"
    if [ -f "/etc/caddy/wws/$INSTANCE.caddyfile" ] && grep -qF "$CADDY_MARKE" "/etc/caddy/wws/$INSTANCE.caddyfile"; then
      rm -f "/etc/caddy/wws/$INSTANCE.caddyfile"
      if [ -z "$(ls -A /etc/caddy/wws 2>/dev/null)" ]; then
        rmdir /etc/caddy/wws 2>/dev/null || true
        if [ -f /etc/caddy/Caddyfile ] && grep -qF "$CADDY_MARKE" /etc/caddy/Caddyfile; then
          if head -n 1 /etc/caddy/Caddyfile | grep -qxF "$CADDY_MARKE"; then
            if [ -f /etc/caddy/Caddyfile.vor-wws ]; then mv /etc/caddy/Caddyfile.vor-wws /etc/caddy/Caddyfile
            else printf '%s\n' "$CADDY_VORGABE" > /etc/caddy/Caddyfile; fi
          else
            caddy_import_entfernen /etc/caddy/Caddyfile
          fi
        fi
      fi
      if systemctl is-active --quiet caddy 2>/dev/null; then
        systemctl reload caddy 2>/dev/null || hinweis "Caddy nicht neu geladen" "Prüfen: caddy validate --config /etc/caddy/Caddyfile"
      fi
      ok "Caddy-Seite entfernt"
    fi
    if [ "$(cat "$MARKEN/tunnel" 2>/dev/null || true)" = "$INSTANCE" ]; then
      if command -v cloudflared >/dev/null; then cloudflared service uninstall >/dev/null 2>&1 || true; fi
      rm -f "$MARKEN/tunnel"
      ok "Cloudflare-Tunnel entfernt (der Tunnel selbst bleibt im Cloudflare-Konto)"
    fi
    if [ "$daten" = loeschen ]; then
      rm -rf "${ROOT:?}" "/srv/wws/bridges/$INSTANCE.env" "/var/lib/wws-update/$INSTANCE"
      ok "Daten und Umgebung von $INSTANCE gelöscht"
    elif [ -d "$ROOT" ]; then
      printf 'Deinstalliert am %s mit install.sh; Daten behalten. Wieder installieren:\n  curl -fsSL %s | sudo WWS_INSTANCE=%s bash\n' \
        "$(date '+%F %T')" "$SKRIPT_QUELLE" "$INSTANCE" > "$ROOT/DEINSTALLIERT"
      ok "Daten bleiben unter $ROOT"
    fi
  fi
  rest=""
  for i in $(instanzen); do rest="$rest $i"; done
  if [ -z "$rest" ]; then
    rm -f /etc/systemd/system/wws@.service /etc/systemd/system/wws@.socket /etc/systemd/system/wws-update-timer@.timer \
      /etc/systemd/system/wws-update-timer@.service /etc/systemd/system/wws-update@.path /etc/systemd/system/wws-update@.service \
      /etc/systemd/system/wws-bridge*@.service /etc/systemd/journald.conf.d/wws.conf \
      /usr/local/bin/wws-einrichtung /usr/local/bin/wws-deinstallieren
    rm -rf /usr/local/lib/wws /var/lib/wws-update
    systemctl restart systemd-journald 2>/dev/null || true
    ok "Gemeinsame Teile entfernt"
    for z in $pakete; do
      DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq "$z" >/dev/null 2>&1 || hinweis "Paket $z nicht entfernt" "sudo apt-get purge $z"
      case "$z" in
        caddy) rm -f /etc/apt/sources.list.d/caddy-stable.list /usr/share/keyrings/caddy-stable-archive-keyring.gpg ;;
        cloudflared) rm -f /etc/apt/sources.list.d/cloudflared.list /usr/share/keyrings/cloudflare-main.gpg ;;
      esac
      if [ -f "$MARKEN/pakete" ]; then { grep -vx "$z" "$MARKEN/pakete" || true; } > "$WORK/pakete"; cat "$WORK/pakete" > "$MARKEN/pakete"; fi
      ok "Paket $z entfernt"
    done
    # Benutzer wws nur, wenn keine Daten mehr da sind (sonst gehörten sie nach einer neuen Installation einem anderen Konto)
    nachher_leer=1
    for i in /srv/wws/*/; do [ -f "$i/env" ] && nachher_leer=""; done
    if [ -n "$nachher_leer" ]; then
      rm -rf /srv/wws/bridges
      rmdir /srv/wws 2>/dev/null || true
      if id wws >/dev/null 2>&1; then userdel wws 2>/dev/null || true; ok "Benutzer wws entfernt"; fi
      [ -s "$MARKEN/pakete" ] || rm -rf "$MARKEN"
    else
      say "Benutzer wws bleibt, ihm gehören die behaltenen Daten unter /srv/wws."
    fi
  fi
  systemctl daemon-reload 2>/dev/null || true

  schritt "Fertig"
  [ -n "$INSTANCE" ] && ok "WWS-Instanz $INSTANCE deinstalliert"
  [ -n "$ABSCHLUSS_DATEI" ] && say "Abschlusssicherung: $ABSCHLUSS_DATEI (enthält ERP_SECRET_KEY; sicher aufbewahren)"
  if [ "$daten" = behalten ] && [ -n "$INSTANCE" ]; then
    say "Daten: $ROOT (wieder installieren: curl -fsSL $SKRIPT_QUELLE | sudo WWS_INSTANCE=$INSTANCE bash)"
  fi
  [ -n "$rest" ] && say "Weiter installiert:$rest"
  say "Protokoll: $LOGDATEI"
  exit 0
}
if [ -n "${WWS_DEINSTALLIEREN:-}" ]; then
  deinstallation
fi

# --- Rückfall von Hand (WWS_ROLLBACK=1, ADR-086 §9) ------------------------------------------------------------------
if [ "${WWS_ROLLBACK:-}" = 1 ]; then
  CURRENT="$(readlink "$ROOT/current" || true)"
  [ -n "$CURRENT" ] && [ -f "$ROOT/env" ] || die "keine installierte Instanz $INSTANCE"
  BIND="$(sed -n 's/^ERP_BIND=//p' "$ROOT/env" | tail -n 1)"
  BESTAETIGT=1
  stop_service
  OUT="$(erp_as_wws "$CURRENT/erp" update rollback)" || { printf '%s\n' "$OUT"; start_service; die "Rückfall nicht möglich"; }
  printf '%s\n' "$OUT"
  TARGET="$(printf '%s\n' "$OUT" | sed -n 's/^ZIEL=//p' | tail -n 1)"
  [ -n "$TARGET" ] && [ -x "$ROOT/releases/$TARGET/erp" ] || { start_service; die "vorherige Version '$TARGET' liegt nicht unter $ROOT/releases"; }
  erp_as_wws "$CURRENT/erp" update rollback --ausfuehren >/dev/null || { start_service; die "Rückfall fehlgeschlagen"; }
  ln -sfn "$ROOT/releases/$TARGET" "$ROOT/current"
  use_socket "$ROOT/releases/$TARGET"
  install -d -o wws -g wws -m 700 "$ROOT/data/update"
  printf 'rueckfall\n' > "$ROOT/data/update/ausloeser" && chown wws:wws "$ROOT/data/update/ausloeser"
  start_service
  ok "Zurück auf $TARGET"
  exit 0
fi

# --- Erster Lauf, Fortsetzen oder Wiederholung ---------------------------------------------------------------------
FIRST=""
[ -f "$ROOT/env" ] || FIRST=1
ZUGANG_NEU=""
FORTSETZEN=""
[ -n "$FIRST" ] && ZUGANG_NEU=1
[ -n "${WWS_ZUGANG:-}" ] && ZUGANG_NEU=1
ALTER_ZUGANG=""
[ -z "$FIRST" ] && ALTER_ZUGANG="$(vorhandener_zugang)"
if [ -z "$FIRST" ] && [ -z "${WWS_ZUGANG:-}" ]; then
  if [ -f "$ROOT/install.wahl" ] && [ ! -f "$ROOT/install.fertig" ]; then
    # Abgebrochener Lauf: mit derselben Wahl fortsetzen
    WWS_ZUGANG="$(wahl_lesen "$ROOT/install.wahl" ZUGANG)"
    WWS_URL="${WWS_URL:-$(wahl_lesen "$ROOT/install.wahl" URL)}"
    ZUGANG_NEU=1
    FORTSETZEN=1
    say "Der letzte Lauf wurde nicht abgeschlossen; setze mit „$(zugang_text "$WWS_ZUGANG")“ fort."
  elif terminal; then
    cat <<EOF

  WWS ist hier schon eingerichtet (Instanz $INSTANCE):
    Version   $(basename "$(readlink "$ROOT/current" 2>/dev/null || echo ?)")
    Adresse   $(sed -n 's/^ERP_PUBLIC_URL=//p' "$ROOT/env" | tail -n 1)
    Zugang    $(zugang_text "$ALTER_ZUGANG")$([ -f "$ROOT/DEINSTALLIERT" ] && printf ' (deinstalliert, Daten behalten)')

    1  Behalten und auf die neueste Version aktualisieren (Vorgabe)
    2  Zugang ändern (Domain, Tunnel oder Probebetrieb) und aktualisieren

EOF
    auswahl W "Auswahl" 2 1
    [ "$W" = 2 ] && ZUGANG_NEU=1
  fi
fi
SCHRITTE=5
if [ -n "$ZUGANG_NEU" ]; then SCHRITTE=7; elif [ -n "${WWS_TUNNEL_TOKEN:-}" ]; then SCHRITTE=6; fi

# --- Rechner prüfen (ändert nichts) ----------------------------------------------------------------------------------
schritt "Rechner prüfen"
case "$(uname -m)" in
  x86_64 | amd64) ARCH=x86_64 ;;
  aarch64 | arm64) ARCH=aarch64 ;;
  *) die "Prozessor $(uname -m) wird nicht unterstützt" "WWS läuft auf x86_64 (Intel, AMD) und aarch64 (ARM)" ;;
esac
GLIBC="$(getconf GNU_LIBC_VERSION 2>/dev/null | awk '{ print $2 }' || true)"
[ -n "$GLIBC" ] || die "Keine glibc gefunden (z. B. Alpine mit musl)" "Ubuntu 22.04 oder Debian 12 und neuer verwenden"
version_ge "$GLIBC" 2.35 || die "glibc $GLIBC ist zu alt, nötig ist 2.35" "Ubuntu 22.04 oder Debian 12 und neuer verwenden"
ok "Linux $ARCH, glibc $GLIBC"
if [ -d /run/systemd/system ] && command -v systemctl >/dev/null; then
  ok "systemd läuft"
elif ist_wsl; then
  fehler "In WSL ist systemd ausgeschaltet"
  if terminal && ja "systemd jetzt in /etc/wsl.conf einschalten?" J; then
    wsl_systemd_einschalten /etc/wsl.conf
    die "systemd in /etc/wsl.conf eingeschaltet; wirkt nach einem Neustart von WSL" \
      "1. In Windows die PowerShell öffnen und ausführen: wsl --shutdown" \
      "2. Ubuntu neu öffnen und diesen Befehl erneut ausführen"
  fi
  die "Ohne systemd geht es nicht" "In /etc/wsl.conf eintragen: [boot] und darunter systemd=true; dann in Windows: wsl --shutdown"
else
  die "systemd läuft nicht" "WWS braucht systemd als Dienstverwaltung (Ubuntu, Debian); in Containern ohne systemd geht es nicht"
fi
FEHLT=""
for c in curl tar xz sha256sum openssl runuser sed awk; do command -v "$c" >/dev/null || FEHLT="$FEHLT $c"; done
[ -z "$FEHLT" ] || die "Es fehlen Programme:$FEHLT" "sudo apt-get install -y curl tar xz-utils openssl coreutils util-linux"
OPENSSL="$(openssl version | awk '{ print $2 }')"
version_ge "$OPENSSL" 3.0 || die "OpenSSL $OPENSSL ist zu alt, nötig ist 3" "Ubuntu 22.04 oder Debian 12 und neuer verwenden"
MEM_MB="$(awk '/^MemTotal:/ { print int($2 / 1024) }' /proc/meminfo 2>/dev/null || echo 0)"
if [ "${MEM_MB:-0}" -ge 3500 ]; then
  ok "Arbeitsspeicher $(( (MEM_MB + 512) / 1024 )) GB"
else
  hinweis "Arbeitsspeicher ${MEM_MB} MB; empfohlen sind 4 GB" "WWS läuft auch mit weniger, große Importe und Sicherungen dauern dann länger"
fi
FREI_MB="$({ df -Pk /srv/wws 2>/dev/null || df -Pk /srv 2>/dev/null || df -Pk /; } | awk 'NR == 2 { print int($4 / 1024) }')"
if [ "${FREI_MB:-0}" -lt 1024 ]; then
  die "Nur ${FREI_MB} MB frei für /srv/wws, nötig ist mindestens 1 GB" "Platz schaffen (z. B. sudo apt-get clean, alte Protokolle) oder die Platte vergrößern"
elif [ "$FREI_MB" -lt 10240 ]; then
  hinweis "$(( FREI_MB / 1024 )) GB frei für /srv/wws" "Für Daten, Sicherungen und fünf Programmstände sind 10 GB und mehr sinnvoll"
else
  ok "$(( FREI_MB / 1024 )) GB frei für /srv/wws"
fi
if [ -n "$FIRST" ] && command -v ss >/dev/null; then
  for p in "$PORT" "$((PORT + 1))"; do
    Z="$(ss -ltnpH "( sport = :$p )" 2>/dev/null | head -n 1 || true)"
    [ -z "$Z" ] || die "Port $p ist belegt von: $(prozess_aus_ss "$Z")" \
      "WWS braucht zwei freie lokale Ports (Dienst und Metriken). Anderen Port wählen, z. B.:" \
      "curl -fsSL $SKRIPT_QUELLE | sudo WWS_PORT=8090 bash"
  done
  ok "Port $PORT und $((PORT + 1)) frei"
fi
QUELLE_DATUM=""
if [ -z "${WWS_ARCHIVE:-}" ]; then
  QUELLE=""
  for q in $RELEASES; do
    if KOPF="$(curl -fsSI -m 15 "${q%/}/latest" 2>/dev/null)"; then
      QUELLE="$q"
      QUELLE_DATUM="$(printf '%s\n' "$KOPF" | tr -d '\r' | sed -n 's/^[Dd]ate: //p' | head -n 1)"
      break
    fi
  done
  [ -n "$QUELLE" ] || die "Keine Verbindung zu den Bezugsquellen ($RELEASES)" \
    "Internet und Namensauflösung prüfen: curl -I https://releases.kassier.eu/latest" \
    "Hinter einem Proxy: curl -fsSL $SKRIPT_QUELLE | sudo https_proxy=http://proxy:3128 bash" \
    "VPN oder Firewall: Zugriff auf releases.kassier.eu und psykeat.github.io (Spiegel) erlauben" \
    "Ohne Internet: Archiv mitbringen und WWS_ARCHIVE setzen (Handbuch „Installation“)"
  ok "Bezugsquelle erreichbar: $(host_aus "$QUELLE")"
fi
NTP="$(timedatectl show -p NTPSynchronized --value 2>/dev/null || true)"
ABWEICHUNG=""
if [ -n "$QUELLE_DATUM" ] && T="$(date -u -d "$QUELLE_DATUM" +%s 2>/dev/null)"; then
  ABWEICHUNG=$(( $(date -u +%s) - T )); ABWEICHUNG="${ABWEICHUNG#-}"
fi
if [ -n "$ABWEICHUNG" ] && [ "$ABWEICHUNG" -gt 120 ]; then
  hinweis "Die Uhr geht um $(( ABWEICHUNG / 60 )) Minuten falsch" \
    "Signaturprüfung, Zertifikate und Bestätigungscodes (2FA) brauchen die richtige Zeit:" \
    "sudo timedatectl set-ntp true$(ist_wsl && printf '; in WSL hilft oft: wsl --shutdown in Windows')"
elif [ "$NTP" = yes ]; then
  ok "Uhrzeit synchron"
else
  hinweis "Zeitabgleich (NTP) nicht aktiv" "Einschalten: sudo timedatectl set-ntp true"
fi

# --- Zugang wählen (ändert nichts) -----------------------------------------------------------------------------------
CADDY_UMLEITUNG=1
ports_pruefen() { # ports_pruefen <host>: wer hält 80 und 443? 443 fremd → Abbruch, 80 fremd → ohne Umleitung
  local host="$1" h80="" h443="" z
  if command -v ss >/dev/null; then
    z="$(ss -ltnpH '( sport = :443 )' 2>/dev/null | head -n 1 || true)"; [ -z "$z" ] || h443="$(prozess_aus_ss "$z")"
    z="$(ss -ltnpH '( sport = :80 )' 2>/dev/null | head -n 1 || true)"; [ -z "$z" ] || h80="$(prozess_aus_ss "$z")"
  fi
  case "$h443" in
    "" | caddy) ;;
    *) die "Port 443 ist belegt von: $h443; nichts geändert" \
      "1. Den anderen Webserver beenden: sudo systemctl disable --now $h443, dann diesen Befehl erneut ausführen" \
      "2. Oder ihn als Reverse Proxy vor WWS nutzen (Ziel http://127.0.0.1:$PORT):" \
      "   curl -fsSL $SKRIPT_QUELLE | sudo WWS_ZUGANG=proxy WWS_URL=https://$host bash" ;;
  esac
  CADDY_UMLEITUNG=1
  case "$h80" in
    "" | caddy) if [ -n "$h443$h80" ]; then ok "Port 80 und 443 gehören schon Caddy"; else ok "Port 80 und 443 frei"; fi ;;
    *)
      CADDY_UMLEITUNG=0
      hinweis "Port 80 ist belegt von: $h80" \
        "Caddy richtet keine Umleitung von http:// ein; das Zertifikat kommt über Port 443 (TLS-ALPN)." \
        "Die Adresse immer mit https:// aufrufen. Port 443 muss aus dem Internet erreichbar sein."
      ;;
  esac
  if ist_wsl; then
    hinweis "WSL teilt Ports mit Windows: Belegt dort ein Programm 80 oder 443 (IIS, Apache, Docker Desktop)," \
      "sieht dieses Skript es nicht, und Caddy startet nicht. In Windows prüfen: netstat -ano | findstr \":443 :80\""
  fi
  return 0
}
dns_pruefen() { # dns_pruefen <host>: 0 passt (oder nicht prüfbar), 1 passt nicht (Abhilfe ausgegeben)
  local host="$1" dns v4 v6 zeilen=() z
  if [ "${WWS_DNS_PRUEFUNG:-}" = aus ]; then hinweis "DNS-Prüfung ausgelassen (WWS_DNS_PRUEFUNG=aus)"; return 0; fi
  dns="$(getent ahosts "$host" 2>/dev/null | awk '{ print $1 }' | grep -v '^::ffff:' | sort -u | tr '\n' ' ' || true)"
  v4="$(curl -4 -fsS -m 5 https://one.one.one.one/cdn-cgi/trace 2>/dev/null | sed -n 's/^ip=//p' || true)"
  v6="$(curl -6 -fsS -m 5 https://one.one.one.one/cdn-cgi/trace 2>/dev/null | sed -n 's/^ip=//p' || true)"
  case "$v6" in *:*) ;; *) v6="" ;; esac
  if [ -z "$v4$v6" ]; then
    hinweis "Öffentliche Adresse dieses Rechners nicht ermittelbar; DNS nicht geprüft"
    return 0
  fi
  if dns_passt "$dns" "$v4 $v6"; then
    ok "$host zeigt auf diesen Rechner (${dns% })"
    return 0
  fi
  if [ -z "${dns// /}" ]; then fehler "$host ist im DNS nicht eingetragen"; else fehler "$host zeigt nicht (nur) auf diesen Rechner: ${dns% }"; fi
  while IFS= read -r z; do zeilen+=("$z"); done < <(dns_abhilfe "$host" "$dns" "$v4" "$v6")
  fehler "Beim DNS-Anbieter der Domain:" "${zeilen[@]}" \
    "Steht ein Router davor: Port 443$([ "$CADDY_UMLEITUNG" = 1 ] && printf ' und 80') an diesen Rechner weiterleiten." \
    "Ein neuer Eintrag braucht oft einige Minuten. Prüfung auslassen (z. B. internes DNS): WWS_DNS_PRUEFUNG=aus"
  return 1
}
domain_waehlen() { # Domain abfragen, Ports und DNS prüfen; bei falschem DNS: erneut prüfen, andere Domain, trotzdem
  local w _d
  for _d in 1 2 3; do
    frage WWS_URL "Domain (z. B. wws.firma.de)" pruef_domain "Nur den Namen eingeben, z. B. wws.firma.de (ohne Pfad und Port)"
    URL="$WWS_URL"
    ports_pruefen "$(host_aus "$URL")"
    dns_pruefen "$(host_aus "$URL")" && return 0
    terminal || die "DNS passt nicht (siehe oben); nichts geändert"
    while :; do
      say "1  Erneut prüfen (nach dem Eintrag)   2  Andere Domain   3  Trotzdem fortfahren"
      auswahl w "Auswahl" 3 1
      case "$w" in
        1) dns_pruefen "$(host_aus "$URL")" && return 0 ;;
        2) WWS_URL=""; break ;;
        3) hinweis "Weiter ohne passenden DNS-Eintrag; Caddy holt das Zertifikat, sobald er stimmt"; return 0 ;;
      esac
    done
  done
  die "Keine passende Domain; nichts geändert"
}
ZUGANG=""
URL=""
TUNNEL_BEHALTEN=""
if [ -n "$ZUGANG_NEU" ]; then
  schritt "Zugang wählen"
  ZUGANG="${WWS_ZUGANG:-}"
  if [ -z "$ZUGANG" ]; then
    if [ -n "${WWS_TUNNEL_TOKEN:-}" ]; then
      ZUGANG=tunnel
    elif [ -n "${WWS_URL:-}" ]; then
      case "$WWS_URL" in http://localhost* | http://127.0.0.1*) ZUGANG=lokal ;; *) ZUGANG=proxy ;; esac
    else
      terminal || die "WWS_ZUGANG fehlt (kein Terminal für die Abfrage)" \
        "Unbeaufsichtigt: WWS_ZUGANG=domain|tunnel|lokal und WWS_URL setzen (Handbuch „Installation“)"
      cat <<EOF
  Wie soll WWS erreichbar sein?

    1  Eigene Domain mit automatischem Zertifikat (für den Betrieb)
       Die Domain, z. B. wws.firma.de, zeigt auf diesen Rechner, Port 443 ist aus dem Internet erreichbar.
       Das Skript installiert Caddy, der das Zertifikat von Let's Encrypt holt und erneuert.
    2  Cloudflare-Tunnel (ohne offene Ports, z. B. Server im Büro hinter dem Router)
       Die Domain liegt bei Cloudflare; Sie brauchen das Token eines Tunnels aus dem Cloudflare-Dashboard.
    3  Nur auf diesem Rechner ausprobieren (Probebetrieb)
       http://localhost:$PORT ohne Zertifikat, aus dem Netz nicht erreichbar; später umstellbar.

EOF
      auswahl W "Auswahl" 3
      case "$W" in 1) ZUGANG=domain ;; 2) ZUGANG=tunnel ;; 3) ZUGANG=lokal ;; esac
    fi
  fi
  case "$ZUGANG" in
    domain)
      domain_waehlen
      ;;
    tunnel)
      frage WWS_URL "Adresse im Tunnel (z. B. wws.firma.de)" pruef_domain "Nur den Namen eingeben, z. B. wws.firma.de"
      URL="$WWS_URL"
      if [ -z "${WWS_TUNNEL_TOKEN:-}" ] && [ -f /etc/systemd/system/cloudflared.service ] && ja "Vorhandenen Cloudflare-Tunnel behalten?" J; then
        TUNNEL_BEHALTEN=1
      else
        frage WWS_TUNNEL_TOKEN "Token des Tunnels (Eingabe unsichtbar)" tunnel_token \
          "Im Cloudflare-Dashboard: Zero Trust → Networks → Tunnels → Tunnel anlegen → Connector installieren; den Befehl mit „service install eyJ…“ kopieren (das Token allein genügt auch)." \
          "" geheim
      fi
      ok "Zugang: $URL über Cloudflare-Tunnel"
      ;;
    lokal)
      URL="$(adresse lokal "" "$PORT")"
      ok "Zugang: Probebetrieb unter $URL (nur auf diesem Rechner)"
      if ist_wsl; then say "In WSL öffnet der Browser von Windows diese Adresse direkt."; fi
      ;;
    proxy)
      frage WWS_URL "Öffentliche Adresse (https://…)" pruef_proxy "Mit https:// beginnen, z. B. https://wws.firma.de"
      URL="$WWS_URL"
      ok "Zugang: $URL über eigenen Reverse Proxy auf 127.0.0.1:$PORT"
      ;;
    *) die "WWS_ZUGANG: domain, tunnel, lokal oder proxy" ;;
  esac
fi

# --- Zusammenfassung und Bestätigung (bis hierher ist nichts geändert) ----------------------------------------------
SICH_FEHLT=""
for c in rclone age python3; do command -v "$c" >/dev/null || SICH_FEHLT="$SICH_FEHLT $c"; done
printf '\n  %sFolgendes wird eingerichtet:%s\n' "$FETT" "$AUS"
if [ -n "$FIRST" ]; then
  say "• WWS ${WWS_VERSION:-(neueste Version, Kanal $KANAL)} unter $ROOT, Dienst wws@$INSTANCE auf 127.0.0.1:$PORT"
else
  say "• Update von $(basename "$(readlink "$ROOT/current" 2>/dev/null || echo ?)") auf ${WWS_VERSION:-die neueste Version (Kanal $KANAL)}; Daten und Umgebung bleiben"
fi
if [ -n "$ZUGANG_NEU" ]; then
  case "$ZUGANG" in
    domain) say "• Caddy für $URL (Paketquelle von Caddy, Zertifikat von Let's Encrypt$([ "$CADDY_UMLEITUNG" = 0 ] && printf ', ohne Umleitung von Port 80'))" ;;
    tunnel) if [ -n "$TUNNEL_BEHALTEN" ]; then say "• Vorhandener Cloudflare-Tunnel für $URL"; else say "• Cloudflare-Tunnel für $URL (cloudflared aus der Paketquelle von Cloudflare)"; fi ;;
    lokal) say "• Probebetrieb unter $URL, nur auf diesem Rechner" ;;
    proxy) say "• Adresse $URL hinter Ihrem Reverse Proxy (nichts weiter)" ;;
  esac
  ALT_URL="$(sed -n 's/^ERP_PUBLIC_URL=//p' "$ROOT/env" 2>/dev/null | tail -n 1)"
  [ -n "$ALT_URL" ] && [ "$ALT_URL" != "$URL" ] && say "• Adresse $ALT_URL → $URL (alle melden sich neu an)"
  [ "$ALTER_ZUGANG" = domain ] && [ "$ZUGANG" != domain ] && say "• Caddy-Seite der bisherigen Domain entfernen"
  [ "$ALTER_ZUGANG" = tunnel ] && [ "$ZUGANG" != tunnel ] && say "• Der bisherige Cloudflare-Tunnel läuft weiter (entfernen: sudo cloudflared service uninstall)"
fi
[ -n "${WWS_TUNNEL_TOKEN:-}" ] && [ -z "$ZUGANG_NEU" ] && say "• Cloudflare-Tunnel mit dem angegebenen Token"
[ -n "$SICH_FEHLT" ] && say "• Werkzeuge für Sicherungen:$SICH_FEHLT (apt)"
[ -n "$FIRST" ] && say "• Befehle sudo wws-einrichtung (neuer Einrichtungslink) und sudo wws-deinstallieren"
say "Protokoll: $LOGDATEI"
if terminal && [ -z "${WWS_JA:-}" ]; then
  ja "Fortfahren?" J || { say "Abgebrochen; nichts geändert"; exit 0; }
fi
BESTAETIGT=1
if [ -n "$ZUGANG_NEU" ]; then
  install -d -m 755 /srv/wws "$ROOT"
  rm -f "$ROOT/install.fertig"
  printf 'ZUGANG=%s\nURL=%s\n' "$ZUGANG" "$URL" > "$ROOT/install.wahl"
fi

# --- Release holen und prüfen ------------------------------------------------------------------------------------
# Vertrauen: Wurzelschlüssel → release-schluessel.pem → SHA256SUMS.sig (mit openssl, ohne erp) bzw. index.json
# (mit `erp release`, prüft zusätzlich Ablauf, laufende Nummer, Rückzug und min_von).
schritt "WWS laden und prüfen"
if [ -n "${WWS_WURZEL_PEM:-}" ]; then cp "$WWS_WURZEL_PEM" "$WORK/wurzel.pem"; else printf '%s\n' "$WURZEL_PEM" > "$WORK/wurzel.pem"; fi
grep -q 'BEGIN PUBLIC KEY' "$WORK/wurzel.pem" || die "kein Wurzelschlüssel für das Versionsverzeichnis (WWS_WURZEL_PEM)"
WWS_RELEASE_WURZEL="$(openssl pkey -pubin -in "$WORK/wurzel.pem" -outform DER | tail -c 32 | od -An -tx1 | tr -d ' \n')"
export WWS_RELEASE_WURZEL WWS_RELEASES="$RELEASES"
install -d -m 755 /srv/wws "$ROOT" "$ROOT/releases"
ZUSTAND="$ROOT/releases/verzeichnis-zustand.json"
signatur_ok() { # signatur_ok <schlüssel.pem> <datei> <datei.sig>
  openssl base64 -d -in "$3" -out "$WORK/sig.bin" 2>/dev/null &&
    openssl pkeyutl -verify -pubin -inkey "$1" -rawin -in "$2" -sigfile "$WORK/sig.bin" >/dev/null 2>&1
}
holen() { # holen <pfad> <ziel>: erste Adresse, dann die übrigen
  local q
  for q in $RELEASES; do curl -fsSL -o "$2" "${q%/}/$1" 2>/dev/null && return 0; done
  return 1
}
SIGNATUR=1 # Archiv gegen SHA256SUMS.sig prüfen (ohne erp)
VERZEICHNIS=0 # nach dem Entpacken mit dem neuen erp gegen index.json prüfen
if [ -n "${WWS_ARCHIVE:-}" ]; then
  ARCHIVE="$WWS_ARCHIVE"
  for f in SHA256SUMS SHA256SUMS.sig release-schluessel.pem release-schluessel.pem.sig; do
    [ -f "$(dirname "$ARCHIVE")/$f" ] || die "$f fehlt neben $ARCHIVE"
    cp "$(dirname "$ARCHIVE")/$f" "$WORK/$f"
  done
  [ -f "$ARCHIVE" ] || die "$ARCHIVE fehlt"
  VERSION="${WWS_VERSION:-$(basename "$ARCHIVE" | sed -E 's/^wws-(.+)-linux-.*$/\1/')}"
elif [ -x "$ROOT/current/erp" ] && grep -q 'erp release holen' "$ROOT/current/erp"; then
  # Update: das laufende erp holt über Verzeichnis und Spiegel und prüft alles
  say "Prüfe Versionsverzeichnis ($KANAL)"
  "$ROOT/current/erp" release holen --kanal "$KANAL" --arch "$ARCH" --ziel "$WORK" --zustand "$ZUSTAND" --daten "$ROOT/data" \
    --von "$(cat "$ROOT/current/VERSION" 2>/dev/null || echo 0)" ${WWS_VERSION:+--version "$WWS_VERSION"} \
    > "$WORK/holen.txt" || die "Release nicht ladbar"
  VERSION="$(sed -n 's/^VERSION=//p' "$WORK/holen.txt")"
  ARCHIVE="$(sed -n 's/^ARCHIVE=//p' "$WORK/holen.txt")"
  SIGNATUR=0
else
  # Erstinstallation: Version laut Verzeichnis-Hinweis, Archiv mit openssl prüfen, danach mit dem neuen erp
  if [ -z "${WWS_VERSION:-}" ]; then
    LATEST=latest; [ "$KANAL" = frueh ] && LATEST=latest-frueh
    holen "$LATEST" "$WORK/latest" || die "neueste Version unter $RELEASES nicht lesbar"
  fi
  VERSION="${WWS_VERSION:-$(tr -d '[:space:]' < "$WORK/latest")}"
  case "$VERSION" in *[!A-Za-z0-9._-]* | "") die "ungültige Version '$VERSION'" ;; esac
  NAME="wws-$VERSION-linux-$ARCH.tar.xz"
  say "Lade WWS $VERSION ($ARCH)"
  for f in "$NAME" SHA256SUMS SHA256SUMS.sig release-schluessel.pem release-schluessel.pem.sig; do
    holen "$VERSION/$f" "$WORK/$f" || die "$VERSION/$f unter $RELEASES nicht ladbar"
  done
  ARCHIVE="$WORK/$NAME"
  VERZEICHNIS=1
fi
case "$VERSION" in *[!A-Za-z0-9._-]* | "") die "ungültige Version '$VERSION'" ;; esac
# Update-Timer (ADR-086 §11): nur, wenn es etwas Neues gibt
if [ "${WWS_AUTO:-}" = 1 ] && [ "$(basename "$(readlink "$ROOT/current" || true)")" = "$VERSION" ]; then
  exit 0
fi
if [ "$SIGNATUR" = 1 ]; then
  signatur_ok "$WORK/wurzel.pem" "$WORK/release-schluessel.pem" "$WORK/release-schluessel.pem.sig" ||
    die "Release-Schlüssel nicht vom Wurzelschlüssel signiert"
  signatur_ok "$WORK/release-schluessel.pem" "$WORK/SHA256SUMS" "$WORK/SHA256SUMS.sig" || die "SHA256SUMS nicht signiert"
  EXPECTED="$(awk -v n="$(basename "$ARCHIVE")" '$2 == n || $2 == "*"n { print $1 }' "$WORK/SHA256SUMS")"
  [ -n "$EXPECTED" ] || die "$(basename "$ARCHIVE") steht nicht in SHA256SUMS"
  [ "$(sha256sum "$ARCHIVE" | cut -d' ' -f1)" = "$EXPECTED" ] || die "Prüfsumme stimmt nicht"
fi

# --- Benutzer, Verzeichnisse, Release ----------------------------------------------------------------------------
id wws >/dev/null 2>&1 || useradd --system --home-dir /srv/wws --shell /usr/sbin/nologin wws
install -d -m 755 /srv/wws "$ROOT" "$ROOT/releases"
install -d -o wws -g wws -m 700 "$ROOT/data"
RELEASE="$ROOT/releases/$VERSION"
rm -rf "$RELEASE.neu"
install -d -m 755 "$RELEASE.neu"
# Archive vom Mac bis 2026.12.1 tragen erweiterte Attribute (com.apple.provenance); GNU tar warnt sonst je Datei
tar --warning=no-unknown-keyword -xJf "$ARCHIVE" --no-same-owner -C "$RELEASE.neu"
[ -x "$RELEASE.neu/erp" ] || die "Archiv ohne erp"
if [ "$VERZEICHNIS" = 1 ]; then
  "$RELEASE.neu/erp" release pruefen --version "$VERSION" --archiv "$ARCHIVE" --zustand "$ZUSTAND" ||
    { rm -rf "$RELEASE.neu"; die "Version $VERSION nicht im gültigen Versionsverzeichnis"; }
fi
rm -rf "$RELEASE"
mv "$RELEASE.neu" "$RELEASE"
ok "WWS $VERSION geprüft (Signatur und Prüfsumme)"

schritt "Installieren"
install -m 644 "$RELEASE/deploy/wws@.service" /etc/systemd/system/wws@.service
for unit in "$RELEASE"/deploy/wws-bridge*@.service; do
  [ -f "$unit" ] && install -m 644 "$unit" /etc/systemd/system/
done
if [ -f "$RELEASE/deploy/journald-wws.conf" ]; then
  install -d /etc/systemd/journald.conf.d
  install -m 644 "$RELEASE/deploy/journald-wws.conf" /etc/systemd/journald.conf.d/wws.conf
fi
for unit in wws@.socket wws-update-timer@.timer wws-update-timer@.service wws-update@.path wws-update@.service; do
  [ -f "$RELEASE/deploy/$unit" ] && install -m 644 "$RELEASE/deploy/$unit" "/etc/systemd/system/$unit"
done
# install.sh selbst für den Update-Timer (ADR-086 §11) und die Deinstallation
if [ -f "$RELEASE/deploy/install.sh" ]; then
  install -d /usr/local/lib/wws
  install -m 755 "$RELEASE/deploy/install.sh" /usr/local/lib/wws/install.sh
fi
# Helfer des geführten Updates im Webclient (ADR-086 §12)
if [ -f "$RELEASE/deploy/wws-update.sh" ]; then
  install -d /usr/local/lib/wws
  install -m 755 "$RELEASE/deploy/wws-update.sh" /usr/local/lib/wws/wws-update.sh
fi
# Kurzbefehle: neuer Einrichtungslink, Deinstallation
einrichtung_befehl > "$WORK/wws-einrichtung"
install -m 755 "$WORK/wws-einrichtung" /usr/local/bin/wws-einrichtung
deinstallieren_befehl > "$WORK/wws-deinstallieren"
install -m 755 "$WORK/wws-deinstallieren" /usr/local/bin/wws-deinstallieren
rm -f "$ROOT/DEINSTALLIERT"
printf 'KANAL=%s\nTIMER=%s\nFENSTER=%s\n' "$KANAL" "$TIMER" "$FENSTER" > "$ROOT/update.conf"
if [ -f /etc/systemd/system/wws-update-timer@.timer ]; then
  install -d "/etc/systemd/system/wws-update-timer@$INSTANCE.timer.d"
  printf '[Timer]\nOnCalendar=\nOnCalendar=*-*-* %s:00\n' "$FENSTER" \
    > "/etc/systemd/system/wws-update-timer@$INSTANCE.timer.d/fenster.conf"
fi
systemctl daemon-reload
if [ "$TIMER" = on ]; then
  systemctl enable --now --quiet "wws-update-timer@$INSTANCE.timer" && ok "Update im Wartungsfenster um $FENSTER (Kanal $KANAL)"
else
  systemctl disable --now --quiet "wws-update-timer@$INSTANCE.timer" 2>/dev/null || true
fi
# Auftrag aus dem Webclient beobachten (ADR-086 §12); der Ordner gehört dem Dienstbenutzer
install -d -o wws -g wws -m 700 "$ROOT/data/update"
if [ -f /etc/systemd/system/wws-update@.path ] && [ -x /usr/local/lib/wws/wws-update.sh ]; then
  systemctl enable --now --quiet "wws-update@$INSTANCE.path" || true
fi
# Ablage der Bridge-Umgebung (ADR-077): Die Datei kommt aus dem Kanal-Assistenten, sobald es einen Mandanten gibt.
install -d -m 750 -o root -g wws /srv/wws/bridges
# Sicherung (deploy/backup) braucht rclone, age und python3; das Ziel wählt der Einrichtungsassistent.
# rclone aus Ubuntu ist zu alt (22.04: 1.53, 24.04: 1.60; SMB erst ab 1.62, R2 meldet bei 1.60 fälschlich 501):
# dann das offizielle Paket in fester Version mit Prüfsumme.
RCLONE_VERSION=1.69.1
rclone_alt() {
  command -v rclone >/dev/null || return 0
  local v
  v="$(rclone version 2>/dev/null | sed -n '1s/^rclone v\([0-9]*\.[0-9]*\).*/\1/p')"
  [ -n "$v" ] || return 0
  if [ "${v%%.*}" -gt 1 ] || [ "${v#*.}" -ge 62 ]; then return 1; fi
  return 0
}
rclone_offiziell() {
  local deb_arch sum tmp
  case "$(uname -m)" in
    x86_64) deb_arch=amd64; sum=6d64ebabbcc93314c53cac9e0155345169c275e481a7123f7c547a9e2bee6795 ;;
    aarch64 | arm64) deb_arch=arm64; sum=6a33fe7266588cbafd59aaccfb07039a8816262156f964b4fa324626d7ead9fd ;;
    *) return 1 ;;
  esac
  tmp="$(mktemp -d)"
  if curl -fsSL -o "$tmp/rclone.deb" "https://downloads.rclone.org/v$RCLONE_VERSION/rclone-v$RCLONE_VERSION-linux-$deb_arch.deb" &&
    [ "$(sha256sum "$tmp/rclone.deb" | cut -d' ' -f1)" = "$sum" ] &&
    dpkg -i "$tmp/rclone.deb" >/dev/null 2>&1; then
    rm -rf "$tmp"
    return 0
  fi
  rm -rf "$tmp"
  return 1
}
if [ -n "$SICH_FEHLT" ]; then
  if apt_installieren rclone age python3; then
    for c in $SICH_FEHLT; do [ "$c" = python3 ] || paket_merken "$c"; done
    ok "Werkzeuge für Sicherungen installiert:$SICH_FEHLT"
  else
    hinweis "Werkzeuge für Sicherungen nicht installiert:$SICH_FEHLT" "Nachholen: sudo apt-get install rclone age python3 (bei Ubuntu aus „universe“)"
  fi
fi
if rclone_alt; then
  if rclone_offiziell; then
    paket_merken rclone
    ok "rclone $RCLONE_VERSION installiert (offizielles Paket, Prüfsumme geprüft)"
  else
    hinweis "rclone ist älter als 1.62" "Sicherung auf NAS (SMB) und R2 brauchen ein neueres rclone: https://rclone.org/install/"
  fi
fi

# Erster Lauf: Umgebung. Ältere Versionen ohne Einrichtungsassistent brauchen S3 und den Administrator hier.
ASSISTENT=""
einrichtung_moeglich "$RELEASE" && ASSISTENT=1
PASSWORD=""
if [ -n "$FIRST" ]; then
  if [ -z "$ASSISTENT" ]; then
    say "WWS $VERSION richtet sich noch im Terminal ein (ohne Einrichtungsassistent):"
    say "Dateiablage für Anhänge, Druck und Medien in einem S3-kompatiblen Speicher, z. B. Hetzner Object Storage."
    frage WWS_S3_ENDPOINT "S3-Endpunkt (https://…)" pruef_proxy "Adresse mit https://, z. B. https://fsn1.your-objectstorage.com"
    frage WWS_S3_BUCKET "S3-Bucket" pruef_text "Name des Buckets"
    frage WWS_S3_REGION "S3-Region" pruef_text "z. B. auto oder eu-central-1" auto
    frage WWS_S3_ACCESS_KEY_ID "S3-Zugriffsschlüssel" pruef_text "Zugriffsschlüssel (Access Key ID) des Speichers"
    frage WWS_S3_SECRET_ACCESS_KEY "S3-Geheimnis (Eingabe unsichtbar)" pruef_text "Geheimer Schlüssel des Speichers" "" geheim
    frage WWS_ADMIN_EMAIL "E-Mail des ersten Administrators" pruef_email "Eine E-Mail-Adresse wie it@firma.de"
  fi
  umask 077
  {
    cat <<EOF
# WWS $INSTANCE, angelegt von install.sh am $(date -u +%Y-%m-%d) (Zugang: $ZUGANG). Handbuch: $URL/handbuch/betrieb/
ERP_ENV=production
ERP_PUBLIC_URL=$URL
# Eingebauter Anmeldedienst (Aussteller = eigene Adresse)
ERP_OIDC_ISSUER=$URL
ERP_SECRET_KEY=$(openssl rand -hex 32)
ERP_AGENT_TOKEN_KEY=$(openssl rand -hex 32)
ERP_BIND=127.0.0.1:$PORT
ERP_DATA_DIR=$ROOT/data
ERP_BACKUP_DIR=$ROOT/data/backup
ERP_REGISTRATION=off
# Metriken und API-Doku nur lokal
ERP_OPS_BIND=127.0.0.1:$((PORT + 1))
EOF
    if [ -n "${WWS_S3_ENDPOINT:-}" ] && [ -n "${WWS_S3_BUCKET:-}" ]; then
      cat <<EOF
# Dateiablage (fest; sonst Wahl im Einrichtungsassistenten)
ERP_S3_ENDPOINT=$WWS_S3_ENDPOINT
ERP_S3_BUCKET=$WWS_S3_BUCKET
ERP_S3_REGION=${WWS_S3_REGION:-auto}
ERP_S3_ACCESS_KEY_ID=${WWS_S3_ACCESS_KEY_ID:-}
ERP_S3_SECRET_ACCESS_KEY=${WWS_S3_SECRET_ACCESS_KEY:-}
EOF
    fi
    cat <<EOF
# Tagesbericht an den Hersteller (Version, Zustand, Vorgänge und Speicher je Mandant, keine Geschäftsdaten), ADR-076;
# abschalten mit ERP_REPORT=off. Lizenzdatei: <daten>/lizenz.json (erp license install <datei>)
# Mailversand des Betriebs (Passwort vergessen, Einladungen), siehe Handbuch „Mailversand“
# ERP_SMTP_HOST=
EOF
  } > "$ROOT/env.neu"
  chown root:wws "$ROOT/env.neu"
  chmod 640 "$ROOT/env.neu"
  mv "$ROOT/env.neu" "$ROOT/env"
  umask 022
  ok "Umgebung $ROOT/env angelegt (mit neuem Schlüssel ERP_SECRET_KEY)"
elif [ -n "$ZUGANG_NEU" ]; then
  # Adresse wechseln, z. B. vom Probebetrieb auf die eigene Domain; ein eigener Aussteller bleibt
  ALT="$(sed -n 's/^ERP_PUBLIC_URL=//p' "$ROOT/env" | tail -n 1)"
  if [ "$ALT" != "$URL" ]; then
    [ "$(sed -n 's/^ERP_OIDC_ISSUER=//p' "$ROOT/env" | tail -n 1)" = "$ALT" ] && env_setzen "$ROOT/env" ERP_OIDC_ISSUER "$URL"
    env_setzen "$ROOT/env" ERP_PUBLIC_URL "$URL"
    ok "Adresse $ALT → $URL (danach neu anmelden)"
  fi
fi
# Bei Updates gilt der Port aus der bestehenden Umgebung, nicht die Vorgabe: sonst prüft der Start eine andere Instanz.
BIND="$(sed -n 's/^ERP_BIND=//p' "$ROOT/env" | tail -n 1)"
[ -n "$BIND" ] && PORT="${BIND##*:}"
case "$PORT" in *[!0-9]* | "") die "ERP_BIND in $ROOT/env ohne gültigen Port" ;; esac

# Migrationsstand mit dem neuen Release lesen (Dienst gestoppt; Turso sperrt die Dateien)
migration_state() {
  (cd "$ROOT" && runuser -u wws -- env ERP_DATA_DIR="$ROOT/data" RUST_LOG=error "$RELEASE/erp" db migration-state)
}
PREVIOUS="$(readlink "$ROOT/current" || true)"
BEFORE=""
OPS="$(sed -n 's/^ERP_OPS_BIND=//p' "$ROOT/env" | tail -n 1)"
if [ -n "$PREVIOUS" ]; then
  [ "$PREVIOUS" = "$RELEASE" ] && say "Version $VERSION ist bereits installiert, starte neu"
  # Vorabprüfung der neuen Version (ADR-086 §3): ausstehende Migrationen, Dauer, Platz für die Sicherungen
  if [ "$PREVIOUS" != "$RELEASE" ]; then
    say "Vorabprüfung von $VERSION"
    if ! erp_as_wws "$RELEASE/erp" update plan; then
      if [ "${WWS_FORCE:-}" = 1 ] && [ -z "${WWS_AUTO:-}" ]; then
        hinweis "Vorabprüfung beanstandet, weiter wegen WWS_FORCE=1"
      else
        die "Vorabprüfung beanstandet (siehe oben); Version nicht gewechselt" "Trotzdem aktualisieren: WWS_FORCE=1"
      fi
    fi
  fi
  stop_service
  BEFORE="$(migration_state || true)"
fi
ln -sfn "$RELEASE" "$ROOT/current"
use_socket "$RELEASE"

if [ -n "$FIRST" ] && [ -z "$ASSISTENT" ]; then
  PASSWORD="$(openssl rand -base64 24 | tr -d '/+=' | cut -c1-20)"
  # Umgebung im Kindprozess laden statt auf der Kommandozeile (Geheimnisse nicht in der Prozessliste)
  printf '%s\n' "$PASSWORD" | (cd "$ROOT" && runuser -u wws -- bash -c 'set -a; . "$1"; set +a; exec "$2" user add --email "$3" --admin' \
    _ "$ROOT/env" "$RELEASE/erp" "$WWS_ADMIN_EMAIL" >/dev/null)
  ok "Administrator $WWS_ADMIN_EMAIL angelegt"
fi

# Einrichtungslink (`erp setup link`), solange die Einrichtung im Browser nicht abgeschlossen ist; der Dienst ist hier
# gestoppt, erp öffnet master.db selbst. Nicht für Timer und Webclient, dort liest niemand das Terminal.
EINRICHTUNG=""
if [ -n "$ASSISTENT" ] && [ -z "${WWS_AUTO:-}" ] && [ -z "${WWS_AUSLOESER:-}" ]; then
  STATUS="$(erp_as_wws "$RELEASE/erp" setup status 2>/dev/null || true)"
  if ! einrichtung_abgeschlossen "$STATUS"; then
    RC=0
    OUT="$(erp_as_wws "$RELEASE/erp" setup link 2>"$WORK/link.err")" || RC=$?
    if [ "$RC" = 0 ] && EINRICHTUNG="$(einrichtung_link "$OUT")" && [ -n "$EINRICHTUNG" ]; then
      ok "Einrichtungslink erzeugt (gültig 24 Stunden)"
    elif [ "$RC" != 3 ]; then
      EINRICHTUNG=""
      hinweis "Einrichtungslink nicht erzeugt: $(tail -n 1 "$WORK/link.err" 2>/dev/null)" "Nach dem Start erneut versuchen: sudo wws-einrichtung"
    fi
  fi
fi

# --- Optional: Lizenzdatei (ADR-076; ohne Datei läuft WWS unverändert, mit Hinweis unter Nutzung) ------------------
if [ -n "${WWS_LICENSE_FILE:-}" ]; then
  [ -f "$WWS_LICENSE_FILE" ] || die "$WWS_LICENSE_FILE fehlt"
  (cd "$ROOT" && runuser -u wws -- env ERP_DATA_DIR="$ROOT/data" RUST_LOG=error "$RELEASE/erp" license install /dev/stdin) \
    < "$WWS_LICENSE_FILE" >/dev/null || die "Lizenzdatei ungültig"
  ok "Lizenz übernommen"
fi

# --- Zugang einrichten ---------------------------------------------------------------------------------------------
if [ -n "$ZUGANG_NEU" ] || [ -n "${WWS_TUNNEL_TOKEN:-}" ]; then
  schritt "Zugang einrichten"
fi
# Bisherige Domain aufgeben: nur die Seite dieser Instanz, die install.sh geschrieben hat
if [ -n "$ZUGANG_NEU" ] && [ "$ZUGANG" != domain ] && [ -f "/etc/caddy/wws/$INSTANCE.caddyfile" ] &&
  grep -qF "$CADDY_MARKE" "/etc/caddy/wws/$INSTANCE.caddyfile"; then
  rm -f "/etc/caddy/wws/$INSTANCE.caddyfile"
  if systemctl is-active --quiet caddy 2>/dev/null; then systemctl reload caddy 2>/dev/null || true; fi
  ok "Caddy-Seite der bisherigen Domain entfernt"
fi
# Eigene Domain: Caddy aus der Paketquelle von Caddy (Schlüssel per Fingerabdruck geprüft), eine Seite je Instanz
if [ -n "$ZUGANG_NEU" ] && [ "$ZUGANG" = domain ]; then
  HOST="$(host_aus "$URL")"
  install -d -m 755 /etc/caddy /etc/caddy/wws
  caddy_site "$INSTANCE" "$HOST" "$PORT" "$CADDY_UMLEITUNG" > "/etc/caddy/wws/$INSTANCE.caddyfile"
  CADDYFILE=/etc/caddy/Caddyfile
  SICHERUNG=""
  if caddy_eigen "$CADDYFILE"; then
    if [ -s "$CADDYFILE" ] && ! grep -qF "$CADDY_MARKE" "$CADDYFILE"; then SICHERUNG="$CADDYFILE.vor-wws"; cp "$CADDYFILE" "$SICHERUNG"; fi
    caddy_haupt "$CADDY_UMLEITUNG" > "$CADDYFILE"
  elif ! grep -qF 'import /etc/caddy/wws/' "$CADDYFILE"; then
    SICHERUNG="$CADDYFILE.vor-wws"
    cp "$CADDYFILE" "$SICHERUNG"
    printf '\n%s\nimport /etc/caddy/wws/*.caddyfile\n' "$CADDY_MARKE" >> "$CADDYFILE"
    hinweis "Vorhandene $CADDYFILE um die WWS-Seite ergänzt (Sicherung: $SICHERUNG)"
    [ "$CADDY_UMLEITUNG" = 0 ] && hinweis "Port 80 ist belegt: dort in den globalen Optionen „auto_https disable_redirects“ eintragen"
  fi
  if ! command -v caddy >/dev/null; then
    command -v apt-get >/dev/null || die "Caddy fehlt, und ohne apt kann dieses Skript es nicht installieren" \
      "Caddy nach caddyserver.com/docs/install installieren und diesen Befehl erneut ausführen," \
      "oder einen eigenen Reverse Proxy nutzen: WWS_ZUGANG=proxy"
    say "Installiere Caddy aus der Paketquelle von Caddy"
    command -v gpg >/dev/null || apt_installieren gnupg || die "gpg fehlt" "sudo apt-get install gnupg"
    curl -fsSL https://dl.cloudsmith.io/public/caddy/stable/gpg.key -o "$WORK/caddy.key" ||
      die "Schlüssel der Paketquelle von Caddy nicht ladbar" "Verbindung zu dl.cloudsmith.io prüfen (Proxy, Firewall)"
    FPR="$(gpg --show-keys --with-colons "$WORK/caddy.key" 2>/dev/null | awk -F: '/^fpr/ { print $10; exit }')"
    [ "$FPR" = "$CADDY_SCHLUESSEL" ] || die "Schlüssel der Paketquelle von Caddy ist nicht der erwartete ($FPR)" \
      "Nichts installiert. Bitte den Support verständigen."
    install -d -m 755 /usr/share/keyrings
    gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg "$WORK/caddy.key"
    echo "deb [signed-by=/usr/share/keyrings/caddy-stable-archive-keyring.gpg] https://dl.cloudsmith.io/public/caddy/stable/deb/debian any-version main" \
      > /etc/apt/sources.list.d/caddy-stable.list
    APT_FRISCH=""
    # Die eben geschriebene Caddyfile behalten; startet das Paket nicht (Port belegt), entscheidet die Prüfung unten
    apt_installieren caddy || command -v caddy >/dev/null || die "Caddy ließ sich nicht installieren" "sudo apt-get install caddy"
    paket_merken caddy
  fi
  if ! caddy validate --adapter caddyfile --config "$CADDYFILE" > "$WORK/caddy.txt" 2>&1; then
    [ -n "$SICHERUNG" ] && cp "$SICHERUNG" "$CADDYFILE"
    die "Caddy-Konfiguration ungültig: $(grep -i error "$WORK/caddy.txt" | tail -n 1)" "Prüfen: caddy validate --config $CADDYFILE"
  fi
  if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q '^Status: active'; then
    ufw allow 443/tcp >/dev/null
    if [ "$CADDY_UMLEITUNG" = 1 ]; then ufw allow 80/tcp >/dev/null; ok "Firewall (ufw): Port 443 und 80 offen"
    else ok "Firewall (ufw): Port 443 offen"; fi
  fi
  systemctl enable --quiet caddy
  if systemctl is-active --quiet caddy; then systemctl reload caddy || systemctl restart caddy || true; else systemctl restart caddy || true; fi
  if ! systemctl is-active --quiet caddy; then
    if journalctl -u caddy -n 30 --no-pager 2>/dev/null | grep -q 'address already in use'; then
      die "Caddy startet nicht: Port 80 oder 443 ist belegt" \
        "Das Programm finden: sudo ss -ltnp '( sport = :443 or sport = :80 )'" \
        "$(ist_wsl && printf 'In WSL auch in Windows: netstat -ano | findstr ":443 :80"')" \
        "Danach erneut ausführen; das Skript setzt fort."
    fi
    die "Caddy startet nicht" "Protokoll: journalctl -u caddy -n 50"
  fi
  if [ "$CADDY_UMLEITUNG" = 1 ]; then ok "Caddy leitet https://$HOST an 127.0.0.1:$PORT (http:// wird umgeleitet)"
  else ok "Caddy leitet https://$HOST an 127.0.0.1:$PORT (ohne Umleitung von http://)"; fi
fi
# Cloudflare-Tunnel: Eingang ohne offene Ports. Hinter dem Tunnel kommt jede Anfrage von Loopback; die Anmeldesperren
# lesen dann CF-Connecting-IP (ERP_TRUSTED_PROXIES, Vorgabe Loopback). Erneuter Lauf mit gleichem Token ändert nichts.
tunnel_warten() { # tunnel_warten <seit epoch>: 0 verbunden, 1 Token abgelehnt, 2 nach 30 s keine Verbindung
  local seit="$1" p log _t
  for _t in $(seq 1 15); do
    for p in 20241 20242 20243 20244 20245; do
      curl -fsS -m 2 "http://127.0.0.1:$p/ready" 2>/dev/null | grep -q '"readyConnections":[1-9]' && return 0
    done
    log="$(journalctl -u cloudflared --since "@$seit" --no-pager 2>/dev/null || true)"
    printf '%s' "$log" | grep -q 'Registered tunnel connection' && return 0
    printf '%s' "$log" | grep -qiE 'unauthorized|invalid token|token is not valid|failed to unmarshal|tunnel credentials' && return 1
    sleep 2
  done
  return 2
}
UNIT=/etc/systemd/system/cloudflared.service
if [ -n "${WWS_TUNNEL_TOKEN:-}" ] || { [ -n "$ZUGANG_NEU" ] && [ "$ZUGANG" = tunnel ]; }; then
  if ! command -v cloudflared >/dev/null; then
    command -v apt-get >/dev/null || die "cloudflared fehlt" "Ohne apt bitte nach Handbuch „Cloudflare-Tunnel“ installieren"
    say "Installiere cloudflared aus der Paketquelle von Cloudflare"
    install -d -m 755 /usr/share/keyrings
    curl -fsSL https://pkg.cloudflare.com/cloudflare-main.gpg -o /usr/share/keyrings/cloudflare-main.gpg ||
      die "Schlüssel der Paketquelle von Cloudflare nicht ladbar" "Verbindung zu pkg.cloudflare.com prüfen"
    # Quelle „any“ statt Codename: neue Ubuntu-Versionen (26.04) haben bei Cloudflare keine eigene Quelle
    echo "deb [signed-by=/usr/share/keyrings/cloudflare-main.gpg] https://pkg.cloudflare.com/cloudflared any main" \
      > /etc/apt/sources.list.d/cloudflared.list
    APT_FRISCH=""
    apt_installieren cloudflared || die "cloudflared ließ sich nicht installieren" "sudo apt-get install cloudflared"
    paket_merken cloudflared
  fi
  for VERSUCH in 1 2 3; do
    SEIT="$(date +%s)"
    if [ -z "$TUNNEL_BEHALTEN" ]; then
      if [ -f "$UNIT" ] && grep -qF -- "$WWS_TUNNEL_TOKEN" "$UNIT"; then
        systemctl is-active --quiet cloudflared || systemctl restart cloudflared || true
      else
        if [ -f "$UNIT" ]; then say "Ersetze bestehenden Tunnel"; cloudflared service uninstall >/dev/null 2>&1 || true; fi
        cloudflared service install "$WWS_TUNNEL_TOKEN" >/dev/null 2>&1 || true
      fi
      chmod 600 "$UNIT" 2>/dev/null || true # die Unit enthält das Token
      install -d -m 755 "$MARKEN"
      printf '%s\n' "$INSTANCE" > "$MARKEN/tunnel"
    fi
    RC=0
    if [ ! -f "$UNIT" ]; then RC=1; else tunnel_warten "$SEIT" || RC=$?; fi
    if [ "$RC" = 0 ]; then ok "Tunnel mit Cloudflare verbunden"; break; fi
    if [ "$RC" = 2 ]; then
      hinweis "Tunnel noch nicht verbunden" \
        "Ausgehende Verbindungen zu Cloudflare (Port 7844, UDP und TCP) müssen erlaubt sein." \
        "Log: journalctl -u cloudflared -n 50"
      break
    fi
    fehler "Cloudflare lehnt das Token ab" "Im Cloudflare-Dashboard beim Tunnel das Token neu kopieren (Connector installieren)"
    cloudflared service uninstall >/dev/null 2>&1 || true
    rm -f "$MARKEN/tunnel"
    if ! terminal || [ "$VERSUCH" = 3 ]; then die "Tunnel nicht eingerichtet (Token abgelehnt)" "Erneut ausführen mit dem richtigen Token"; fi
    TUNNEL_BEHALTEN=""
    WWS_TUNNEL_TOKEN=""
    frage WWS_TUNNEL_TOKEN "Neues Token des Tunnels (Eingabe unsichtbar)" tunnel_token "Das Token beginnt mit eyJ" "" geheim
  done
fi
if [ -n "$ZUGANG_NEU" ]; then
  case "$ZUGANG" in
    lokal) ok "Nichts einzurichten (Probebetrieb)" ;;
    proxy) ok "Nichts einzurichten (eigener Reverse Proxy)" ;;
  esac
fi

# --- Starten und prüfen ------------------------------------------------------------------------------------------
# Ohne feste Frist (ADR-086 §3): gewartet wird, solange der Dienst ohne Neustart läuft und `/ready` (Ops-Port) oder die
# Datenbankdateien Fortschritt zeigen. Abbruch nur bei Prozessende oder nach WWS_DEPLOY_STALL Sekunden Stillstand.
schritt "Starten"
# Auslöser fürs Update-Protokoll (ADR-086 §17); der Server liest und löscht die Datei beim Start
if [ -n "$PREVIOUS" ] && [ "$PREVIOUS" != "$RELEASE" ]; then
  AUSLOESER="${WWS_AUSLOESER:-install.sh}"
  [ "${WWS_AUTO:-}" = 1 ] && [ -z "${WWS_AUSLOESER:-}" ] && AUSLOESER=timer
  case "$AUSLOESER" in timer | install.sh | webclient:*) ;; *) AUSLOESER=install.sh ;; esac
  printf '%s\n' "$AUSLOESER" > "$ROOT/data/update/ausloeser"
  chown wws:wws "$ROOT/data/update/ausloeser"
fi
systemctl enable --quiet "wws@$INSTANCE"
start_service
say "wws@$INSTANCE gestartet, warte auf Bereitschaft"
RESTARTS="$(systemctl show -p NRestarts --value "wws@$INSTANCE")"
STARTED="$(date +%s)"
LAST="$STARTED"
SEEN=""
CRASHED=""
last_write() { find "$ROOT/data" -maxdepth 1 \( -name '*.db' -o -name '*.db-wal' \) -printf '%T@\n' 2>/dev/null | sort -n | tail -n 1 | cut -d. -f1 || true; }
json_field() { printf '%s' "$1" | sed -n "s/.*\"$2\":\([0-9a-z]*\).*/\1/p"; }
# Selbsttest: Dienst, /health lokal und über die gewählte Adresse, Zertifikat bzw. Tunnel; Probleme mit Ursache
PROBLEME=0
selbsttest() {
  local host code ende i n caddylog z ursache
  schritt "Selbsttest"
  [ -n "$ZUGANG" ] || ZUGANG="$(vorhandener_zugang)"
  host="$(host_aus "$URL")"
  if systemctl is-active --quiet "wws@$INSTANCE"; then ok "Dienst wws@$INSTANCE läuft"
  else fehler "Dienst wws@$INSTANCE läuft nicht" "journalctl -u wws@$INSTANCE -n 50"; PROBLEME=$((PROBLEME + 1)); fi
  if curl -fsS -m 5 "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; then ok "Lokal: http://127.0.0.1:$PORT/health antwortet"
  else fehler "Lokal antwortet /health nicht"; PROBLEME=$((PROBLEME + 1)); fi
  case "$ZUGANG" in
    lokal)
      if curl -fsS -m 5 "$URL/health" >/dev/null 2>&1; then ok "$URL antwortet"
      else fehler "$URL antwortet nicht" "Port in ERP_BIND ($ROOT/env) und Adresse vergleichen"; PROBLEME=$((PROBLEME + 1)); fi
      ;;
    domain)
      n=""
      for i in $(seq 1 30); do
        if curl -fsS -m 5 --resolve "$host:443:127.0.0.1" "https://$host/health" >/dev/null 2>&1; then n="$i"; break; fi
        if [ "$i" = 1 ]; then say "Caddy holt das Zertifikat …"; fi
        sleep 2
      done
      if [ -n "$n" ]; then
        ende="$(echo | openssl s_client -connect 127.0.0.1:443 -servername "$host" 2>/dev/null | openssl x509 -noout -enddate 2>/dev/null | sed 's/^notAfter=//' || true)"
        ok "Zertifikat für $host gültig${ende:+ bis $ende} (Caddy erneuert es selbst)"
        if curl -fsS -m 10 "https://$host/health" >/dev/null 2>&1; then
          ok "https://$host antwortet über die öffentliche Adresse"
        else
          hinweis "https://$host ist von diesem Rechner aus über die öffentliche Adresse nicht erreichbar" \
            "Hinter einem Router oft normal (kein Hairpin-NAT). Bitte vom Handy im Mobilnetz öffnen;" \
            "geht es dort nicht: Portweiterleitung 443 am Router, Firewall des Anbieters prüfen."
        fi
      else
        caddylog="$(journalctl -u caddy -n 80 --no-pager 2>/dev/null | grep -iE 'error|challenge' | tail -n 1 | cut -c1-240 || true)"
        fehler "https://$host hat noch kein gültiges Zertifikat; Caddy versucht es im Hintergrund weiter" \
          "Häufige Ursachen: DNS-Eintrag, Portweiterleitung 443$([ "$CADDY_UMLEITUNG" = 1 ] && printf '/80') am Router, Firewall des Anbieters" \
          "${caddylog:+Letzte Meldung von Caddy: $caddylog}" \
          "Stand: journalctl -u caddy -n 50"
        PROBLEME=$((PROBLEME + 1))
      fi
      ;;
    tunnel)
      for i in 1 2 3; do
        code=000
        for n in 1 2 3 4 5; do
          code="$(curl -s -o /dev/null -m 10 -w '%{http_code}' "https://$host/health" 2>/dev/null || true)"
          [ "$code" = 200 ] && break
          [ "$n" = 5 ] || sleep 3
        done
        if [ "$code" = 200 ]; then ok "https://$host antwortet über den Tunnel"; return 0; fi
        ursache=()
        while IFS= read -r z; do ursache+=("$z"); done < <(tunnel_ursache "${code:-000}" "$host" "$PORT")
        fehler "https://$host antwortet nicht über den Tunnel (HTTP ${code:-000})" "${ursache[@]}"
        if [ "$i" = 3 ] || ! terminal || ! ja "Im Cloudflare-Dashboard korrigiert? Erneut prüfen" J; then break; fi
      done
      PROBLEME=$((PROBLEME + 1))
      ;;
    proxy)
      if curl -fsS -m 10 "$URL/health" >/dev/null 2>&1; then ok "$URL antwortet über Ihren Reverse Proxy"
      else hinweis "$URL antwortet noch nicht" "Ihr Reverse Proxy muss $(host_aus "$URL") mit TLS an http://127.0.0.1:$PORT weiterleiten"; fi
      ;;
  esac
  return 0
}
finish() {
    # Die letzten fünf Stände behalten, den aktiven und den vorherigen immer
    # shellcheck disable=SC2012 # Versionsnamen ohne Sonderzeichen (geprüft)
    ls -1t "$ROOT/releases" | tail -n +6 | while read -r old; do
      [ "$ROOT/releases/$old" = "$PREVIOUS" ] || [ "$old" = "$VERSION" ] || rm -rf "${ROOT:?}/releases/$old"
    done
    URL="$(sed -n 's/^ERP_PUBLIC_URL=//p' "$ROOT/env" | tail -n 1)"
    ok "WWS $VERSION läuft"
    # Bridge mit dem neuen Programm, sofern eingerichtet (Umgebung aus dem Kanal-Assistenten)
    if [ -f "/srv/wws/bridges/$INSTANCE.env" ]; then
      systemctl enable --quiet "wws-bridge@$INSTANCE" && systemctl restart "wws-bridge@$INSTANCE" \
        && ok "Bridge wws-bridge@$INSTANCE neu gestartet"
    fi
    selbsttest
    if [ -n "$ZUGANG_NEU" ]; then touch "$ROOT/install.fertig"; fi
    if [ -n "$EINRICHTUNG" ]; then
      nur_terminal Einrichtungslink <<EOF

  ${FETT}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${AUS}

  ${FETT}Jetzt im Browser öffnen und WWS einrichten:${AUS}

      $EINRICHTUNG

  Der Link gilt 24 Stunden und nur bis zum Abschluss der Einrichtung.
  Neuer Link: sudo wws-einrichtung

  ${FETT}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${AUS}
EOF
    elif [ -n "$FIRST" ] && [ -n "$PASSWORD" ]; then
      nur_terminal "Erstes Passwort" <<EOF

  Anmeldung:      $WWS_ADMIN_EMAIL
  Passwort:       $PASSWORD   (nach der ersten Anmeldung ändern)
EOF
    fi
    if [ -n "$FIRST" ] || [ -n "$FORTSETZEN" ]; then
      cat <<EOF

  Adresse:   $URL
  Handbuch:  $URL/handbuch/
  Umgebung:  $ROOT/env – gehört in jede Sicherung, ERP_SECRET_KEY entschlüsselt gespeicherte Zugangsdaten
  Befehle:   sudo wws-einrichtung (neuer Einrichtungslink), sudo wws-deinstallieren
EOF
    fi
    if [ -n "$ZUGANG_NEU" ] && [ "$ZUGANG" = lokal ]; then
      cat <<EOF

  Probebetrieb: nur auf diesem Rechner erreichbar. Später auf eine eigene Domain umstellen:
    curl -fsSL $SKRIPT_QUELLE | sudo WWS_ZUGANG=domain bash
EOF
    elif [ -n "$ZUGANG_NEU" ] && [ "$ZUGANG" = proxy ]; then
      cat <<EOF

  Reverse Proxy mit TLS auf 127.0.0.1:$PORT, z. B. Caddy (/etc/caddy/Caddyfile):
    $(host_aus "$URL") {
      encode zstd gzip
      reverse_proxy 127.0.0.1:$PORT
    }
EOF
    fi
    if [ "$PROBLEME" -gt 0 ]; then
      printf '\n'
      hinweis "Selbsttest: $PROBLEME Punkt(e) offen (siehe oben). WWS läuft; nach der Korrektur erneut prüfen:" \
        "curl -fsSL $SKRIPT_QUELLE | sudo bash      Protokoll: $LOGDATEI"
    fi
    printf '\n'
    exit 0
}
while :; do
  if [ "$(systemctl show -p NRestarts --value "wws@$INSTANCE")" != "$RESTARTS" ] || systemctl is-failed --quiet "wws@$INSTANCE"; then
    CRASHED=1
    break
  fi
  NOW="$(date +%s)"
  if curl -fsS -m 2 "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; then
    [ -z "$OPS" ] && finish
    READY="$(curl -sS -m 5 "http://$OPS/ready" 2>/dev/null || true)"
    # Ältere Fassung ohne /ready: /health genügt
    [ -z "$READY" ] && finish
    TOTAL="$(json_field "$READY" tenantsTotal)"; DONE="$(json_field "$READY" tenantsReady)"
    FAILED="$(json_field "$READY" tenantsFailed)"
    if [ "$(json_field "$READY" ready)" = true ]; then
      [ "${FAILED:-0}" != 0 ] && fehler "$FAILED Mandant(en) nach fehlgeschlagener Migration gesperrt" "Stand: http://$OPS/ready, Rückfall: WWS_ROLLBACK=1"
      finish
    fi
    # Fortschritt = Mandantenstand oder andere laufende Migration; Sekunden zählen nicht (eine hängende Migration zählt weiter)
    STATE="$DONE/$TOTAL/$FAILED/$(printf '%s' "$READY" | sed -n 's/.*"migration":"\([^"]*\)".*/\1/p')"
    if [ "$STATE" != "$SEEN" ]; then SEEN="$STATE"; LAST="$NOW"; fi
    [ $(( (NOW - STARTED) % 30 )) -eq 0 ] && say "Mandanten ${DONE:-0}/${TOTAL:-?} bereit, ${FAILED:-0} fehlgeschlagen; $(printf '%s' "$READY" | sed -n 's/.*"running":\[\(.\{0,200\}\).*/\1/p')"
  fi
  W="$(last_write)"; [ -n "$W" ] && [ "$W" -gt "$LAST" ] && LAST="$W"
  if [ $(( NOW - LAST )) -ge "$STALL" ]; then
    break
  fi
  sleep 1
done

journalctl -u "wws@$INSTANCE" -n 30 --no-pager >&2 || true
if [ -z "$CRASHED" ]; then
  # Dienst läuft, zeigt aber seit STALL Sekunden keinen Fortschritt: nicht eingreifen
  fehler "WWS $VERSION zeigt seit $STALL s keinen Fortschritt; der Dienst läuft weiter" "Stand: http://${OPS:-127.0.0.1:$PORT}/ready" "Protokoll: $LOGDATEI"
  exit 3
fi
if [ -z "$PREVIOUS" ] || [ "$PREVIOUS" = "$RELEASE" ]; then
  stop_service
  die "WWS $VERSION startet nicht (siehe Protokoll oben)" "Protokoll des Dienstes: journalctl -u wws@$INSTANCE -n 100"
fi
stop_service
if [ -n "$BEFORE" ] && [ "$(migration_state || true)" = "$BEFORE" ]; then
  ln -sfn "$PREVIOUS" "$ROOT/current"
  use_socket "$PREVIOUS"
  start_service
  die "WWS $VERSION startet nicht; zurück auf $(basename "$PREVIOUS") (keine Migration angewandt)"
fi
# Migrationen angewandt: Rückfall, soweit verträglich oder gesichert (ADR-086 §9)
if erp_as_wws "$RELEASE/erp" update rollback --ausfuehren; then
  ln -sfn "$PREVIOUS" "$ROOT/current"
  use_socket "$PREVIOUS"
  start_service
  die "WWS $VERSION startet nicht; zurück auf $(basename "$PREVIOUS") (Rückfall siehe oben)"
fi
start_service || true
die "WWS $VERSION startet nicht, Rückfall nicht möglich (siehe oben)" "Bitte den Support verständigen (Supportpaket: erp support-bundle)"
