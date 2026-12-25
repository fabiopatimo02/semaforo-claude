// Semaforo di Claude: ricevitore dei segnali (hook) di Claude Code.
// Claude lo lancia a ogni evento della sessione e gli passa i dettagli in JSON.
// Lui aggiorna ~/.claude/semaforo/sessioni/<id sessione>.json, che l'app nella
// barra dei menu legge. Esce sempre con 0, così non può mai bloccare Claude.
// Stampa solo in due casi: contesto quasi finito (chiede a Claude di salvare il punto) e chat appena compattata (glielo fa rileggere).
import Foundation

// Il semaforo stesso chiede a Claude i limiti d'uso (claude -p /usage): quei segnali li ignoro.
if ProcessInfo.processInfo.environment["SEMAFORO_USO"] == "1" { exit(0) }

let fm = FileManager.default
let cartella = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/semaforo")
let sessioni = cartella.appendingPathComponent("sessioni")
try? fm.createDirectory(at: sessioni, withIntermediateDirectories: true)

let dati = FileHandle.standardInput.readDataToEndOfFile()
guard let ev = (try? JSONSerialization.jsonObject(with: dati)) as? [String: Any] else { exit(0) }

let evento = ev["hook_event_name"] as? String ?? ""
let sid = ev["session_id"] as? String ?? ""
guard sid.range(of: "^[A-Za-z0-9_-][A-Za-z0-9._-]{0,127}$", options: .regularExpression) != nil else { exit(0) }
let strumento = ev["tool_name"] as? String ?? ""
let idStrumento = ev["tool_use_id"] as? String ?? ""
let input = ev["tool_input"] as? [String: Any] ?? [:]
let file = sessioni.appendingPathComponent(sid + ".json")
let transcript = ev["transcript_path"] as? String ?? ""

// Un solo lucchetto per tutti: due segnali che arrivano insieme non si pestano i piedi.
let lucchetto = open(cartella.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o644)
if lucchetto >= 0 { flock(lucchetto, LOCK_EX) }

if evento == "SessionEnd" {
    try? fm.removeItem(at: file)
    exit(0)
}

var st: [String: Any] = [:]
if let d = try? Data(contentsOf: file), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { st = o }
let nuova = st.isEmpty
var base = st["base"] as? String ?? "fermo"       // lavorando / finito / fermo
var attesa = st["attesa"] as? String ?? ""        // "", "giallo" (autorizzazione), "rosso" (controllo del Mac)
var idAttesa = st["id_attesa"] as? String ?? ""
var motivo = st["motivo"] as? String ?? ""
var titolo = st["titolo"] as? String ?? ""

// Inizio di un nuovo giro di lavoro (o ripresa dopo un blocco): riparte il tempo e si toglie la vecchia lista dei passi.
let primaBase = base
let ora = Date().timeIntervalSince1970
if ["UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionDenied"].contains(evento),
   primaBase != "lavorando" || ora - (st["ts"] as? Double ?? 0) > 900 {
    st["inizio_turno"] = ora
    st.removeValue(forKey: "passi")
}

