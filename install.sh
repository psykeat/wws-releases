#!/usr/bin/env bash
# WWS installieren oder aktualisieren (Linux mit systemd, x86_64 oder aarch64):
#
#   curl -fsSL https://kassier.eu/install.sh | sudo bash
#
# Erster Lauf: legt Dienstbenutzer, /srv/wws/<instanz>, Umgebung (mit neuem ERP_SECRET_KEY), systemd-Dienst und
# den ersten Administrator an und startet WWS hinter 127.0.0.1:<port>. Jeder weitere Lauf aktualisiert auf die
# angegebene oder neueste Version des Kanals (ADR-086 §3): Vorabprüfung `erp update plan` (Dauer, Platz für die
# Sicherungen je Mandant), Dienst stoppen, umschalten, starten. Mandanten migrieren danach im Hintergrund; gewartet
# wird ohne feste Frist, solange der Dienst läuft und `/ready` oder die Dateien Fortschritt zeigen. Startet die neue
# Version nicht, geht der Dienst auf die vorherige zurück, wenn `erp update rollback` es erlaubt (verträgliche
# Migrationen oder Sicherung ohne Schreibvorgang seither). Die Umgebung und die Daten bleiben unverändert.
#
# Rückfall auf die vorherige Version von Hand: WWS_ROLLBACK=1 (zeigt je Mandant, was geschieht, und führt es aus).
#
# Einstellungen als Umgebung oder Abfrage (bei `curl | bash` über das Terminal):
#   WWS_URL          öffentliche Adresse, z. B. https://wws.firma.de (nur erster Lauf)
#   WWS_ADMIN_EMAIL  erster Administrator (nur erster Lauf)
#   WWS_S3_ENDPOINT, WWS_S3_BUCKET, WWS_S3_REGION, WWS_S3_ACCESS_KEY_ID, WWS_S3_SECRET_ACCESS_KEY
#                    Dateiablage (Anhänge, Druck, Medien) in einem S3-kompatiblen Speicher, z. B. Hetzner Object
#                    Storage, Cloudflare R2 oder Garage/MinIO auf dem eigenen Server (nur erster Lauf)
#   WWS_TUNNEL_TOKEN Token eines Cloudflare-Tunnels im Konto des Kunden (optional, statt Reverse Proxy und offener
#                    Ports): installiert cloudflared aus der Paketquelle von Cloudflare (Debian/Ubuntu) als Dienst.
#                    Hostname und Ziel http://127.0.0.1:<port> stehen im Cloudflare-Dashboard.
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
#
# Geführtes Update im Webclient (ADR-086 §12): install.sh richtet wws-update@<instanz>.path ein. Der Server schreibt
# nur den Auftrag data/update/auftrag.json; wws-update@.service (root, /usr/local/lib/wws/wws-update.sh) führt ihn
# mit diesem Skript aus.
set -euo pipefail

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
# Gespeicherte Update-Einstellungen der Instanz (Kanal, Timer); Umgebung überschreibt
if [ -f "$ROOT/update.conf" ]; then
  SAVED_KANAL="$(sed -n 's/^KANAL=//p' "$ROOT/update.conf" | tail -n 1)"
  SAVED_TIMER="$(sed -n 's/^TIMER=//p' "$ROOT/update.conf" | tail -n 1)"
  SAVED_FENSTER="$(sed -n 's/^FENSTER=//p' "$ROOT/update.conf" | tail -n 1)"
fi
KANAL="${WWS_KANAL:-${SAVED_KANAL:-stabil}}"
TIMER="${WWS_UPDATE_TIMER:-${SAVED_TIMER:-off}}"
FENSTER="${WWS_UPDATE_FENSTER:-${SAVED_FENSTER:-03:30}}"
case "$KANAL" in stabil | frueh) ;; *) echo "Fehler: WWS_KANAL: stabil oder frueh" >&2; exit 1 ;; esac
case "$TIMER" in on | off) ;; *) echo "Fehler: WWS_UPDATE_TIMER: on oder off" >&2; exit 1 ;; esac
case "$FENSTER" in [0-2][0-9]:[0-5][0-9]) ;; *) echo "Fehler: WWS_UPDATE_FENSTER: HH:MM" >&2; exit 1 ;; esac

