// Semaforo di Claude: ricevitore dei segnali (hook) di Claude Code.
// Claude lo lancia a ogni evento della sessione e gli passa i dettagli in JSON.
// Lui aggiorna ~/.claude/semaforo/sessioni/<id sessione>.json, che l'app nella
// barra dei menu legge. Esce sempre con 0, così non può mai bloccare Claude.
// Stampa solo in due casi: contesto quasi finito (chiede a Claude di salvare il punto) e chat appena compattata (glielo fa rileggere).
import Foundation

// Il semaforo stesso chiede a Claude i limiti d'uso (claude -p /usage): quei segnali li ignoro.
if ProcessInfo.processInfo.environment["SEMAFORO_USO"] == "1" { exit(0) }

/// Impegno adatto a una richiesta, con il motivo. nil = pochi indizi: non consiglio niente (resta quello di prima se continua lo stesso lavoro).
func consiglia(_ testo: String, skill: String = "") -> (livello: String, perche: String)? {
    let senzaLink = testo.replacingOccurrences(of: "https?://\\S+", with: " ", options: .regularExpression)
    let parole = senzaLink.lowercased().folding(options: .diacriticInsensitive, locale: nil).split(whereSeparator: { !($0.isLetter || $0.isNumber) })
    let p = " " + parole.joined(separator: " ") + " ", n = parole.count, domanda = testo.contains("?")
    func c(_ r: String) -> Bool { p.range(of: " (" + r + ")", options: .regularExpression) != nil }
    if n == 0 || c("(lascia|lasciala|lascialo) (stare|cosi)|non fare n|pausa ") { return nil }
    let montaggio = c("final cut|fcp|timeline|multicam|xml|libreria|montaggio|progetto|clip compost")
    let guaio = c("si (e )?(blocca|bloccat|incanta|incantat|impalla)|crash|corrott|non si sincronizza|fuori sincrono|non parte|non si apre|schermo nero|file mancant")
    let ancora = c("di nuovo|ancora|continua a|non funziona (mai|sempre|piu)|sempre lo stesso|per la terza|non capisco perche|come mai")
    if guaio && ancora && montaggio && n >= 6 { return ("xhigh", "Problema difficile, causa non chiara") }
    let fai = c("fai|fammi|facciamo|mi fa(i|ccia|cessi)|crea|creami|crei|vorrei|voglio|devo|dovresti|procedi|procediamo|attiva|rifai|rifallo|monta|montami|monti|montare|sistema|cambia|aggiungi|occuper|implementa|prepara|esegui")
    if n >= 7, fai, c("montami|montare|montaggio|reel |after ?movie|aftermovie|recap|sgross|lyric|multicam|cambi d angolo|cambi angolo|podcast|puntata|videoclip|video musicale|ken burns|rough ?cut") { return ("high", "Montaggio con molte scelte da fare") }
    if n >= 6, fai, c("skill |app |applicazione|script|automazion|programma |icona |icone |funzione|widget|status bar|grafiche|sito ") && c("crea|creami|crei|implementa|vorrei|voglio|aggiungi|fammi|mi faccia|mi facessi") { return ("high", "Qualcosa di nuovo da costruire") }
    if guaio && montaggio && n >= 5 { return ("high", "Un problema da capire prima di toccare") }
    if skill.range(of: "podcast|roughcut|multicam|montaggio", options: .regularExpression) != nil, n >= 7 { return ("high", "Montaggio con molte scelte da fare") }
    if n >= 70, fai { return ("high", "Richiesta lunga, con piu parti".replacingOccurrences(of: "piu", with: "più")) }
    if c("esporta|riesporta|export|rinomin|copia |copie |sposta|pulizia|pulisci|sostitui|scurisc|schiarisc|converti|trascrivi|ricolleg|correggi|togli|toglimi") && n >= 4 && !domanda { return ("medium", "Lavoro con regole già chiare") }
    if n <= 9, !c("cerca di"), c("carica(la|lo|li)? (su|la|il|anche)|aggiorna (tutto su )?(su )?github|pubblica |apri |cerca |trova(mi)? |quanto (spazio|pesa|dura)|dove (si trova|sta|e )|come si dice|traduci|muta |espelli ") && !guaio { return ("low", "Richiesta veloce, poco da decidere") }
    return nil
}
if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "--impegno" {      // prova: una richiesta per riga → livello
    while let r = readLine() { print(consiglia(r).map { $0.livello + "\t" + $0.perche } ?? "-\t") }
    exit(0)
}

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