/// La lista dei passi che Claude mostra sotto il messaggio (strumento update_plan).
/// Per ogni passo segno anche quando è iniziato ("dal") e quando è finito ("fatto"):
/// il semaforo ci stima la percentuale del passo in corso e il tempo che manca.
func aggiornaPiano() {
    let ora = Date().timeIntervalSince1970
    let vecchi = st["passi"] as? [[String: Any]] ?? []
    var passi = vecchi
    if let items = input["items"] as? [[String: Any]] {
        var perTesto: [String: [String: Any]] = [:]
        for v in vecchi { if let t = v["testo"] as? String { perTesto[t] = v } }
        passi = items.map { it in
            let t = it["content"] as? String ?? ""
            var p: [String: Any] = ["testo": t, "stato": it["status"] as? String ?? "pending"]
            if let v = perTesto[t] { p["dal"] = v["dal"]; p["fatto"] = v["fatto"] }
            return p
        }
    }
    func stato(_ i: Int) -> String { passi[i]["stato"] as? String ?? "" }
    if input["advance"] as? Bool == true {
        if let i = passi.indices.first(where: { stato($0) == "in_progress" }) { passi[i]["stato"] = "completed" }
        if let j = passi.indices.first(where: { stato($0) == "pending" }) { passi[j]["stato"] = "in_progress" }
    }
    for d in input["done"] as? [Any] ?? [] {
        if let n = d as? Int, n >= 1, n <= passi.count { passi[n - 1]["stato"] = "completed" }
    }
    if let n = input["start"] as? Int, n >= 1, n <= passi.count { passi[n - 1]["stato"] = "in_progress" }
    for i in passi.indices {
        switch stato(i) {
        case "in_progress": if passi[i]["dal"] == nil { passi[i]["dal"] = ora }; passi[i]["fatto"] = nil
        case "completed": if passi[i]["dal"] != nil && passi[i]["fatto"] == nil { passi[i]["fatto"] = ora }
        default: passi[i]["dal"] = nil; passi[i]["fatto"] = nil
        }
    }
    if !passi.isEmpty { st["passi"] = passi }
}

func metti(_ colore: String, _ id: String, _ perche: String) { attesa = colore; idAttesa = id; motivo = perche }
func togli() { attesa = ""; idAttesa = ""; motivo = "" }

func nomi(_ v: Any?) -> String {
    guard let arr = v as? [Any] else { return "" }
    let n: [String] = arr.compactMap { x in
        if let s = x as? String { return s }
        if let o = x as? [String: Any] { return (o["displayName"] ?? o["name"] ?? o["app"] ?? o["bundleId"]) as? String }
        return nil
    }
    return n.prefix(3).joined(separator: ", ")
}

func nomeStrumento(_ t: String) -> String {
    switch t {
    case "Bash": return "lanciare un comando"
    case "Edit", "Write", "NotebookEdit": return "modificare un file"
    case "Read", "Glob", "Grep": return "leggere dei file"
    case "WebFetch", "WebSearch": return "andare sul web"
    default: return "usare uno strumento"
    }
}

// Strumenti che aspettano te: rosso = controllo del Mac, giallo = autorizzazione o risposta.
func richiesta(_ t: String, _ inp: [String: Any]) -> (String, String)? {
    let l = t.lowercased()
    if l.contains("computer") && l.hasSuffix("request_full_control") { return ("rosso", "vuole il controllo completo del Mac") }
    if l.contains("computer") && l.hasSuffix("request_access") {
        let a = nomi(inp["apps"])
        return ("rosso", a.isEmpty ? "vuole usare un'app del Mac" : "vuole usare " + a)
    }
    if t == "AskUserQuestion" { return ("giallo", "ti fa una domanda") }
    if t == "ExitPlanMode" { return ("giallo", "aspetta il tuo ok al piano") }
    if l.hasSuffix("__start_session") && (inp["initiation"] as? String) == "offer" { return ("giallo", "ti propone una nuova sessione") }
    if l.contains("browser") && l.hasSuffix("request_access") { return ("giallo", "chiede di usare un sito") }
    if l.hasSuffix("__request_directory") { return ("giallo", "chiede di usare una cartella") }
    return nil
}