say() { printf '\033[1m==\033[0m %s\n' "$*"; }
die() { printf 'Fehler: %s\n' "$*" >&2; exit 1; }
ask() { # ask VAR "Frage" [Vorgabe]
  local var="$1" prompt="$2" def="${3:-}" val="${!1:-}"
  if [ -z "$val" ]; then
    [ -r /dev/tty ] || die "$var fehlt (kein Terminal für die Abfrage)"
    read -r -p "$prompt${def:+ [$def]}: " val < /dev/tty
    val="${val:-$def}"
  fi
  [ -n "$val" ] || die "$var fehlt"
  printf -v "$var" '%s' "$val"
}

# --- Voraussetzungen ---------------------------------------------------------------------------------------------
[ "$(id -u)" = 0 ] || die "bitte als root ausführen (sudo)"
[ "$(uname -s)" = Linux ] || die "nur Linux wird unterstützt"
command -v systemctl >/dev/null || die "systemd fehlt"
for c in curl tar xz sha256sum openssl runuser sed; do command -v "$c" >/dev/null || die "$c fehlt"; done
case "$(uname -m)" in
  x86_64 | amd64) ARCH=x86_64 ;;
  aarch64 | arm64) ARCH=aarch64 ;;
  *) die "Architektur $(uname -m) wird nicht unterstützt" ;;
esac
case "$INSTANCE" in *[!a-z0-9-]* | "") die "WWS_INSTANCE: nur a-z, 0-9 und -" ;; esac

# Befehl von erp als Dienstbenutzer mit der Umgebung der Instanz (Geheimnisse nicht auf der Kommandozeile)
erp_as_wws() { # erp_as_wws <binary> <argumente…>
  local bin="$1"; shift
  (cd "$ROOT" && runuser -u wws -- bash -c 'set -a; . "$1"; set +a; bin="$2"; shift 2; exec "$bin" "$@"' \
    _ "$ROOT/env" "$bin" "$@")
}
# Socket-Aktivierung nur mit einem erp, das den Socket von systemd übernimmt (ältere Fassungen binden selbst)
socket_capable() { grep -aq LISTEN_FDS "$1/erp"; }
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
stop_service() { systemctl stop "wws@$INSTANCE.socket" "wws@$INSTANCE" 2>/dev/null || systemctl stop "wws@$INSTANCE" || true; }
start_service() {
  [ -n "${SOCKET:-}" ] && systemctl start "wws@$INSTANCE.socket"
  systemctl restart "wws@$INSTANCE"
}

# --- Rückfall von Hand (WWS_ROLLBACK=1, ADR-086 §9) ------------------------------------------------------------------
if [ "${WWS_ROLLBACK:-}" = 1 ]; then
  CURRENT="$(readlink "$ROOT/current" || true)"
  [ -n "$CURRENT" ] && [ -f "$ROOT/env" ] || die "keine installierte Instanz $INSTANCE"
  BIND="$(sed -n 's/^ERP_BIND=//p' "$ROOT/env" | tail -n 1)"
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
  say "Zurück auf $TARGET"
  exit 0
fi

# --- Release holen und prüfen ------------------------------------------------------------------------------------
# Vertrauen: Wurzelschlüssel → release-schluessel.pem → SHA256SUMS.sig (mit openssl, ohne erp) bzw. index.json
# (mit `erp release`, prüft zusätzlich Ablauf, laufende Nummer, Rückzug und min_von).
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
case "$KANAL" in stabil | frueh) ;; *) die "WWS_KANAL: stabil oder frueh" ;; esac
[ "$(openssl version | awk '{ split($2, v, "."); print v[1] }')" -ge 3 ] 2>/dev/null || die "OpenSSL 3 oder neuer nötig"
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
tar -xJf "$ARCHIVE" --no-same-owner -C "$RELEASE.neu"
[ -x "$RELEASE.neu/erp" ] || die "Archiv ohne erp"
if [ "$VERZEICHNIS" = 1 ]; then
  "$RELEASE.neu/erp" release pruefen --version "$VERSION" --archiv "$ARCHIVE" --zustand "$ZUSTAND" ||
    { rm -rf "$RELEASE.neu"; die "Version $VERSION nicht im gültigen Versionsverzeichnis"; }
