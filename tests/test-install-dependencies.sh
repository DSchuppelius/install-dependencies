#!/usr/bin/env bash
# Test von install-dependencies.sh in einem Wegwerf-Baum: Attrappen fuer sudo,
# apt-get, dpkg, pip3 und curl, erfundener Token. Kein Netz, keine Installation,
# kein root noetig.
#
# Verwendung: tests/test-install-dependencies.sh
#             INSTALL_SCRIPT=/pfad/zu/anderem/stand tests/test-install-dependencies.sh

set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_SCRIPT="${INSTALL_SCRIPT:-$TEST_DIR/../install-dependencies.sh}"
if [[ "$(id -u)" == "0" ]]; then
  echo "Nicht als root ausfuehren: Die Faelle ohne Schreibrecht greifen dann nicht." >&2
  exit 1
fi

TMP=$(mktemp -d)
trap 'chmod -R u+w "$TMP" 2>/dev/null; rm -rf -- "$TMP"' EXIT
export STUB="$TMP/stub"
TOKEN="erfundener-token-0815"
FAILED=0
PASSED=0

ok() { PASSED=$((PASSED + 1)); }
fail() { FAILED=$((FAILED + 1)); echo "  FEHLER: $1"; [[ -n "${2:-}" ]] && sed 's/^/    | /' <<< "$2"; return 0; }
is() { if [[ "$1" == "$2" ]]; then ok; else fail "$3 (erwartet '$1', erhalten '$2')"; fi; }
has() { if [[ "$1" == *"$2"* ]]; then ok; else fail "$3 ('$2' fehlt)" "$1"; fi; }
hasnt() { if [[ "$1" != *"$2"* ]]; then ok; else fail "$3 ('$2' kommt vor)" "$1"; fi; }

# --- Attrappen ----------------------------------------------------------------
# Jede vermerkt ihren Aufruf in "argv" und, ob sie GITHUB_TOKEN in der Umgebung sieht
mkdir -p "$TMP/bin" "$STUB"
cat > "$TMP/bin/stub-log" << 'STUBEND'
#!/usr/bin/env bash
echo "$*" >> "$STUB/argv"
[[ -n "${GITHUB_TOKEN:-}" ]] && echo "$1 GITHUB_TOKEN" >> "$STUB/umgebung"
exit 0
STUBEND
cat > "$TMP/bin/sudo" << 'STUBEND'
#!/usr/bin/env bash
stub-log sudo "$@"
[[ -f "$STUB/kein-sudo" ]] && exit 1
exec env "$@"
STUBEND
cat > "$TMP/bin/apt-get" << 'STUBEND'
#!/usr/bin/env bash
stub-log apt-get "$@"
[[ "$*" == *fehlt-im-spiegel* ]] && { echo "E: Paket fehlt-im-spiegel kann nicht gefunden werden"; exit 100; }
exit 0
STUBEND
cat > "$TMP/bin/dpkg" << 'STUBEND'
#!/usr/bin/env bash
exit 1
STUBEND
cat > "$TMP/bin/pip3" << 'STUBEND'
#!/usr/bin/env bash
stub-log pip3 "$@"
exit 1
STUBEND
# curl: GitHub-API (Kopfzeile ueber stdin oder Argument) und Downloads aus $STUB/web/<Name>.
# $STUB/abbruch: schreibt eine halbe Datei und beendet das aufrufende Skript
cat > "$TMP/bin/curl" << 'STUBEND'
#!/usr/bin/env bash
stub-log curl "$@"
out="" url="" config=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    -o) out="$2"; shift ;;
    -H|--max-time|--retry) shift ;;
    --config) config=1; shift ;;
    -*) ;;
    *) url="$1" ;;
  esac
  shift