// Operazione lanciata in background (Bash con run_in_background): la segno in lavori/,
// così la barra di avanzamento del semaforo la segue finché il comando non finisce.
func registraLavoroInBackground() {
    guard strumento == "Bash",
          let risposta = ev["tool_response"] as? [String: Any],
          let idLavoro = risposta["backgroundTaskId"] as? String,
          idLavoro.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil else { return }
    let lavori = cartella.appendingPathComponent("lavori")
    try? fm.createDirectory(at: lavori, withIntermediateDirectories: true)
    // Il file dove Claude scrive l'uscita del comando: /private/tmp/claude-<uid>/<progetto>/<sessione>/tasks/<id>.output
    var uscita = ""
    let radice = "/private/tmp/claude-\(getuid())"
    if let progetti = try? fm.contentsOfDirectory(atPath: radice) {
        for p in progetti {
            let f = "\(radice)/\(p)/\(sid)/tasks/\(idLavoro).output"
            if fm.fileExists(atPath: f) { uscita = f; break }
        }
    }
    var nome = (input["description"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if nome.isEmpty { nome = String((input["command"] as? String ?? "Operazione").prefix(50)) }
    let lavoro: [String: Any] = ["titolo": nome, "sessione": sid, "inizio": Date().timeIntervalSince1970,
                                 "uscita": uscita, "id": idLavoro, "transcript": transcript]
    if let out = try? JSONSerialization.data(withJSONObject: lavoro, options: [.sortedKeys]) {
        try? out.write(to: lavori.appendingPathComponent(idLavoro + ".json"), options: .atomic)
    }
}

if ["UserPromptSubmit", "PreToolUse", "PostToolUse"].contains(evento) { st.removeValue(forKey: "stop_crediti") }

// Claude usa un'app in sottofondo, con un cursore suo (strumenti app_* del controllo del Mac): l'app mostra i due cursori.
if strumento.contains("computer-use__app_"), ["PreToolUse", "PostToolUse", "PostToolUseFailure"].contains(evento) {
    if strumento.hasSuffix("app_release") { st.removeValue(forKey: "mouse") }
    else if !strumento.hasSuffix("app_list_windows") {
        st["mouse"] = Date().timeIntervalSince1970
        if let a = input["app"] as? String { st["mouse_app"] = a }
    }
} else if ["UserPromptSubmit", "Stop", "StopFailure", "Interrupt"].contains(evento) { st.removeValue(forKey: "mouse") }

// MARK: - Salvataggio del punto prima che il contesto finisca

/// Quando resta meno di questo (in % di quanto manca al riassunto automatico) Claude salva il punto da solo.
let sogliaPunto = 12.0
var daStampare: [String: Any]?

/// Token occupati, dall'ultimo messaggio di Claude nella conversazione, e modello. nil se subito prima c'è stato un riassunto.
func tokenChat() -> (n: Int, modello: String)? {
    guard let h = FileHandle(forReadingAtPath: transcript) else { return nil }
    defer { try? h.close() }
    let fine = (try? h.seekToEnd()) ?? 0
    for quanta: UInt64 in [100_000, 1_500_000] {
        try? h.seek(toOffset: fine > quanta ? fine - quanta : 0)
        guard let d = try? h.readToEnd() else { return nil }
        for r in String(decoding: d, as: UTF8.self).split(separator: "\n").reversed() {
            if r.contains("\"subtype\":\"compact_boundary\"") && r.hasPrefix("{") { return nil }
            guard r.contains("\"type\":\"assistant\""), r.contains("\"usage\""), !r.contains("\"isSidechain\":true"),
                  let o = (try? JSONSerialization.jsonObject(with: Data(r.utf8))) as? [String: Any],
                  let m = o["message"] as? [String: Any], let u = m["usage"] as? [String: Any] else { continue }
            let n = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "output_tokens"].reduce(0) { $0 + (u[$1] as? Int ?? 0) }
            if n > 0 { return (n, m["model"] as? String ?? "") }
        }
        if fine <= quanta { return nil }
    }
    return nil
}
/// Finestra della chat: quella delle impostazioni (400 mila) o meno, se il modello ne ha meno.
func finestraChat(_ modello: String) -> Double {
    let c = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
    func leggi(_ u: URL) -> [String: Any]? { (try? Data(contentsOf: u)).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } }
    let f = leggi(c.appendingPathComponent("settings.json"))?["autoCompactWindow"] as? Int ?? 400_000
    let cat = c.appendingPathComponent("cache/model-catalog")
    for u in (try? fm.contentsOfDirectory(at: cat, includingPropertiesForKeys: nil)) ?? [] where !modello.isEmpty {
        let conf = (leggi(u)?["catalog"] as? [String: Any])?["config"] as? [String: Any]
        for m in conf?["models"] as? [[String: Any]] ?? [] where modello.hasPrefix(m["id"] as? String ?? "§") {
            if let x = (m["runtime"] as? [String: Any])?["max_input_tokens"] as? Int, x > 0 { return Double(min(f, x)) }
        }
    }
    return Double(f)
}
func filePunto() -> URL {
    let c = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/punti")
    try? fm.createDirectory(at: c, withIntermediateDirectories: true)
    return c.appendingPathComponent("punto-" + sid.prefix(8) + ".md")
}
func aggiungi(_ testo: String) { daStampare = ["hookSpecificOutput": ["hookEventName": evento, "additionalContext": testo]] }

