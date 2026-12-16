// Semaforo Interruttore: preme pulsanti e interruttori nell'app Claude per conto del semaforo
// (per ora: spegnere il Remote Control). Serve il permesso Accessibilità.
// Uso (da `open -n -a … --args`):
//   --dump <file>                      scrive l'elenco degli elementi dell'app Claude
//   --passi <file-esito> <passo>...    passo = premi:<ruolo|*>:<testo>  spegni:<ruolo|*>:<testo>  attendi:<secondi>
import AppKit

let args = Array(CommandLine.arguments.dropFirst())
func scrivi(_ testo: String, _ file: String) { try? testo.write(toFile: file, atomically: true, encoding: .utf8) }
let fileEsito = args.count >= 2 ? args[1] : NSTemporaryDirectory() + "interruttore.txt"

let fiducia = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
guard fiducia else { scrivi("permesso mancante", fileEsito); exit(2) }
guard let claude = NSRunningApplication.runningApplications(withBundleIdentifier: "com.anthropic.claudefordesktop").first else {
    scrivi("Claude non è aperto", fileEsito); exit(3)
}
let radice = AXUIElementCreateApplication(claude.processIdentifier)
AXUIElementSetAttributeValue(radice, "AXManualAccessibility" as CFString, kCFBooleanTrue)   // Electron: mostra la pagina
Thread.sleep(forTimeInterval: 0.6)

func attr(_ e: AXUIElement, _ k: String) -> CFTypeRef? { var v: CFTypeRef?; AXUIElementCopyAttributeValue(e, k as CFString, &v); return v }
func testo(_ e: AXUIElement, _ k: String) -> String { (attr(e, k) as? String) ?? "" }
func figli(_ e: AXUIElement) -> [AXUIElement] { (attr(e, "AXChildren") as? [AXUIElement]) ?? [] }
func etichetta(_ e: AXUIElement) -> String {
    [testo(e, "AXTitle"), testo(e, "AXDescription"), testo(e, "AXValue"), testo(e, "AXHelp")].filter { !$0.isEmpty }.joined(separator: " | ")
}
func valore(_ e: AXUIElement) -> Int? { (attr(e, "AXValue") as? NSNumber)?.intValue }

func visita(_ e: AXUIElement, _ d: Int = 0, _ f: (AXUIElement, Int) -> Bool) -> Bool {
    if d > 80 { return false }
    if f(e, d) { return true }
    for c in figli(e) where visita(c, d + 1, f) { return true }
    return false
}

func cerca(_ ruolo: String, _ t: String, attesa: Double = 4) -> AXUIElement? {
    let fine = Date().addingTimeInterval(attesa)
    repeat {
        var trovato: AXUIElement?
        _ = visita(radice) { e, _ in
            if ruolo != "*" && testo(e, "AXRole") != ruolo { return false }
            if etichetta(e).lowercased().contains(t.lowercased()) { trovato = e; return true }
            return false
        }
        if let trovato { return trovato }
        Thread.sleep(forTimeInterval: 0.3)
    } while Date() < fine
    return nil
}

if args.first == "--dump" {
    var righe: [String] = []
    _ = visita(radice) { e, d in
        let r = testo(e, "AXRole"), et = etichetta(e)
        if !et.isEmpty || ["AXButton", "AXCheckBox", "AXSwitch", "AXRow", "AXLink"].contains(r) {
            righe.append(String(repeating: " ", count: min(d, 40)) + r + " " + testo(e, "AXSubrole") + " v=\(valore(e).map(String.init) ?? "") [" + String(et.prefix(140)) + "]")
        }
        return righe.count > 30000
    }
    scrivi(righe.joined(separator: "\n"), fileEsito); exit(0)
}

if args.first == "--passi" {
    var esito: [String] = []
    for p in args.dropFirst(2) {
        let parti = p.split(separator: ":", maxSplits: 2).map(String.init)
        switch parti.first {
        case "attendi": Thread.sleep(forTimeInterval: Double(parti.count > 1 ? parti[1] : "1") ?? 1)
        case "premi", "spegni":
            guard parti.count == 3, let e = cerca(parti[1], parti[2]) else { esito.append("non trovato: \(p)"); scrivi(esito.joined(separator: "\n"), fileEsito); exit(4) }
            if parti[0] == "spegni" && valore(e) == 0 { esito.append("già spento: \(parti[2])"); continue }
            AXUIElementPerformAction(e, kAXPressAction as CFString)
            Thread.sleep(forTimeInterval: 0.5)
            esito.append(parti[0] == "spegni" ? (valore(e) == 0 ? "spento: \(parti[2])" : "premuto, stato: \(valore(e).map(String.init) ?? "?")") : "premuto: \(parti[2])")
        default: esito.append("passo sconosciuto: \(p)")
        }
    }
    scrivi(esito.joined(separator: "\n"), fileEsito); exit(0)
}
scrivi("nessun comando", fileEsito)