done
[[ $config -eq 1 ]] && cat >> "$STUB/curl-stdin"
if [[ "$url" == https://api.github.com/* ]]; then
  echo '{"assets":[{"browser_download_url":"https://example.invalid/dl/werkzeug.jar"}]}'
  exit 0
fi
if [[ -f "$STUB/abbruch" ]]; then
  printf 'halb' > "$out"
  kill -TERM "$(cat "$STUB/pid")"
  exit 0
fi
[[ -f "$STUB/web/$(basename "$url")" ]] || exit 22
cat "$STUB/web/$(basename "$url")" > "$out"
STUBEND
chmod +x "$TMP/bin/"*
export PATH="$TMP/bin:$PATH" TMP

# --- Wegwerf-Baum -------------------------------------------------------------
# lage: leerer Baum; Dateien im "Netz" unter $STUB/web
lage() {
  chmod -R u+w "$TMP/repo" 2>/dev/null
  rm -rf "$TMP/repo" "$STUB"
  mkdir -p "$TMP/repo/installscript" "$TMP/repo/config" "$TMP/repo/vendor" "$STUB/web"
  cp "$INSTALL_SCRIPT" "$TMP/repo/installscript/install-dependencies.sh"
  touch "$STUB/argv"
  { printf 'PK\003\004neu'; head -c 20000 /dev/zero; } > "$STUB/web/werkzeug.jar"
  SHA=$(sha256sum "$STUB/web/werkzeug.jar" | awk '{print $1}')
  JAR="$TMP/repo/tools/werkzeug.jar"
}
config() { printf '%s\n' "$1" > "$TMP/repo/config/executables.json"; }
jar_config() { config "{\"javaExecutables\":{\"werkzeug\":{\"url\":\"$1\",\"path\":\"tools/werkzeug.jar\",\"sha256\":\"$2\"}}}"; }
lauf() { env -u INSTALL_DEPS_RUNNING -u CONFIG_DIR bash -c 'echo $$ > "$STUB/pid"; exec bash "$@"' _ "$TMP/repo/installscript/install-dependencies.sh" "$@" 2>&1; }

# =============================================================================
echo "Token nur ueber stdin an die GitHub-API"
lage
config "{\"shellExecutables\":{\"a\":{\"package\":\"paket-a\"}},\"javaExecutables\":{\"werkzeug\":{\"url\":\"https://github.com/x/y/releases/tag/v1\",\"path\":\"tools/werkzeug.jar\",\"sha256\":\"$SHA\"}}}"
OUT=$(GITHUB_TOKEN="$TOKEN" lauf)
is 0 "$?" "Exit-Code"
has "$OUT" "GitHub-Release aufgeloest: https://example.invalid/dl/werkzeug.jar" "Release-Seite aufgeloest"
has "$(cat "$STUB/curl-stdin" 2>/dev/null)" "Authorization: Bearer $TOKEN" "curl bekommt den Token ueber stdin"
hasnt "$(cat "$STUB/argv")" "$TOKEN" "Token in keinem Argument"
is "" "$(cat "$STUB/umgebung" 2>/dev/null)" "kein Aufruf sieht GITHUB_TOKEN in der Umgebung"
rm -rf "$TMP/repo/tools" "$STUB/curl-stdin"
OUT=$(env -u GITHUB_TOKEN bash -c "$(declare -f lauf); lauf")
is 0 "$?" "ohne Token: Exit-Code"
is "" "$(cat "$STUB/curl-stdin")" "ohne Token keine Kopfzeile"

echo "Alles da: Erfolgsmeldung, auch mit --strict"
lage
jar_config "https://example.invalid/werkzeug.jar" "$SHA"
OUT=$(lauf --strict)
is 0 "$?" "Exit-Code"
has "$OUT" "wurden geprueft und installiert" "Schlusszeile"
is "$SHA" "$(sha256sum "$JAR" 2>/dev/null | awk '{print $1}')" "JAR liegt am Ziel"
is "755" "$(stat -c %a "$JAR" 2>/dev/null)" "ausfuehrbar"

echo "Paket nicht installierbar: genannt, --strict endet mit 3"
lage
config '{"shellExecutables":{"a":{"package":"fehlt-im-spiegel"},"b":{"package":"paket-b"}}}'
OUT=$(lauf)
is 0 "$?" "ohne --strict bleibt es bei Exit 0 (Aufrufer mit set -e)"
hasnt "$OUT" "geprueft und installiert" "kein Erfolg gemeldet"
has "$OUT" "FEHLER: 1 Abhaengigkeit(en) nicht installiert" "Schlusszeile nennt den Fehlschlag"
has "$OUT" "* fehlt-im-spiegel (apt)" "Schlusszeile nennt das Paket"
has "$(cat "$STUB/argv")" "apt-get install -y paket-b" "das naechste Paket kommt trotzdem"
OUT=$(lauf --strict)
is 3 "$?" "--strict: Exit-Code"

echo "pip scheitert: der Lauf geht weiter"
lage
config "{\"pythonExecutables\":{\"p\":{\"installer\":\"pip\",\"package\":\"py-paket\",\"path\":\"gibt-es-nicht-py\"}},\"javaExecutables\":{\"werkzeug\":{\"url\":\"https://example.invalid/werkzeug.jar\",\"path\":\"tools/werkzeug.jar\",\"sha256\":\"$SHA\"}}}"
OUT=$(lauf)
is 0 "$?" "Exit-Code"
has "$OUT" "* py-paket (pip)" "Schlusszeile nennt das Paket"
is "$SHA" "$(sha256sum "$JAR" 2>/dev/null | awk '{print $1}')" "die JAR danach kommt trotzdem"

echo "JAR: Die alte Datei bleibt, bis der Download geprueft ist"
for FALL in "Download scheitert" "Pruefsumme falsch" "keine JAR"; do
  lage
  mkdir -p "$TMP/repo/tools"
  { printf 'PK\003\004alt'; head -c 20000 /dev/zero; } > "$JAR"
  ALT=$(sha256sum "$JAR" | awk '{print $1}')
  case "$FALL" in
    "Download scheitert") rm "$STUB/web/werkzeug.jar" ;;
    "Pruefsumme falsch") printf 'x' >> "$STUB/web/werkzeug.jar" ;;
    "keine JAR") echo "<html>" > "$STUB/web/werkzeug.jar" ;;
  esac
  jar_config "https://example.invalid/werkzeug.jar" "$SHA"
  OUT=$(lauf --strict)
  is 3 "$?" "$FALL: Exit-Code"
  is "$ALT" "$(sha256sum "$JAR" 2>/dev/null | awk '{print $1}')" "$FALL: die vorhandene Datei bleibt"
  has "$OUT" "tools/werkzeug.jar (JAR, vorhandene Datei entspricht nicht der Vorgabe)" "$FALL: Schlusszeile"
  is "werkzeug.jar" "$(ls -A "$TMP/repo/tools")" "$FALL: keine Reste daneben"