/// Una volta sola per ogni riempimento. Guarda la conversazione al massimo ogni 45 secondi; ogni 10 quando è già piena a metà.
func controllaContesto() {
    guard ev["agent_id"] == nil, !transcript.isEmpty else { return }      // gli aiutanti di Claude hanno un contesto loro
    let ora = Date().timeIntervalSince1970, resta = st["ctx_resta"] as? Double ?? 50
    guard ora - (st["ctx_ts"] as? Double ?? 0) >= (resta < 40 ? 10 : 45) else { return }
    st["ctx_ts"] = ora
    guard let t = tokenChat() else { return }
    let limite = finestraChat(t.modello) * 0.92, r = max(0, (limite - Double(t.n)) / limite * 100)
    st["ctx_resta"] = r
    if r > 40 { st.removeValue(forKey: "punto_chiesto") }      // compattata: si riparte
    guard r <= sogliaPunto, st["punto_chiesto"] == nil else { return }
    let f = filePunto()
    st["punto_chiesto"] = ora; st["punto_file"] = f.path
    aggiungi("""
    Il contesto di questa chat è quasi finito (resta circa il \(Int(r.rounded()))%): tra poco Claude Code la compatta da solo. L'utente ha chiesto che in questo caso il punto venga salvato in automatico. \
    Adesso, prima di proseguire, scrivi (sostituendolo se c'è già) il file \(f.path) in italiano, breve ma completo: richiesta in corso con le parole dell'utente, cosa è già fatto e verificato, cosa manca e il prossimo passo preciso, \
    file e percorsi toccati, comandi in background ancora attivi, decisioni e divieti dell'utente da rispettare, errori da non ripetere. Niente password né chiavi. \
    Poi continua subito il lavoro che stavi facendo, senza fermarti e senza chiedere niente. Non provare a compattare tu.
    """)
}
/// Appena compattata: se il punto è stato salvato dopo l'ultima richiesta, Claude lo rilegge.
func dopoCompattazione() {
    let f = filePunto(), chiesto = st["punto_chiesto"] as? Double
    for k in ["punto_chiesto", "ctx_resta", "ctx_ts"] { st.removeValue(forKey: k) }
    st["compattata"] = Date().timeIntervalSince1970      // il semaforo annulla la compattazione in attesa
    guard let chiesto, let m = (try? fm.attributesOfItem(atPath: f.path))?[.modificationDate] as? Date, m.timeIntervalSince1970 >= chiesto else { return }
    aggiungi("La chat è stata appena compattata. Prima della compattazione hai salvato il punto in \(f.path): leggilo prima di continuare. Se il riassunto e i messaggi più recenti dicono altro, valgono quelli.")
}
if ["UserPromptSubmit", "PostToolUse"].contains(evento) { controllaContesto() }

/// Un file che l'utente ha chiesto in chat e che Claude gli manda. Restituisce il nome.
/// Non contano: quelli mandati di iniziativa ("proactive"), le immagini che Claude guarda, i caricamenti sui siti.
func mandato(_ t: String, _ i: [String: Any]) -> String? {
    guard t == "SendUserFile", i["status"] as? String != "proactive" else { return nil }
    return (i["files"] as? [Any])?.first.flatMap { $0 as? String }.map { ($0 as NSString).lastPathComponent } ?? "un file"
}
func pesoMandato(_ i: [String: Any]) -> Double {
    let v = [i["file_path"], i["path"]].compactMap { $0 as? String } + [i["files"], i["paths"]].flatMap { ($0 as? [Any] ?? []).compactMap { $0 as? String ?? ($0 as? [String: Any])?["path"] as? String } }
    return v.reduce(0) { $0 + ((try? fm.attributesOfItem(atPath: $1)[.size] as? Double) ?? 0) }
}
if ["PreToolUse", "PostToolUse"].contains(evento), let n = mandato(strumento, input) {
    st["su"] = Date().timeIntervalSince1970; st["su_nome"] = n; st["su_byte"] = pesoMandato(input); st["su_finito"] = evento == "PostToolUse"
} else if evento == "PostToolUseFailure", mandato(strumento, input) != nil { st.removeValue(forKey: "su") }      // non arrivato: niente 100%

