#!/usr/bin/env python3
"""Pulizia dei file temporanei delle chat di Claude: la usa la finestra "Pulisci i dati temporanei" del semaforo.

Sposta nel Cestino solo quello che scegli, mai in modo definitivo, dopo aver controllato che nessun programma,
nessuna chat al lavoro e nessuna libreria di Final Cut (su Mac e dischi collegati) lo stia usando.
"""
import argparse, glob, json, mmap, os, re, subprocess, time, unicodedata
from concurrent.futures import ThreadPoolExecutor

CASA = os.path.expanduser("~")
TEMP = f"/private/tmp/claude-{os.getuid()}"
ULTIME = f"{CASA}/.claude/semaforo/ultime-pulizie.json"  # dove sono finiti nel Cestino i file delle ultime 10 pulizie, per rimetterli a posto
REGISTRO = f"{CASA}/.claude/semaforo/registro-pulizie.md"
DETTO = [0.0]


def avanza(fatti, tot, unita, cosa):
    """Una riga per il Semaforo: barra, percentuale e cosa sta facendo. Al massimo due al secondo, tranne inizio e fine."""
    ora = time.time()
    if 0 < fatti < tot and ora - DETTO[0] < 0.5: return
    DETTO[0] = ora
    print(f"AVANZAMENTO {fatti}% · {cosa}" if unita == "%" else f"AVANZAMENTO {fatti}/{tot} {unita} · {cosa}", flush=True)


def norma(p):
    return unicodedata.normalize("NFC", p).casefold()


def peso(b):
    return f"{b/1e9:.1f} GB" if b >= 1e9 else f"{b/1e6:.0f} MB" if b >= 1e6 else f"{b/1e3:.0f} KB"


def file_in(p):
    """(percorso, byte su disco, ultima modifica) di ogni file, senza seguire i collegamenti."""
    if os.path.islink(p) or not os.path.isdir(p):
        try:
            s = os.lstat(p); yield p, s.st_blocks * 512, s.st_mtime
        except OSError: pass
        return
    for d, _, ff in os.walk(p):
        for f in ff:
            q = os.path.join(d, f)
            try: s = os.lstat(q)
            except OSError: continue
            yield q, s.st_blocks * 512, s.st_mtime


def misura(p):
    b = n = 0; m = 0.0
    for _, x, t in file_in(p): b += x; n += 1; m = max(m, t)
    return b, n, m


def chat_vive():
    v = {}
    for f in glob.glob(f"{CASA}/.claude/sessions/*.json"):
        try: j = json.load(open(f)); os.kill(j["pid"], 0)
        except (OSError, ValueError, KeyError): continue
        v[j["sessionId"]] = {"nome": j.get("name", "senza nome"), "stato": j.get("status", "?")}
    return v


def chat_di(cartella, vive):
    """La chat che ha usato una cartella s/<numero>: quella che la nomina piu' spesso nella conversazione."""
    numero = os.path.basename(cartella)
    if not numero.isdigit(): return numero  # forma lunga: il nome e' gia' l'id della chat
    ago = f"claude-{os.getuid()}/s/{numero}/".encode()
    nata = os.stat(cartella).st_birthtime
    conti = {}
    for f in glob.glob(f"{CASA}/.claude/projects/*/*.jsonl"):
        try:
            if os.path.getmtime(f) < nata or not os.path.getsize(f): continue
            with open(f, "rb") as h, mmap.mmap(h.fileno(), 0, access=mmap.ACCESS_READ) as m:
                n, i = 0, m.find(ago)
                while i >= 0: n += 1; i = m.find(ago, i + 1)
        except (OSError, ValueError): continue
        if n: conti[os.path.basename(f)[:-6]] = n
    return max(conti, key=conti.get) if conti else ""


def librerie():
    out, coda = [], [(d, 0) for d in glob.glob("/Volumes/*") if not os.path.islink(d)] + [(f"{CASA}/Movies", 0)]
    while coda:
        d, p = coda.pop()
        try: v = list(os.scandir(d))
        except OSError: continue
        for e in v:
            try:
                if not e.is_dir(follow_symlinks=False): continue
            except OSError: continue
            if e.name.endswith(".fcpbundle"): out.append(e.path)
            elif p < 5 and not e.name.startswith(".") and e.path not in (f"{CASA}/Movies/TV", f"{CASA}/Movies/Music"): coda.append((e.path, p + 1))
    return out