done

echo "JAR: Abbruch mitten im Download hinterlaesst keine halbe Datei"
lage
touch "$STUB/abbruch"
jar_config "https://example.invalid/werkzeug.jar" "$SHA"
OUT=$(TMPDIR="$STUB" lauf)
is 143 "$?" "Exit-Code"
if [[ -e "$JAR" ]]; then fail "Teildatei am Ziel"; else ok; fi
is "" "$(find "$STUB" -maxdepth 1 -name 'tmp.*')" "Arbeitsordner ist weg"

echo "Archiv: Ziel nicht beschreibbar heisst nicht installiert"
lage
mkdir -p "$TMP/archiv/w" "$TMP/repo/bin"
echo "#!/bin/sh" > "$TMP/archiv/w/cli"
tar -czf "$STUB/web/cli.tar.gz" -C "$TMP/archiv" w
config "{\"shellExecutables\":{\"cli\":{\"path\":\"cli\",\"install\":{\"type\":\"tarball\",\"url\":\"https://example.invalid/cli.tar.gz\",\"member\":\"w/cli\",\"target\":\"$TMP/repo/bin/cli\"}}}}"
chmod 555 "$TMP/repo/bin"
touch "$STUB/kein-sudo"
OUT=$(lauf --strict)
is 3 "$?" "Exit-Code"
hasnt "$OUT" "bin/cli installiert" "keine Erfolgsmeldung"
has "$OUT" "* cli (tarball)" "Schlusszeile"
chmod 755 "$TMP/repo/bin"
OUT=$(lauf --strict)
is 0 "$?" "beschreibbar: Exit-Code"
is "755" "$(stat -c %a "$TMP/repo/bin/cli" 2>/dev/null)" "beschreibbar: ausfuehrbar am Ziel"

echo "Aufruf: --help und unbekannte Optionen starten keinen Lauf"
lage
config '{"shellExecutables":{"a":{"package":"paket-a"}}}'
OUT=$(lauf --help)
is 0 "$?" "--help: Exit-Code"
has "$OUT" "--vendor-root" "--help nennt die Optionen"
OUT=$(lauf --vendor-rot /tmp)
is 2 "$?" "unbekannte Option: Exit-Code"
has "$OUT" "Unbekannte Option: --vendor-rot" "Meldung"
OUT=$(lauf --vendor-root)
is 2 "$?" "--vendor-root ohne Pfad: Exit-Code"
is "" "$(cat "$STUB/argv")" "kein Werkzeug aufgerufen"

echo ""
echo "$PASSED Pruefungen bestanden, $FAILED gescheitert"
[[ $FAILED -eq 0 ]]