fi
rm -rf "$RELEASE"
mv "$RELEASE.neu" "$RELEASE"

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
# install.sh selbst für den Update-Timer (ADR-086 §11)
if [ -f "$RELEASE/deploy/install.sh" ]; then
  install -d /usr/local/lib/wws
  install -m 755 "$RELEASE/deploy/install.sh" /usr/local/lib/wws/install.sh
fi
# Helfer des geführten Updates im Webclient (ADR-086 §12)
if [ -f "$RELEASE/deploy/wws-update.sh" ]; then
  install -d /usr/local/lib/wws
  install -m 755 "$RELEASE/deploy/wws-update.sh" /usr/local/lib/wws/wws-update.sh
fi
printf 'KANAL=%s\nTIMER=%s\nFENSTER=%s\n' "$KANAL" "$TIMER" "$FENSTER" > "$ROOT/update.conf"
if [ -f /etc/systemd/system/wws-update-timer@.timer ]; then
  install -d "/etc/systemd/system/wws-update-timer@$INSTANCE.timer.d"
  printf '[Timer]\nOnCalendar=\nOnCalendar=*-*-* %s:00\n' "$FENSTER" \
    > "/etc/systemd/system/wws-update-timer@$INSTANCE.timer.d/fenster.conf"
fi
systemctl daemon-reload
if [ "$TIMER" = on ]; then
  systemctl enable --now --quiet "wws-update-timer@$INSTANCE.timer" && say "Update im Wartungsfenster um $FENSTER (Kanal $KANAL)"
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

# --- Erster Lauf: Umgebung und Administrator ---------------------------------------------------------------------
FIRST=""
PASSWORD=""
if [ ! -f "$ROOT/env" ]; then
  FIRST=1
  ask WWS_URL "Öffentliche Adresse (https://…)"
  ask WWS_ADMIN_EMAIL "E-Mail des ersten Administrators"
  ask WWS_S3_ENDPOINT "S3-Endpunkt (https://…)"
  ask WWS_S3_BUCKET "S3-Bucket"
  ask WWS_S3_REGION "S3-Region" auto
  ask WWS_S3_ACCESS_KEY_ID "S3-Zugriffsschlüssel"
  ask WWS_S3_SECRET_ACCESS_KEY "S3-Geheimnis"
  WWS_URL="${WWS_URL%/}"
  case "$WWS_URL" in https://* | http://localhost* | http://127.0.0.1*) ;; *) die "WWS_URL muss mit https:// beginnen" ;; esac
  umask 077
  cat > "$ROOT/env" <<EOF
# WWS $INSTANCE, angelegt von install.sh am $(date -u +%Y-%m-%d). Handbuch: $WWS_URL/handbuch/betrieb/
ERP_ENV=production
ERP_PUBLIC_URL=$WWS_URL
# Eingebauter Anmeldedienst (Aussteller = eigene Adresse)
ERP_OIDC_ISSUER=$WWS_URL
ERP_SECRET_KEY=$(openssl rand -hex 32)
ERP_AGENT_TOKEN_KEY=$(openssl rand -hex 32)
ERP_BIND=127.0.0.1:$PORT
ERP_DATA_DIR=$ROOT/data
ERP_BACKUP_DIR=$ROOT/data/backup
ERP_REGISTRATION=off
# Metriken und API-Doku nur lokal
ERP_OPS_BIND=127.0.0.1:$((PORT + 1))
ERP_S3_ENDPOINT=$WWS_S3_ENDPOINT
ERP_S3_BUCKET=$WWS_S3_BUCKET
ERP_S3_REGION=$WWS_S3_REGION
ERP_S3_ACCESS_KEY_ID=$WWS_S3_ACCESS_KEY_ID
ERP_S3_SECRET_ACCESS_KEY=$WWS_S3_SECRET_ACCESS_KEY
# Tagesbericht an den Hersteller (Version, Zustand, Vorgänge und Speicher je Mandant, keine Geschäftsdaten), ADR-076;
# abschalten mit ERP_REPORT=off. Lizenzdatei: <daten>/lizenz.json (erp license install <datei>)
# Mailversand des Betriebs (Passwort vergessen, Einladungen), siehe Handbuch „Mailversand“
# ERP_SMTP_HOST=
EOF
  chown root:wws "$ROOT/env"
  chmod 640 "$ROOT/env"
  umask 022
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
        say "Vorabprüfung beanstandet, weiter wegen WWS_FORCE=1"
      else
        die "Vorabprüfung beanstandet (siehe oben); nichts geändert. Trotzdem: WWS_FORCE=1"
      fi
    fi
  fi
  stop_service
  BEFORE="$(migration_state || true)"
