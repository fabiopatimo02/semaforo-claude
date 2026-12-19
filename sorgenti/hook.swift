// Semaforo di Claude: ricevitore dei segnali (hook) di Claude Code.
// Claude lo lancia a ogni evento della sessione e gli passa i dettagli in JSON.
// Lui aggiorna ~/.claude/semaforo/sessioni/<id sessione>.json, che l'app nella
// barra dei menu legge. Non stampa mai niente ed esce sempre con 0, così non
// può mai bloccare o rallentare Claude.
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

switch evento {
case "UserPromptSubmit":
    base = "lavorando"; togli()
    // Gli avvisi automatici di Claude (<task-notification>, <side-sessions-event>...) arrivano come
    // messaggi: non sono tuoi, quindi non cambiano il titolo né la "sessione corrente".
    let p = (ev["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if p.range(of: "^<[a-z][a-z_-]*[ >]", options: .regularExpression) == nil {
        st["prompt_ts"] = Date().timeIntervalSince1970
        let pulito = p.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        if !pulito.isEmpty { titolo = String(pulito.prefix(60)) }
    }
case "PreToolUse":
    base = "lavorando"
    if strumento.hasSuffix("update_plan") { aggiornaPiano() }
    if let (colore, perche) = richiesta(strumento, input) {
        metti(colore, idStrumento.isEmpty ? "strumento" : idStrumento, perche)
    } else if idAttesa == "permesso" {
        togli()
    }
case "PostToolUse", "PostToolUseFailure", "PermissionDenied":
    base = "lavorando"
    if evento == "PostToolUse" { registraLavoroInBackground() }
    if idAttesa == "permesso" || idAttesa == "strumento" || (!idStrumento.isEmpty && idAttesa == idStrumento) { togli() }
case "PermissionRequest":
    metti("giallo", idStrumento.isEmpty ? "permesso" : idStrumento, "chiede il permesso per " + nomeStrumento(strumento))
case "Notification":
    let tipo = (ev["notification_type"] as? String ?? "").lowercased()
    let msg = (ev["message"] as? String ?? "").lowercased()
    if (tipo.contains("permission") || tipo.contains("elicitation") || (tipo.isEmpty && msg.contains("permission"))) && attesa.isEmpty {
        metti("giallo", "permesso", "aspetta un tuo permesso")
    }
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
    if !nuova { exit(0) }
    base = "fermo"; togli()
default:
    exit(0)
}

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
exit(0)