/// "mac", oppure "disco:<nome>" se si cerca in un disco esterno.
func disco(_ testo: String) -> String {
    let piano = testo.replacingOccurrences(of: "\\ ", with: " ")
    guard piano.contains("/Volumes/") else { return "mac" }
    // il nome può avere spazi: si confronta con i dischi collegati, dal più lungo
    let nomi = ((try? fm.contentsOfDirectory(atPath: "/Volumes")) ?? []).filter { !$0.hasPrefix(".") }.sorted { $0.count > $1.count }
    return nomi.first { piano.contains("/Volumes/" + $0) }.map { "disco:" + $0 } ?? "mac"
}
/// Claude sta cercando qualcosa o usa un servizio esterno? Restituisce dove ("mac", "disco:<nome>", "rete" o "servizio:<connettore>") e che cosa. Conta solo chi cerca davvero:
/// un comando vale se la ricerca è la prima cosa che fa, non se filtra l'uscita di un altro programma.
func ricerca(_ t: String, _ i: [String: Any]) -> (dove: String, cosa: String)? {
    func s(_ k: String) -> String { i[k] as? String ?? "" }
    func fuori(_ u: String) -> Bool { !u.isEmpty && !u.hasPrefix("file:") && u != "back" && u != "forward" && u.range(of: #"(localhost|127\.0\.0\.1|\[::1\]|\.test\b)"#, options: .regularExpression) == nil }
    func sito(_ u: String) -> String { URL(string: u.contains("://") ? u : "https://" + u)?.host ?? "" }
    switch t {
    case "Grep", "Glob": return (disco(s("path").isEmpty ? (ev["cwd"] as? String ?? "") : s("path")), s("pattern"))
    case "WebSearch": return ("rete", s("query"))
    case "WebFetch": return ("rete", sito(s("url")))
    case "Bash":
        // primo comando vero: si saltano cd, variabili ed echo
        for r in s("command").replacingOccurrences(of: "&&", with: "\n").replacingOccurrences(of: ";", with: "\n").split(separator: "\n").prefix(8) {
            let p = r.split(whereSeparator: { $0.isWhitespace }).map(String.init).drop { $0.range(of: "^[A-Za-z_][A-Za-z0-9_]*=", options: .regularExpression) != nil }
            guard let c = p.first.map({ ($0 as NSString).lastPathComponent }), !["cd", "echo", "#"].contains(c) else { continue }
            if ["grep", "egrep", "rg", "find", "mdfind", "ag", "fd", "locate"].contains(c) { return (disco(s("command")), "") }
            // curl che salva un file è uno scaricamento: ha già la sua icona
            if c == "curl", !p.contains(where: { $0.hasPrefix("--output") || $0.hasPrefix("--remote-name") || $0.range(of: "^-[a-zA-Z]*[oO]", options: .regularExpression) != nil }),
               let u = p.map({ $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }).first(where: { $0.hasPrefix("http") }), fuori(u) { return ("rete", sito(u)) }
            return nil
        }
        return nil
    default:
        guard t.hasPrefix("mcp__") else { return nil }
        let l = t.lowercased(), n = l.components(separatedBy: "__").last ?? ""
        if l.contains("browser") || l.contains("claude-in-chrome") { return ["navigate", "preview_start"].contains(n) && fuori(s("url")) ? ("rete", sito(s("url"))) : nil }
        let servizio = String(t.dropFirst(5).components(separatedBy: "__").first ?? "")
        // strumenti interni dell'app Claude: non sono servizi esterni
        let interni = ["ccd_", "computer-use", "visualize", "mcp-registry", "scheduled-tasks", "terminal", "claude_code_", "claude-code-", "claude-artifacts", "remote-devices", "ide"]
        if interni.contains(where: { $0 == "ide" ? servizio.lowercased() == $0 : servizio.lowercased().hasPrefix($0) }) { return n.hasPrefix("search") ? ("mac", s("query")) : nil }
        let verbi = [("search", "cerca"), ("list", "cerca"), ("find", "cerca"), ("query", "cerca"), ("read", "legge"), ("get", "legge"), ("download", "scarica"), ("export", "scarica"), ("create", "crea"), ("copy", "copia"),
                     ("update", "modifica"), ("edit", "modifica"), ("batch", "modifica"), ("share", "condivide"), ("trash", "cestina"), ("delete", "elimina"), ("send", "manda")]
        let v = verbi.first { n.hasPrefix($0.0) }?.1 ?? n.replacingOccurrences(of: "_", with: " ")
        let q = n.hasPrefix("search") ? s("query") : s("title").isEmpty ? s("name") : s("title")
        return ("servizio:" + servizio, v + (q.isEmpty ? "" : " " + q))
    }
}
if !idStrumento.isEmpty {
    var c = st["cerca"] as? [String: [String: Any]] ?? [:]
    if evento == "PreToolUse", let r = ricerca(strumento, input) {
        let d: [String: Any] = ["dove": r.dove, "cosa": String(r.cosa.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(60)), "ts": ora]
        c[idStrumento] = d; st["cerca"] = c
    } else if ["PostToolUse", "PostToolUseFailure", "PermissionDenied"].contains(evento), var u = c.removeValue(forKey: idStrumento) {
        st["cerca"] = c.isEmpty ? nil : c
        // finita da poco: l'icona resta ancora un attimo (una per la lente, una per il globo, una per la catena)
        var f = st["cercato"] as? [String: [String: Any]] ?? [:]
        u["ts"] = ora; let d = u["dove"] as? String ?? ""; f[d == "rete" ? "rete" : d.hasPrefix("servizio:") ? "servizio" : "mac"] = u; st["cercato"] = f
    }
}
if ["UserPromptSubmit", "Stop", "StopFailure", "Interrupt"].contains(evento) { st.removeValue(forKey: "cerca"); st.removeValue(forKey: "cercato") }

switch evento {
case "UserPromptSubmit":
    base = "lavorando"; togli()
    if primaBase != "lavorando" { st.removeValue(forKey: "skill") }
    // Gli avvisi automatici di Claude (<task-notification>, <side-sessions-event>...) arrivano come
    // messaggi: non sono tuoi, quindi non cambiano il titolo né la "sessione corrente".
    let p = (ev["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if p.range(of: "^<[a-z][a-z_-]*[ >]", options: .regularExpression) == nil {
        st["prompt_ts"] = Date().timeIntervalSince1970
        let pulito = p.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        // "/nome-skill" scritto in chat: la skill parte senza passare dallo strumento
        if p.hasPrefix("/"), let c = p.dropFirst().split(whereSeparator: { $0.isWhitespace }).first, let n = c.split(separator: ":").last.map(String.init),
           c.range(of: "^[A-Za-z0-9_:-]+$", options: .regularExpression) != nil {
            let mie = fm.homeDirectoryForCurrentUser.path + "/.claude/skills"
            let dove = [mie] + ((try? fm.contentsOfDirectory(atPath: mie + "/synced")) ?? []).map { mie + "/synced/" + $0 } + ((ev["cwd"] as? String).map { [$0 + "/.claude/skills"] } ?? [])
            if dove.contains(where: { fm.fileExists(atPath: "\($0)/\(n)/SKILL.md") }) { st["skill"] = n }
        }
        if !pulito.isEmpty { titolo = String(pulito.prefix(60)) }
    }
case "PreToolUse":
    base = "lavorando"
    if strumento.hasSuffix("update_plan") { aggiornaPiano() }
    // skill in uso: Claude dice solo quando la apre, quindi vale fino alla fine della risposta
    if strumento == "Skill", let k = (input["skill"] as? String)?.split(separator: ":").last { st["skill"] = String(k); st.removeValue(forKey: "skill_rotta") }
    if let (colore, perche) = richiesta(strumento, input) {
        metti(colore, idStrumento.isEmpty ? "strumento" : idStrumento, perche)
    } else if idAttesa == "permesso" {
        togli()
    }
case "PostToolUse", "PostToolUseFailure", "PermissionDenied":
    base = "lavorando"
    if strumento == "Skill", let k = (input["skill"] as? String)?.split(separator: ":").last.map(String.init) {
        // l'esito dell'ultima apertura: il semaforo mette il triangolo di pericolo a quelle che non si aprono
        let f = cartella.appendingPathComponent("skill-errori.json"), prima = (try? Data(contentsOf: f)).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: String] } ?? [:]
        var dopo = prima
        if evento == "PostToolUse" { dopo[k] = nil; st.removeValue(forKey: "skill_rotta") }
        if evento == "PostToolUseFailure", ev["is_interrupt"] as? Bool != true { dopo[k] = String((ev["error"] as? String ?? "errore sconosciuto").prefix(200)); st["skill"] = k; st["skill_rotta"] = true }
        if evento == "PermissionDenied" { st.removeValue(forKey: "skill") }
        if dopo != prima, let d = try? JSONSerialization.data(withJSONObject: dopo) { try? d.write(to: f, options: .atomic) }
    }
    if evento == "PostToolUse" { registraLavoroInBackground() }
    if idAttesa == "permesso" || idAttesa == "strumento" || (!idStrumento.isEmpty && idAttesa == idStrumento) { togli() }
case "PermissionRequest":
    metti("giallo", idStrumento.isEmpty ? "permesso" : idStrumento, "chiede il permesso per " + nomeStrumento(strumento))
case "Notification":
    let tipo = (ev["notification_type"] as? String ?? "").lowercased()
    let msg = (ev["message"] as? String ?? "").lowercased()
    if (tipo.contains("permission") || tipo.contains("elicitation") || (tipo.isEmpty && msg.contains("permission"))) && attesa.isEmpty {
        metti("giallo", "permesso", "aspetta un tuo permesso")
    } else { exit(0) }      // promemoria "ti sto aspettando": non è una novità, o il verde già visto si riaccenderebbe
case "Stop":
    base = "finito"; togli()
case "StopFailure":
    base = "fermo"; togli(); motivo = "si è fermato per un errore"
    // si è fermato perché i crediti sono finiti? (limite d'uso raggiunto)
    let testoErrore = ev.values.compactMap { $0 as? String }.joined(separator: " ").lowercased()
        + " " + String(describing: ev["error"] ?? "").lowercased()
    if ["rate_limit", "rate limit", "usage limit", "limit reached", "hit your limit", "out of credits", "quota"].contains(where: { testoErrore.contains($0) }) {
        st["stop_crediti"] = true
        motivo = "si è fermato: crediti finiti"
    }
case "Interrupt":
    base = "fermo"; togli(); motivo = "l'hai interrotto"
case "SessionStart":
    if ev["source"] as? String == "compact" { dopoCompattazione(); break }
    if !nuova { exit(0) }
    base = "fermo"; togli()
default:
    exit(0)
}

if ["Stop", "StopFailure", "Interrupt"].contains(evento) { st.removeValue(forKey: "skill"); st.removeValue(forKey: "skill_rotta") }
st["base"] = base
st["attesa"] = attesa
st["id_attesa"] = idAttesa
st["motivo"] = motivo
st["titolo"] = titolo
st["ts"] = Date().timeIntervalSince1970
if let c = ev["cwd"] as? String { st["cwd"] = c }
if !transcript.isEmpty { st["transcript"] = transcript }
if let out = try? JSONSerialization.data(withJSONObject: st, options: [.sortedKeys]) {
    try? out.write(to: file, options: .atomic)
}
if let o = daStampare, let d = try? JSONSerialization.data(withJSONObject: o) { FileHandle.standardOutput.write(d) }
exit(0)