def usati_da_fcp(dico=None):
    """I file che Final Cut legge fuori dalle librerie: sono i collegamenti in Original Media.
    Restituisce (bersagli, nomi dei collegamenti illeggibili)."""
    def una(lib):
        ok, no = set(), set()
        try: ev = [e.path for e in os.scandir(lib) if e.is_dir(follow_symlinks=False)]
        except OSError: return ok, no
        for e in ev:
            try: v = list(os.scandir(e + "/Original Media"))
            except OSError: continue
            for f in v:
                # sull'exFAT macOS a volte "dimentica" un collegamento: quello che non si legge conta come usato, per nome
                try:
                    if f.is_symlink(): ok.add(norma(os.path.realpath(os.readlink(f.path))))
                    elif not f.is_file(follow_symlinks=False) and not f.is_dir(follow_symlinks=False): no.add(norma(f.name))
                except OSError: no.add(norma(f.name))
        return ok, no
    ll = librerie(); r = []
    with ThreadPoolExecutor(4) as p:
        for i, x in enumerate(p.map(una, ll)):
            r.append(x)
            if dico: dico((i + 1) / len(ll))
    return set().union(*(a for a, _ in r)), set().union(*(b for _, b in r))


def aperti():
    r = subprocess.run(["lsof", "-n", "-P", "-w", "-Fn", "-u", str(os.getuid())], capture_output=True, text=True, errors="replace")
    return {norma(x[1:]) for x in r.stdout.splitlines() if x.startswith("n" + TEMP)}


def cartelle_temp():
    """Ogni cartella temporanea di una chat: s/<numero> (forma breve) e <progetto>/<id chat> (forma lunga)."""
    return [d for d in glob.glob(f"{TEMP}/s/*") + glob.glob(f"{TEMP}/-*/*") if os.path.isdir(d) and not os.path.islink(d)]


def cartella_temp_di(p):
    """La cartella temporanea della chat a cui appartiene un percorso, o None."""
    q = p[len(TEMP) + 1:].split("/") if p.startswith(TEMP + "/") else []
    if len(q) < 2 or not (q[0] == "s" and q[1].isdigit() or q[0].startswith("-") and re.fullmatch(r"[0-9a-f-]{36}", q[1])): return None
    return "/".join([TEMP] + q[:2])


def dentro(p, base):
    return p == base or p.startswith(base + "/")


def usa_fcp(p, fcp):
    return norma(os.path.realpath(p)) in fcp[0] or norma(os.path.basename(p)) in fcp[1]


def sessioni():
    """Le chat con almeno 10 MB di temporanei, dalla piu' pesante. Solo la cartella scratchpad: e' quella che si puo' togliere."""
    vive = chat_vive(); out = {}
    for d in cartelle_temp():
        q = d + "/scratchpad"
        if not os.path.isdir(q) or os.path.islink(q): continue
        byte, n, mod = misura(q)
        if byte < 1e5: continue
        s = chat_di(d, vive); v = vive.get(s)
        x = out.setdefault(s or d, {"sessione": s or d, "nome": v["nome"] if v else "", "byte": 0, "file": 0, "usata": 0, "percorsi": [],
                                    "stato": "lavora" if v and v["stato"] == "busy" else "aperta" if v else "chiusa"})
        x["byte"] += byte; x["file"] += n; x["usata"] = max(x["usata"], mod); x["percorsi"].append(q)
    print(json.dumps(sorted((x for x in out.values() if x["byte"] >= 1e7), key=lambda x: -x["byte"])))


def voci(percorsi):
    """Cosa c'e' dentro, in JSON, dal piu' pesante: file e cartelle senza doppioni. Le cartelle pesanti si aprono, le altre restano intere."""
    out = []
    def apri(d, base, livello):
        for e in os.scandir(d):
            b, n, _ = misura(e.path); cartella = e.is_dir(follow_symlinks=False)
            if cartella and livello < 3 and b > 2e8 and 1 <= len(os.listdir(e.path)) <= 600: apri(e.path, base, livello + 1); continue
            out.append({"percorso": e.path, "nome": os.path.relpath(e.path, base) + (f"/ ({n} file)" if cartella else ""), "byte": b})
    for p in percorsi:
        if os.path.isdir(p) and not os.path.islink(p): apri(p, p, 0)
        elif os.path.lexists(p): out.append({"percorso": p, "nome": os.path.basename(p), "byte": misura(p)[0]})
    print(json.dumps(sorted((x for x in out if x["byte"] >= 1e5), key=lambda x: -x["byte"])[:120]))