/// "pausa" scritto in chat come richiesta ("si è staccato il disco, pausa"), non come argomento ("togli la pausa", "il tasto pausa").
func chiedePausa(_ t: String) -> Bool {
    let p = t.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).joined(separator: " ")
    if t.contains("?") || p.count > 60 || p.range(of: "\\b(non|no|togli|toglila|fine|finita|finito|basta|riprendi|riparti|ripresa|tasto|pulsante|icona|simbolo|la pausa|della pausa|dalla pausa|alla pausa|una pausa di)\\b", options: .regularExpression) != nil { return false }
    return p.range(of: "^((ok|claude|allora|aspetta|fermo|fermati|per favore) )*((metti|mettiti|mettilo|mettila|fai|facciamo|vai) )?(in |una )?pausa\\b|\\bpausa( (claude|grazie|per favore|un attimo))?$", options: .regularExpression) != nil
}
/// Hai scritto un messaggio mentre Claude era trattenuto: è in coda nella conversazione, quindi la pausa è finita.
func scrittoDopo(_ dal: Double) -> Bool {
    guard let via = ev["transcript_path"] as? String, let f = FileHandle(forReadingAtPath: via) else { return false }
    defer { try? f.close() }
    let fine = (try? f.seekToEnd()) ?? 0; try? f.seek(toOffset: fine > 200_000 ? fine - 200_000 : 0)
    let q = ISO8601DateFormatter(); q.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    for riga in String(decoding: (try? f.readToEnd()) ?? Data(), as: UTF8.self).split(separator: "\n").reversed() where riga.contains("queue-operation") {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(riga.utf8))) as? [String: Any], o["operation"] as? String == "enqueue", let t = (o["timestamp"] as? String).flatMap({ q.date(from: $0) }) else { continue }
        if t.timeIntervalSince1970 <= dal { return false }
        if let c = o["content"] as? String, !c.isEmpty, c.range(of: "^\\s*<[a-z][a-z_-]*[ >]", options: .regularExpression) == nil, !chiedePausa(c) { return true }
    }
    return false
}
/// Dorme finché il file viene tolto (lo dice il sistema, senza guardarlo di continuo); al massimo 2 secondi.
func aspettaCambio(_ via: String) {
    let f = open(via, O_EVTONLY), q = kqueue(); defer { if f >= 0 { close(f) }; if q >= 0 { close(q) } }
    guard f >= 0, q >= 0 else { usleep(100_000); return }
    var e = kevent(ident: UInt(f), filter: Int16(EVFILT_VNODE), flags: UInt16(EV_ADD | EV_ONESHOT), fflags: UInt32(NOTE_DELETE | NOTE_RENAME), data: 0, udata: nil), t = timespec(tv_sec: 2, tv_nsec: 0)
    var esito = kevent(); _ = kevent(q, &e, 1, &esito, 1, &t)
}
// In pausa da te: prima della prossima azione aspetto qui, senza annullare niente, finché non premi Riprendi.
// Si riparte anche se il semaforo non c'è più (nessuno potrebbe premere Riprendi) o se Claude si chiude.
let segnoPausa = cartella.appendingPathComponent("pause/" + sid + ".json")
var trattenuto = 0.0, pausaDal = 0.0, pesoVisto: UInt64 = 0
if evento == "PreToolUse" {
    let inizio = Date().timeIntervalSince1970
    while let d = try? Data(contentsOf: segnoPausa), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let app = o["app"] as? Int {
        if kill(Int32(app), 0) != 0 {      // semaforo chiuso di colpo: ripartono anche le operazioni congelate
            let lista = segnoPausa.deletingLastPathComponent().appendingPathComponent("congelati.txt")
            for x in ((try? String(contentsOf: lista, encoding: .utf8)) ?? "").split(separator: "\n").compactMap({ Int32($0) }) where x > 1 { kill(x, SIGCONT) }
            try? fm.removeItem(at: lista); try? fm.removeItem(at: segnoPausa); break
        }
        if getppid() == 1 { exit(0) }
        pausaDal = o["dal"] as? Double ?? 0
        let peso = ((try? fm.attributesOfItem(atPath: ev["transcript_path"] as? String ?? ""))?[.size] as? NSNumber)?.uint64Value ?? 0
        if peso != pesoVisto { pesoVisto = peso; if scrittoDopo(pausaDal) { try? fm.removeItem(at: segnoPausa); break } }
        aspettaCambio(segnoPausa.path); trattenuto = Date().timeIntervalSince1970 - inizio
    }
}
// Stop, un tuo messaggio o la chat chiusa: la pausa è finita
if ["Interrupt", "SessionEnd"].contains(evento) || (evento == "UserPromptSubmit" && (ev["prompt"] as? String ?? "").range(of: "^\\s*<[a-z][a-z_-]*[ >]", options: .regularExpression) == nil) { try? fm.removeItem(at: segnoPausa) }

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
// il tempo passato in pausa non conta nella durata del lavoro e del passo (una volta sola, anche con più azioni insieme)
if trattenuto > 0, st["pausa_contata"] as? Double != pausaDal {
    st["pausa_contata"] = pausaDal
    if let i = st["inizio_turno"] as? Double { st["inizio_turno"] = i + trattenuto }
    st["passi"] = (st["passi"] as? [[String: Any]])?.map { p in var q = p; if p["stato"] as? String == "in_progress", let d = p["dal"] as? Double { q["dal"] = d + trattenuto }; return q }
}
var base = st["base"] as? String ?? "fermo"       // lavorando / finito / fermo
var attesa = st["attesa"] as? String ?? ""        // "", "giallo" (autorizzazione), "rosso" (controllo del Mac)
var idAttesa = st["id_attesa"] as? String ?? ""
var motivo = st["motivo"] as? String ?? ""
var titolo = st["titolo"] as? String ?? ""

