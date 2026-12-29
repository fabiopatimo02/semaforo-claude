#!/bin/bash
# Installa il Semaforo di Claude: copia i sorgenti in ~/.claude/semaforo, compila e registra i segnali (hook) di Claude Code.
# Serve: macOS 13+, Xcode Command Line Tools (xcode-select --install), Claude Code.
set -e
QUI="$(cd "$(dirname "$0")" && pwd)"
# Solo prova: SOLO_COMPILA=<cartella> ./installa.sh compila lì dentro e non tocca niente di installato.
if [ -n "$SOLO_COMPILA" ]; then
  mkdir -p "$SOLO_COMPILA"
  swiftc -O "$QUI/sorgenti/hook.swift" -o "$SOLO_COMPILA/semaforo-hook"
  swiftc -O -wmo "$QUI/sorgenti/app.swift" -o "$SOLO_COMPILA/Semaforo"
  echo "✓ Compilato in $SOLO_COMPILA, niente installato."; exit 0
fi
DEST="$HOME/.claude/semaforo"
mkdir -p "$DEST/interruttore"
cp "$QUI/sorgenti/"{app.swift,hook.swift,build.sh,pulizia.py,avvia.applescript} "$DEST/"
cp "$QUI/sorgenti/interruttore/main.swift" "$DEST/interruttore/"
chmod +x "$DEST/build.sh"

echo "→ Compilo il semaforo…"
"$DEST/build.sh"

echo "→ Compilo Semaforo Interruttore (per spegnere il Remote Control)…"
A="$HOME/Applications/Semaforo Interruttore.app"
mkdir -p "$A/Contents/MacOS"
swiftc -O "$DEST/interruttore/main.swift" -o "$A/Contents/MacOS/Interruttore"
cat > "$A/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.semaforo.semaforo-interruttore</string>
<key>CFBundleName</key><string>Semaforo Interruttore</string>
<key>CFBundleExecutable</key><string>Interruttore</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$A" >/dev/null 2>&1

echo "→ App per riavviare le barre…"
osacompile -o "$HOME/Applications/Avvia barre di Claude.app" "$DEST/avvia.applescript"

echo "→ Registro i segnali in ~/.claude/settings.json (copia di sicurezza: settings.prima-del-semaforo.json)…"
S="$HOME/.claude/settings.json"; [ -f "$S" ] || echo '{}' > "$S"
cp "$S" "$DEST/settings.prima-del-semaforo.json"
/usr/bin/python3 - "$S" "$DEST/semaforo-hook" <<'PY'
import json, sys
p, cmd = sys.argv[1], sys.argv[2]
s = json.load(open(p))
h = s.setdefault("hooks", {})
for ev in ["UserPromptSubmit","PreToolUse","PostToolUse","PostToolUseFailure","PermissionRequest","PermissionDenied",
           "Notification","Stop","StopFailure","Interrupt","SessionStart","SessionEnd"]:
    lst = h.setdefault(ev, [])
    if not any(x.get("command") == cmd for e in lst for x in e.get("hooks", [])):
        lst.append({"hooks": [{"type": "command", "command": cmd, "timeout": 5}]})
    for e in lst:
        for x in e.get("hooks", []):
            if x.get("command") == cmd: x["timeout"] = 86400 if ev == "PreToolUse" else 5      # in pausa Claude aspetta qui
json.dump(s, open(p, "w"), indent=2, ensure_ascii=False)
PY

open "$HOME/Applications/Semaforo Claude.app"
echo "✓ Fatto. Il semaforo è nella barra dei menu e si riapre a ogni accensione del Mac."
echo "  Per il tasto 'Interrompi' del Remote Control: Impostazioni di Sistema → Privacy e sicurezza → Accessibilità → Semaforo Interruttore."