def motivo_no(p, vive, fcp, ap):
    """Perche' un percorso NON si puo' spostare; None se va bene. Si toccano solo le cartelle temporanee delle chat."""
    v = os.path.realpath(p)
    if not os.path.lexists(p): return "non esiste"
    if os.path.islink(p): return "e' un collegamento"
    if not dentro(v, TEMP): return "fuori dalle cartelle temporanee di Claude"
    if any(dentro(x, norma(v)) for x in ap): return "un programma lo sta usando adesso"
    if any(usa_fcp(f, fcp) for f, _, _ in file_in(v)): return "Final Cut usa almeno un file qui dentro"
    c = cartella_temp_di(v)
    if not c or not dentro(v, c + "/scratchpad"): return "cartella di servizio"
    s = chat_di(c, vive)
    if s in vive and vive[s]["stato"] == "busy": return f"la chat \"{vive[s]['nome']}\" sta lavorando"
    return None


def registra(fatti, tot):
    os.makedirs(os.path.dirname(REGISTRO), exist_ok=True); nuovo = not os.path.exists(REGISTRO)
    with open(REGISTRO, "a") as f:
        if nuovo: f.write("# File temporanei messi nel Cestino da Claude\n")
        f.write(f"\n## {time.strftime('%d/%m/%Y, %H:%M')} · {peso(tot)}\n" + "".join(f"- {peso(b)} · `{v}`\n" for v, b in fatti))


def pulizie():
    """Le ultime pulizie, dalla piu' vecchia, con solo quello che e' ancora nel Cestino (stesso file: si confronta l'inode)."""
    try: tutte = json.load(open(ULTIME))
    except (OSError, ValueError): return []
    def c_e(x):
        try: return os.lstat(x["cestino"]).st_ino == x["inode"]
        except OSError: return False
    return [t for t in ({**t, "voci": [x for x in t["voci"] if c_e(x)]} for t in tutte) if t["voci"]]


def salva_pulizie(t):
    with open(ULTIME + ".nuovo", "w") as f: json.dump(t[-10:], f)
    os.replace(ULTIME + ".nuovo", ULTIME)


def rimetti(da, a):
    """Riporta `da` in `a`. Se in `a` c'e' gia' una cartella le unisce, senza mai sovrascrivere: torna i percorsi rimasti fuori."""
    if not os.path.lexists(a): os.makedirs(os.path.dirname(a), exist_ok=True); os.rename(da, a); return []
    if not all(os.path.isdir(x) and not os.path.islink(x) for x in (da, a)): return [da]
    fuori = [q for n in os.listdir(da) for q in rimetti(f"{da}/{n}", f"{a}/{n}")]
    if not os.listdir(da): os.rmdir(da)
    return fuori


def ripristina():
    """Rimette a posto l'ultima pulizia."""
    tutte = pulizie(); esiti = []
    if not tutte: print("ESITO []\nNiente da rimettere a posto: il Cestino e' stato svuotato."); return
    ultima, restano = tutte.pop(), []
    for i, x in enumerate(ultima["voci"]):
        avanza(i, len(ultima["voci"]), "voci", f"rimetto a posto: {os.path.basename(x['da'])}"); motivo = ""
        try:
            if os.path.isdir(x["da"]) and os.path.isdir(x["cestino"]):  # c'e' di nuovo una cartella con quel nome: si esce prima dal Cestino, che non si puo' leggere
                fuori = f"{x['da'].rstrip('/')}.ripristino-{os.getpid()}"; os.rename(x["cestino"], fuori)
                if rimetti(fuori, x["da"]): motivo = f"alcuni file c'erano gia': le copie sono in {os.path.basename(fuori)}"
            elif rimetti(x["cestino"], x["da"]): motivo = "al suo posto c'e' gia' un altro file"; restano.append(x)
        except OSError as e: motivo = f"non riuscito: {e.strerror}"; restano.append(x)
        esiti.append({"percorso": x["da"], "byte": 0 if x in restano else x["byte"], "motivo": motivo}); print(f"{'NON RIUSCITO' if x in restano else 'RIMESSO'}  {x['da']}  {motivo}")
    salva_pulizie(tutte + ([{**ultima, "voci": restano}] if restano else []))
    print("ESITO " + json.dumps(esiti), flush=True); avanza(1, 1, "voci", "rimesso a posto")