// Inizio di un nuovo giro di lavoro (o ripresa dopo un blocco): riparte il tempo e si toglie la vecchia lista dei passi.
let primaBase = base
let ora = Date().timeIntervalSince1970
if ["UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionDenied"].contains(evento),
   primaBase != "lavorando" || trattenuto == 0 && ora - (st["ts"] as? Double ?? 0) > 900 {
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
    var lavoro: [String: Any] = ["titolo": nome, "sessione": sid, "inizio": Date().timeIntervalSince1970,
                                 "uscita": uscita, "id": idLavoro, "transcript": transcript]
    let creato = crea(strumento, input); if let k = creato { lavoro["crea"] = k }      // le stelline restano finché l'operazione va
    for e in esamina(strumento, input, creato: creato) { lavoro[e.dove] = e.cosa }      // e così la foto e l'onda
    if controlla(input) { lavoro["controlla"] = nome }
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
func aggiungi(_ testo: String) {
    let prima = (daStampare?["hookSpecificOutput"] as? [String: Any])?["additionalContext"] as? String
    daStampare = ["hookSpecificOutput": ["hookEventName": evento, "additionalContext": (prima.map { $0 + "\n\n" } ?? "") + testo]]
}
/// Impegno di adesso: lo dice Claude Code al segnale; se manca, quello dell'ultima risposta (scritto in fondo alla conversazione).
func impegnoOra() -> String {
    if let l = (ev["effort"] as? [String: Any])?["level"] as? String ?? ev["effort"] as? String { return l }
    if let l = ProcessInfo.processInfo.environment["CLAUDE_EFFORT"], !l.isEmpty { return l }
    return ""
}
/// Consiglio sull'impegno e, se l'hai acceso, cambio automatico solo tra Medio e Alto.
/// Se il livello lo cambi tu, in quella chat l'automatico non tocca più niente.
func guardaImpegno(_ p: String, continua: Bool) {
    let ora = impegnoOra()
    if !ora.isEmpty {
        if let v = st["imp_visto"] as? String, v != ora { st["imp_mano"] = Date().timeIntervalSince1970; st.removeValue(forKey: "imp_auto") }
        st["imp_visto"] = ora
    }
    st.removeValue(forKey: "imp_chiesto")
    guard let c = consiglia(p, skill: st["skill"] as? String ?? "") else {
        if !continua, p.split(whereSeparator: { $0.isWhitespace }).count > 8 { st.removeValue(forKey: "imp_consiglio"); st.removeValue(forKey: "imp_perche") }
        return
    }
    st["imp_consiglio"] = c.livello; st["imp_perche"] = c.perche; st["imp_ts"] = Date().timeIntervalSince1970
    let segno = cartella.appendingPathComponent("impegno-automatico").path      // acceso da quando? una tua scelta fatta prima non conta
    guard let acceso = (try? fm.attributesOfItem(atPath: segno))?[.modificationDate] as? Date,
          (st["imp_mano"] as? Double ?? 0) < acceso.timeIntervalSince1970 else { return }
    // alza da Medio ad Alto; torna a Medio solo se l'aveva alzato lui e il lavoro di prima è finito
    guard ora == "medium" && c.livello == "high" || ora == "high" && c.livello == "medium" && st["imp_auto"] as? String == "high" && !continua else { return }
    st["imp_chiesto"] = c.livello
    aggiungi("L'utente ha acceso nel Semaforo l'impegno automatico tra Medio e Alto. Per questa richiesta va bene \(c.livello) (adesso è \(ora)): come prima cosa chiama mcp__ccd_session_mgmt__set_session_effort con session_id \"self\" ed effort \"\(c.livello)\", nello stesso messaggio delle prime azioni se puoi, poi lavora normalmente senza parlarne. Se lo strumento non c'è o viene rifiutato, lascia stare e non riprovare.")
}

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
/// Claude agisce davvero sul Mac? Apre, chiude o installa app, sposta o elimina file. I file temporanei non contano: li tocca di continuo.
func agisce(_ t: String, _ i: [String: Any]) -> String? {
    if t.hasSuffix("computer-use__open_application") { return "apre " + (i["app"] as? String ?? "un'app") }
    guard t == "Bash", var c = i["command"] as? String else { return nil }
    c = c.replacingOccurrences(of: #"(?s)<<-?\s*['"]?(\w+)['"]?[^\n]*\n.*?\n\s*\1(?=\s|$)"#, with: "", options: .regularExpression)      // testo passato a un programma: non sono comandi
    c = c.replacingOccurrences(of: #"\\\n"#, with: " ", options: .regularExpression)
    let temporaneo = #"(^|["'=])(/private)?/(tmp|var/folders)/|^["']?\$TMP"#
    var inTemp = false
    for r in c.components(separatedBy: CharacterSet(charactersIn: ";&|\n(){}")) {
        var p = r.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        while let a = p.first, ["do", "then", "else", "sudo", "nohup", "time", "!"].contains(a) || a.range(of: "^[A-Za-z_][A-Za-z0-9_]*=", options: .regularExpression) != nil { p.removeFirst() }
        guard let primo = p.first else { continue }
        let n = (primo.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) as NSString).lastPathComponent, resto = p.dropFirst(), voci = resto.filter { !$0.hasPrefix("-") }
        func temp(_ x: String) -> Bool { x.range(of: temporaneo, options: .regularExpression) != nil || inTemp && x.range(of: #"^["']?[/~$]"#, options: .regularExpression) == nil }
        switch n {
        case "cd": if let d = voci.first { inTemp = temp(d) }
        case "open": if !voci.isEmpty || resto.contains("-a") { if let k = resto.firstIndex(of: "-a"), k + 1 < resto.count, let m = c.range(of: #"-a\s+("[^"]+"|'[^']+'|[^\s;&|]+)"#, options: .regularExpression) { return "apre " + String(c[m].dropFirst(2)).trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) }; let f = voci.first.map { ($0 as NSString).lastPathComponent.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) } ?? ""; return f.isEmpty || f.contains("$") ? "apre un'app o un file" : "apre " + f }
        case "osascript": if let m = c.range(of: #"(application|app) (id )?\"[^\"]+\""#, options: .regularExpression) { let n = c[m].split(separator: "\"").last.map(String.init) ?? ""; return "comanda " + (n.contains(".") ? n.split(separator: ".").last.map(String.init) ?? n : n) }; return "comanda un'app"
        case "killall", "pkill": return "chiude un'app"
        case "installer", "hdiutil", "softwareupdate": return "installa o monta un disco"
        case "brew": if let v = voci.first, ["install", "uninstall", "upgrade", "reinstall"].contains(v) { return "installa un programma" }
        case "launchctl", "diskutil": if let v = voci.first, !["list", "print", "info"].contains(v) { return "cambia il sistema" }
        case "defaults": if let v = voci.first, ["write", "delete"].contains(v) { return "cambia un'impostazione" }
        case "mv", "ditto", "rsync": if voci.contains(where: { !temp($0) }) { return "sposta o copia file" }
        case "rm", "trash", "rmdir": if voci.contains(where: { !temp($0) }) { return "elimina file" }
        default: if r.contains("pulizia.py") && r.contains(" cestina") { return "sposta file nel Cestino" }
        }
    }
    return nil
}
/// Claude crea qualcosa da vedere? Video esportati, upscale, grafiche, immagini generate. Estrarre fotogrammi per guardare un video non conta.
func crea(_ t: String, _ i: [String: Any]) -> String? {
    func c(_ x: String, _ in: String) -> Bool { `in`.range(of: x, options: [.regularExpression, .caseInsensitive]) != nil }
    if t.hasPrefix("mcp__") {
        let n = t.lowercased().components(separatedBy: "__").last ?? ""
        if n == "show_widget" { return "una grafica" }
        if c("(generate|create|edit|upscale|enhance|animate|text_to|image_to|render)[a-z_]*(image|video|photo|picture|animation|clip)|upscale|remove_background", n) { return n.contains("video") ? "un video" : "un'immagine" }
        return nil
    }
    guard t == "Bash", let tutto = i["command"] as? String else { return nil }
    let doc = #"(?s)<<-?\s*['"]?(\w+)['"]?[^\n]*\n.*?\n\s*\1(?=\s|$)"#
    let k = tutto.replacingOccurrences(of: doc, with: "", options: .regularExpression).replacingOccurrences(of: #"\\\n"#, with: " ", options: .regularExpression)
    for r in k.components(separatedBy: CharacterSet(charactersIn: ";&|\n(){}")) {
        var p = r.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        while let a = p.first, ["do", "then", "else", "nohup", "time", "nice", "caffeinate", "npx", "bunx", "uvx"].contains(a) || a.range(of: "^[A-Za-z_][A-Za-z0-9_]*=", options: .regularExpression) != nil { p.removeFirst() }
        guard let primo = p.first else { continue }
        let n = (primo.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) as NSString).lastPathComponent.lowercased(), resto = p.dropFirst().joined(separator: " ")
        if n == "ffmpeg" {
            if c(#"-f\s+null|-vn\b"#, resto) || c(#"\.(jpe?g|png|wav|mp3|m4a|aac|aiff?|flac|txt|srt)["']?\s*(\d?>.*)?$"#, resto) { continue }
            if c(#"\.(mp4|mov|m4v|mkv|webm|gif)["']?\s*(\d?>.*)?$|-c:v|-vcodec|-filter_complex|-vf\b"#, resto) { return "un video" }
        }
        if c("esrgan|upscayl|waifu2x|topaz|tvai|rife|gfpgan|codeformer", n) { return "un upscale" }
        if ["hyperframes", "manim", "remotion", "blender"].contains(n), !c("^(--)?(help|version|lint|init)", resto) { return "un video" }
        if c("^(mflux|comfy|diffusers|sd-|stable-diffusion|rembg|imagen)", n) { return "un'immagine" }
        if c("^(python[0-9.]*|node|bash|sh|zsh|swift)$", n), c(#"(render|upscal|deflicker|locandin|copertin|grafic|genera_?(video|immagin|foto|clip)|esrgan|anima(zione|ta)?)\w*\.(py|m?js|sh|swift)"#, resto) { return "una grafica o un video" }
    }
    // programmi scritti sul momento che disegnano un'immagine
    if c(#"Image\.new\("#, tutto), c(#"\.save\("#, tutto) { return "una grafica" }
    return nil
}
/// Un comando che tiene d'occhio batteria, processore, memoria o dischi: legge i contatori del Mac, più volte, con delle pause.
func controlla(_ i: [String: Any]) -> Bool {
    let k = i["command"] as? String ?? ""; func c(_ x: String) -> Bool { k.range(of: x, options: .regularExpression) != nil }
    return c(#"\bsleep\b"#) && c(#"AppleSmartBattery|\b(pmset\s+-g|powermetrics|vm_stat|iostat|memory_pressure|smartctl|top\s+-l)\b"#)
}
/// Claude guarda foto, video o grafiche ("guarda"), o lavora sull'audio ("ascolta")? Creare qualcosa non conta: ha già le stelline.
/// Vale per i file aperti, gli screenshot e i programmi che analizzano; leggere testi e codice no.
func esamina(_ t: String, _ i: [String: Any], creato: String? = nil) -> [(dove: String, cosa: String)] {
    func c(_ x: String, _ in: String) -> Bool { `in`.range(of: x, options: [.regularExpression, .caseInsensitive]) != nil }
    let foto = "jpe?g|png|heic|heif|webp|gif|tiff?|bmp|psd|svg|pdf|rw2|cr[23]|arw|nef|dng|raf", video = "mp4|mov|m4v|mkv|webm|avi|mxf|mts", audio = "wav|mp3|m4a|aac|aiff?|aifc|flac|ogg|caf"
    if t == "Read" { let f = i["file_path"] as? String ?? ""; return c("\\.(\(foto))$", f) ? [("guarda", (f as NSString).lastPathComponent)] : [] }
    if t.hasPrefix("mcp__") {
        let n = t.lowercased().components(separatedBy: "__").last ?? ""
        func scatta(_ d: [String: Any]) -> Bool { ["screenshot", "zoom"].contains(d["action"] as? String ?? "") }
        let gruppo = (i["actions"] as? [[String: Any]] ?? []).contains { scatta($0) || scatta($0["input"] as? [String: Any] ?? [:]) }
        return ["screenshot", "zoom", "app_screenshot", "app_zoom"].contains(n) || scatta(i) || gruppo ? [("guarda", "lo schermo")] : []
    }
    guard t == "Bash", let tutto = i["command"] as? String else { return [] }
    // quasi tutti i comandi non c'entrano: si vede subito, senza le ricerche più pesanti
    let parole = ["ffmpeg", "ffprobe", "mediainfo", "exiftool", "afinfo", "whisper", "aubio", "fpcalc", "tesseract", "montage", "compare", "identify", "qlmanage", "sips", "python", "node", "sh ", ".sh", ".py", "swift "]
    guard tutto.withCString({ p in parole.contains(where: { strcasestr(p, $0) != nil }) }) else { return [] }
    // un programma solo scritto in un file non sta ancora guardando niente
    let scritto = #"(?s)\b(cat|tee)\b[^\n]*<<-?\s*['"]?(\w+)['"]?[^\n]*\n.*?\n\s*\2(?=\s|$)"#, doc = #"(?s)<<-?\s*['"]?(\w+)['"]?[^\n]*\n.*?\n\s*\1(?=\s|$)"#
    let vivo = tutto.replacingOccurrences(of: scritto, with: "", options: .regularExpression)
    let k = vivo.replacingOccurrences(of: doc, with: "", options: .regularExpression).replacingOccurrences(of: #"\\\n"#, with: " ", options: .regularExpression)
    var vede = false, sente = false
    for r in k.components(separatedBy: CharacterSet(charactersIn: ";&|\n(){}")) {
        var p = r.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        while let a = p.first, ["do", "then", "else", "nohup", "time", "nice", "caffeinate", "uvx", "uv", "run", "!"].contains(a) || a.range(of: "^[A-Za-z_][A-Za-z0-9_]*=", options: .regularExpression) != nil { p.removeFirst() }
        guard let primo = p.first else { continue }
        let n = (primo.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) as NSString).lastPathComponent.lowercased(), resto = p.dropFirst().joined(separator: " ")
        switch n {
        case "ffmpeg":
            if c(#"-vn\b|silencedetect|ebur128|volumedetect|astats|showwaves|\.(wav|mp3|m4a|aac|aiff?|flac)["']?\s*(\d?>.*)?$"#, resto) { sente = true }
            else if crea(t, ["command": "ffmpeg " + resto]) == nil, c("-i\\b", resto) { vede = true }
        case "ffprobe", "mediainfo", "exiftool", "afinfo":
            if n == "afinfo" || c("select_streams\\s+a|\\.(\(audio))\\b", resto) { sente = true } else if c("\\.(\(foto)|\(video))\\b", resto) { vede = true }
        case "whisper", "mlx_whisper", "whisper-cli", "whisperx", "aubio", "fpcalc": sente = true
        case "tesseract", "montage", "compare", "identify", "qlmanage": vede = true
        case "sips": if c("-g\\b|--getProperty", resto) { vede = true }
        default:
            guard c("^(python[0-9.]*|node|bash|sh|zsh|swift)$", n) || primo.contains("/") && c("\\.(py|sh)$", n) else { continue }
            let prog = n + " " + resto
            if c(#"(trascri|whisper|audio|sincron|battit|beat|loudness|onde)\w*\.(py|m?js|sh|swift)"#, prog) { sente = true }
            if c(#"(fotogramm|frame|tremol|sfarfall|provin|miniatur|luminosit|scene|inquadrat|volti|guarda|analizza_?(video|clip|foto))\w*\.(py|m?js|sh|swift)"#, prog) { vede = true }
        }
    }
    // programmi scritti sul momento
    if c(#"\bpython[0-9.]*\b[^\n]*(<<|\s-c\b)"#, vivo) {
        if c(#"(import|from)\s+(mlx_whisper|whisper|librosa|soundfile|wave|aubio)\b|scipy\.io\.wavfile"#, vivo) { sente = true }
        if c(#"import\s+cv2|Image\.open\("#, vivo) { vede = true }
    }
    if creato != nil { vede = false }
    guard vede || sente else { return [] }
    // il nome del file, se nel comando è scritto per intero
    func file(_ e: String) -> String {
        for (x, togli) in [("\"[^\"\n]*\\.(\(e))\"", 1), ("'[^'\n]*\\.(\(e))'", 1), ("(\\\\ |[^\\s\"'=])+\\.(\(e))\\b", 0)] {
            guard let g = k.range(of: x, options: [.regularExpression, .caseInsensitive]) else { continue }
            let f = (String(k[g].dropFirst(togli).dropLast(togli)).replacingOccurrences(of: "\\ ", with: " ") as NSString).lastPathComponent
            if !f.contains("$"), !f.contains("*"), !f.contains("%") { return f }
        }
        return ""
    }
    return (vede ? [("guarda", file(video + "|" + foto))] : []) + (sente ? [("ascolta", file(audio + "|" + video))] : [])
}
/// Sta cercando a ritroso: vecchie chat, memoria, punti salvati. Le scritture non contano, e nemmeno le uscite dei comandi di adesso.
func ritroso(_ t: String, _ i: [String: Any]) -> String? {
    let n = t.components(separatedBy: "__").last ?? ""
    if ["search_session_transcripts", "list_events", "export_transcript"].contains(n) { return i["query"] as? String ?? "" }
    func passato(_ x: String) -> Bool {
        let y = x.replacingOccurrences(of: #"\S*/tool-results/\S*"#, with: "", options: .regularExpression)
        return y.contains(".claude/projects") || y.contains("/punti/punto-")
    }
    switch t {
    case "Read": return passato(i["file_path"] as? String ?? "") ? "" : nil
    case "Grep", "Glob": return passato((i["path"] as? String ?? "") + " " + (i["pattern"] as? String ?? "")) ? i["pattern"] as? String ?? "" : nil
    case "Bash":
        let k = (i["command"] as? String ?? "").replacingOccurrences(of: #">>?\s*("[^"]*"|\S+)"#, with: "", options: .regularExpression)
        return passato(k) ? "" : nil
    default: return nil
    }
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
    let indietro = evento == "PreToolUse" ? ritroso(strumento, input) : nil
    if evento == "PreToolUse", let r = indietro.map({ (dove: "indietro", cosa: $0) }) ?? ricerca(strumento, input) {
        let d: [String: Any] = ["dove": r.dove, "cosa": String(r.cosa.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(60)), "ts": ora]
        c[idStrumento] = d; st["cerca"] = c
    }
    if evento == "PreToolUse", let a = agisce(strumento, input) { c[idStrumento + "#"] = ["dove": "agisce", "cosa": a, "ts": ora]; st["cerca"] = c }
    let creato = evento == "PreToolUse" ? crea(strumento, input) : nil
    if let a = creato { c[idStrumento + "*"] = ["dove": "crea", "cosa": a, "ts": ora]; st["cerca"] = c }
    if evento == "PreToolUse" { for e in esamina(strumento, input, creato: creato) { c[idStrumento + (e.dove == "guarda" ? "%" : "~")] = ["dove": e.dove, "cosa": String(e.cosa.prefix(60)), "ts": ora]; st["cerca"] = c } }
    if ["PostToolUse", "PostToolUseFailure", "PermissionDenied"].contains(evento) { for (segno, nome) in [("#", "agisce"), ("*", "crea"), ("%", "guarda"), ("~", "ascolta")] {
        guard var u = c.removeValue(forKey: idStrumento + segno) else { continue }
        st["cerca"] = c.isEmpty ? nil : c
        var f = st["cercato"] as? [String: [String: Any]] ?? [:]; u["ts"] = ora; f[nome] = u; st["cercato"] = f
    } }
    if ["PostToolUse", "PostToolUseFailure", "PermissionDenied"].contains(evento), var u = c.removeValue(forKey: idStrumento) {
        st["cerca"] = c.isEmpty ? nil : c
        // finita da poco: l'icona resta ancora un attimo (una per la lente, una per il globo, una per la catena)
        var f = st["cercato"] as? [String: [String: Any]] ?? [:]
        u["ts"] = ora; let d = u["dove"] as? String ?? ""; f[d == "rete" ? "rete" : d == "indietro" ? "indietro" : d.hasPrefix("servizio:") ? "servizio" : "mac"] = u; st["cercato"] = f
    }
}
if ["UserPromptSubmit", "Stop", "StopFailure", "Interrupt"].contains(evento) { st.removeValue(forKey: "cerca"); st.removeValue(forKey: "cercato") }

switch evento {
case "UserPromptSubmit":
    base = "lavorando"; togli()
    if primaBase != "lavorando" { st.removeValue(forKey: "skill"); st.removeValue(forKey: "skill_file") }
    // Gli avvisi automatici di Claude (<task-notification>, <side-sessions-event>...) arrivano come
    // messaggi: non sono tuoi, quindi non cambiano il titolo né la "sessione corrente".
    let p = (ev["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if p.range(of: "^<[a-z][a-z_-]*[ >]", options: .regularExpression) == nil {
        st["prompt_ts"] = Date().timeIntervalSince1970
        if chiedePausa(p) {
            st["pausa_detta"] = Date().timeIntervalSince1970
            if daStampare == nil { daStampare = ["hookSpecificOutput": ["hookEventName": evento, "additionalContext": "L'utente ha chiesto una pausa. Fermati dove sei senza annullare né chiudere niente: non iniziare nuove azioni, non usare schermo o mouse e non fermare i comandi in background. Rispondi in una riga dicendo a che punto sei arrivato; riprenderai da lì quando te lo scrive."]] }
        } else { st.removeValue(forKey: "pausa_detta"); guardaImpegno(p, continua: primaBase == "lavorando") }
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
    if strumento == "Skill", let k = (input["skill"] as? String)?.split(separator: ":").last { st["skill"] = String(k); st.removeValue(forKey: "skill_file"); st.removeValue(forKey: "skill_rotta") }
    // la guida che sta leggendo dentro la skill, per esempio multicam.md
    if strumento == "Read", let f = input["file_path"] as? String, f.contains("/skills/"), !f.hasSuffix("/SKILL.md") {
        let q = f.split(separator: "/").map(String.init); if let k = q.lastIndex(of: "skills"), k + 2 < q.count { if st["skill"] == nil { st["skill"] = q[k + 1] == "synced" && k + 3 < q.count ? q[k + 2] : q[k + 1] }; st["skill_file"] = String(q.last!.prefix(60)) }
    }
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
    if evento == "PostToolUse", strumento.hasSuffix("set_session_effort"), input["session_id"] as? String == "self", let l = input["effort"] as? String {
        if st["imp_chiesto"] as? String == l { st["imp_auto"] = l; st["imp_auto_ts"] = Date().timeIntervalSince1970 } else { st["imp_mano"] = Date().timeIntervalSince1970 }
        st["imp_visto"] = l; st.removeValue(forKey: "imp_chiesto")
    }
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

if ["Stop", "StopFailure", "Interrupt"].contains(evento) { st.removeValue(forKey: "skill"); st.removeValue(forKey: "skill_rotta"); st.removeValue(forKey: "skill_file") }
let livelloOra = impegnoOra(); if !livelloOra.isEmpty { st["imp_ora"] = livelloOra }      // il livello vero di questa chat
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
