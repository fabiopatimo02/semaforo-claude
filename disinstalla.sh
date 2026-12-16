#!/bin/bash
# Toglie il Semaforo di Claude e rimette le impostazioni di Claude Code com'erano.
pkill -f "Semaforo Claude.app/Contents/MacOS/Semafor[o]"
S="$HOME/.claude/settings.json"; CMD="$HOME/.claude/semaforo/semaforo-hook"
/usr/bin/python3 - "$S" "$CMD" <<'PY'
import json, sys
p, cmd = sys.argv[1], sys.argv[2]
s = json.load(open(p)); h = s.get("hooks", {})
for ev in list(h):
    for e in h[ev]: e["hooks"] = [x for x in e.get("hooks", []) if x.get("command") != cmd]
    h[ev] = [e for e in h[ev] if e["hooks"]]
    if not h[ev]: del h[ev]
json.dump(s, open(p, "w"), indent=2, ensure_ascii=False)
PY
mv "$HOME/Applications/Semaforo Claude.app" "$HOME/Applications/Semaforo Interruttore.app" "$HOME/Applications/Avvia barre di Claude.app" "$HOME/.Trash/" 2>/dev/null
mv "$HOME/.claude/semaforo" "$HOME/.Trash/semaforo-claude" 2>/dev/null
echo "✓ Tolto (i file sono nel Cestino)."