def cestina(percorsi):
    avanza(0, len(percorsi) + 1, "voci", "controllo che nessuno le usi"); vive = chat_vive()
    with ThreadPoolExecutor(2) as p: a, b = p.submit(usati_da_fcp), p.submit(aperti); fcp, ap = a.result(), b.result()
    fatti, tot, esiti, prime, mosse = [], 0, [], pulizie(), []
    for i, p in enumerate(percorsi):
        avanza(i + 1, len(percorsi) + 1, "voci", f"verso il Cestino: {os.path.basename(p.rstrip('/'))}")
        p = os.path.abspath(os.path.expanduser(p))
        no = motivo_no(p, vive, fcp, ap)
        if no: esiti.append({"percorso": p, "byte": 0, "motivo": no}); print(f"SALTATO  {p}\n         {no}"); continue
        v = os.path.realpath(p); byte = misura(v)[0]
        da, vuota = v, None
        if dentro(v, TEMP):  # nel Cestino "scratchpad" non direbbe niente: gli do un nome leggibile
            s = chat_di(cartella_temp_di(v), vive)
            nome = (vive.get(s, {}).get("nome") or s[:8] or "chat").replace("/", "-")
            vuota = f"{TEMP}/cestino-{os.getpid()}-{len(fatti)}"; os.makedirs(vuota)
            da = f"{vuota}/Temporanei Claude - {nome} - {os.path.basename(v)}"; os.rename(v, da)
        r = subprocess.run(["/usr/bin/trash", "-v", da], capture_output=True, text=True)
        if r.returncode or os.path.lexists(da):
            if da != v: os.rename(da, v)
            esiti.append({"percorso": v, "byte": 0, "motivo": "lo spostamento nel Cestino non è riuscito"})
            print(f"NON RIUSCITO  {v}\n         {r.stderr.strip()}")
        else:
            if os.path.basename(v) == "scratchpad": os.makedirs(v, mode=0o700, exist_ok=True)
            dove = re.search(r' to "(.*)"\s*$', r.stdout + r.stderr, re.S)
            try:
                if dove: mosse.append({"da": v, "cestino": dove[1], "inode": os.lstat(dove[1]).st_ino, "byte": byte}); salva_pulizie(prime + [{"quando": time.time(), "voci": mosse}])
            except OSError: pass
            esiti.append({"percorso": v, "byte": byte, "motivo": ""}); fatti.append((v, byte)); tot += byte; print(f"NEL CESTINO  {peso(byte):>8}  {v}")
        if vuota: os.rmdir(vuota)
    if fatti:
        try: registra(fatti, tot)
        except OSError as e: print(f"ATTENZIONE  registro non scritto: {e}")
    print("ESITO " + json.dumps(esiti), flush=True)
    avanza(len(percorsi) + 1, len(percorsi) + 1, "voci", "pulizia finita")


if __name__ == "__main__":
    a = argparse.ArgumentParser(); c = a.add_subparsers(dest="cosa", required=True)
    for k in ("sessioni", "lavori", "ultima", "ripristina"): c.add_parser(k)
    c.add_parser("voci").add_argument("percorsi", nargs="+")
    z = c.add_parser("cestina"); z.add_argument("percorsi", nargs="+"); z.add_argument("--finestra", action="store_true"); z.add_argument("--chat-aperta-ok", action="store_true")
    o = a.parse_args()
    if o.cosa == "sessioni": sessioni()
    elif o.cosa == "lavori": print("[]")
    elif o.cosa == "voci": voci(o.percorsi)
    elif o.cosa == "ripristina": ripristina()
    elif o.cosa == "ultima":
        t = pulizie(); print(json.dumps({"quando": t[-1]["quando"], "byte": sum(x["byte"] for x in t[-1]["voci"]), "nomi": [os.path.basename(x["da"]) for x in t[-1]["voci"]][:25], "quante": len(t[-1]["voci"])} if t else None))
    else: cestina(o.percorsi)