fi
ln -sfn "$RELEASE" "$ROOT/current"
use_socket "$RELEASE"

if [ -n "$FIRST" ]; then
  say "Lege Administrator $WWS_ADMIN_EMAIL an"
  PASSWORD="$(openssl rand -base64 24 | tr -d '/+=' | cut -c1-20)"
  # Umgebung im Kindprozess laden statt auf der Kommandozeile (Geheimnisse nicht in der Prozessliste)
  printf '%s\n' "$PASSWORD" | (cd "$ROOT" && runuser -u wws -- bash -c 'set -a; . "$1"; set +a; exec "$2" user add --email "$3" --admin' \
    _ "$ROOT/env" "$RELEASE/erp" "$WWS_ADMIN_EMAIL" >/dev/null)
fi

# --- Optional: Lizenzdatei (ADR-076; ohne Datei läuft WWS unverändert, mit Hinweis unter Nutzung) ------------------
if [ -n "${WWS_LICENSE_FILE:-}" ]; then
  [ -f "$WWS_LICENSE_FILE" ] || die "$WWS_LICENSE_FILE fehlt"
  (cd "$ROOT" && runuser -u wws -- env ERP_DATA_DIR="$ROOT/data" RUST_LOG=error "$RELEASE/erp" license install /dev/stdin) \
    < "$WWS_LICENSE_FILE" >/dev/null || die "Lizenzdatei ungültig"
  say "Lizenz übernommen"
fi

# --- Optional: Cloudflare-Tunnel ---------------------------------------------------------------------------------
# Eingang ohne offene Ports. Hinter dem Tunnel kommt jede Anfrage von Loopback; die Anmeldesperren lesen dann
# CF-Connecting-IP (ERP_TRUSTED_PROXIES, Vorgabe Loopback). Erneuter Lauf mit gleichem Token ändert nichts.
TUNNEL=""
if [ -n "${WWS_TUNNEL_TOKEN:-}" ]; then
  TUNNEL=1
  UNIT=/etc/systemd/system/cloudflared.service
  if ! command -v cloudflared >/dev/null; then
    command -v apt-get >/dev/null || die "cloudflared fehlt; ohne apt bitte nach Handbuch „Cloudflare-Tunnel“ installieren"
    say "Installiere cloudflared"
    install -d -m 755 /usr/share/keyrings
    curl -fsSL https://pkg.cloudflare.com/cloudflare-main.gpg -o /usr/share/keyrings/cloudflare-main.gpg
    # Quelle „any“ statt Codename: neue Ubuntu-Versionen (26.04) haben bei Cloudflare keine eigene Quelle
    echo "deb [signed-by=/usr/share/keyrings/cloudflare-main.gpg] https://pkg.cloudflare.com/cloudflared any main" \
      > /etc/apt/sources.list.d/cloudflared.list
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq cloudflared >/dev/null
  fi
  if [ -f "$UNIT" ] && grep -qF -- "$WWS_TUNNEL_TOKEN" "$UNIT"; then
    systemctl is-active --quiet cloudflared || systemctl start cloudflared
  else
    [ -f "$UNIT" ] && { say "Ersetze bestehenden Tunnel"; cloudflared service uninstall >/dev/null 2>&1 || true; }
    say "Richte Cloudflare-Tunnel ein"
    cloudflared service install "$WWS_TUNNEL_TOKEN" >/dev/null 2>&1 || die "cloudflared service install fehlgeschlagen (Token prüfen)"
  fi
  chmod 600 "$UNIT" 2>/dev/null || true # die Unit enthält das Token
fi

# --- Starten und prüfen ------------------------------------------------------------------------------------------
# Ohne feste Frist (ADR-086 §3): gewartet wird, solange der Dienst ohne Neustart läuft und `/ready` (Ops-Port) oder die
# Datenbankdateien Fortschritt zeigen. Abbruch nur bei Prozessende oder nach WWS_DEPLOY_STALL Sekunden Stillstand.
say "Starte wws@$INSTANCE"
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
RESTARTS="$(systemctl show -p NRestarts --value "wws@$INSTANCE")"
STARTED="$(date +%s)"
LAST="$STARTED"
SEEN=""
CRASHED=""
last_write() { find "$ROOT/data" -maxdepth 1 \( -name '*.db' -o -name '*.db-wal' \) -printf '%T@\n' 2>/dev/null | sort -n | tail -n 1 | cut -d. -f1 || true; }
json_field() { printf '%s' "$1" | sed -n "s/.*\"$2\":\([0-9a-z]*\).*/\1/p"; }
finish() {
    # Die letzten fünf Stände behalten, den aktiven und den vorherigen immer
    ls -1t "$ROOT/releases" | tail -n +6 | while read -r old; do
      [ "$ROOT/releases/$old" = "$PREVIOUS" ] || [ "$old" = "$VERSION" ] || rm -rf "${ROOT:?}/releases/$old"
    done
    URL="$(sed -n 's/^ERP_PUBLIC_URL=//p' "$ROOT/env")"
    say "WWS $VERSION läuft"
    # Bridge mit dem neuen Programm, sofern eingerichtet (Umgebung aus dem Kanal-Assistenten)
    if [ -f "/srv/wws/bridges/$INSTANCE.env" ]; then
      systemctl enable --quiet "wws-bridge@$INSTANCE" && systemctl restart "wws-bridge@$INSTANCE" \
        && say "Bridge wws-bridge@$INSTANCE neu gestartet"
    fi
    if [ -n "$FIRST" ]; then
      cat <<EOF

  Adresse:        $URL
  Anmeldung:      $WWS_ADMIN_EMAIL
  Passwort:       $PASSWORD   (nach der ersten Anmeldung ändern)
  Umgebung:       $ROOT/env
  Handbuch:       $URL/handbuch/

  Shops und Marktplätze: unter „Kanäle“ führt ein Assistent durch die Anbindung; die Datei für die Bridge
  kommt nach /srv/wws/bridges/$INSTANCE.env, Start mit: systemctl enable --now wws-bridge@$INSTANCE
EOF
    fi
    if [ -n "$FIRST" ] && [ -n "$TUNNEL" ]; then
      cat <<EOF

  Tunnel läuft. Im Cloudflare-Dashboard den öffentlichen Hostnamen ${URL#https://} auf
  http://127.0.0.1:$PORT zeigen lassen.
EOF
    elif [ -n "$FIRST" ]; then
      cat <<EOF

  Reverse Proxy mit TLS auf 127.0.0.1:$PORT, z. B. Caddy (/etc/caddy/Caddyfile):
    ${URL#https://} {
      encode zstd gzip
      reverse_proxy 127.0.0.1:$PORT
    }
EOF
    fi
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
      [ "${FAILED:-0}" != 0 ] && printf 'Achtung: %s Mandant(en) nach fehlgeschlagener Migration gesperrt (http://%s/ready, Rückfall: WWS_ROLLBACK=1)\n' "$FAILED" "$OPS" >&2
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
  printf 'WWS %s zeigt seit %s s keinen Fortschritt; Dienst läuft weiter, Stand: http://%s/ready\n' "$VERSION" "$STALL" "${OPS:-127.0.0.1:$PORT}" >&2
  exit 3
fi
if [ -z "$PREVIOUS" ] || [ "$PREVIOUS" = "$RELEASE" ]; then
  stop_service
  die "WWS $VERSION startet nicht (siehe Protokoll oben)"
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
die "WWS $VERSION startet nicht, Rückfall nicht möglich (siehe oben); bitte Support kontaktieren"
