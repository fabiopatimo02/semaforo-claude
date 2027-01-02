// Semaforo di Claude: icona nella barra dei menu del Mac.
// Legge gli stati scritti dal ricevitore (semaforo-hook) in ~/.claude/semaforo/sessioni
// e accende il semaforo:
//   rosso che lampeggia  = mi serve il controllo del Mac
//   giallo che lampeggia = mi serve un'autorizzazione o una risposta
//   verde fisso          = ho finito, tocca a te
//   luce bianca che sale = sto lavorando
//   nessun semaforo      = sono fermo (solo crediti e contesto)
import IOKit.ps
import IOKit.pwr_mgt
import Network
import CoreAudio
import UserNotifications
import Cocoa
import ServiceManagement

enum Stato: Int, Comparable {
    case fermo = 0, pausa, lavorando, finito, operazione, crediti, errore, giallo, rosso
    static func < (a: Stato, b: Stato) -> Bool { a.rawValue < b.rawValue }
    var frase: String {
        switch self {
        case .rosso: return "Mi serve il controllo del Mac"
        case .giallo: return "Mi serve un'autorizzazione"
        case .finito: return "Ho finito, tocca a te"
        case .operazione: return "Puoi scrivermi, ma un'operazione è ancora in corso"
        case .crediti: return "Mi sono fermato: crediti finiti"
        case .errore: return "Mi sono fermato per un errore"
        case .lavorando: return "Sto lavorando"
        case .pausa: return "In pausa da te"
        case .fermo: return "Sono fermo"
        }
    }
    var colore: NSColor {
        switch self {
        case .rosso, .errore: return Colori.rosso
        case .giallo: return Colori.giallo
        case .finito: return Colori.verde
        case .operazione: return Colori.blu
        case .crediti: return Colori.giallo
        case .lavorando: return Colori.bianco
        case .fermo, .pausa: return NSColor(white: 0.5, alpha: 1)
        }
    }
}

enum Colori {
    static let rosso = NSColor(srgbRed: 1.00, green: 0.23, blue: 0.19, alpha: 1)
    static let giallo = NSColor(srgbRed: 1.00, green: 0.80, blue: 0.00, alpha: 1)
    static let verde = NSColor(srgbRed: 0.20, green: 0.84, blue: 0.35, alpha: 1)
    static let blu = NSColor(srgbRed: 0.14, green: 0.45, blue: 1.00, alpha: 1)      // più scuro di occhio e fumetto
    static let bianco = NSColor(srgbRed: 0.92, green: 0.95, blue: 1.00, alpha: 1)
}

struct Sessione {
    let id: String
    let stato: Stato
    let titolo: String
    let dettaglio: String
    let ts: Double
    var transcript = ""
    var promptTs: Double = 0
    var passi: [Passo] = []
    var inizioTurno: Double = 0
    var mouse: Double = 0         // ultima volta che Claude ha usato un'app in sottofondo col suo cursore
    var mouseApp = ""
    var muta = false              // blu senza suono (la chat era ferma, non ha appena risposto)
}

struct Passo {
    var testo: String
    var stato: String
    var dal: Double?
    var fatto: Double?
}

let cartellaSessioni = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/semaforo/sessioni")
let idClaude = "com.anthropic.claudefordesktop"
let minutiBlocco: Double = 15      // "sto lavorando" senza segnali da più di 15 min = fermo
let oreScadenza: Double = 12       // dopo 12 ore senza segnali una sessione si spegne
let oreElenco: Double = 24         // nel menu solo le sessioni delle ultime 24 ore

// MARK: - Disegno del semaforo

/// luci: 0 = rossa (in alto), 1 = gialla, 2 = verde (in basso). Valore = intensità 0...1.
func iconaSemaforo(_ luci: [Int: CGFloat], bianca: Int? = nil, blu: Bool = false, pausa: Bool? = nil, altezza: CGFloat = 22) -> NSImage {
    let k = altezza / 22
    let dim = NSSize(width: 12 * k, height: 22 * k)
    return NSImage(size: dim, flipped: true) { _ in
        let corpo = NSRect(x: 1.5 * k, y: 0.5 * k, width: 9 * k, height: 21 * k)
        let p = NSBezierPath(roundedRect: corpo, xRadius: 3 * k, yRadius: 3 * k)
        NSColor(white: 0.13, alpha: 1).setFill(); p.fill()
        NSColor(white: 0.62, alpha: 0.8).setStroke(); p.lineWidth = 0.8 * k; p.stroke()
        let colori = [Colori.rosso, Colori.giallo, Colori.verde]
        let d: CGFloat = 5.6 * k
        for i in 0..<3 {
            let cy = (0.5 + 21 * (CGFloat(i) + 0.5) / 3) * k
            let r = NSRect(x: 6 * k - d / 2, y: cy - d / 2, width: d, height: d)
            let c: NSColor
            if let pausa { c = Colori.bianco.withAlphaComponent(pausa ? 0.9 : 0.12) }      // in pausa: tutte e tre insieme, accese o spente
            else if bianca == i { c = Colori.bianco.withAlphaComponent(0.9) }
            else if blu && i == 2 { c = Colori.blu }
            else if let a = luci[i], a > 0 { c = colori[i].withAlphaComponent(a) }
            else { c = colori[i].withAlphaComponent(0.17) }
            c.setFill(); NSBezierPath(ovalIn: r).fill()
        }
        return true
    }
}

func icona(per stato: Stato, passo: Int, altezza: CGFloat = 22, alfa: CGFloat = 1) -> NSImage {
    let acceso = passo % 2 == 0
    switch stato {
    case .crediti: return iconaSemaforo([1: alfa], altezza: altezza)      // giallo fisso: come il rosso fisso, si è fermato
    case .errore: return iconaSemaforo([0: 1], altezza: altezza)      // rosso fisso
    case .rosso: return iconaSemaforo([0: acceso ? 1 : 0.3], altezza: altezza)
    case .giallo: return iconaSemaforo([1: acceso ? 1 : 0.3], altezza: altezza)
    case .finito: return iconaSemaforo([2: 1], altezza: altezza)
    case .operazione: return iconaSemaforo([:], blu: true, altezza: altezza)
    case .lavorando: return iconaSemaforo([:], bianca: 2 - ((passo / 2) % 3), altezza: altezza)
    case .pausa: return iconaSemaforo([:], pausa: acceso, altezza: altezza)
    case .fermo: return iconaSemaforo([:], altezza: altezza)
    }
}

func pallino(_ c: NSColor) -> NSImage {
    NSImage(size: NSSize(width: 12, height: 12), flipped: false) { r in
        c.setFill(); NSBezierPath(ovalIn: r.insetBy(dx: 1.5, dy: 1.5)).fill()
        NSColor(white: 0.4, alpha: 0.6).setStroke()
        let b = NSBezierPath(ovalIn: r.insetBy(dx: 1.5, dy: 1.5)); b.lineWidth = 0.5; b.stroke()
        return true
    }
}

func quando(_ ts: Double) -> String {
    let s = Date().timeIntervalSince1970 - ts
    if s < 60 { return "ora" }
    if s < 3600 { return "\(Int(s / 60)) min fa" }
    return "\(Int(s / 3600)) h fa"
}

/// Il Mac va a batteria? Allora le icone si aggiornano con metà della frequenza. Lo controllo ogni 10 secondi.
/// Prova: defaults write <app> provaBatteria -bool true
var aBatteriaLetto = (alle: -999.0, v: false)
var aBatteria: Bool {
    let t = ProcessInfo.processInfo.systemUptime
    if t - aBatteriaLetto.alle >= 10 {
        let s = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
        let tipo = s.flatMap { IOPSGetProvidingPowerSourceType($0)?.takeUnretainedValue() as String? }
        aBatteriaLetto = (t, tipo == "Battery Power" || ProcessInfo.processInfo.isLowPowerModeEnabled || UserDefaults.standard.bool(forKey: "provaBatteria"))
    }
    return aBatteriaLetto.v
}

/// All'accensione: se una delle altre barre non è partita da sola, la apre il semaforo (in sottofondo, solo una volta).
func riaccendiCompagne() {
    for (nome, id) in [("Export Final Cut", "com.exportfinalcut.app"), ("Velocità Rete", "com.velocitarete.app"),
                       ("Tempo Batteria", "com.tempobatteria.app"), ("Risorse Mac", "com.risorsemac.app")] {
        let u = URL(fileURLWithPath: NSHomeDirectory() + "/Applications/" + nome + ".app")
        guard FileManager.default.fileExists(atPath: u.path), NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else { continue }
        let c = NSWorkspace.OpenConfiguration(); c.activates = false
        NSWorkspace.shared.openApplication(at: u, configuration: c)
    }
}

// MARK: - Storico, ritorno, spazio sui dischi, microfono

struct Fatta: Codable { let id, titolo, esito, problema: String; let inizio, fine: Double
    var coda: String? = nil, sessione: String? = nil, transcript: String? = nil       // per la finestra che spiega gli errori
    var ripresa: Bool? = nil                                                          // interrotta, ma poi la chat è andata avanti
    /// Nello storico: oltre un minuto, oppure finita male (anche se breve).
    var importante: Bool { fine - inizio > 60 || esito == "errore" || esito == "interrotto" }
    var diDisco: Bool { esito == "errore" && ["errno 5]", "input/output error", "errno 6]", "device not configured"].contains { (problema + (coda ?? "")).lowercased().contains($0) } }
    /// Fermata apposta: lo dice l'esito, o il codice di un comando chiuso da fuori.
    var interrotta: Bool { esito == "interrotto" || (esito == "errore" && [130, 137, 143, 144].contains(cerca(#"exited with code (\d+)"#, coda ?? "").flatMap { Int($0[1]) } ?? 0)) }
    /// Le ultime righe si salvano subito: i file di uscita sono temporanei e spariscono.
    /// Per l'icona: "ripreso" = era interrotta, ma la chat è andata avanti.
    var esitoVisto: String { interrotta ? (ripresa == true ? "ripreso" : "interrotto") : esito }
    var chat: String?             // il nome della sessione di allora: resta anche se la chat viene eliminata
    mutating func completa(_ uscita: String, _ s: String, _ t: String) {
        sessione = s; transcript = t
        if esito == "errore" || esito == "interrotto" { coda = String(leggiPezzi(uscita, coda: 3000).coda.suffix(1500)) }
    }
}

/// Le operazioni finite, su disco (storico.json): restano anche dopo un riavvio.
final class Storico {
    static let io = Storico()
    let file = cartellaLavori.deletingLastPathComponent().appendingPathComponent("storico.json")
    private(set) var fatte: [Fatta] = []
    var registrati = Set<String>()
    var nomeChat: (String) -> String? = { _ in nil }, cambiato: () -> Void = {}
    var suDisco: (Fatta) -> Void = { _ in }       // un'operazione si è fermata perché un disco non si legge
    init() {
        if let d = try? Data(contentsOf: file), let v = try? JSONDecoder().decode([Fatta].self, from: d) { fatte = v.filter { $0.importante } }
        registrati = Set(fatte.map { $0.id })
        for k in fatte.indices where fatte[k].sessione == nil {      // voci salvate prima che esistesse la finestra
            if let d = try? Data(contentsOf: cartellaLavori.appendingPathComponent(fatte[k].id + ".json")), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                fatte[k].completa(o["uscita"] as? String ?? "", o["sessione"] as? String ?? "", o["transcript"] as? String ?? "")
            }
        }
    }
    func registra(_ lavori: [Lavoro]) {
        let ora = Date().timeIntervalSince1970; var nuove = false
        for l in lavori where !l.guardia && !registrati.contains(l.id) {
            guard let f = l.fine, l.esito != nil || ora - f > 120 else { continue }       // l'esito può arrivare un po' dopo
            registrati.insert(l.id)
            var x = Fatta(id: l.id, titolo: l.titolo, esito: l.esito ?? (l.errori > 0 ? "errore" : ""), problema: l.ultimoProblema, inizio: l.inizio, fine: f)
            if l.ripresa { x.ripresa = true }
            if x.importante {
                x.completa(l.uscita, l.sessione, l.transcript); x.chat = nomeChat(l.sessione); fatte.append(x); nuove = true
                if x.diDisco, ora - f < 300 { suDisco(x) }
            }
        }
        guard nuove else { return }
        fatte = Array(fatte.sorted { $0.fine < $1.fine }.suffix(500))      // qualche mese di lavoro, per i filtri della finestra
        scrivi()
    }
    func segnaRipresa(_ id: String) {
        guard let k = fatte.firstIndex(where: { $0.id == id }), fatte[k].ripresa != true else { return }
        fatte[k].ripresa = true; scrivi()
    }
    private func scrivi() {
        if let d = try? JSONEncoder().encode(fatte) { try? d.write(to: file, options: .atomic) }; cambiato()
    }
    static func segno(_ e: String) -> (String, NSColor) {
        e == "errore" ? ("xmark.circle.fill", rossoErrore) : e == "interrotto" ? ("exclamationmark.circle.fill", aranciaAvviso)
            : e == "ripreso" ? ("arrow.clockwise.circle.fill", grigioLeggibile)
            : e == "ok" ? ("checkmark.circle.fill", .systemGreen) : ("circle.dotted", grigioLeggibile)
    }
}

// MARK: - Finestra dello storico: tutte le operazioni finite, con filtri e dettagli

final class FinestraStorico: NSObject, NSWindowDelegate, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static let io = FinestraStorico()
    static let largo: CGFloat = 960, alto: CGFloat = 680
    var finestra: NSWindow?, dati: () -> [Fatta] = { Storico.io.fatte }, nomeDi: (Fatta) -> String = { $0.chat ?? "" }, apriChat: (String) -> Void = { _ in }, siApre: (String) -> Bool = { _ in false }
    var righe: [Fatta] = [], sessioni: [String] = [], scelta = ""
    let campo = NSSearchField(), stato = NSPopUpButton(), data = NSPopUpButton(), ora = NSPopUpButton(), chat = NSPopUpButton(), durata = NSPopUpButton()
    let giorno = NSDatePicker(), dalle = NSPopUpButton(), alle = NSPopUpButton(), alleTesto = NSTextField(labelWithString: "alle"), conto = NSTextField(labelWithString: ""), tavola = NSTableView(), scorri = NSScrollView(), vuoto = NSTextField(labelWithString: "Nessuna operazione con questi filtri")
    let dettaglio = NSTextView(), scorriDettaglio = NSScrollView()
    lazy var azzera = NSButton(title: "Azzera i filtri", target: self, action: #selector(azzeraFiltri))
    lazy var apriB = NSButton(title: "Apri la chat", target: self, action: #selector(vaiAllaChat))
    lazy var copiaB = NSButton(title: "Copia i dettagli", target: self, action: #selector(copia))
    static let parole = ["ok": "Riuscita", "errore": "Errore", "interrotto": "Interrotta", "ripreso": "Interrotta, poi ripresa", "": "Senza esito"]
    static func parola(_ f: Fatta) -> String { parole[f.esitoVisto] ?? "Senza esito" }
    static func formato(_ s: String) -> DateFormatter { let d = DateFormatter(); d.locale = Locale(identifier: "it_IT"); d.dateFormat = s; return d }
    static let gg = formato("EEE d MMM yyyy"), hm = formato("HH:mm"), hms = formato("HH:mm:ss"), lungo = formato("EEEE d MMMM yyyy")
    static func quanto(_ s: Double) -> String { let n = Int(max(1, s.rounded())); return n < 60 ? "\(n) s" : n < 3600 ? "\(n / 60) min" + (n % 60 == 0 ? "" : " \(n % 60) s") : "\(n / 3600) h" + (n % 3600 / 60 == 0 ? "" : " \(n % 3600 / 60) min") }

    func apri() {
        if finestra == nil { finestra = costruisci(); finestra?.center() }
        aggiorna(); NSApp.activate(ignoringOtherApps: true); finestra?.makeKeyAndOrderFront(nil); finestra?.orderFrontRegardless()
    }
    func windowWillClose(_ n: Notification) { finestra = nil; righe = []; scelta = "" }

    func costruisci() -> NSWindow {
        let L = Self.largo, H = Self.alto
        let w = FinestraScrivibile(contentRect: NSRect(x: 0, y: 0, width: L, height: H), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "Storico delle operazioni"; w.isReleasedWhenClosed = false; w.delegate = self
        let v = NSView(frame: NSRect(x: 0, y: 0, width: L, height: H)); w.contentView = v
        campo.frame = NSRect(x: 20, y: H - 50, width: L - 40, height: 32); campo.controlSize = .large; campo.font = .systemFont(ofSize: 15); campo.placeholderString = "Cerca per nome, sessione o errore"; campo.delegate = self
        func riempi(_ p: NSPopUpButton, _ t: [String]) { p.removeAllItems(); p.addItems(withTitles: t); p.target = self; p.action = #selector(cambiato) }
        riempi(stato, ["Tutti gli stati", "Riuscite", "Con errori", "Interrotte", "Interrotte e riprese", "Senza esito"])
        riempi(data, ["Tutte le date", "Oggi", "Ieri", "Ultimi 7 giorni", "Ultimi 30 giorni", "Un giorno preciso…"])
        riempi(ora, ["Tutte le ore", "Mattina (6-12)", "Pomeriggio (12-18)", "Sera (18-24)", "Notte (0-6)", "Un orario preciso…"])
        riempi(durata, ["Tutte le durate", "Meno di 5 min", "Da 5 a 30 min", "Più di 30 min"])
        riempi(dalle, (0..<24).map { "\($0):00" }); riempi(alle, (1...24).map { "\($0):00" }); dalle.selectItem(at: 9); alle.selectItem(at: 17)
        chat.target = self; chat.action = #selector(cambiato); chat.menu?.autoenablesItems = false
        giorno.datePickerStyle = .textFieldAndStepper; giorno.datePickerElements = .yearMonthDay; giorno.locale = Locale(identifier: "it_IT"); giorno.dateValue = Date(); giorno.maxDate = Date(); giorno.target = self; giorno.action = #selector(cambiato)
        var x: CGFloat = 18; for (p, l) in [(stato, 150.0), (data, 160), (ora, 165), (durata, 145), (chat, 300)] { p.frame = NSRect(x: x, y: H - 86, width: l, height: 26); x += l + 1 }
        giorno.frame = NSRect(x: 172, y: H - 116, width: 120, height: 24); dalle.frame = NSRect(x: 330, y: H - 117, width: 78, height: 26); alleTesto.frame = NSRect(x: 410, y: H - 112, width: 28, height: 17); alle.frame = NSRect(x: 438, y: H - 117, width: 78, height: 26)
        conto.textColor = .secondaryLabelColor; conto.lineBreakMode = .byTruncatingTail; azzera.bezelStyle = .rounded; azzera.controlSize = .small; azzera.font = .systemFont(ofSize: 11.5)
        for (id, t, l) in [("stato", "Stato", 118.0), ("titolo", "Operazione", 262), ("chat", "Sessione", 160), ("giorno", "Giorno", 98), ("inizio", "Inizio", 48), ("fine", "Fine", 48), ("durata", "Durata", 72)] {
            let c = NSTableColumn(identifier: .init(id)); c.title = t; c.width = l; c.minWidth = 40; c.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: ["stato", "titolo", "chat"].contains(id)); tavola.addTableColumn(c) }
        tavola.sortDescriptors = [NSSortDescriptor(key: "giorno", ascending: false)]; tavola.dataSource = self; tavola.delegate = self; tavola.rowHeight = 26; tavola.style = .inset; tavola.allowsEmptySelection = true; tavola.target = self; tavola.doubleAction = #selector(vaiAllaChat)
        scorri.documentView = tavola; scorri.hasVerticalScroller = true; scorri.autohidesScrollers = true; scorri.borderType = .noBorder
        vuoto.alignment = .center; vuoto.textColor = .secondaryLabelColor
        dettaglio.isEditable = false; dettaglio.drawsBackground = false; dettaglio.textContainerInset = NSSize(width: 4, height: 6); dettaglio.autoresizingMask = .width; dettaglio.frame = NSRect(x: 0, y: 0, width: L - 40, height: 150); scorriDettaglio.documentView = dettaglio; scorriDettaglio.hasVerticalScroller = true; scorriDettaglio.autohidesScrollers = true; scorriDettaglio.drawsBackground = false
        scorriDettaglio.frame = NSRect(x: 20, y: 52, width: L - 40, height: 156)
        for b in [apriB, copiaB] { b.bezelStyle = .rounded }; FinestraRicerca.icona(apriB, "bubble.left"); FinestraRicerca.icona(copiaB, "doc.on.doc"); apriB.frame = NSRect(x: L / 2 - 150, y: 14, width: 145, height: 28); copiaB.frame = NSRect(x: L / 2 + 5, y: 14, width: 145, height: 28)
        let filo = NSBox(frame: NSRect(x: 20, y: 212, width: L - 40, height: 1)); filo.boxType = .separator
        for z in [campo, stato, data, ora, durata, chat, giorno, dalle, alleTesto, alle, conto, azzera, scorri, vuoto, filo, scorriDettaglio, apriB, copiaB] as [NSView] { v.addSubview(z) }
        w.initialFirstResponder = campo; disponi(); return w
    }
    /// La riga del giorno e dell'orario precisi compare solo quando serve.
    func disponi() {
        let H = Self.alto, L = Self.largo, g = data.indexOfSelectedItem == 5, o = ora.indexOfSelectedItem == 5, giu: CGFloat = g || o ? 30 : 0
        giorno.isHidden = !g; for z in [dalle, alle, alleTesto] as [NSView] { z.isHidden = !o }
        conto.frame = NSRect(x: 22, y: H - 112 - giu, width: L - 170, height: 17); azzera.frame = NSRect(x: L - 134, y: H - 116 - giu, width: 116, height: 24)
        scorri.frame = NSRect(x: 8, y: 220, width: L - 16, height: H - 126 - giu - 220); vuoto.frame = NSRect(x: 20, y: 220 + (H - 126 - 220) / 2, width: L - 40, height: 20)
    }
    /// I filtri: ora e giorno si guardano sull'inizio dell'operazione.
    func passa(_ f: Fatta, _ adesso: Date = Date()) -> Bool {
        let c = Calendar.current, d = Date(timeIntervalSince1970: f.inizio), oggi = c.startOfDay(for: adesso), h = c.component(.hour, from: d), s = f.fine - f.inizio
        func giorni(_ n: Int) -> Bool { d >= c.date(byAdding: .day, value: 1 - n, to: oggi)! }
        switch stato.indexOfSelectedItem { case 1: guard f.esitoVisto == "ok" else { return false }; case 2: guard f.esitoVisto == "errore" else { return false }; case 3: guard f.esitoVisto == "interrotto" else { return false }; case 4: guard f.esitoVisto == "ripreso" else { return false }; case 5: guard f.esitoVisto.isEmpty else { return false }; default: break }
        switch data.indexOfSelectedItem { case 1: guard giorni(1) else { return false }; case 2: guard giorni(2), !giorni(1) else { return false }; case 3: guard giorni(7) else { return false }; case 4: guard giorni(30) else { return false }; case 5: guard c.isDate(d, inSameDayAs: giorno.dateValue) else { return false }; default: break }
        switch ora.indexOfSelectedItem { case 1: guard (6..<12).contains(h) else { return false }; case 2: guard (12..<18).contains(h) else { return false }; case 3: guard h >= 18 else { return false }; case 4: guard h < 6 else { return false }
        case 5: let a = dalle.indexOfSelectedItem, b = alle.indexOfSelectedItem + 1; guard a < b ? h >= a && h < b : h >= a || h < b else { return false }      // "dalle 22 alle 6" passa la mezzanotte
        default: break }
        switch durata.indexOfSelectedItem { case 1: guard s < 300 else { return false }; case 2: guard s >= 300, s <= 1800 else { return false }; case 3: guard s > 1800 else { return false }; default: break }
        if let k = chat.selectedItem?.representedObject as? String, (f.sessione ?? "") != k { return false }
        let q = campo.stringValue.lowercased().split(separator: " "); if q.isEmpty { return true }
        let t = (f.titolo + " " + nomeDi(f) + " " + f.problema + " " + Self.parola(f)).folding(options: .diacriticInsensitive, locale: nil).lowercased(); return q.allSatisfy { t.contains($0.folding(options: .diacriticInsensitive, locale: nil)) }
    }
    func aggiorna() {
        guard finestra != nil else { return }; let tutte = dati(), prima = chat.selectedItem?.representedObject as? String
        var viste = Set<String>(); let ids = tutte.reversed().compactMap { $0.sessione }.filter { !$0.isEmpty && viste.insert($0).inserted }
        chat.removeAllItems(); chat.addItem(withTitle: "Tutte le sessioni")
        for i in ids { let m = NSMenuItem(title: String((tutte.last { $0.sessione == i }.map(nomeDi) ?? "").prefix(40)) + " (\(tutte.filter { $0.sessione == i }.count))", action: nil, keyEquivalent: ""); m.representedObject = i; chat.menu?.addItem(m); if i == prima { chat.select(m) } }
        cambiato()
    }
    @objc func cambiato() {
        disponi(); let tutte = dati(); righe = tutte.filter { passa($0) }; ordina()
        let err = righe.filter { $0.esitoVisto == "errore" }.count, tempo = righe.reduce(0) { $0 + $1.fine - $1.inizio }, filtrate = righe.count != tutte.count
        conto.stringValue = "\(righe.count)" + (filtrate ? " di \(tutte.count)" : "") + " operazioni · " + (err == 0 ? "nessun errore" : err == 1 ? "1 errore" : "\(err) errori") + (righe.isEmpty ? "" : " · durata totale " + Self.quanto(tempo) + " · in media " + Self.quanto(tempo / Double(righe.count)))
        azzera.isHidden = [stato, data, ora, durata, chat].allSatisfy { $0.indexOfSelectedItem <= 0 } && campo.stringValue.isEmpty
        vuoto.isHidden = !righe.isEmpty; tavola.reloadData()
        if let k = righe.firstIndex(where: { $0.id == scelta }) ?? righe.indices.first { tavola.selectRowIndexes([k], byExtendingSelection: false) } else { scelta = "" }; mostraDettaglio()
    }
    func controlTextDidChange(_ n: Notification) { cambiato() }
    @objc func azzeraFiltri() { for p in [stato, data, ora, durata, chat] { p.selectItem(at: 0) }; campo.stringValue = ""; cambiato() }
    func ordina() {
        guard let s = tavola.sortDescriptors.first, let k = s.key else { return }
        func prima(_ a: Fatta, _ b: Fatta) -> Bool { switch k {
            case "stato": return Self.parola(a) < Self.parola(b); case "titolo": return a.titolo.localizedCaseInsensitiveCompare(b.titolo) == .orderedAscending; case "chat": return nomeDi(a).localizedCaseInsensitiveCompare(nomeDi(b)) == .orderedAscending
            case "durata": return a.fine - a.inizio < b.fine - b.inizio; case "fine": return a.fine < b.fine; default: return a.inizio < b.inizio } }
        righe.sort { s.ascending ? prima($0, $1) : prima($1, $0) }
    }
    func tableView(_ t: NSTableView, sortDescriptorsDidChange o: [NSSortDescriptor]) { cambiato() }
    func numberOfRows(in t: NSTableView) -> Int { righe.count }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        guard let id = c?.identifier, righe.indices.contains(row) else { return nil }; let f = righe[row], da = Date(timeIntervalSince1970: f.inizio), a = Date(timeIntervalSince1970: f.fine), k = id.rawValue
        let q = t.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? { let q = NSTableCellView(), l = NSTextField(labelWithString: ""), i = NSImageView(); q.identifier = id; l.lineBreakMode = .byTruncatingTail; l.translatesAutoresizingMaskIntoConstraints = false; i.translatesAutoresizingMaskIntoConstraints = false; q.addSubview(l); q.textField = l
            if k == "stato" { q.addSubview(i); q.imageView = i; NSLayoutConstraint.activate([i.leadingAnchor.constraint(equalTo: q.leadingAnchor), i.centerYAnchor.constraint(equalTo: q.centerYAnchor), i.widthAnchor.constraint(equalToConstant: 16)]) }
            NSLayoutConstraint.activate([l.leadingAnchor.constraint(equalTo: q.leadingAnchor, constant: k == "stato" ? 21 : 0), l.trailingAnchor.constraint(equalTo: q.trailingAnchor), l.centerYAnchor.constraint(equalTo: q.centerYAnchor)]); return q }()
        let numeri = ["giorno", "inizio", "fine", "durata"].contains(k); q.textField?.font = numeri ? fontStretto(13, .regular) : .systemFont(ofSize: 12.5)
        q.textField?.stringValue = k == "stato" ? (f.esitoVisto == "ripreso" ? "Ripresa" : Self.parola(f)) : k == "titolo" ? f.titolo : k == "chat" ? nomeDi(f) : k == "giorno" ? Self.gg.string(from: da).replacingOccurrences(of: " \(Calendar.current.component(.year, from: Date()))", with: "") : k == "inizio" ? Self.hm.string(from: da) : k == "fine" ? Self.hm.string(from: a) : Self.quanto(f.fine - f.inizio)
        q.toolTip = k == "titolo" || k == "chat" ? q.textField?.stringValue : nil; if k == "stato" { let (n, col) = Storico.segno(f.esitoVisto); q.imageView?.image = simbolo(n, col, 13) }; return q
    }
    func tableViewSelectionDidChange(_ n: Notification) { if righe.indices.contains(tavola.selectedRow) { scelta = righe[tavola.selectedRow].id }; mostraDettaglio() }
    var questa: Fatta? { righe.first { $0.id == scelta } }
    func voci(_ f: Fatta) -> [(String, String)] {
        let da = Date(timeIntervalSince1970: f.inizio), a = Date(timeIntervalSince1970: f.fine), male = ["errore", "interrotto", "ripreso"].contains(f.esitoVisto), s = male ? spiega(f) : ("", "")
        let codice = cerca(#"exit(?:ed with)? code (\d+)"#, f.coda ?? "", ultimo: true).map { $0[1] } ?? ""
        return [("Stato", Self.parola(f) + (codice.isEmpty ? "" : " (codice \(codice))")), ("Sessione", nomeDi(f)), ("Quando", Self.lungo.string(from: da) + ", dalle " + Self.hms.string(from: da) + " alle " + Self.hms.string(from: a) + (Calendar.current.isDate(da, inSameDayAs: a) ? "" : " di " + Self.lungo.string(from: a))), ("Durata", Self.quanto(f.fine - f.inizio)), ("Cosa è successo", s.0), ("Cosa fare", f.ripresa == true ? "" : s.1), ("Messaggio", f.problema), ("Ultime righe", (f.coda ?? "").trimmingCharacters(in: .whitespacesAndNewlines))].filter { !$0.1.isEmpty }
    }
    func mostraDettaglio() {
        let t = NSMutableAttributedString(); apriB.isEnabled = questa.flatMap { $0.sessione }.map(siApre) ?? false; copiaB.isEnabled = questa != nil
        if let f = questa { t.append(NSAttributedString(string: f.titolo + "\n", attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.labelColor]))
            let p = NSMutableParagraphStyle(); p.tabStops = [NSTextTab(textAlignment: .left, location: 118)]; p.headIndent = 118; p.paragraphSpacingBefore = 3
            for (k, v) in voci(f) { let righe = k == "Ultime righe"; t.append(NSAttributedString(string: k + "\t", attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: p])); t.append(NSAttributedString(string: v.replacingOccurrences(of: "\n", with: "\u{2028}") + "\n", attributes: [.font: righe ? NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular) : NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor, .paragraphStyle: p])) } }
        dettaglio.textStorage?.setAttributedString(t); dettaglio.scroll(.zero)
    }
    @objc func vaiAllaChat() { if let s = questa?.sessione, siApre(s) { apriChat(s) } }
    @objc func copia() { guard let f = questa else { return }; NSPasteboard.general.clearContents(); NSPasteboard.general.setString(f.titolo + "\n" + voci(f).map { $0.0 + ": " + $0.1 }.joined(separator: "\n"), forType: .string) }
}

// MARK: - Finestra "Mentre non c'eri": errori spiegati in parole semplici

/// Dal messaggio tecnico a: cos'è successo, cosa fare. Regole fisse: niente crediti, niente Internet.
func spiega(_ f: Fatta) -> (cosa: String, fare: String) {
    let t = (f.problema + "\n" + (f.coda ?? "")).lowercased()
    func c(_ p: String...) -> Bool { p.contains { t.contains($0) } }
    if f.interrotta, f.ripresa == true { return ("L'operazione è stata fermata prima della fine, ma poi la chat è andata avanti.", "Di solito non devi fare niente: se serviva ancora, Claude l'ha rifatta, magari con un altro nome. Se hai un dubbio, chiediglielo nella chat.") }
    if f.interrotta { return ("L'operazione è stata fermata prima della fine: da te, da Claude, o perché la chat si è chiusa.", "Se ti serve ancora, chiedi a Claude di riprenderla.") }
    if c("errno 5]", "input/output error") { return ("Un disco ha smesso di rispondere mentre Claude leggeva o scriveva un file.", "Controlla cavo e alimentazione del disco, poi chiedi a Claude di riprovare. Se ricapita, il disco potrebbe avere un problema: non cancellare le altre copie.") }
    if c("errno 28]", "no space left", "disk full", "spazio insufficiente") { return ("Il disco di destinazione si è riempito.", "Libera spazio o scegli un altro disco, poi fai ripartire l'operazione.") }
    if c("errno 6]", "device not configured", "errno 19]") { return ("Il disco si è scollegato durante il lavoro.", "Ricollegalo e chiedi a Claude di riprovare.") }
    if c("errno 30]", "read-only file system") { return ("Il disco si può solo leggere, quindi Claude non ha potuto scriverci.", "Controlla in che formato è il disco, o usane un altro.") }
    if c("errno 13]", "errno 1]", "permission denied", "operation not permitted") { return ("Il Mac non ha dato il permesso di aprire o modificare un file.", "Chiedi a Claude quale permesso manca.") }
    if let m = cerca(#"(?i)attesi (\d+), trovati (\d+)"#, f.problema + "\n" + (f.coda ?? "")) {
        return m[2] == "0" ? ("Claude si aspettava \(m[1]) file e non ne ha trovato nessuno. Di solito vuol dire che il disco non era leggibile, o che la cartella ha cambiato posto.", "Controlla che il disco sia collegato e si apra nel Finder, poi fai ripetere il controllo.")
            : ("Claude si aspettava \(m[1]) file e ne ha trovati \(m[2]).", "Non cancellare niente finché Claude non ha chiarito la differenza.")
    }
    if c("errno 2]", "no such file or directory", "filenotfounderror") { return ("Claude cercava un file o una cartella che non c'era: può essere stato spostato o rinominato, o il disco era scollegato.", "Controlla che il disco sia collegato, poi chiedi a Claude di riprovare.") }
    if c("could not resolve host", "network is unreachable", "connection refused", "connection reset", "urlerror", "timed out", "timeout") { return ("Il collegamento non ha risposto: Internet o il sito non erano raggiungibili.", "Quando la connessione va, chiedi a Claude di riprovare.") }
    if c("invalid data found", "moov atom not found", "conversion failed", "error while decoding") { return ("Un video non si è potuto leggere o convertire: può essere rovinato o incompleto.", "Chiedi a Claude quale file è e prova ad aprirlo.") }
    if c("out of memory", "memoryerror", "cannot allocate memory", "killed: 9") { return ("Il Mac non aveva abbastanza memoria per finire.", "Chiudi le app pesanti e fai ripartire l'operazione.") }
    if c("modulenotfounderror", "command not found", "syntaxerror", "nameerror", "typeerror", "keyerror", "valueerror", "indexerror") { return ("C'era un errore nel comando scritto da Claude, non nei tuoi file.", "Chiedi a Claude di correggerlo e rilanciarlo.") }
    return ("L'operazione si è fermata con un errore che non so riconoscere.", "Apri la chat e chiedi a Claude cosa è successo.")
}

/// La riga tecnica più utile: quella in fondo a un errore di Python, non "Traceback".
func rigaTecnica(_ f: Fatta) -> String {
    let r = (f.coda ?? "").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    if f.problema.contains("Traceback"), let i = r.lastIndex(where: { $0.contains("Traceback") }),
       let x = r[i...].last(where: { cerca(#"^[\w.]*(Error|Exception|Interrupt)\b"#, $0) != nil }) { return x }
    return f.problema
}

/// Quello che Claude ha scritto nella chat dopo l'operazione (la sua risposta, entro mezz'ora e prima del tuo messaggio dopo).
var righeChat: (file: String, mod: Double, righe: [String])?
func dettoDaClaude(_ f: Fatta) -> String? {
    guard let sid = f.sessione, let tr = f.transcript, !sid.isEmpty else { return nil }
    let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    var testo: String?
    if righeChat?.file != tr || righeChat?.mod != modificato(tr) {      // una lettura sola per chat, e solo le righe di conversazione
        righeChat = (tr, modificato(tr), leggiPezzi(tr, coda: 4_000_000).coda.split(separator: "\n").filter { $0.utf8.count < 60_000 && ($0.contains("\"type\":\"assistant\"") || $0.contains("\"type\":\"user\"")) }.map(String.init))
    }
    for riga in righeChat?.righe ?? [] {
        guard let o = try? JSONSerialization.jsonObject(with: Data(riga.utf8)) as? [String: Any], o["isSidechain"] as? Bool != true,
              let q = (o["timestamp"] as? String).flatMap({ iso.date(from: $0) })?.timeIntervalSince1970, q >= f.fine - 2 else { continue }
        if q > f.fine + 1800 { break }
        let c = (o["message"] as? [String: Any])?["content"]
        if o["type"] as? String == "user", let s = c as? String, !s.hasPrefix("<") { break }
        if o["type"] as? String == "assistant", let v = c as? [[String: Any]],
           let s = v.last(where: { $0["type"] as? String == "text" })?["text"] as? String, !s.isEmpty { testo = s }
    }
    guard var s = testo?.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "").replacingOccurrences(of: #"(?m)^#+ *"#, with: "", options: .regularExpression)
        .replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression).replacingOccurrences(of: #"(?m)^\s*\|.*$"#, with: "", options: .regularExpression).replacingOccurrences(of: #"(?m)^[^.!?:\n]{1,50}\n(\s*\n)*(?=\n)"#, with: "", options: .regularExpression)
        .replacingOccurrences(of: #"\n{2,}"#, with: "\n", options: .regularExpression) else { return nil }
    if s.count > 420 {
        s = String(s.prefix(420))
        let v = Array(s)
        if let p = v.indices.dropLast().last(where: { ".!?".contains(v[$0]) && v[$0 + 1].isWhitespace && !($0 > 0 && v[$0 - 1].isNumber) }), p > 150 { s = String(v[...p]) } else { s += "…" }
    }
    return s
}

/// Il messaggio pronto per far riprendere l'operazione.
func messaggioRiprova(_ f: Fatta) -> String {
    let r = rigaTecnica(f)
    return "Riprova l'operazione \"\(f.titolo)\": " + (f.interrotta ? "è stata interrotta " : "si è fermata con un errore ") + giornoEOra(f.fine) + "."
        + (r.isEmpty || f.interrotta ? "" : " Il messaggio era: \(r.prefix(240)).")
        + " Prima controlla che dischi e file necessari siano raggiungibili, poi riprendi da dove eri arrivato senza rifare le parti già finite. Non cancellare niente."
}

final class VistaDallAlto: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ r: NSRect) { NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.14, alpha: 1) : NSColor(white: 0.94, alpha: 1) }.setFill(); r.fill() }
}

/// Pulsante tondo con la sola icona; il nome compare fermandoci sopra il mouse.
final class BottoneTondo: NSButton {
    let icona: String, tinta: NSColor
    init(_ i: String, _ t: NSColor, _ nome: String, _ chi: AnyObject, _ a: Selector) {
        icona = i; tinta = t; super.init(frame: NSRect(x: 0, y: 0, width: 36, height: 36))
        title = ""; isBordered = false; target = chi; action = a; toolTip = nome; setAccessibilityLabel(nome)
        translatesAutoresizingMaskIntoConstraints = false; widthAnchor.constraint(equalToConstant: 36).isActive = true; heightAnchor.constraint(equalToConstant: 36).isActive = true
    }
    required init?(coder: NSCoder) { nil }
    override func draw(_ r: NSRect) {
        tinta.withAlphaComponent(isHighlighted ? 0.4 : 0.18).setFill(); NSBezierPath(ovalIn: bounds).fill()
        let s = simbolo(icona, tinta, 15), d = disegnoVero(s)
        s.draw(in: NSRect(x: bounds.midX - d.width / 2, y: bounds.midY - d.height / 2, width: d.width, height: d.height), from: d, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

/// Si crea al clic e si butta alla chiusura: da chiusa non pesa niente.
final class FinestraRitorno: NSObject, NSWindowDelegate {
    static let io = FinestraRitorno()
    var finestra: NSWindow?
    var apri: (String) -> Void = { _ in }
    static let largo: CGFloat = 520

    static func testo(_ s: String, _ f: NSFont, _ c: NSColor = .labelColor, largo: CGFloat) -> NSTextField {
        let t = NSTextField(wrappingLabelWithString: s); t.font = f; t.textColor = c; t.isSelectable = true
        t.preferredMaxLayoutWidth = largo; t.translatesAutoresizingMaskIntoConstraints = false
        t.widthAnchor.constraint(equalToConstant: largo).isActive = true; return t
    }
    static func pila(_ v: [NSView], _ spazio: CGFloat) -> NSStackView {
        let p = NSStackView(views: v); p.orientation = .vertical; p.alignment = .leading; p.spacing = spazio; p.translatesAutoresizingMaskIntoConstraints = false; return p
    }
    func scheda(_ f: Fatta) -> NSView {
        let w = Self.largo - 40 - 28 - 28, male = f.esito == "errore" || f.esito == "interrotto"
        let (nome, col) = Storico.segno(f.esitoVisto)
        let ic = simbolo(nome, col, 17)
        let durata = f.fine - f.inizio < 60 ? "\(Int(max(1, f.fine - f.inizio))) sec" : minuti(f.fine - f.inizio)
        var tasti: NSView? = nil
        let come = f.interrotta ? (f.ripresa == true ? "Interrotta e poi ripresa," : "Interrotta") : f.esito == "errore" ? "Errore" : "Finita"
        var v: [NSView] = [Self.testo(f.titolo, .systemFont(ofSize: 15, weight: .semibold), largo: w),
                           Self.testo("\(come) \(giornoEOra(f.fine)) · partita \(giornoEOra(f.inizio)) · durata \(durata)", .systemFont(ofSize: 12.5), .secondaryLabelColor, largo: w)]
        func voce(_ t: String, _ icona: String, _ col: NSColor, _ s: String, _ font: NSFont = .systemFont(ofSize: 14)) { v.append(Self.voce(t, icona, col, s, font, w)) }
        if male {
            let (cosa, fare) = spiega(f)
            voce("Spiegazione", "info.circle.fill", .systemBlue, cosa); voce("Soluzione", "wrench.and.screwdriver.fill", .systemGreen, fare)
            if let s = dettoDaClaude(f) { voce("Cosa ha scritto Claude dopo", "bubble.left.fill", .systemOrange, s) }
            let r = rigaTecnica(f); if !r.isEmpty { voce("Messaggio tecnico", "chevron.left.forwardslash.chevron.right", .systemGray, String(r.prefix(240)), .monospacedSystemFont(ofSize: 12, weight: .regular)) }
            if let s = f.sessione, !s.isEmpty {
                let apri = BottoneTondo("bubble.left.and.text.bubble.right.fill", .systemBlue, "Apri la chat", self, #selector(premuto(_:))); apri.identifier = .init(s)
                let riprova = BottoneTondo("arrow.clockwise", .systemOrange, "Riprova: copia il messaggio pronto e apre la chat", self, #selector(riprova(_:)))
                messaggi[s + f.id] = messaggioRiprova(f); riprova.identifier = .init(s + "|" + s + f.id)
                let r = NSStackView(views: [riprova, apri]); r.spacing = 16
                let nota = Self.testo("La freccia copia un messaggio pronto: incollalo nella chat con ⌘V.", .systemFont(ofSize: 12), .secondaryLabelColor, largo: Self.largo - 68); nota.alignment = .center
                let g = Self.pila([r, nota], 7); g.alignment = .centerX; tasti = g
            }
        }
        return Self.cornice(ic, v, sotto: tasti)
    }
    /// Icona in una casella fissa, col disegno centrato davvero: i simboli hanno margini vuoti diversi tra loro.
    static func casella(_ i: NSImage, _ w: CGFloat, _ h: CGFloat) -> NSImageView {
        let d = disegnoVero(i)
        let v = NSImageView(image: NSImage(size: NSSize(width: w, height: h), flipped: false) { q in i.draw(at: NSPoint(x: q.midX - d.width / 2, y: q.midY - d.height / 2), from: d, operation: .sourceOver, fraction: 1); return true })
        v.translatesAutoresizingMaskIntoConstraints = false; v.widthAnchor.constraint(equalToConstant: w).isActive = true; v.heightAnchor.constraint(equalToConstant: h).isActive = true; return v
    }
    /// Titoletto in stampatello con la sua icona; il testo comincia sotto il titoletto.
    static func voce(_ t: String, _ icona: String, _ col: NSColor, _ s: String, _ font: NSFont, _ w: CGFloat) -> NSView {
        let capo = NSStackView(views: [casella(simbolo(icona, col, 13), 18, 16), testo(t.uppercased(), .systemFont(ofSize: 12, weight: .semibold), .secondaryLabelColor, largo: w - 24)]); capo.spacing = 6; capo.alignment = .centerY
        let sotto = testo(s, font, largo: w - 24), p = pila([capo, sotto], 3)
        sotto.leadingAnchor.constraint(equalTo: p.leadingAnchor, constant: 24).isActive = true
        return p
    }
    /// Il riquadro: icona grande a sinistra, testi a destra, eventuali pulsanti sotto al centro.
    static func cornice(_ ic: NSImage, _ v: [NSView], sotto: NSView? = nil) -> NSView {
        let dentro = Self.pila(v, 10); dentro.setCustomSpacing(2, after: v[0])
        let corpo = NSStackView(views: [casella(ic, 20, 19), dentro]); corpo.orientation = .horizontal; corpo.alignment = .top; corpo.spacing = 8
        let riga = Self.pila([corpo] + (sotto.map { [$0] } ?? []), 14)
        if let sotto { sotto.centerXAnchor.constraint(equalTo: riga.centerXAnchor).isActive = true }
        riga.translatesAutoresizingMaskIntoConstraints = false
        let box = NSBox(); box.boxType = .custom; box.cornerRadius = 10; box.borderWidth = 0; box.fillColor = NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.21, alpha: 1) : .white }
        box.contentViewMargins = .zero; box.translatesAutoresizingMaskIntoConstraints = false
        let c = box.contentView!; c.addSubview(riga)
        NSLayoutConstraint.activate([riga.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 14), riga.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -14),
                                     riga.topAnchor.constraint(equalTo: c.topAnchor, constant: 12), riga.bottomAnchor.constraint(equalTo: c.bottomAnchor, constant: -12),
                                     box.widthAnchor.constraint(equalToConstant: Self.largo - 40)])
        return box
    }
    func contenutoDisco(_ n: String, _ d: Salute.Disco, collegato: Bool) -> NSView {
        let w = Self.largo - 40 - 28 - 28, ora = Date().timeIntervalSince1970, (nome, col) = Salute.aspetto(Salute.voto(d, ora)), (cosa, fare) = Salute.spiega(d, ora)
        let ic = simbolo(nome, col, 17)
        let spazio = d.totale > 0 ? "\(Salute.byte(d.libero)) liberi su \(Salute.byte(d.totale))" : "Spazio non disponibile"
        let f = NSFont.systemFont(ofSize: 14)
        var v: [NSView] = [Self.testo(n, .systemFont(ofSize: 15, weight: .semibold), largo: w), Self.testo(collegato ? spazio : "Non collegato · " + spazio, .systemFont(ofSize: 12.5), .secondaryLabelColor, largo: w)]
        if d.totale > 0 {
            let b = NSImageView(image: miniBarra(1 - d.libero / d.totale, colore: d.libero / d.totale < 0.05 ? rossoErrore : .systemBlue, larghezza: w, altezza: 6)); v.append(b)
        }
        v += [Self.voce("Spiegazione", "info.circle.fill", .systemBlue, cosa, f, w), Self.voce("Soluzione", "wrench.and.screwdriver.fill", .systemGreen, fare, f, w),
              Self.voce("Errori contati dal Mac", "number.circle.fill", .systemGray, d.errori == 0 ? "Nessuno" : "\(d.errori)", f, w)]
        if !d.eventi.isEmpty {
            v.append(Self.voce("Problemi registrati", "clock.fill", .systemOrange, d.eventi.suffix(12).reversed().map { e in
                let g = giornoEOra(e.quando); return g.prefix(1).uppercased() + g.dropFirst() + ": " + Salute.nome(e) + (e.lavoro.isEmpty ? "" : " (\(e.lavoro))") }.joined(separator: "\n"), f, w))
        }
        return Self.foglio([Self.cornice(ic, v)])
    }
    func mostraDisco(_ n: String, _ d: Salute.Disco, collegato: Bool) { finestra?.close(); presenta(contenutoDisco(n, d, collegato: collegato), titolo: "Salute del disco") }
    /// Prima gli errori, poi le interrotte, poi le finite; in fondo le chat pronte.
    func contenuto(_ f: [Fatta], chat: [String], sopra: String) -> NSView {
        let peso = ["errore": 0, "interrotto": 1, "ripreso": 3]
        let ord = f.sorted { (peso[$0.esitoVisto] ?? 2, -$0.fine) < (peso[$1.esitoVisto] ?? 2, -$1.fine) }
        var v: [NSView] = sopra.isEmpty ? [] : [Self.testo(sopra, .systemFont(ofSize: 14), .secondaryLabelColor, largo: Self.largo - 40)]
        v += ord.map(scheda)
        if !chat.isEmpty { v.append(Self.testo("Chat pronte: " + chat.joined(separator: ", "), .systemFont(ofSize: 14), largo: Self.largo - 40)) }
        return Self.foglio(v)
    }
    static func foglio(_ v: [NSView]) -> NSView {
        let p = pila(v, 12), su = VistaDallAlto(); su.addSubview(p)
        NSLayoutConstraint.activate([p.leadingAnchor.constraint(equalTo: su.leadingAnchor, constant: 20), p.topAnchor.constraint(equalTo: su.topAnchor, constant: 16)])
        su.frame = NSRect(x: 0, y: 0, width: Self.largo, height: 100); su.layoutSubtreeIfNeeded()
        su.setFrameSize(NSSize(width: Self.largo, height: ceil(p.fittingSize.height) + 36)); su.layoutSubtreeIfNeeded()
        return su
    }
    func mostra(_ f: [Fatta], chat: [String] = [], titolo: String, sopra: String) {
        finestra?.close()
        presenta(contenuto(f, chat: chat, sopra: sopra), titolo: titolo)
    }
    func presenta(_ v: NSView, titolo: String) {
        let sc = NSScreen.main?.visibleFrame.height ?? 800, alto = min(v.frame.height, sc * 0.75)
        righeChat = nil
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.largo, height: alto), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = titolo; w.isReleasedWhenClosed = false; w.delegate = self
        let s = NSScrollView(frame: NSRect(x: 0, y: 0, width: Self.largo, height: alto)); s.hasVerticalScroller = true; s.scrollerStyle = .overlay; s.drawsBackground = false
        s.documentView = v; w.contentView = s; w.center(); finestra = w
        NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil); w.orderFrontRegardless()
        w.makeFirstResponder(nil); v.scroll(.zero)                      // si parte dall'alto, sempre davanti
        DispatchQueue.main.async { v.scroll(.zero) }
    }
    func windowWillClose(_ n: Notification) { if n.object as? NSWindow === finestra { finestra?.contentView = nil; finestra = nil; messaggi = [:] } }
    var messaggi: [String: String] = [:]
    /// Non invia niente: copia il messaggio e apre la chat, l'invio resta a te.
    @objc func riprova(_ b: NSButton) {
        let p = (b.identifier?.rawValue ?? "").split(separator: "|", maxSplits: 1).map(String.init); guard p.count == 2, let m = messaggi[p[1]] else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(m, forType: .string)
        finestra?.close(); apri(p[0])
    }
    @objc func premuto(_ b: NSButton) { finestra?.close(); apri(b.identifier?.rawValue ?? "") }
}
/// "alle 00:56", "ieri alle 18:30", "il 17/12 alle 09:12".
func giornoEOra(_ s: Double) -> String {
    let d = Date(timeIntervalSince1970: s), f = DateFormatter(); f.locale = Locale(identifier: "it_IT"); f.dateFormat = "HH:mm"
    let ora = "alle " + f.string(from: d), c = Calendar.current
    if c.isDateInToday(d) { return ora }; if c.isDateInYesterday(d) { return "ieri " + ora }
    f.dateFormat = "d/MM"; return "il " + f.string(from: d) + " " + ora
}

/// "dalle 23:10 alle 02:00", col giorno se non è oggi.
func tra(_ a: Double, _ b: Double) -> String { giornoEOra(a).replacingOccurrences(of: "alle ", with: "dalle ") + " " + giornoEOra(b) }

// MARK: - Finestra della pulizia
//
// Elenca le chat con file temporanei, dalla più pesante. Sposta nel Cestino solo quello che premi, passando dagli stessi
// controlli della skill: niente che Final Cut, un programma o una chat al lavoro stia usando.

struct SessioneTemp {
    var id: String, nome: String, byte: Double, usata: Double, stato: String, percorsi: [String], cosa = ""
    var lavoro: Bool { stato == "lavoro" }      // file temporanei dentro lavori/, non di una chat
    var lavora: Bool { stato == "lavora" }
    /// Ferma da almeno 2 giorni: la sola regola per "Pulisci tutto", per i GB nel menu e per il cestino arancione.
    func ferma(_ ora: Double = Date().timeIntervalSince1970) -> Bool { !lavora && ora - usata >= 48 * 3600 }
    static func leggi(_ d: Data) -> [SessioneTemp]? {
        (try? JSONSerialization.jsonObject(with: d) as? [[String: Any]])?.map {
            SessioneTemp(id: $0["sessione"] as? String ?? "", nome: $0["nome"] as? String ?? "", byte: ($0["byte"] as? NSNumber)?.doubleValue ?? 0,
                         usata: ($0["usata"] as? NSNumber)?.doubleValue ?? 0, stato: $0["stato"] as? String ?? "", percorsi: $0["percorsi"] as? [String] ?? [], cosa: $0["cosa"] as? String ?? "")
        }
    }
}

/// Lo script della skill, lanciato fuori dal filo principale.
enum Pulitore {
    /// Quello della skill, se c'è: guarda anche nei lavori. Altrimenti quello installato col semaforo, che guarda solo le cartelle temporanee delle chat.
    static let script = [NSHomeDirectory() + "/.claude/skills/pulizia-file-claude/scripts/pulizia.py", NSHomeDirectory() + "/.claude/semaforo/pulizia.py"].first { FileManager.default.fileExists(atPath: $0) } ?? ""
    static var python: String { [NSHomeDirectory() + "/.local/bin/python3", "/opt/homebrew/bin/python3", "/usr/local/bin/python3"].first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/python3" }
    static var pronto: Bool { FileManager.default.fileExists(atPath: script) }
    static func lancia(_ a: [String], riga: @escaping (String) -> Void = { _ in }, fine: @escaping (Data) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process(), t = Pipe(); p.executableURL = URL(fileURLWithPath: python); p.arguments = [script] + a; p.standardOutput = t; p.standardError = FileHandle.nullDevice
            var tutto = Data(), resto = Data()
            do { try p.run() } catch { DispatchQueue.main.async { fine(Data()) }; return }
            while true {
                let d = t.fileHandleForReading.availableData; if d.isEmpty { break }
                tutto.append(d); resto.append(d)
                while let i = resto.firstIndex(of: 10) { let s = String(decoding: resto[resto.startIndex..<i], as: UTF8.self); resto = Data(resto[(i + 1)...]); DispatchQueue.main.async { riga(s) } }
            }
            p.waitUntilExit(); DispatchQueue.main.async { fine(tutto) }
        }
    }
    static func lavori(_ fine: @escaping ([SessioneTemp]?) -> Void) { lancia(["lavori"]) { fine(SessioneTemp.leggi($0)) } }
    static func sessioni(_ fine: @escaping ([SessioneTemp]?) -> Void) { lancia(["sessioni"]) { fine(SessioneTemp.leggi($0)) } }
    /// Percorso → motivo per cui non è andato nel Cestino ("" = andato).
    static func esito(_ d: Data) -> [String: (byte: Double, motivo: String)]? {
        guard let r = String(decoding: d, as: UTF8.self).split(separator: "\n").last(where: { $0.hasPrefix("ESITO ") }), let l = try? JSONSerialization.jsonObject(with: Data(r.dropFirst(6).utf8)) as? [[String: Any]] else { return nil }
        return Dictionary(l.map { ($0["percorso"] as? String ?? "", (($0["byte"] as? NSNumber)?.doubleValue ?? 0, $0["motivo"] as? String ?? "")) }, uniquingKeysWith: { a, _ in a })
    }
}

struct VoceTemp { var percorso: String, nome: String, byte: Double
    static func leggi(_ d: Data) -> [VoceTemp]? { (try? JSONSerialization.jsonObject(with: d) as? [[String: Any]])?.map { VoceTemp(percorso: $0["percorso"] as? String ?? "", nome: $0["nome"] as? String ?? "", byte: ($0["byte"] as? NSNumber)?.doubleValue ?? 0) } }
}

/// Il testo delle chat, per ritrovare le cose. Un file per chat in ricerca/: si legge solo la parte nuova, e solo quando apri la ricerca.
final class Archivio {
    struct Messaggio: Codable { let t: Double, mio: Bool, s: String }
    struct Chat: Codable { var id: String, letto = 0, titolo = "", messaggi: [Messaggio] = []
        var inizio = 0.0, fine = 0.0, azione = 0.0      // azione = secondi in cui Claude ha lavorato davvero, senza le attese tra un messaggio e l'altro
        var nuovi = 0, riletti = 0, ultimoId = "", ultimiNuovi = 0, ultimiRiletti = 0
        /// Una risposta sta su più righe con lo stesso id e lo stesso conto: vale una volta sola.
        mutating func conta(_ m: [String: Any]) {
            guard let u = m["usage"] as? [String: Any], let id = m["id"] as? String else { return }
            func n(_ k: String) -> Int { (u[k] as? NSNumber)?.intValue ?? 0 }
            if id == ultimoId { nuovi -= ultimiNuovi; riletti -= ultimiRiletti }
            ultimoId = id; ultimiNuovi = n("input_tokens") + n("output_tokens") + n("cache_creation_input_tokens"); ultimiRiletti = n("cache_read_input_tokens"); nuovi += ultimiNuovi; riletti += ultimiRiletti
        }
        /// lavoro = la riga l'ha prodotta Claude (risposta o strumento). Una pausa oltre mezz'ora non conta tutta.
        mutating func passa(_ t: Double, lavoro: Bool) { guard t > 0 else { return }; if inizio == 0 { inizio = t }; if lavoro, fine > 0, t > fine { azione += min(t - fine, 1800) }; fine = max(fine, t) }
    }
    struct Trovato { let chat: String, indice: Int, quando: Double, tutte: Bool }
    var cartella = cartellaLavori.deletingLastPathComponent().appendingPathComponent("ricerca")
    var fonti = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
    var app = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
    var chat: [String: Chat] = [:], piatti: [String: [[UInt8]]] = [:], nomi: [String: (titolo: String, file: String)] = [:], pesi: [String: Double] = [:]
    let coda = DispatchQueue(label: "semaforo.ricerca", qos: .userInitiated)

    static func piatto(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
    static let vuote = Set("a ad al alla alle ai agli di del della delle dei degli da dal dalla in nel nella nelle con su sul sulla per tra fra il lo la i gli le un uno una e ed o ma che chi cui non mi ti si ci vi ne ho hai ha abbiamo avete hanno ero era sono sei quando come dove cosa quale quella quello quel ricordi ricorda ricordami fatto facevi facevamo abbia stato stata volta claude".split(separator: " ").map(String.init))
    static func parole(_ q: String) -> [String] {
        let t = piatto(q).split { !$0.isLetter && !$0.isNumber }.map(String.init), v = t.filter { !vuote.contains($0) && $0.count > 1 }
        var r: [String] = []; for p in v.isEmpty ? t : v where !r.contains(p) { r.append(p) }; return r
    }
    /// Il testo vero di una riga: quello che hai scritto tu o che ha risposto Claude. Niente comandi, avvisi automatici o riassunti.
    static func messaggio(_ o: [String: Any]) -> Messaggio? {
        guard o["isMeta"] as? Bool != true, o["isCompactSummary"] as? Bool != true, o["isSidechain"] as? Bool != true else { return nil }
        var s = "", mio = true
        switch o["type"] as? String {
        case "attachment":
            guard let a = o["attachment"] as? [String: Any], a["type"] as? String == "queued_command", (a["origin"] as? [String: Any])?["kind"] as? String == "human" else { return nil }
            s = a["prompt"] as? String ?? ((a["prompt"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: "\n") ?? "")
        case "user", "assistant":
            mio = o["type"] as? String == "user"; let c = (o["message"] as? [String: Any])?["content"]
            s = c as? String ?? (c as? [[String: Any]])?.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n") ?? ""
        default: return nil
        }
        if mio { s = s.replacingOccurrences(of: #"(?s)<(system-reminder|pasted_content[^>]*)>.*?</[a-z_-]+>"#, with: " ", options: .regularExpression) }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty || mio && (s.hasPrefix("<") || s.hasPrefix("[Image") || s.hasPrefix("[Request interrupted")) { return nil }
        return Messaggio(t: dataISO(o["timestamp"] as? String ?? ""), mio: mio, s: s)
    }
    static let iso: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
    static func dataISO(_ s: String) -> Double { iso.date(from: s)?.timeIntervalSince1970 ?? 0 }

    /// Legge solo le righe aggiunte dall'ultima volta. Il file può essere di centinaia di MB: si scorre senza caricarlo in memoria.
    func leggi(_ f: URL, _ c: inout Chat) -> Bool {
        guard let peso = (try? FileManager.default.attributesOfItem(atPath: f.path))?[.size] as? Int, peso != c.letto else { return false }
        if peso < c.letto { c = Chat(id: c.id) }
        guard let d = try? Data(contentsOf: f, options: .alwaysMapped) else { return false }
        let salta = ["{\"type\":\"api-", "{\"type\":\"data-", "{\"type\":\"call-", "{\"type\":\"file-"].map { Array($0.utf8) }
        func b8(_ x: String) -> [UInt8] { Array(x.utf8) }
        let utente = b8("\"type\":\"user\""), claude = b8("\"type\":\"assistant\""), coda = b8("\"queued_command\""), uscita = b8("\"type\":\"tool_result\""), ora = b8("\"timestamp\":\""), titolo = b8("{\"type\":\"custom-title\"")
        d.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            guard let base = b.baseAddress else { return }
            var i = c.letto
            while i < b.count, let fine = memchr(base + i, 10, b.count - i) {
                let n = base.distance(to: UnsafeRawPointer(fine)) - i, p = base + i; i += n + 1; c.letto = i
                func inizia(_ s: [UInt8]) -> Bool { n > s.count && memcmp(p, s, s.count) == 0 }
                func ha(_ s: [UInt8]) -> UnsafeMutableRawPointer? { memmem(p, n, s, s.count) }
                if inizia(titolo) { autoreleasepool { c.titolo = ((try? JSONSerialization.jsonObject(with: Data(bytes: p, count: n))) as? [String: Any])?["customTitle"] as? String ?? c.titolo }; continue }
                if salta.contains(where: inizia) { continue }
                let suo = ha(claude) != nil
                if !suo, ha(utente) != nil, ha(uscita) != nil {      // l'uscita di uno strumento può pesare molti MB: serve solo l'ora
                    if let x = ha(ora), p.distance(to: UnsafeRawPointer(x)) + ora.count + 24 <= n { c.passa(Self.dataISO(String(decoding: UnsafeRawBufferPointer(start: UnsafeRawPointer(x) + ora.count, count: 24), as: UTF8.self)), lavoro: true) }
                    continue
                }
                if !suo, ha(utente) == nil, ha(coda) == nil { continue }
                autoreleasepool {
                    guard let o = (try? JSONSerialization.jsonObject(with: Data(bytes: p, count: n))) as? [String: Any], let tipo = o["type"] as? String, ["user", "assistant", "attachment"].contains(tipo) else { return }
                    if tipo == "assistant", let m = o["message"] as? [String: Any] { c.conta(m) }
                    if tipo != "attachment" { c.passa(Self.dataISO(o["timestamp"] as? String ?? ""), lavoro: tipo == "assistant") }
                    if let m = Self.messaggio(o) { c.messaggi.append(m) }
                }
            }
        }
        return true
    }
    /// Da chiamare sulla coda.
    func carica(_ passo: (Int, Int) -> Void = { _, _ in }) {
        let fm = FileManager.default; try? fm.createDirectory(at: cartella, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for f in (try? fm.contentsOfDirectory(at: cartella, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "json" {
            let id = f.deletingPathExtension().lastPathComponent
            if chat[id] == nil, let d = try? Data(contentsOf: f), let c = try? JSONDecoder().decode(Chat.self, from: d) { chat[id] = c }
        }
        let file = ((try? fm.contentsOfDirectory(at: fonti, includingPropertiesForKeys: nil)) ?? []).flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }.filter { $0.pathExtension == "jsonl" }
        for (k, f) in file.enumerated() {
            passo(k, file.count); let id = f.deletingPathExtension().lastPathComponent; var c = chat[id] ?? Chat(id: id)
            pesi[id] = ((try? fm.attributesOfItem(atPath: f.path))?[.size] as? NSNumber)?.doubleValue ?? 0
            if leggi(f, &c) { chat[id] = c; piatti[id] = nil
                let u = cartella.appendingPathComponent(id + ".json"); if let d = try? JSONEncoder().encode(c) { try? d.write(to: u, options: .atomic); try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path) } }
        }
        let e = fm.enumerator(at: app, includingPropertiesForKeys: nil)
        while let f = e?.nextObject() as? URL { if f.lastPathComponent.hasPrefix("local_"), f.pathExtension == "json", let d = try? Data(contentsOf: f), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let id = o["cliSessionId"] as? String { nomi[id] = (o["title"] as? String ?? "", f.deletingPathExtension().lastPathComponent) } }
        for (id, c) in chat where piatti[id] == nil { piatti[id] = c.messaggi.map { Array(Self.piatto($0.s).utf8) } }
    }
    // MARK: cartelle (solo del semaforo: Claude non le vede) ed eliminazione
    struct Cartelle: Codable { var nomi: [String] = [], di: [String: String] = [:] }
    lazy var cartelle: Cartelle = (try? Data(contentsOf: cartella.appendingPathComponent("cartelle.dati"))).flatMap { try? JSONDecoder().decode(Cartelle.self, from: $0) } ?? Cartelle()
    func salvaCartelle() { if let d = try? JSONEncoder().encode(cartelle) { try? d.write(to: cartella.appendingPathComponent("cartelle.dati"), options: .atomic) } }
    func sposta(_ id: Set<String>, in n: String) { if !n.isEmpty, !cartelle.nomi.contains(n) { cartelle.nomi.append(n) }; for i in id { cartelle.di[i] = n.isEmpty ? nil : n }; salvaCartelle() }
    func rinomina(_ a: String, _ b: String) { guard !b.isEmpty, a != b, let i = cartelle.nomi.firstIndex(of: a) else { return }; if cartelle.nomi.contains(b) { cartelle.nomi.remove(at: i) } else { cartelle.nomi[i] = b }; for (k, v) in cartelle.di where v == a { cartelle.di[k] = b }; salvaCartelle() }
    func togliCartella(_ a: String) { cartelle.nomi.removeAll { $0 == a }; cartelle.di = cartelle.di.filter { $0.value != a }; salvaCartelle() }

    func svuota() { for f in (try? FileManager.default.contentsOfDirectory(at: cartella, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "json" { try? FileManager.default.trashItem(at: f, resultingItemURL: nil) } }      // le cartelle restano
    struct Spostato: Codable { let da: String, a: String }
    var ultime: URL { cartella.appendingPathComponent("eliminate.dati") }
    /// Tutto quello che appartiene a una sessione: la chat, i suoi allegati, la voce nell'elenco di Claude, l'indice.
    func file(di id: String) -> [URL] {
        guard id.range(of: "^[0-9a-fA-F-]{36}$", options: .regularExpression) != nil else { return [] }
        let fm = FileManager.default; var v: [URL] = []
        for p in (try? fm.contentsOfDirectory(at: fonti, includingPropertiesForKeys: nil)) ?? [] { v += [p.appendingPathComponent(id + ".jsonl"), p.appendingPathComponent(id)] }
        let e = fm.enumerator(at: app, includingPropertiesForKeys: nil)
        while let f = e?.nextObject() as? URL { if let l = nomi[id]?.file, f.lastPathComponent == l + ".json" { v.append(f) } }
        return (v + [cartella.appendingPathComponent(id + ".json")]).filter { fm.fileExists(atPath: $0.path) }
    }
    /// Nel Cestino, mai cancellate. Se un pezzo non si sposta, rimette a posto quelli già spostati di quella sessione. Restituisce quelle eliminate.
    func elimina(_ id: [String], temporanei: [String: [String]]) -> [String] {
        let fm = FileManager.default; var fatte: [String] = [], tutti: [Spostato] = []
        for i in id {
            var miei: [Spostato] = [], bene = true
            for f in file(di: i) + (temporanei[i] ?? []).map({ URL(fileURLWithPath: $0) }) where fm.fileExists(atPath: f.path) {
                var n: NSURL?; do { try fm.trashItem(at: f, resultingItemURL: &n); if let p = n?.path { miei.append(Spostato(da: f.path, a: p)) } } catch { bene = false; break }
            }
            if bene, !miei.isEmpty { fatte.append(i); tutti += miei; chat[i] = nil; piatti[i] = nil; nomi[i] = nil } else { for x in miei.reversed() { try? fm.moveItem(atPath: x.a, toPath: x.da) } }
        }
        if !tutti.isEmpty, let d = try? JSONEncoder().encode(tutti) { try? d.write(to: ultime, options: .atomic) }
        return fatte
    }
    /// Annulla l'ultima eliminazione. Non sovrascrive mai: se al suo posto c'è già qualcosa, quel pezzo resta nel Cestino.
    func rimetti() -> (Int, Int) {
        guard let d = try? Data(contentsOf: ultime), let v = try? JSONDecoder().decode([Spostato].self, from: d) else { return (0, 0) }
        let fm = FileManager.default; var ok = 0, no: [Spostato] = []
        for x in v { do { try fm.createDirectory(atPath: (x.da as NSString).deletingLastPathComponent, withIntermediateDirectories: true); if fm.fileExists(atPath: x.da) { no.append(x) } else { try fm.moveItem(atPath: x.a, toPath: x.da); ok += 1 } } catch { no.append(x) } }
        try? fm.removeItem(at: ultime); if !no.isEmpty, let d = try? JSONEncoder().encode(no) { try? d.write(to: ultime, options: .atomic) }
        return (ok, no.count)
    }
    func nome(_ id: String) -> String {
        if let t = nomi[id]?.titolo, !t.isEmpty { return t }
        if let t = chat[id]?.titolo, !t.isEmpty { return t }
        return chat[id]?.messaggi.first { $0.mio }.map { String($0.s.prefix(50)) } ?? "Chat senza nome"
    }
    /// La parola deve cominciare lì: "led" non trova "crudeledda".
    static func contiene(_ t: [UInt8], _ p: [UInt8]) -> Bool {
        t.withUnsafeBytes { b in
            guard let base = b.baseAddress else { return false }; var i = 0
            while i < b.count, let x = memmem(base + i, b.count - i, p, p.count) {
                let k = base.distance(to: UnsafeRawPointer(x))
                if k == 0 { return true }; let q = b[k - 1]; if !(q >= 97 && q <= 122 || q >= 48 && q <= 57 || q >= 128) { return true }
                i = k + 1
            }
            return false
        }
    }
    /// Prima i messaggi con tutte le parole, dal più recente; poi quelli a cui ne manca una. Al massimo 3 per chat.
    func cerca(_ q: String, massimo: Int = 40) -> [Trovato] {
        let p = Self.parole(q).map { Array($0.utf8) }; guard !p.isEmpty else { return [] }
        var v: [Trovato] = []
        for (id, m) in piatti { guard let c = chat[id] else { continue }
            let t = Array(Self.piatto(nome(id)).utf8), nel = p.map { Self.contiene(t, $0) }; var uno = false
            for (i, x) in m.enumerated() {
                var n = 0, qui = 0; for (k, w) in p.enumerated() { if Self.contiene(x, w) { n += 1; qui += 1 } else if nel[k] { n += 1 } }
                if qui > 0, n == p.count || p.count > 2 && n == p.count - 1 { uno = true; v.append(Trovato(chat: id, indice: i, quando: c.messaggi[i].t, tutte: n == p.count)) }
            }
            if !uno, !nel.contains(false), !m.isEmpty { v.append(Trovato(chat: id, indice: m.count - 1, quando: c.messaggi[m.count - 1].t, tutte: true)) }
        }
        v.sort { $0.tutte != $1.tutte ? $0.tutte : $0.quando > $1.quando }
        var perChat: [String: Int] = [:], visti = Set<String>(), r: [Trovato] = []
        for x in v { let m = chat[x.chat]!.messaggi[x.indice]
            guard perChat[x.chat, default: 0] < 3, visti.insert("\(Int(m.t))" + m.s.prefix(60)).inserted else { continue }      // una chat ripresa altrove ripete gli stessi messaggi
            perChat[x.chat, default: 0] += 1; r.append(x); if r.count == massimo { break } }
        return r
    }
    /// La frase attorno alla parola trovata, con le parole evidenziate.
    static func frase(_ s: String, _ parole: [String], attorno: Int = 130) -> NSAttributedString {
        let t = s.replacingOccurrences(of: #"[*`#|]+|\s+"#, with: " ", options: .regularExpression).replacingOccurrences(of: "  ", with: " ") as NSString
        let o: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        func dove(_ p: String, _ x: NSString) -> [NSRange] { var v: [NSRange] = [], da = 0
            while da < x.length { let q = x.range(of: p, options: o, range: NSRange(location: da, length: x.length - da)); if q.location == NSNotFound { break }
                if q.location == 0 || !CharacterSet.alphanumerics.contains(UnicodeScalar(x.character(at: q.location - 1)) ?? " ") { v.append(q) }; da = NSMaxRange(q) }
            return v }
        let primo = parole.compactMap { dove($0, t).first?.location }.min() ?? 0, da = max(0, primo - attorno / 2), a = min(t.length, da + attorno * 2)
        let pezzo = t.substring(with: t.rangeOfComposedCharacterSequences(for: NSRange(location: da, length: a - da))).trimmingCharacters(in: .whitespaces)
        let r = NSMutableAttributedString(string: (da > 0 ? "…" : "") + pezzo + (a < t.length ? "…" : ""), attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor])
        for p in parole { for q in dove(p, r.string as NSString) { r.addAttributes([.backgroundColor: Ricerca.blu.withAlphaComponent(0.32), .font: NSFont.systemFont(ofSize: 13, weight: .semibold)], range: q) } }
        return r
    }
}
/// Il semaforo non ha una barra dei menu sua: Copia, Incolla e Chiudi da tastiera vanno passati a mano.
final class FinestraScrivibile: NSWindow {
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            switch e.charactersIgnoringModifiers {
            case "v": return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
            case "c": return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
            case "x": return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
            case "a": return NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self)
            case "w": performClose(nil); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: e)
    }
}
/// Il mese della vista calendario: un disegno solo, si rifà soltanto quando cambia qualcosa.
final class Mese: NSView {
    var conta: [Int: Int] = [:], scelto: Int?, cambiato: () -> Void = {}, primo = Date()      // primo = il primo giorno del mese mostrato
    static let alto: CGFloat = 40, testa: CGFloat = 54
    private let titolo = NSTextField(labelWithString: ""), indietro = NSButton(), avanti = NSButton(), oggi = NSButton()
    override var isFlipped: Bool { true }
    static func giorno(_ t: Double) -> Int { Int(((t + Double(TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: t)))) / 86400).rounded(.down)) }
    static func data(_ g: Int) -> Date { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; let x = c.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(g) * 86400)); return Calendar(identifier: .gregorian).date(from: DateComponents(year: x.year, month: x.month, day: x.day, hour: 12))! }
    private static func forma(_ f: String) -> DateFormatter { let d = DateFormatter(); d.locale = Locale(identifier: "it_IT"); d.dateFormat = f; return d }
    private static let lungo = forma("EEEE d MMMM yyyy"), mese = forma("LLLL yyyy")
    static func maiuscola(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }
    static func nome(_ g: Int) -> String { maiuscola(lungo.string(from: data(g))) }
    private static func inizio(_ d: Date) -> Date { let c = Calendar(identifier: .gregorian); return c.date(from: DateComponents(year: c.component(.year, from: d), month: c.component(.month, from: d), day: 1, hour: 12))! }
    private var inizioGiorno: Int { Self.giorno(primo.timeIntervalSince1970) }
    private var quanti: Int { Calendar(identifier: .gregorian).range(of: .day, in: .month, for: primo)!.count }
    private var salto: Int { (Calendar(identifier: .gregorian).component(.weekday, from: primo) + 5) % 7 }      // lunedì = 0
    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: FinestraRicerca.largo - 40, height: 300)); titolo.font = .systemFont(ofSize: 15, weight: .bold); titolo.alignment = .center
        for (b, i, a) in [(indietro, "chevron.left", "Mese prima"), (avanti, "chevron.right", "Mese dopo")] { b.image = NSImage(systemSymbolName: i, accessibilityDescription: a)?.withSymbolConfiguration(.init(pointSize: 13, weight: .semibold)); b.isBordered = false; b.toolTip = a; b.target = self; b.action = #selector(sposta(_:)) }
        oggi.title = "Oggi"; oggi.bezelStyle = .rounded; oggi.controlSize = .small; oggi.font = .systemFont(ofSize: 11.5); oggi.target = self; oggi.action = #selector(vaiOggi); [titolo, indietro, avanti, oggi].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }
    func vaiAlScelto() { primo = Self.inizio(scelto.map(Self.data) ?? Date()) }
    @objc private func sposta(_ b: NSButton) { primo = Calendar(identifier: .gregorian).date(byAdding: .month, value: b === avanti ? 1 : -1, to: primo)!; disponi(); cambiato() }
    @objc private func vaiOggi() { let o = Self.giorno(Date().timeIntervalSince1970); scelto = conta[o] != nil ? o : conta.keys.max(); vaiAlScelto(); disponi(); cambiato() }
    func disponi() {
        let w = bounds.width, a = Self.inizio(Date()), r = (salto + quanti + 6) / 7; setFrameSize(NSSize(width: w, height: Self.testa + CGFloat(r) * Self.alto + 4))
        titolo.stringValue = Self.maiuscola(Self.mese.string(from: primo)); titolo.frame = NSRect(x: (w - 180) / 2, y: 4, width: 180, height: 20)
        indietro.frame = NSRect(x: (w - 180) / 2 - 28, y: 1, width: 28, height: 26); avanti.frame = NSRect(x: (w + 180) / 2, y: 1, width: 28, height: 26); oggi.sizeToFit(); oggi.frame.origin = NSPoint(x: w - oggi.frame.width, y: 2)
        indietro.isEnabled = conta.keys.min().map { $0 < inizioGiorno } ?? false; avanti.isEnabled = primo < a
        removeAllToolTips(); for k in 0..<quanti { if let n = conta[inizioGiorno + k] { addToolTip(casella(k), owner: "\(Self.nome(inizioGiorno + k)): \(n) session\(n == 1 ? "e" : "i")" as NSString, userData: nil) } }
        needsDisplay = true
    }
    private func casella(_ k: Int) -> NSRect { let l = bounds.width / 7, p = salto + k; return NSRect(x: CGFloat(p % 7) * l + 2, y: Self.testa + CGFloat(p / 7) * Self.alto + 2, width: l - 4, height: Self.alto - 4) }
    override func draw(_ r: NSRect) {
        func scrivi(_ s: String, _ f: NSFont, _ c: NSColor, _ q: NSRect, _ y: CGFloat) { let a = NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: c]), z = a.size(); a.draw(at: NSPoint(x: q.midX - z.width / 2, y: y)) }
        let l = bounds.width / 7, adesso = Self.giorno(Date().timeIntervalSince1970); for (i, n) in ["lun", "mar", "mer", "gio", "ven", "sab", "dom"].enumerated() { scrivi(n, .systemFont(ofSize: 11, weight: .medium), .secondaryLabelColor, NSRect(x: CGFloat(i) * l, y: 0, width: l, height: 1), 34) }
        for k in 0..<quanti {
            let g = inizioGiorno + k, n = conta[g] ?? 0, q = casella(k), f = NSBezierPath(roundedRect: q, xRadius: 7, yRadius: 7), su = g == scelto
            if su { NSColor.controlAccentColor.setFill(); f.fill() } else if n > 0 { Ricerca.blu.withAlphaComponent(min(0.1 + 0.05 * CGFloat(n), 0.4)).setFill(); f.fill() }
            if g == adesso, !su { let b = NSBezierPath(roundedRect: q.insetBy(dx: 0.75, dy: 0.75), xRadius: 6.5, yRadius: 6.5); b.lineWidth = 1.5; NSColor.controlAccentColor.setStroke(); b.stroke() }
            let c: NSColor = su ? .white : n > 0 ? .labelColor : .tertiaryLabelColor
            scrivi("\(k + 1)", fontStretto(14, n > 0 ? .semibold : .regular), c, q, n > 0 ? q.minY + 2 : q.midY - 8.5)
            if n > 0 { scrivi("\(n) session\(n == 1 ? "e" : "i")", fontStretto(10.5, .medium), su ? .white : .secondaryLabelColor, q, q.minY + 19) }
        }
    }
    override func mouseDown(with e: NSEvent) { clic(convert(e.locationInWindow, from: nil)) }
    func clic(_ p: NSPoint) { if let k = (0..<quanti).first(where: { casella($0).contains(p) }), conta[inizioGiorno + k] != nil, scelto != inizioGiorno + k { scelto = inizioGiorno + k; needsDisplay = true; cambiato() } }
}
final class FinestraRicerca: NSObject, NSWindowDelegate, NSSearchFieldDelegate {
    static let io = FinestraRicerca()
    static var usata = 0.0      // l'ultima ricerca fatta qui: accende la freccia circolare nella barra
    static let largo: CGFloat = 600
    var archivio = Archivio(), finestra: NSWindow?, trovati: [Archivio.Trovato] = [], aperto = "", giro = 0, pronto = false
    var chiedi: (String) -> Void = { _ in }, apriChat: (String) -> Void = { _ in }
    let campo = NSSearchField(), stato = NSTextField(labelWithString: ""), scorri = NSScrollView()
    lazy var domanda = NSButton(title: "Chiedi a Claude", target: self, action: #selector(chiediAClaude))

    func apri() {
        if let w = finestra { NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil); w.makeFirstResponder(campo); return }
        calendario = false; vista.selectedSegment = 0;      // si apre sempre con la lista: il calendario lo scegli tu
        giorniDi = ""; mese.scelto = nil
        let w = costruisci(); w.center(); NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil); w.orderFrontRegardless(); w.makeFirstResponder(campo)
        stato.stringValue = "Preparo le chat…"
        archivio.coda.async { [weak self] in guard let self else { return }
            self.archivio.carica { k, n in if k % 5 == 0 { DispatchQueue.main.async { if !self.pronto { self.stato.stringValue = "Preparo le chat… \(k) di \(n)" } } } }
            DispatchQueue.main.async { guard self.finestra != nil else { self.libera(); return }; self.pronto = true; self.cerca() }
        }
        Pulitore.sessioni { [weak self] s in guard let self, let s, self.finestra != nil else { return }; self.temporanei = Dictionary(s.map { ($0.id, $0.byte) }, uniquingKeysWith: +); self.percorsi = Dictionary(s.map { ($0.id, $0.percorsi) }, uniquingKeysWith: +); if self.pronto, self.trovati.isEmpty { self.ridisegna(tieni: true) } }
    }
    func costruisci() -> NSWindow {
        let L = Self.largo, H: CGFloat = 700
        let w = FinestraScrivibile(contentRect: NSRect(x: 0, y: 0, width: L, height: H), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Sessioni di Claude"; w.isReleasedWhenClosed = false; w.delegate = self
        let v = NSView(frame: NSRect(x: 0, y: 0, width: L, height: H)); w.contentView = v
        campo.frame = NSRect(x: 20, y: H - 50, width: L - 40 - 92, height: 32); vista.frame = NSRect(x: L - 104, y: H - 47, width: 86, height: 26); vista.isHidden = true; totali.frame = NSRect(x: 20, y: H - 154, width: L - 40, height: 62); totali.isHidden = true; campo.controlSize = .large; campo.font = .systemFont(ofSize: 15); campo.placeholderString = "Ti ricordi quando…"; campo.delegate = self; campo.stringValue = ""
        stato.frame = NSRect(x: 22, y: H - 76, width: 240, height: 17); scelta.frame = NSRect(x: L - 140, y: H - 81, width: 122, height: 24); filtri.frame = NSRect(x: L - 322, y: H - 81, width: 178, height: 24); filtri.controlSize = .small; filtri.font = .systemFont(ofSize: 11.5); scelta.isHidden = true; filtri.isHidden = true; stato.font = .systemFont(ofSize: 12); stato.textColor = .secondaryLabelColor
        scorri.frame = Self.spazio(H, false); scorri.hasVerticalScroller = true; scorri.scrollerStyle = .overlay; scorri.drawsBackground = false
        domanda.bezelStyle = .rounded; domanda.sizeToFit(); domanda.frame.origin = NSPoint(x: L - domanda.frame.width - 18, y: 14); domanda.isEnabled = false
        domanda.toolTip = "Apre una chat nuova con la domanda già scritta: la mandi tu. Claude cerca sul Mac e, col Remote Control acceso in quella chat, anche nel cloud."
        nota.alignment = .center; Self.icona(domanda, "questionmark.bubble"); nota.frame = NSRect(x: 20, y: 46, width: L - 40, height: 17); nota.font = .systemFont(ofSize: 12); nota.textColor = .secondaryLabelColor; nota.lineBreakMode = .byTruncatingTail
        sotto.spacing = 10; sotto.orientation = .horizontal; [campo, vista, stato, scelta, filtri, totali, scorri, sotto, nota].forEach(v.addSubview); finestra = w; aggiornaSotto(); return w
    }
    func controlTextDidChange(_ n: Notification) {
        giro += 1; let g = giro; domanda.isEnabled = !campo.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in if self?.giro == g { self?.cerca() } }
    }
    func cerca() {
        guard pronto else { return }
        let q = campo.stringValue, g = giro; aperto = ""
        guard q.trimmingCharacters(in: .whitespaces).count > 1 else { trovati = []; ridisegna(); return }
        Self.usata = Date().timeIntervalSince1970
        archivio.coda.async { [weak self] in guard let self else { return }; let r = self.archivio.cerca(q); DispatchQueue.main.async { if self.giro == g, self.finestra != nil { self.trovati = r; self.ridisegna() } } }
    }
    static let giorno: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "it_IT"); f.dateFormat = "EEEE d MMMM, HH:mm"; return f }()
    func chiave(_ t: Archivio.Trovato) -> String { t.chat + "|\(t.indice)" }
    func scheda(_ t: Archivio.Trovato, _ parole: [String]) -> NSView {
        let w = Self.largo - 40 - 28, m = archivio.chat[t.chat]!.messaggi, x = m[t.indice], k = chiave(t)
        let nome = TitoloInvertito(archivio.nome(t.chat), massimo: w)
        let quando = FinestraRitorno.testo(Self.giorno.string(from: Date(timeIntervalSince1970: x.t)) + " · " + (x.mio ? "hai scritto tu" : "ha risposto Claude") + (t.tutte ? "" : " · manca una parola"), .systemFont(ofSize: 12), .secondaryLabelColor, largo: w)
        var v: [NSView] = [nome, quando]
        func riga(_ y: Archivio.Messaggio, _ corpo: NSAttributedString, chi: Bool) { let f = FinestraRitorno.testo("", .systemFont(ofSize: 13), largo: w)
            let a = NSMutableAttributedString(string: chi ? (y.mio ? "Tu: " : "Claude: ") : "", attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: y.mio ? Ricerca.blu : NSColor.secondaryLabelColor]); a.append(corpo); f.attributedStringValue = a; v.append(f) }
        if aperto == k { for i in max(0, t.indice - 2)...min(m.count - 1, t.indice + 2) { riga(m[i], Archivio.frase(m[i].s, parole, attorno: i == t.indice ? 600 : 180), chi: true) } } else { riga(x, Archivio.frase(x.s, parole), chi: false) }
        let a = NSButton(title: "Apri la chat", target: self, action: #selector(apriTrovata(_:))), b = NSButton(title: aperto == k ? "Chiudi" : "Leggi qui", target: self, action: #selector(leggiQui(_:)))
        a.isEnabled = archivio.nomi[t.chat] != nil; if !a.isEnabled { a.toolTip = "Questa chat non c'è più in Claude: qui ne resta il testo." }
        Self.icona(a, "bubble.left.and.text.bubble.right", 11); Self.icona(b, aperto == k ? "chevron.up" : "text.alignleft", 11); v.append(tasti([a, b], k, w))
        let p = FinestraRitorno.pila(v, 5); p.setCustomSpacing(8, after: nome); p.setCustomSpacing(8, after: quando); return riquadro(p)
    }
    func ridisegna(tieni: Bool = false) {
        let vuoto = campo.stringValue.trimmingCharacters(in: .whitespaces).count < 2, chat = Set(trovati.map { $0.chat }).count
        let prima = archivio.chat.values.compactMap { $0.messaggi.first?.t }.filter { $0 > 0 }.min() ?? 0
        stato.stringValue = vuoto ? (filtro.isEmpty ? "\(sessioni().count) sessioni, da " + Self.giorno.string(from: Date(timeIntervalSince1970: prima)).components(separatedBy: ",")[0] : "\(sessioni().count) sessioni") : trovati.isEmpty ? "Non trovo niente con queste parole. Prova con meno parole, o chiedilo a Claude." : "\(trovati.count) risultat\(trovati.count == 1 ? "o" : "i") in \(chat) chat"
        let y = scorri.contentView.bounds.origin, parole = Archivio.parole(campo.stringValue)
        scelta.isHidden = !vuoto; filtri.isHidden = !vuoto; vista.isHidden = !vuoto; aggiornaTotali(vuoto && pronto); if !vuoto { scelte = []; conferma = false }; aggiornaFiltri(); aggiornaSotto()
        if vuoto && pronto { disponiSessioni() } else {
            let p = FinestraRitorno.pila(trovati.map { scheda($0, parole) }, 10); p.edgeInsets = NSEdgeInsets(top: 4, left: 20, bottom: 12, right: 20)
            let doc = VistaCapovolta(); p.translatesAutoresizingMaskIntoConstraints = false; doc.addSubview(p)
            NSLayoutConstraint.activate([p.topAnchor.constraint(equalTo: doc.topAnchor), p.leadingAnchor.constraint(equalTo: doc.leadingAnchor)])
            doc.frame = NSRect(x: 0, y: 0, width: Self.largo, height: max(p.fittingSize.height, 1)); scorri.documentView = doc; doc.layoutSubtreeIfNeeded()
        }
        scorri.contentView.scroll(to: tieni ? y : .zero); scorri.reflectScrolledClipView(scorri.contentView)
    }
    // MARK: lista o calendario, e il totale di tutto
    let totali = NSView(), mese = Mese(); var calendario = false, giorni: [Int: Set<String>] = [:], giorniDi = ""
    lazy var vista: NSSegmentedControl = {
        let s = NSSegmentedControl(images: [("list.bullet", "Lista"), ("calendar", "Calendario")].map { NSImage(systemSymbolName: $0.0, accessibilityDescription: $0.1)!.withSymbolConfiguration(.init(pointSize: 13, weight: .medium))! }, trackingMode: .selectOne, target: self, action: #selector(cambiaVista))
        s.setToolTip("Lista", forSegment: 0); s.setToolTip("Calendario: clicca un giorno per vedere le sue sessioni", forSegment: 1); s.setWidth(40, forSegment: 0); s.setWidth(40, forSegment: 1); s.selectedSegment = calendario ? 1 : 0; return s }()
    @objc func cambiaVista() { calendario = vista.selectedSegment == 1; ridisegna() }
    static func spazio(_ H: CGFloat, _ conTotale: Bool) -> NSRect { NSRect(x: 0, y: 72, width: largo, height: H - 72 - (conTotale ? 160 : 84)) }
    /// Somma delle sessioni mostrate: tutte, o quelle della cartella scelta.
    func aggiornaTotali(_ si: Bool) {
        let v = si ? sessioni() : []; totali.isHidden = v.isEmpty; if let H = finestra?.contentView?.bounds.height { scorri.frame = Self.spazio(H, !v.isEmpty) }
        totali.subviews.forEach { $0.removeFromSuperview() }; guard !v.isEmpty else { return }
        let m = v.reduce(0) { $0 + $1.messaggi.count }, miei = v.reduce(0) { $0 + $1.messaggi.filter { $0.mio }.count }, c = v.reduce(0) { $0 + (archivio.pesi[$1.id] ?? 0) }, t = v.reduce(0) { $0 + (temporanei[$1.id] ?? 0) }
        let titolo = FinestraRitorno.testo(filtro.isEmpty ? "Totale" : filtro == senza ? "Totale senza cartella" : "Totale di \(filtro)", .systemFont(ofSize: 13, weight: .bold), .labelColor, largo: Self.largo - 68)
        let p = FinestraRitorno.pila([titolo, rigaDati(m, miei, v.reduce(0) { $0 + $1.azione }, v.reduce(0) { $0 + $1.nuovi }, v.reduce(0) { $0 + $1.riletti }, c, t)], 6)
        let q = riquadro(p); p.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 11, right: 14); totali.addSubview(q)
        NSLayoutConstraint.activate([q.topAnchor.constraint(equalTo: totali.topAnchor), q.leadingAnchor.constraint(equalTo: totali.leadingAnchor)])
    }
    static let punti: NumberFormatter = { let f = NumberFormatter(); f.locale = Locale(identifier: "en_US"); f.numberStyle = .decimal; f.groupingSeparator = "."; f.usesGroupingSeparator = true; return f }()
    func dato(_ simb: String, _ s: String, _ aiuto: String, _ largo: CGFloat) -> NSView {
        let i = NSImageView(image: simbolo(simb, .secondaryLabelColor, 10.5)); i.translatesAutoresizingMaskIntoConstraints = false; i.widthAnchor.constraint(equalToConstant: 15).isActive = true
        let x = NSTextField(labelWithString: s); x.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        let r = NSStackView(views: [i, x]); r.spacing = 5; r.toolTip = aiuto; r.translatesAutoresizingMaskIntoConstraints = false; r.widthAnchor.constraint(equalToConstant: largo).isActive = true; r.distribution = .fill; x.setContentHuggingPriority(.defaultLow, for: .horizontal); return r
    }
    /// Messaggi, tempo, token e peso: le stesse quattro colonne per una sessione e per il totale.
    func rigaDati(_ m: Int, _ miei: Int, _ azione: Double, _ nuovi: Int, _ riletti: Int, _ chat: Double, _ temp: Double) -> NSView {
        func n(_ x: Int) -> String { Self.punti.string(from: x as NSNumber) ?? "\(x)" }
        let d = NSStackView(views: [
            dato("bubble.left.and.bubble.right", n(m) + " messaggi", "\(n(miei)) tuoi e \(n(m - miei)) di Claude", 132),
            dato("timer", Self.tempo(azione), "Tempo in cui Claude ha lavorato, senza le attese tra un messaggio e l'altro", 122),
            dato("circle.hexagongrid", Self.migliaia(nuovi) + " token", "Token nuovi, letti o scritti. In più ha riletto dalla memoria \(Self.migliaia(riletti)) token, che costano molto meno.", 140),
            dato("internaldrive", DesktopClaude.quanto(chat + temp), "Le chat pesano \(DesktopClaude.quanto(chat)), i file temporanei \(DesktopClaude.quanto(temp))", 110)]); d.spacing = 8; return d
    }
    /// Una sessione sta in tutti i giorni in cui vi siete scritti, non solo nell'ultimo.
    func contaGiorni() {
        let v = sessioni(), f = filtro + "|\(v.count)|\(v.reduce(0) { $0 + $1.messaggi.count })|\(Mese.giorno(Date().timeIntervalSince1970))"; guard f != giorniDi else { return }
        giorniDi = f; giorni = [:]; for c in v { for g in Set(c.messaggi.lazy.filter { $0.t > 0 }.map { Mese.giorno($0.t) }) { giorni[g, default: []].insert(c.id) } }
        mese.conta = giorni.mapValues { $0.count }; if mese.scelto == nil || giorni[mese.scelto!] == nil { mese.scelto = giorni.keys.max(); mese.vaiAlScelto() }
        mese.cambiato = { [weak self] in self?.avviso = ""; self?.ridisegna(tieni: true) }; mese.disponi()
    }
    // MARK: le sessioni recenti, quando il campo è vuoto
    var temporanei: [String: Double] = [:], pulizia: (String) -> Void = { _ in }, ordine = 0
    lazy var scelta: NSPopUpButton = { let p = NSPopUpButton(); p.addItems(withTitles: ["Più recenti", "Più pesanti", "Più token", "Più lunghe"]); p.controlSize = .small; p.font = .systemFont(ofSize: 11.5); p.target = self; p.action = #selector(riordina); return p }()
    static let puoiEliminare = false
    var scelte: Set<String> = [], filtro = "", conferma = false, avviso = "", percorsi: [String: [String]] = [:], occupate: () -> Set<String> = { [] }, senza = "\u{1}senza"
    let filtri = NSPopUpButton(), sotto = NSStackView(), nota = NSTextField(labelWithString: "")
    var ripristinabile: Bool { FileManager.default.fileExists(atPath: archivio.ultime.path) }
    static func icona(_ b: NSButton, _ n: String, _ punti: CGFloat = 12) { b.image = NSImage(systemSymbolName: n, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: punti, weight: .medium)); b.imagePosition = .imageLeading; b.imageHugsTitle = true }
    func piccolo(_ t: String, _ i: String, _ a: Selector, _ c: NSColor? = nil) -> NSButton { let b = NSButton(title: t, target: self, action: a); b.bezelStyle = .rounded; b.bezelColor = c; Self.icona(b, i); return b }
    /// I tasti di una scheda, al centro.
    func tasti(_ v: [NSButton], _ id: String, _ w: CGFloat) -> NSView {
        for z in v { z.identifier = .init(id); z.bezelStyle = .rounded; z.controlSize = .regular; z.font = .systemFont(ofSize: 12.5) }
        let r = NSStackView(views: v), q = NSView(); r.spacing = 10; r.translatesAutoresizingMaskIntoConstraints = false; q.translatesAutoresizingMaskIntoConstraints = false; q.addSubview(r)
        NSLayoutConstraint.activate([q.widthAnchor.constraint(equalToConstant: w), r.centerXAnchor.constraint(equalTo: q.centerXAnchor), r.topAnchor.constraint(equalTo: q.topAnchor), r.bottomAnchor.constraint(equalTo: q.bottomAnchor)]); return q
    }
    /// La riga in basso: con qualcosa di spuntato mostra cosa farne, altrimenti pulizia e domanda.
    func aggiornaSotto() {
        sotto.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if scelte.isEmpty {
            nota.stringValue = !avviso.isEmpty ? avviso : "Non ricordi le parole giuste? Lo cerco io."
            var v: [NSView] = []; if !avviso.isEmpty, ripristinabile { v.append(piccolo("Rimetti a posto", "arrow.uturn.backward", #selector(rimettiAPosto))) }
            v += [piccolo("Pulizia…", "bubbles.and.sparkles", #selector(vaiAllaPulizia(_:)))]
            if v.count == 1 { let b = piccolo("Claude sul web", "cloud", #selector(apriWeb)); b.toolTip = "Apre claude.ai nel browser: lì ci sono le sessioni cloud, che il semaforo non può leggere."; v.append(b) }
            v.append(domanda); v.forEach(sotto.addArrangedSubview)
        } else {
            let n = scelte.count, p = scelte.reduce(0) { $0 + peso($1) }
            nota.stringValue = "\(n) selezionat\(n == 1 ? "a" : "e") · " + DesktopClaude.quanto(p)
            let m = NSPopUpButton(frame: .zero, pullsDown: true); m.addItem(withTitle: "Sposta in…"); m.lastItem?.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            for c in archivio.cartelle.nomi { m.addItem(withTitle: c); m.lastItem?.representedObject = c }
            m.menu?.addItem(.separator()); m.addItem(withTitle: "Nuova cartella…"); m.lastItem?.tag = 1; m.addItem(withTitle: "Togli dalla cartella"); m.lastItem?.tag = 2; m.target = self; m.action = #selector(spostaIn(_:))
            sotto.addArrangedSubview(piccolo("Annulla", "xmark", #selector(annullaScelta))); sotto.addArrangedSubview(m)
            if Self.puoiEliminare { sotto.addArrangedSubview(piccolo(conferma ? "Confermi? Vanno nel Cestino" : "Elimina", "trash", #selector(eliminaScelte), conferma ? .systemRed : nil)) }
        }
        let s = sotto.fittingSize; sotto.frame = NSRect(x: (Self.largo - s.width) / 2, y: 12, width: s.width, height: 28)
    }
    func aggiornaFiltri() {
        filtri.removeAllItems(); let ids = Set(archivio.chat.values.filter { !$0.messaggi.isEmpty }.map { $0.id }), di = archivio.cartelle.di.filter { ids.contains($0.key) }
        func voce(_ t: String, _ k: String, _ tag: Int = 0) { let i = NSMenuItem(title: t, action: nil, keyEquivalent: ""); i.representedObject = k; i.tag = tag; filtri.menu?.addItem(i); if tag == 0, k == filtro { filtri.select(i) } }
        voce("Tutte le sessioni", ""); for c in archivio.cartelle.nomi { voce("\(c) (\(di.values.filter { $0 == c }.count))", c) }
        if !archivio.cartelle.nomi.isEmpty { voce("Senza cartella", senza) }
        filtri.menu?.addItem(.separator()); voce("Nuova cartella…", "", 1)
        if !filtro.isEmpty, filtro != senza { voce("Rinomina \"\(filtro)\"…", "", 2); voce("Togli la cartella \"\(filtro)\"", "", 3) }
        voce("Svuota l'indice…", "", 4)
        filtri.target = self; filtri.action = #selector(filtra)
    }
    func chiediNome(_ titolo: String, _ t: String = "") -> String? {
        let a = NSAlert(); a.messageText = titolo; a.addButton(withTitle: "Va bene"); a.addButton(withTitle: "Annulla")
        let c = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24)); c.stringValue = t; a.accessoryView = c; a.window.initialFirstResponder = c
        guard a.runModal() == .alertFirstButtonReturn else { return nil }; let n = c.stringValue.trimmingCharacters(in: .whitespacesAndNewlines); return n.isEmpty ? nil : String(n.prefix(40))
    }
    @objc func filtra() {
        guard let i = filtri.selectedItem else { return }
        switch i.tag {
        case 1: if let n = chiediNome("Nome della nuova cartella") { archivio.sposta([], in: n); filtro = n }
        case 2: if let n = chiediNome("Nuovo nome della cartella", filtro) { archivio.rinomina(filtro, n); filtro = n }
        case 3: archivio.togliCartella(filtro); filtro = ""; avviso = "Cartella tolta: le sessioni ci sono ancora."
        case 4:
            let a = NSAlert(); a.messageText = "Svuotare l'indice della ricerca?"; a.informativeText = "Il testo salvato va nel Cestino. Le chat restano in Claude, e alla prossima apertura l'indice si rifà. Le sessioni che Claude ha già cancellato non si troveranno più."
            a.addButton(withTitle: "Svuota"); a.addButton(withTitle: "Annulla"); guard a.runModal() == .alertFirstButtonReturn else { ridisegna(tieni: true); return }
            archivio.svuota(); finestra?.close(); return
        default: filtro = i.representedObject as? String ?? ""
        }
        scelte = []; conferma = false; ridisegna()
    }
    @objc func spostaIn(_ m: NSPopUpButton) {
        guard let i = m.selectedItem else { return }; var n = i.representedObject as? String ?? ""
        if i.tag == 1 { guard let x = chiediNome("Nome della nuova cartella") else { return }; n = x } else if i.tag != 2, n.isEmpty { return }
        archivio.sposta(scelte, in: n); scelte = []; conferma = false; ridisegna(tieni: true)
    }
    @objc func spuntaSessione(_ b: NSButton) { let k = b.identifier?.rawValue ?? ""; if b.state == .on { scelte.insert(k) } else { scelte.remove(k) }; conferma = false; avviso = ""; aggiornaSotto() }
    @objc func annullaScelta() { scelte = []; conferma = false; ridisegna(tieni: true) }
    @objc func eliminaScelte() {
        if !conferma { conferma = true; aggiornaSotto(); return }
        let no = occupate(), v = scelte.filter { !no.contains($0) }, a = archivio, p = percorsi, saltate = scelte.count - v.count; conferma = false; scelte = []
        a.coda.async { let f = a.elimina(Array(v), temporanei: p); DispatchQueue.main.async { [weak self] in guard let self, self.archivio === a else { return }
            let n = f.count; self.avviso = "\(n) session\(n == 1 ? "e" : "i") nel Cestino" + (saltate > 0 ? ", \(saltate) in uso saltat\(saltate == 1 ? "a" : "e")" : "") + (v.count > n ? ", \(v.count - n) non riuscit\(v.count - n == 1 ? "a" : "e")" : "") + "."; self.ridisegna(tieni: true) } }
    }
    @objc func rimettiAPosto() {
        let a = archivio; a.coda.async { let (ok, no) = a.rimetti(); a.carica(); DispatchQueue.main.async { [weak self] in guard let self, self.archivio === a else { return }; self.avviso = no == 0 && ok > 0 ? "Rimesse a posto." : "Rimessi \(ok) file, \(no) sono ancora nel Cestino."; self.ridisegna(tieni: true) } }
    }
    @objc func riordina() { ordine = scelta.indexOfSelectedItem; ridisegna() }
    @objc func vaiAllaPulizia(_ b: NSButton) { pulizia(b.identifier?.rawValue ?? "") }
    static func tempo(_ s: Double) -> String { let m = Int((s / 60).rounded()); return m < 1 ? "meno di 1 min" : m < 60 ? "\(m) min" : m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min" }
    static func migliaia(_ n: Int) -> String { n < 1000 ? "\(n)" : n < 1_000_000 ? "\(Int((Double(n) / 1000).rounded())) mila" : String(format: n < 1_000_000_000 ? "%.1f mln" : "%.2f mld", Double(n) / (n < 1_000_000_000 ? 1e6 : 1e9)).replacingOccurrences(of: ".", with: ",") }
    static func gruppo(_ t: Double, _ ora: Date = Date()) -> String {
        let c = Calendar.current, d = Date(timeIntervalSince1970: t), g = c.dateComponents([.day], from: c.startOfDay(for: d), to: c.startOfDay(for: ora)).day ?? 0
        return g <= 0 ? "Oggi" : g == 1 ? "Ieri" : g < 7 ? "Ultimi 7 giorni" : g < 30 ? "Ultimo mese" : "Più vecchie"
    }
    static let breve: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "it_IT"); f.dateFormat = "EEE d MMM, HH:mm"; return f }()
    func peso(_ id: String) -> Double { (archivio.pesi[id] ?? 0) + (temporanei[id] ?? 0) }
    func sessioni() -> [Archivio.Chat] {
        let di = archivio.cartelle.di, v = archivio.chat.values.filter { !$0.messaggi.isEmpty && $0.fine > 0 && (filtro.isEmpty || filtro == senza ? filtro.isEmpty || di[$0.id] == nil : di[$0.id] == filtro) }
        switch ordine {
        case 1: return v.sorted { peso($0.id) > peso($1.id) }
        case 2: return v.sorted { $0.nuovi > $1.nuovi }
        case 3: return v.sorted { $0.azione > $1.azione }
        default: return v.sorted { $0.fine > $1.fine }
        }
    }
    /// Una scheda si rifà solo se qualcosa che mostra è cambiato: spuntare, filtrare, riordinare o eliminare riusa quelle già pronte.
    private var schede: [String: (firma: String, vista: NSView, spunta: NSButton)] = [:]
    func schedaSessione(_ c: Archivio.Chat, _ no: Set<String>) -> NSView {
        let u = no.contains(c.id), f = "\(c.messaggi.count)|\(c.nuovi)|\(c.riletti)|\(c.azione)|\(c.inizio)|\(c.fine)|\(archivio.pesi[c.id] ?? 0)|\(temporanei[c.id] ?? 0)|\(u)|\(archivio.cartelle.di[c.id] ?? "")|\(archivio.nomi[c.id] != nil)|\(archivio.nome(c.id))"
        if let s = schede[c.id], s.firma == f { s.spunta.state = scelte.contains(c.id) ? .on : .off; return s.vista }
        let (r, b) = rigaSessione(c, inUso: u), v = Self.ferma(r); schede[c.id] = (f, v, b); return v
    }
    func rigaSessione(_ c: Archivio.Chat, inUso: Bool) -> (NSView, NSButton) {
        let w = Self.largo - 40 - 28, t = temporanei[c.id] ?? 0, miei = c.messaggi.filter { $0.mio }.count
        let cart = archivio.cartelle.di[c.id] ?? ""
        let nome = TitoloInvertito(archivio.nome(c.id), massimo: w - (cart.isEmpty ? 30 : 190))
        let sp = NSButton(checkboxWithTitle: "", target: self, action: #selector(spuntaSessione(_:))); sp.identifier = .init(c.id); sp.state = scelte.contains(c.id) ? .on : .off; sp.isEnabled = !inUso; sp.toolTip = inUso ? "È la chat aperta o sta lavorando: non si può eliminare." : "Seleziona per spostarla in una cartella" + (Self.puoiEliminare ? " o eliminarla" : "")
        let vuoto = NSView(); vuoto.setContentHuggingPriority(.init(1), for: .horizontal)
        let testa = NSStackView(views: [sp, nome, vuoto]); testa.spacing = 6; testa.translatesAutoresizingMaskIntoConstraints = false; testa.widthAnchor.constraint(equalToConstant: w).isActive = true
        if !cart.isEmpty { let i = NSImageView(image: simbolo("folder.fill", Ricerca.blu, 10.5)), l = NSTextField(labelWithString: cart); l.font = .systemFont(ofSize: 12, weight: .medium); l.textColor = Ricerca.blu; l.lineBreakMode = .byTruncatingTail; l.widthAnchor.constraint(lessThanOrEqualToConstant: 130).isActive = true; testa.addArrangedSubview(i); testa.addArrangedSubview(l) }
        let f = Self.breve, date = FinestraRitorno.testo("Iniziata " + f.string(from: Date(timeIntervalSince1970: c.inizio)) + "   ·   ultima attività " + f.string(from: Date(timeIntervalSince1970: c.fine)), .systemFont(ofSize: 12), .secondaryLabelColor, largo: w)
        let dati = rigaDati(c.messaggi.count, miei, c.azione, c.nuovi, c.riletti, archivio.pesi[c.id] ?? 0, t)
        let a = NSButton(title: "Apri la chat", target: self, action: #selector(apriTrovata(_:))); a.isEnabled = archivio.nomi[c.id] != nil; if !a.isEnabled { a.toolTip = "Questa chat non c'è più in Claude: qui ne resta il testo." }
        Self.icona(a, "bubble.left.and.text.bubble.right", 11); var tasti = [a]
        if t >= 1e6 { let p = NSButton(title: "Togli temporanei · " + DesktopClaude.quanto(t), target: self, action: #selector(vaiAllaPulizia(_:))); p.toolTip = "Apre la finestra della pulizia su questa sessione: scegli lì cosa togliere."; Self.icona(p, "bubbles.and.sparkles", 11); tasti.append(p) }
        let r = self.tasti(tasti, c.id, w)
        let p = FinestraRitorno.pila([testa, date, dati, r], 5); p.setCustomSpacing(8, after: testa); p.setCustomSpacing(9, after: date); p.setCustomSpacing(10, after: dati)
        return (riquadro(p), sp)
    }
    func riquadro(_ p: NSStackView) -> NSView {
        p.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        let c = NSBox(); c.boxType = .custom; c.titlePosition = .noTitle; c.cornerRadius = 10; c.borderWidth = 0; c.fillColor = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.05) : NSColor(white: 0, alpha: 0.055) }; c.contentViewMargins = .zero; c.translatesAutoresizingMaskIntoConstraints = false
        c.contentView!.addSubview(p); let q = c.contentView!
        NSLayoutConstraint.activate([p.topAnchor.constraint(equalTo: q.topAnchor), p.bottomAnchor.constraint(equalTo: q.bottomAnchor), p.leadingAnchor.constraint(equalTo: q.leadingAnchor), p.trailingAnchor.constraint(equalTo: q.trailingAnchor), c.widthAnchor.constraint(equalToConstant: Self.largo - 40)])
        return c
    }
    /// Le schede stanno in un foglio che resta: si misurano una volta sola e poi si spostano, senza ricalcolare tutto l'elenco a ogni clic.
    private var foglio = VistaCapovolta()
    static func ferma(_ v: NSView) -> NSView {
        let f = VistaCapovolta(); f.addSubview(v); NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: f.topAnchor), v.leadingAnchor.constraint(equalTo: f.leadingAnchor)])
        f.frame.size = NSSize(width: largo - 40, height: ceil(v.fittingSize.height)); return f
    }
    func disponiSessioni() {
        var g = "", y: CGFloat = 4, dopo: [NSView] = []; let no = occupate()
        func metti(_ v: NSView) { v.setFrameOrigin(NSPoint(x: 20, y: y)); y += v.frame.height + 10; dopo.append(v) }
        var v = sessioni()
        if calendario {
            contaGiorni(); metti(mese); let s = mese.scelto.flatMap { giorni[$0] } ?? []; v = v.filter { s.contains($0.id) }
            if let d = mese.scelto { metti(Self.ferma(FinestraRitorno.testo(Mese.nome(d) + " · \(v.count) session\(v.count == 1 ? "e" : "i")", .systemFont(ofSize: 13, weight: .bold), .secondaryLabelColor, largo: Self.largo - 40))) }
        }
        for c in v {
            let n = calendario ? g : Self.gruppo(c.fine)
            if ordine == 0, !calendario, n != g { g = n; metti(titoli[n] ?? { let t = Self.ferma(FinestraRitorno.testo(n, .systemFont(ofSize: 13, weight: .bold), .secondaryLabelColor, largo: Self.largo - 40)); titoli[n] = t; return t }()) }
            metti(schedaSessione(c, no))
        }
        let tenute = Set(dopo.map { ObjectIdentifier($0) }); foglio.subviews.filter { !tenute.contains(ObjectIdentifier($0)) }.forEach { $0.removeFromSuperview() }
        for v in dopo where v.superview !== foglio { foglio.addSubview(v) }
        foglio.frame = NSRect(x: 0, y: 0, width: Self.largo, height: max(y + 2, 1)); if scorri.documentView !== foglio { scorri.documentView = foglio }
    }
    private var titoli: [String: NSView] = [:]
    @objc func leggiQui(_ b: NSButton) { let k = b.identifier?.rawValue ?? ""; aperto = aperto == k ? "" : k; ridisegna(tieni: true) }
    @objc func apriTrovata(_ b: NSButton) { if let id = b.identifier?.rawValue.split(separator: "|").first, let f = archivio.nomi[String(id)]?.file { apriChat(f) } }
    @objc func chiediAClaude() {
        let q = campo.stringValue.trimmingCharacters(in: .whitespacesAndNewlines); guard !q.isEmpty else { return }
        chiedi(Self.testoDomanda(q))
    }
    /// Il semaforo non legge il cloud: lo fa Claude coi suoi strumenti, e l'elenco cloud c'è solo col Remote Control acceso.
    static func testoDomanda(_ q: String) -> String { "Cerca nelle nostre sessioni precedenti, sia su questo Mac sia in Claude cloud: \"\(q)\". Dimmi in quale chat era, quando, e cosa avevamo fatto. Se le sessioni cloud non le vedi, dimmelo: forse va acceso il Remote Control in questa chat." }
    static let web = URL(string: "https://claude.ai/code")!
    @objc func apriWeb() { NSWorkspace.shared.open(Self.web) }
    func libera() { schede = [:]; titoli = [:]; foglio = VistaCapovolta(); archivio = Archivio(); trovati = []; pronto = false; aperto = ""; temporanei = [:]; percorsi = [:]; scelte = []; conferma = false; avviso = ""; filtro = "" }
    func windowWillClose(_ n: Notification) { finestra?.contentView = nil; finestra = nil; scorri.documentView = nil; if pronto { libera() } }      // il testo non resta in memoria
}
/// Il titolo di una sessione, a colori invertiti: chiaro sul tema scuro, scuro su quello chiaro. Si adegua da solo se il tema cambia.
final class TitoloInvertito: NSView {
    init(_ s: String, massimo: CGFloat) {
        super.init(frame: .zero); translatesAutoresizingMaskIntoConstraints = false; toolTip = s
        let t = NSTextField(labelWithString: s); t.font = .systemFont(ofSize: 14, weight: .semibold); t.lineBreakMode = .byTruncatingTail; t.translatesAutoresizingMaskIntoConstraints = false
        t.textColor = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.08, alpha: 1) : .white }
        t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal); addSubview(t)
        NSLayoutConstraint.activate([t.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9), t.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9), t.topAnchor.constraint(equalTo: topAnchor, constant: 3), t.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3), widthAnchor.constraint(lessThanOrEqualToConstant: massimo)])
    }
    required init?(coder: NSCoder) { nil }
    override func draw(_ r: NSRect) {
        (effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.95, alpha: 1) : NSColor(white: 0.13, alpha: 1)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}
final class VistaCapovolta: NSView { override var isFlipped: Bool { true } }

/// La guida ai simboli: cosa vuol dire ogni luce, colore e icona della barra. Si costruisce quando la apri e si butta quando la chiudi.
final class FinestraGuida: NSObject, NSWindowDelegate {
    static let io = FinestraGuida(), largo: CGFloat = 540
    var finestra: NSWindow?
    typealias Voce = (NSImage, String, String)
    static func capitoli() -> [(String, String, [Voce])] {
        func s(_ n: String, _ c: NSColor = .labelColor) -> NSImage { simbolo(n, c, 16) }
        func luce(_ x: Stato, _ passo: Int = 0) -> NSImage { icona(per: x, passo: passo, altezza: 30) }
        return [
            ("Il semaforo", "Ti dice a che punto è Claude, senza dover aprire la chat.", [
                (luce(.lavorando, 1), "Luce bianca che sale", "Claude sta lavorando. Puoi fare altro: quando avrà finito o avrà bisogno di te, la luce cambierà."),
                (luce(.finito), "Verde", "Claude ha finito e ora tocca a te. La luce si spegne dopo che hai guardato la chat."),
                (luce(.giallo), "Giallo che lampeggia", "Claude è fermo perché aspetta una tua risposta o un permesso. Finché non rispondi, non va avanti."),
                (luce(.rosso), "Rosso che lampeggia", "Claude ha bisogno di usare il tuo Mac, con mouse e tastiera, e aspetta che tu glielo permetta."),
                (luce(.errore), "Rosso fisso", "Claude si è fermato per un errore, per esempio perché è caduta la connessione, e il lavoro è rimasto a metà. Apri la chat e digli di continuare."),
                (luce(.operazione), "Blu", "Claude ti ha già risposto e puoi scrivergli, ma un lavoro lungo sta ancora andando avanti per conto suo."),
                (luce(.pausa), "Tre luci bianche insieme", "Hai messo tu il lavoro in pausa. Per farlo ripartire scegli Riprendi nel menu."),
                (luce(.crediti), "Giallo fisso", "I crediti sono finiti e Claude si è dovuto fermare. Potrà riprendere quando si ricaricano.")]),
            ("Crediti e memoria della chat", "Le percentuali dicono sempre quanto ti resta, non quanto hai usato.", [
                (s("circle.circle.fill"), "Gettone bianco (nero col tema chiaro)", "Sono i crediti che si ricaricano ogni 5 ore. Quando finiscono, al posto della percentuale leggi fra quanto tornano."),
                (s("circle.circle.fill", verdeSettimana), "Gettone verde", "Sono i crediti di tutta la settimana. Si alterna con quello bianco, per non occupare altro spazio."),
                (s("circle.circle.fill", rossoErrore), "Gettone rosso", "I crediti stanno per finire: ne resta meno del 20%."),
                (s("bubble.left.fill", bluContesto), "Fumetto blu", "È lo spazio che resta nella memoria della chat aperta. Più la conversazione si allunga, più la percentuale scende."),
                (s("bubble.left.fill", Colori.giallo), "Fumetto giallo", "La memoria della chat è quasi piena. Fra poco Claude riassumerà da solo la conversazione per fare spazio, e poi continuerà.")]),
            ("Cosa sta facendo Claude", "Queste icone compaiono mentre succede qualcosa e poi spariscono da sole.", [
                (s("magnifyingglass"), "Lente", "Sta cercando un file o un'informazione nel Mac o in un disco esterno."),
                (s("ritroso", Ricerca.blu), "Freccia che torna indietro", "Sta rileggendo le vostre sessioni precedenti per ritrovare qualcosa di già fatto."),
                (s("globe", Ricerca.celeste), "Globo", "Sta cercando su Internet."),
                (s("link", Ricerca.fucsia), "Catena", "Sta usando un servizio collegato al tuo account, per esempio Google Drive."),
                (s("photo.fill"), "Foto", "Sta guardando una foto, un video, una grafica o quello che c'è sullo schermo."),
                (s("waveform"), "Onda", "Sta lavorando su un audio: lo trascrive, lo sincronizza o ne cerca il ritmo."),
                (s("waveform.path.ecg"), "Battito", "Sta monitorando qualcosa, per esempio la batteria o le prestazioni. Nel menu c'è scritto che cosa."),
                (s("stelle", Ricerca.rosa), "Stelline", "Sta creando qualcosa da vedere, come un video, una grafica o un'immagine ingrandita."),
                (s("terminale", Ricerca.acqua), "Segno del terminale", "Sta facendo qualcosa sul Mac al posto tuo, come aprire un'app o spostare dei file. Non tocca il tuo mouse."),
                (ingrandita(iconaCursore(), 1.4), "Freccia arancione", "Sta usando un'app in sottofondo con un mouse tutto suo. Tu puoi continuare a usare il tuo."),
                (s("puzzlepiece.extension.fill", DesktopClaude.lilla), "Pezzo di puzzle", "Sta seguendo una skill, cioè le istruzioni già pronte per un certo tipo di lavoro."),
                (DesktopClaude.disegnoSkill(16, rotta: true), "Puzzle col triangolo", "La skill non si è aperta o ha un problema. Chiedi a Claude di controllarla.")]),
            ("File e dischi", "Ti aiutano a capire quando un file è pronto e quando un disco si può staccare.", [
                (s("arrow.down.doc.fill", .systemOrange), "Foglio arancione", "Claude sta salvando un file sul Mac, o una sua operazione sta scaricando da Internet. Accanto vedi a che punto è."),
                (s("arrow.up.doc.fill", .systemGreen), "Foglio verde", "Claude ti sta mandando in chat un file che gli hai chiesto."),
                (s("disco"), "Disco con la freccia", "Claude sta copiando dei file su un disco esterno, o ci sta lavorando sopra. Aspetta prima di staccarlo."),
                (s("disco-ok"), "Disco con la spunta verde", "La copia è finita. La spunta resta per qualche secondo; prima di staccare il disco, ricordati di espellerlo."),
                (s("disco-x"), "Disco con la croce", "La copia è stata annullata prima di finire, quindi sul disco potrebbero mancare dei file."),
                (s("disco-err"), "Disco col punto esclamativo", "Qualcosa è andato storto: la scrittura non è riuscita, oppure il disco si è scollegato a metà."),
                (s("trash.fill", .systemOrange), "Cestino", "Vecchie chat hanno lasciato almeno 1 GB di file temporanei che puoi togliere. Se lampeggia, la pulizia è in corso.")]),
            ("La chat che stai guardando", "Queste icone restano accese finché l'impostazione è attiva.", [
                (s("leaf.fill", Colori.verde), "Foglia", "L'impegno è basso: Claude risponde più in fretta e consuma meno crediti. L'impegno medio non ha un'icona."),
                (s("flame.fill", .systemOrange), "Fiamma", "L'impegno è alto: Claude ragiona di più prima di rispondere."),
                (s("bolt.fill", Colori.giallo), "Fulmine", "L'impegno è Extra o Max. È adatto ai lavori difficili, ma consuma molti crediti."),
                (s("atomo", violaAtomo), "Atomo", "Ultracode è acceso: Claude può farsi aiutare da tanti altri Claude insieme, e i crediti scendono molto più in fretta."),
                (s("iphone"), "Telefono", "Puoi seguire e comandare la chat dal telefono. Il numero dice quante chat sono collegate; le ondine compaiono quando arriva un comando."),
                (s("eye.fill", .systemTeal), "Occhio azzurro", "C'è una guardia che tiene d'occhio il lavoro in corso e ti avvisa se si blocca.")]),
            ("I suoni", "Si spengono e si accendono dal menu.", [
                (s("checkmark.circle.fill", Colori.verde), "Vetro", "Claude ha finito, oppure è arrivata una buona notizia, come Internet che è tornato."),
                (s("questionmark.circle.fill", Colori.giallo), "Ping", "Claude aspetta una tua risposta."),
                (s("desktopcomputer", Colori.rosso), "Sottomarino", "Claude ha bisogno di usare il Mac."),
                (s("arrow.down.doc.fill", .systemOrange), "Squillo", "È arrivato un file."),
                (s("exclamationmark.triangle.fill", .systemOrange), "Suono basso", "C'è stato un errore, o c'è un avviso da leggere.")])]
    }
    func apri() {
        if let w = finestra { NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil); return }
        let v = contenuto(), alto = min(v.frame.height, (NSScreen.main?.visibleFrame.height ?? 800) * 0.75)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.largo, height: alto), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Guida ai simboli"; w.isReleasedWhenClosed = false; w.delegate = self
        let s = NSScrollView(); s.hasVerticalScroller = true; s.scrollerStyle = .overlay; s.drawsBackground = false; s.documentView = v; w.contentView = s
        finestra = w; w.center(); v.scroll(.zero); s.flashScrollers()
        NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil); w.orderFrontRegardless()
    }
    func windowWillClose(_ n: Notification) { finestra?.contentView = nil; finestra = nil }
    func contenuto() -> NSView {
        let w = Self.largo - 40, dentro = w - 28, wTesto = dentro - 52; var v: [NSView] = []
        for (n, (titolo, sotto, voci)) in Self.capitoli().enumerated() {
            let t = FinestraRitorno.pila([FinestraRitorno.testo(titolo, .systemFont(ofSize: 17, weight: .bold), largo: w), FinestraRitorno.testo(sotto, .systemFont(ofSize: 13), .secondaryLabelColor, largo: w)], 2)
            if n > 0, let u = v.last { v.append(t); spazi.append(u) } else { v.append(t) }
            let righe: [NSView] = voci.map { i, nome, cosa in
                let r = NSStackView(views: [FinestraRitorno.casella(i, 38, 32), FinestraRitorno.pila([FinestraRitorno.testo(nome, .systemFont(ofSize: 14, weight: .semibold), largo: wTesto), FinestraRitorno.testo(cosa, .systemFont(ofSize: 13), .secondaryLabelColor, largo: wTesto)], 2)])
                r.spacing = 14; r.alignment = .centerY; return r
            }
            v.append(cornice(FinestraRitorno.pila(righe, 13), w))
        }
        let g = FinestraRitorno.pila(v, 10), su = VistaDallAlto(); spazi.forEach { g.setCustomSpacing(24, after: $0) }; spazi = []; su.addSubview(g)
        NSLayoutConstraint.activate([g.leadingAnchor.constraint(equalTo: su.leadingAnchor, constant: 20), g.topAnchor.constraint(equalTo: su.topAnchor, constant: 18)])
        su.frame = NSRect(x: 0, y: 0, width: Self.largo, height: 100); su.layoutSubtreeIfNeeded()
        su.setFrameSize(NSSize(width: Self.largo, height: ceil(g.fittingSize.height) + 38)); su.layoutSubtreeIfNeeded(); return su
    }
    private var spazi: [NSView] = []      // dopo questi riquadri comincia un altro capitolo: più aria
    func cornice(_ v: NSView, _ w: CGFloat) -> NSView {
        let b = NSBox(); b.boxType = .custom; b.titlePosition = .noTitle; b.cornerRadius = 10; b.borderWidth = 0; b.contentViewMargins = .zero; b.translatesAutoresizingMaskIntoConstraints = false
        b.fillColor = NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.21, alpha: 1) : .white }
        let c = b.contentView!; c.addSubview(v)
        NSLayoutConstraint.activate([v.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 14), v.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -14), v.topAnchor.constraint(equalTo: c.topAnchor, constant: 13), v.bottomAnchor.constraint(equalTo: c.bottomAnchor, constant: -13), b.widthAnchor.constraint(equalToConstant: w)])
        return b
    }
}
final class FinestraPulizia: NSObject, NSWindowDelegate {
    // la sessione aperta, cosa c'è dentro e cosa hai spuntato
    var aperta = "", voci: [VoceTemp]?, scelte: Set<String> = []
    static let soloScelti = "scelti"
    var pesoScelti: Double { (voci ?? []).filter { scelte.contains($0.percorso) }.reduce(0) { $0 + $1.byte } }
    weak var tastoScelti: NSButton?, tastoTutti: NSButton?
    var testoScelti: String { scelte.isEmpty ? "Elimina selezionati" : conferma == Self.soloScelti ? "Confermi? \(DesktopClaude.quanto(pesoScelti))" : "Elimina selezionati · \(DesktopClaude.quanto(pesoScelti))" }
    @objc func toccata(_ g: NSClickGestureRecognizer) {
        guard !occupato, let id = g.view?.identifier?.rawValue, let x = sessioni?.first(where: { $0.id == id }) else { return }
        if aperta == id { conferma = ""; scelte = []; voci = nil; aperta = ""; ridisegna(); return }
        mostra(x)
    }
    var daAprire = ""      // sessione da mostrare già aperta, quando si arriva dall'elenco delle sessioni
    func mostra(_ x: SessioneTemp) {
        let id = x.id; conferma = ""; scelte = []; voci = nil; aperta = id; ridisegna()
        Pulitore.lancia(["voci"] + x.percorsi) { [weak self] d in guard let self, self.aperta == id else { return }; self.voci = VoceTemp.leggi(d) ?? []; self.ridisegna() }
    }
    func aggiornaScelti() { conferma = ""; tastoScelti?.title = testoScelti; tastoScelti?.isEnabled = !scelte.isEmpty; tastoScelti?.bezelColor = nil; tastoTutti?.title = scelte.count == voci?.count ? "Deseleziona tutto" : "Seleziona tutto" }
    @objc func spunta(_ b: NSButton) { let p = b.identifier?.rawValue ?? ""; if b.state == .on { scelte.insert(p) } else { scelte.remove(p) }; aggiornaScelti() }
    @objc func spuntaTutti() { let v = voci ?? []; scelte = scelte.count == v.count ? [] : Set(v.map { $0.percorso }); conferma = ""; ridisegna() }
    /// L'elenco sotto alla sessione aperta.
    func elenco(_ s: SessioneTemp, _ w: CGFloat) -> NSView {
        guard let voci else { return Self.testo("Guardo cosa c'è dentro…", .systemFont(ofSize: 12.5), .secondaryLabelColor, largo: w) }
        if voci.isEmpty { return Self.testo("Solo file molto piccoli.", .systemFont(ofSize: 12.5), .secondaryLabelColor, largo: w) }
        var v: [NSView] = voci.map { x in
            let b = NSButton(checkboxWithTitle: " " + x.nome, target: self, action: #selector(spunta(_:))); b.state = scelte.contains(x.percorso) ? .on : .off; b.isEnabled = !s.lavora && !occupato
            b.identifier = .init(x.percorso); b.lineBreakMode = .byTruncatingMiddle; b.font = .systemFont(ofSize: 13); b.toolTip = x.nome; b.translatesAutoresizingMaskIntoConstraints = false; b.widthAnchor.constraint(equalToConstant: w - 92).isActive = true
            let p = Self.testo(DesktopClaude.quanto(x.byte), .monospacedDigitSystemFont(ofSize: 13, weight: .medium), largo: 80); p.alignment = .right
            let r = NSStackView(views: [b, p]); r.spacing = 12; return r
        }
        let resto = s.byte - voci.reduce(0) { $0 + $1.byte }
        if resto > 1e7 { v.append(Self.testo("Altri file più piccoli: \(DesktopClaude.quanto(resto)). Vanno via con Pulisci.", .systemFont(ofSize: 12.5), .secondaryLabelColor, largo: w)) }
        if !s.lavora {
            let e = tasto(testoScelti, Self.soloScelti, #selector(premuto(_:)), conferma == Self.soloScelti ? .systemOrange : nil, attivo: !scelte.isEmpty), t = tasto(scelte.count == voci.count ? "Deseleziona tutto" : "Seleziona tutto", "", #selector(spuntaTutti))
            tastoScelti = e; tastoTutti = t; let r = NSStackView(views: [e, t]); r.spacing = 10; v.append(r)
        }
        return FinestraRitorno.pila(v, 7)
    }
    static let io = FinestraPulizia()
    var finestra: NSWindow?, sessioni: [SessioneTemp]?, titoli: [String: String] = [:]
    var conferma = "", occupato = false, puliti = 0.0, note: [String: String] = [:], errore = ""
    var cambiato: ([SessioneTemp]) -> Void = { _ in }
    var frase = "", quota = 0.0, cerca = false, giro = 0, senzaLavori = false
    weak var etichetta: NSTextField?; weak var barra: NSProgressIndicator?
    static let largo: CGFloat = 520, tutte = "*"

    func apri() {
        if let w = finestra { NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil); if !occupato { ricarica() }; return }
        if !occupato { puliti = 0; note = [:]; errore = ""; conferma = "" }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.largo, height: 200), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Pulizia dei dati temporanei"; w.isReleasedWhenClosed = false; w.delegate = self
        let s = NSScrollView(); s.hasVerticalScroller = true; s.scrollerStyle = .overlay; s.drawsBackground = false; w.contentView = s
        finestra = w; ridisegna(); w.center()
        NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil); w.orderFrontRegardless()
        if !occupato { ricarica() }
    }
    func ricarica() {
        Pulitore.sessioni { [weak self] s in
            guard let self, !self.occupato else { return }
            if let s { self.sessioni = s; self.cambiato(s); let d = self.daAprire; self.daAprire = ""; if let x = s.first(where: { $0.id == d }) { self.mostra(x) } } else { self.sessioni = []; self.errore = "Non riesco a leggere i file temporanei." }
            // poi i lavori: qui serve qualche secondo, perché controlla cosa usa Final Cut
            self.guardaUltima(); self.giro += 1; let g = self.giro; self.cerca = true; self.ridisegna()
            Pulitore.lavori { [weak self] l in
                guard let self, self.giro == g else { return }
                self.cerca = false; if !self.occupato { self.senzaLavori = l == nil; if let l { self.sessioni = (self.sessioni ?? []) + l }; self.ridisegna() }
            }
        }
    }
    func windowWillClose(_ n: Notification) { finestra?.contentView = nil; finestra = nil; conferma = ""; aperta = ""; voci = nil; scelte = []; rimessi = "" }

    func nome(_ s: SessioneTemp) -> String {
        if let t = titoli[s.id], !t.isEmpty { return t }
        return s.nome.isEmpty ? "Chat senza nome" : s.nome
    }
    static func quando(_ t: Double) -> String {
        let o = (Date().timeIntervalSince1970 - t) / 3600
        return o < 1 ? "usata da poco" : o < 48 ? "usata \(Int(o.rounded())) or\(Int(o.rounded()) == 1 ? "a" : "e") fa" : "ferma da \(Int(o / 24)) giorni"
    }
    func tasto(_ t: String, _ id: String, _ a: Selector, _ c: NSColor? = nil, attivo: Bool = true) -> NSButton {
        let b = NSButton(title: t, target: self, action: a); b.bezelStyle = .rounded; b.identifier = .init(id); b.isEnabled = attivo && !occupato
        if let c { b.bezelColor = c }
        b.translatesAutoresizingMaskIntoConstraints = false; return b
    }
    static func testo(_ s: String, _ f: NSFont, _ c: NSColor = .labelColor, largo: CGFloat) -> NSTextField { FinestraRitorno.testo(s, f, c, largo: largo) }

    func scheda(_ s: SessioneTemp) -> NSView {
        let dentro = Self.largo - 40 - 28, wTasto: CGFloat = 104, wPeso: CGFloat = 80, wNome = dentro - wTasto - wPeso - 24
        let ferma = Date().timeIntervalSince1970 - s.usata > 48 * 3600
        let stato = s.lavoro ? s.cosa + " · " + Self.quando(s.usata).replacingOccurrences(of: "ferma", with: "fermi") : s.lavora ? "al lavoro: finché lavora non si tocca" : s.stato == "aperta" ? "chat aperta · " + Self.quando(s.usata) : "chat chiusa · " + Self.quando(s.usata)
        let n = Self.testo((aperta == s.id ? "▾ " : "▸ ") + nome(s), .systemFont(ofSize: 15, weight: .semibold), largo: wNome); n.maximumNumberOfLines = 1; n.lineBreakMode = .byTruncatingTail; n.cell?.truncatesLastVisibleLine = true
        var righe: [NSView] = [n, Self.testo(stato, .systemFont(ofSize: 12.5), .secondaryLabelColor, largo: wNome)]
        if let m = note[s.id] { righe.append(Self.testo(m, .systemFont(ofSize: 12.5, weight: .medium), .labelColor, largo: wNome)) }
        else if conferma == s.id { righe.append(Self.testo(ferma ? "Va nel Cestino." : "L'hai usata negli ultimi 2 giorni: se il lavoro non è finito, i file potrebbero servire.", .systemFont(ofSize: 12.5), .labelColor, largo: wNome)) }
        let p = Self.testo(DesktopClaude.quanto(s.byte), .monospacedDigitSystemFont(ofSize: 15, weight: .semibold), s.lavora ? .secondaryLabelColor : .labelColor, largo: wPeso); p.alignment = .right
        let b = tasto(conferma == s.id ? "Confermi?" : "Pulisci", s.id, #selector(premuto(_:)), conferma == s.id ? .systemOrange : nil, attivo: !s.lavora); b.widthAnchor.constraint(equalToConstant: wTasto).isActive = true
        let sx = FinestraRitorno.pila(righe, 2); sx.identifier = .init(s.id); sx.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(toccata(_:)))); righe.forEach { ($0 as? NSTextField)?.isSelectable = false }
        sx.toolTip = "Tocca per vedere i file"
        let r = NSStackView(views: [sx, p, b]); r.spacing = 12; r.alignment = .centerY
        let k = cornice(aperta == s.id ? FinestraRitorno.pila([r, elenco(s, dentro)], 12) : r, arancione: !s.lavora)
        if s.lavoro { k.toolTip = s.percorsi.prefix(25).map { ($0 as NSString).lastPathComponent }.joined(separator: "\n") + (s.percorsi.count > 25 ? "\n… e altri \(s.percorsi.count - 25)" : "") }
        return k
    }
    func cornice(_ v: NSView, arancione: Bool) -> NSView {      // arancione = si può eliminare, grigia = ancora in corso
        let box = NSBox(); box.boxType = .custom; box.cornerRadius = 10; box.borderWidth = 0; box.contentViewMargins = .zero; box.translatesAutoresizingMaskIntoConstraints = false
        box.fillColor = NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.21, alpha: 1) : .white }
        if arancione { box.borderWidth = 1.5; box.borderColor = .systemOrange; box.fillColor = NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(srgbRed: 0.36, green: 0.23, blue: 0.08, alpha: 1) : NSColor(srgbRed: 1, green: 0.90, blue: 0.76, alpha: 1) } }
        v.translatesAutoresizingMaskIntoConstraints = false; let c = box.contentView!; c.addSubview(v)
        NSLayoutConstraint.activate([v.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 14), v.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -14), v.topAnchor.constraint(equalTo: c.topAnchor, constant: 12), v.bottomAnchor.constraint(equalTo: c.bottomAnchor, constant: -12),
                                     box.widthAnchor.constraint(equalToConstant: Self.largo - 40)])
        return box
    }
    var pulibili: [SessioneTemp] { (sessioni ?? []).filter { !$0.lavora } }
    var ferme: [SessioneTemp] { pulibili.filter { $0.ferma() } }      // quelle di "Pulisci tutto"
    func contenuto() -> NSView {
        let w = Self.largo - 40; var v: [NSView] = []
        let tot = ferme.reduce(0) { $0 + $1.byte }, recenti = pulibili.count - ferme.count
        let sopra = sessioni == nil ? "Guardo quanto spazio occupano le chat…" : !errore.isEmpty ? errore : sessioni!.isEmpty && !cerca ? "Non ci sono file temporanei da togliere." : pulibili.isEmpty ? "Per ora non si può togliere niente." : tot == 0 ? "Niente è fermo da almeno 2 giorni. Le chat recenti le puoi pulire una per una, se il lavoro è finito." : "\"Pulisci tutto\" toglie \(DesktopClaude.quanto(tot)): quello che è fermo da almeno 2 giorni." + (recenti > 0 ? " Le chat recenti le puoi pulire una per una." : "") + " Tutto va nel Cestino, dopo aver controllato che Final Cut non lo usi."
        v.append(Self.testo(sopra, .systemFont(ofSize: 14), .secondaryLabelColor, largo: w))
        func titolo(_ t: String) { v.append(Self.testo(t, .systemFont(ofSize: 12, weight: .semibold), .secondaryLabelColor, largo: w)) }
        let chat = (sessioni ?? []).filter { !$0.lavoro }, lav = (sessioni ?? []).filter { $0.lavoro }
        if !chat.isEmpty { titolo("SESSIONI DI CLAUDE"); v += chat.map(scheda) }
        if !lav.isEmpty { titolo("SCREENSHOT, VIDEO, GRAFICHE E DOCUMENTI TEMPORANEI"); v += lav.map(scheda) }
        if senzaLavori, !cerca { v.append(Self.testo("Screenshot, video e grafiche nei lavori non li ho controllati: serve il disco dei progetti collegato, e il permesso se il Mac lo chiede.", .systemFont(ofSize: 12.5), .systemOrange, largo: w)) }
        if cerca, !occupato { v.append(Self.testo("Cerco anche screenshot, video e grafiche temporanei nei lavori…", .systemFont(ofSize: 12.5), .secondaryLabelColor, largo: w)) }
        if occupato {
            let e = Self.testo(frase, .systemFont(ofSize: 13), .secondaryLabelColor, largo: w), b = NSProgressIndicator(); b.isIndeterminate = false; b.minValue = 0; b.maxValue = 1; b.doubleValue = quota
            b.translatesAutoresizingMaskIntoConstraints = false; b.widthAnchor.constraint(equalToConstant: w).isActive = true; etichetta = e; barra = b; v += [e, b]
        } else if !rimessi.isEmpty {
            v.append(Self.testo(rimessi, .systemFont(ofSize: 14, weight: .medium), rimessiMale ? .systemOrange : .systemGreen, largo: w))
        } else if puliti > 0 {
            v.append(Self.testo("Nel Cestino: \(DesktopClaude.quanto(puliti)). Lo spazio si libera quando lo svuoti.", .systemFont(ofSize: 14, weight: .medium), .systemGreen, largo: w))
        }
        var tasti: [NSView] = []
        if !ferme.isEmpty, !cerca {
            tasti.append(tasto(conferma == Self.tutte ? "Confermi? \(DesktopClaude.quanto(tot))" : "Pulisci tutto", Self.tutte, #selector(premuto(_:)), conferma == Self.tutte ? .systemOrange : .controlAccentColor))
        }
        if let u = ultima {
            let b = tasto("Rimetti a posto · \(DesktopClaude.quanto(u.byte))", "", #selector(rimettiAPosto)), f = DateFormatter(); f.locale = Locale(identifier: "it_IT"); f.dateFormat = "d MMMM, HH:mm"
            b.toolTip = "Riporta dov'erano i file della pulizia del \(f.string(from: Date(timeIntervalSince1970: u.quando))):\n" + u.nomi.joined(separator: "\n") + (u.quante > u.nomi.count ? "\n… e altri \(u.quante - u.nomi.count)" : ""); tasti.append(b)
        }
        if puliti > 0 { tasti.append(tasto("Apri il Cestino", "", #selector(cestino))) }
        if !tasti.isEmpty { let r = NSStackView(views: tasti); r.spacing = 10; v.append(r) }
        let g = FinestraRitorno.pila(v, 12), su = VistaDallAlto(); su.addSubview(g)
        NSLayoutConstraint.activate([g.leadingAnchor.constraint(equalTo: su.leadingAnchor, constant: 20), g.topAnchor.constraint(equalTo: su.topAnchor, constant: 16)])
        su.frame = NSRect(x: 0, y: 0, width: Self.largo, height: 100); su.layoutSubtreeIfNeeded()
        su.setFrameSize(NSSize(width: Self.largo, height: ceil(g.fittingSize.height) + 36)); su.layoutSubtreeIfNeeded(); return su
    }
    func ridisegna() {
        guard let w = finestra, let s = w.contentView as? NSScrollView else { return }
        let dove = s.contentView.bounds.origin, v = contenuto(), alto = min(v.frame.height, ((w.screen ?? NSScreen.main  )?.visibleFrame.height ?? 800) * 0.75), f = w.frame, nuovo = w.frameRect(forContentRect: NSRect(x: 0, y: 0, width: Self.largo, height: alto)).height
        w.setFrame(NSRect(x: f.minX, y: f.maxY - nuovo, width: f.width, height: nuovo), display: false)      // il bordo in alto resta fermo
        s.documentView = v; v.scroll(NSPoint(x: 0, y: min(dove.y, max(0, v.frame.height - alto)))); w.display()
    }
    /// Primo clic: chiede conferma. Secondo clic: pulisce.
    @objc func premuto(_ b: NSButton) {
        let id = b.identifier?.rawValue ?? ""; guard !occupato else { return }
        guard conferma == id else {
            conferma = id; note[id] = nil; ridisegna()
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in if let self, self.conferma == id, !self.occupato { self.conferma = ""; self.ridisegna() } }
            return
        }
        if id == Self.soloScelti {
            guard var x = sessioni?.first(where: { $0.id == aperta }), !scelte.isEmpty else { return }
            x.percorsi = (voci ?? []).map { $0.percorso }.filter(scelte.contains); conferma = ""; pulisci([x]); return
        }
        conferma = ""; pulisci(id == Self.tutte ? ferme : pulibili.filter { $0.id == id })
    }
    func pulisci(_ s: [SessioneTemp]) {
        guard !s.isEmpty else { return }
        occupato = true; frase = "Controllo che nessuno usi questi file… Se il Mac chiede un permesso, premi Consenti."; quota = 0; note = [:]; rimessi = ""; ridisegna()
        Pulitore.lancia(["cestina", "--finestra", "--chat-aperta-ok"] + s.flatMap { $0.percorsi }, riga: { [weak self] r in
            guard let self, r.hasPrefix("AVANZAMENTO "), let n = r.split(separator: " ").dropFirst().first?.split(separator: "/"), n.count == 2, let a = Double(n[0]), let b = Double(n[1]), b > 0 else { return }
            self.quota = a / b; if a > 0 { self.frase = "Sposto nel Cestino… \(Int(min(a, b - 1))) di \(Int(b - 1))" }
            self.barra?.doubleValue = self.quota; self.etichetta?.stringValue = self.frase
        }) { [weak self] d in
            guard let self else { return }
            let e = Pulitore.esito(d); self.occupato = false
            for x in s {
                let r = x.percorsi.map { e?[$0] ?? (0, "non è riuscito: riprova, o usa la pulizia con Claude") }
                self.puliti += r.reduce(0) { $0 + $1.byte }
                if let m = r.first(where: { !$0.motivo.isEmpty })?.motivo { self.note[x.id] = (r.count == 1 ? "Non toccata: " : "\(r.filter { !$0.motivo.isEmpty }.count) file non toccati: ") + m.replacingOccurrences(of: "e' ", with: "è ") }
            }
            self.aperta = ""; self.voci = nil; self.scelte = []; self.ridisegna(); self.ricarica()
        }
    }
    @objc func cestino() { NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/.Trash")) }
    // l'ultima pulizia, finché è ancora nel Cestino: si può rimettere tutto al suo posto
    struct Ultima { var quando: Double, byte: Double, quante: Int, nomi: [String]
        static func leggi(_ d: Data) -> Ultima? {
            guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let q = (o["quando"] as? NSNumber)?.doubleValue else { return nil }
            return Ultima(quando: q, byte: (o["byte"] as? NSNumber)?.doubleValue ?? 0, quante: o["quante"] as? Int ?? 0, nomi: o["nomi"] as? [String] ?? [])
        }
    }
    var ultima: Ultima?, rimessi = "", rimessiMale = false
    func guardaUltima() { Pulitore.lancia(["ultima"]) { [weak self] d in guard let self, !self.occupato else { return }; let p = self.ultima?.quando; self.ultima = Ultima.leggi(d); if p != self.ultima?.quando { self.ridisegna() } } }
    @objc func rimettiAPosto() {
        guard !occupato, let u = ultima else { return }
        occupato = true; frase = "Rimetto a posto…"; quota = 0; conferma = ""; rimessi = ""; ridisegna()
        Pulitore.lancia(["ripristina"]) { [weak self] d in
            guard let self else { return }
            let e = Pulitore.esito(d); self.occupato = false; self.ultima = nil; self.puliti = max(0, self.puliti - u.byte)
            let male = e?.values.first { !$0.motivo.isEmpty }?.motivo.replacingOccurrences(of: "e' ", with: "è ").replacingOccurrences(of: "c'erano gia'", with: "c'erano già").replacingOccurrences(of: "gia'", with: "già")
            self.rimessiMale = e == nil || e!.isEmpty || male != nil
            self.rimessi = e == nil || e!.isEmpty ? "Non sono riuscito a rimetterli a posto: forse il Cestino è stato svuotato." : male.map { "Non tutto è tornato a posto: " + $0 } ?? "Rimessi a posto: \(DesktopClaude.quanto(e!.values.reduce(0) { $0 + $1.byte })), dov'erano prima."
            self.ridisegna(); self.ricarica()
        }
    }
}

/// Quando non tocchi tastiera e mouse per più di 5 minuti sei via; al ritorno il menu dice per mezz'ora cosa è successo.
struct Ritorno {
    var viaDa: Double? = nil, ultima: (da: Double, a: Double)? = nil
    mutating func guarda(fermoDa f: Double, ora: Double) {
        if f > 300 { if viaDa == nil { viaDa = ora - f } }
        else if let d = viaDa { ultima = (d, ora); viaDa = nil }
    }
    /// Solo le tue mani: i clic che fa Claude non contano.
    static var fermoDa: Double { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!) }
    static func frase(_ f: [Fatta], chat: Int) -> String? {
        let ri = f.filter { $0.esitoVisto == "ripreso" }.count, st = f.filter { $0.interrotta }.count - ri, ko = f.filter { $0.esito == "errore" && !$0.interrotta }.count, ok = f.count - ko - st - ri
        var p: [String] = []
        if ok > 0 { p.append(ok == 1 ? "1 finita" : "\(ok) finite") }
        if ko > 0 { p.append(ko == 1 ? "1 errore" : "\(ko) errori") }
        if st > 0 { p.append(st == 1 ? "1 interrotta" : "\(st) interrotte") }
        if ri > 0 { p.append(ri == 1 ? "1 ripresa" : "\(ri) riprese") }
        if chat > 0 { p.append(chat == 1 ? "1 chat pronta" : "\(chat) chat pronte") }
        return p.isEmpty ? nil : p.joined(separator: ", ")
    }
}

/// Spazio libero dei dischi mentre c'è del lavoro: dalla velocità con cui cala capisco se si riempie prima della fine.
final class Spazio {
    var storia: [String: [(t: Double, libero: Double)]] = [:]
    var avvisati: [String: Double] = [:]
    let coda = DispatchQueue(label: "semaforo.spazio", qos: .utility)
    static func dischi() -> [(nome: String, libero: Double, totale: Double)] {
        var v: [(String, Double, Double)] = []
        for m in montaggi() {
            let fl = Int32(bitPattern: m.f_flags)
            guard fl & MNT_LOCAL != 0, fl & MNT_RDONLY == 0 else { continue }       // niente dischi di rete: possono bloccare
            let via = withUnsafeBytes(of: m.f_mntonname) { b in String(decoding: b.prefix { $0 != 0 }, as: UTF8.self) }
            guard via == "/System/Volumes/Data" || via.hasPrefix("/Volumes/") else { continue }
            var x = statfs(); guard statfs(via, &x) == 0 else { continue }
            v.append((via.hasPrefix("/Volumes/") ? String(via.dropFirst(9)) : "Mac", Double(x.f_bavail) * Double(x.f_bsize), Double(x.f_blocks) * Double(x.f_bsize)))
        }
        return v
    }
    /// Secondi prima che il disco sia pieno (nil = non cala, o dati insufficienti).
    static func pienoTra(_ s: [(t: Double, libero: Double)], totale: Double) -> Double? {
        guard let z = s.last, let a = s.first(where: { z.t - $0.t <= 300 }), z.t - a.t >= 85, a.libero - z.libero > min(500e6, totale * 0.01) else { return nil }
        return z.libero / ((a.libero - z.libero) / (z.t - a.t))
    }
    /// Avviso se si riempie prima che l'operazione più lunga finisca; se non so quanto dura, se mancano meno di 20 minuti.
    static func pericolo(pienoTra p: Double, manca: Double?) -> Bool { p < (manca ?? 1200) }
    func guarda(_ op: [Lavoro], alLavoro: Bool, avvisa: @escaping (String, String) -> Void) {
        guard alLavoro else { if !storia.isEmpty { storia = [:] }; return }
        let tempi = op.map { $0.mancano }, manca = tempi.isEmpty || tempi.contains { $0 == nil } ? nil : tempi.compactMap { $0 }.max()
        coda.async {
            let v = Spazio.dischi(), ora = Date().timeIntervalSince1970
            DispatchQueue.main.async {
                for d in v {
                    var s = (self.storia[d.nome] ?? []).filter { ora - $0.t < 330 }; s.append((ora, d.libero)); self.storia[d.nome] = s
                    guard let p = Spazio.pienoTra(s, totale: d.totale), Spazio.pericolo(pienoTra: p, manca: manca), ora - (self.avvisati[d.nome] ?? 0) > 3600 else { continue }
                    self.avvisati[d.nome] = ora
                    avvisa("Spazio quasi finito: " + d.nome, "Restano \(ByteCountFormatter.string(fromByteCount: Int64(d.libero), countStyle: .file)), a questo ritmo è pieno tra \(minuti(p))."
                           + (manca.map { " All'operazione servono ancora \(minuti($0))." } ?? ""))
                }
            }
        }
    }
}

/// Un'app sta ascoltando dal microfono (registrazione o chiamata). Si chiede solo quando c'è un suono da fare.
func microfonoInUso() -> [String] {
    guard #available(macOS 14.2, *) else { return [] }
    func dato<T>(_ o: AudioObjectID, _ s: AudioObjectPropertySelector, _ v: T) -> T {
        var a = AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var x = v, n = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(o, &a, 0, nil, &n, &x) == noErr ? x : v
    }
    var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var n: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n) == noErr, n > 0 else { return [] }
    var v = [AudioObjectID](repeating: 0, count: Int(n) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n, &v) == noErr else { return [] }
    return v.filter { dato($0, kAudioProcessPropertyIsRunningInput, UInt32(0)) != 0 }.map { o in
        let c: CFString = dato(o, kAudioProcessPropertyBundleID, "" as CFString); return c as String
    }.filter { b in !["eqmac", "corespeech", "siri", "assistant", "voicetrigger", "heard"].contains { b.lowercased().contains($0) } }      // ascoltano sempre: non sono registrazioni
}
/// Silenzio automatico: si accende dalle Impostazioni.
func inSilenzio() -> Bool { UserDefaults.standard.bool(forKey: "silenzioAuto") && !microfonoInUso().isEmpty }

// MARK: - Avvisi (notifiche del semaforo: la sua icona a sinistra, a destra quella del tipo di avviso)

/// L'avviso sullo schermo, disegnato da me: macOS mette sempre a sinistra l'icona dell'app, qui invece c'è quella giusta per l'avviso.
/// Una copia silenziosa va comunque nel Centro Notifiche. Se non sei al Mac resta lì finché non torni.
final class Cartello: NSObject {
    static var aperti: [Cartello] = []
    static let largo: CGFloat = 356
    final class Pannello: NSPanel { override var canBecomeKey: Bool { false } }
    final class Bottone: NSButton { override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true } }
    final class Fondo: NSVisualEffectView {
        var clic: () -> Void = {}, sopra = false
        override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
        override func mouseDown(with e: NSEvent) {}
        override func mouseUp(with e: NSEvent) { clic() }
        override func hitTest(_ p: NSPoint) -> NSView? { let v = super.hitTest(p); return v is NSButton ? v : v == nil ? nil : self }
        override func updateTrackingAreas() { trackingAreas.forEach(removeTrackingArea); addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)) }
        override func mouseEntered(with e: NSEvent) { sopra = true }
        override func mouseExited(with e: NSEvent) { sopra = false }
    }
    let p: Pannello, fondo = Fondo(), chat: String?, lavoro: String?, copia: String?, titolo: String, annulla: (() -> Void)?
    init(_ titolo: String, _ testo: String, chat: String?, lavoro: String?, copia: String? = nil, annulla: (() -> Void)? = nil) {
        self.titolo = titolo; self.annulla = annulla; self.chat = chat; self.lavoro = lavoro; self.copia = copia
        let L = Self.largo, w = L - 14 - 42 - 12 - 30
        func riga(_ s: String, _ f: NSFont, _ c: NSColor, _ n: Int) -> NSTextField {
            let t = NSTextField(wrappingLabelWithString: s); t.font = f; t.textColor = c; t.isSelectable = false; t.maximumNumberOfLines = n
            t.cell?.truncatesLastVisibleLine = true; t.preferredMaxLayoutWidth = w; t.translatesAutoresizingMaskIntoConstraints = false; t.widthAnchor.constraint(equalToConstant: w).isActive = true; return t
        }
        p = Pannello(contentRect: NSRect(x: 0, y: 0, width: L, height: 70), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        let ic = NSImageView(); if let r = Avvisi.disegna(titolo) { let i = NSImage(size: NSSize(width: 42, height: 42)); i.addRepresentation(r); ic.image = i }
        ic.imageScaling = .scaleProportionallyUpOrDown
        let pila = NSStackView(views: [riga(titolo, .systemFont(ofSize: 13, weight: .semibold), .labelColor, 2)]); pila.orientation = .vertical; pila.alignment = .leading; pila.spacing = 3
        if !testo.isEmpty { pila.addArrangedSubview(riga(testo, .systemFont(ofSize: 12), .secondaryLabelColor, 5)) }
        if lavoro != nil || copia != nil {
            let b = lavoro != nil ? Bottone(title: "Ferma e fai riprendere", target: self, action: #selector(premiRiprendi)) : Bottone(title: "Compatta ora", target: self, action: #selector(premiCopia)); b.bezelStyle = .rounded; b.controlSize = .regular
            b.image = NSImage(systemSymbolName: lavoro != nil ? "arrow.clockwise" : "arrow.down.right.and.arrow.up.left", accessibilityDescription: nil); b.imagePosition = .imageLeading
            pila.setCustomSpacing(8, after: pila.arrangedSubviews.last!); pila.addArrangedSubview(b)
        }
        if annulla != nil {
            let b = Bottone(title: "Annulla lo stop", target: self, action: #selector(premiAnnulla)); b.bezelStyle = .rounded
            pila.setCustomSpacing(8, after: pila.arrangedSubviews.last!); pila.addArrangedSubview(b)
        }
        let x = Bottone(image: simbolo("xmark", .secondaryLabelColor, 9), target: self, action: #selector(chiudi)); x.isBordered = false
        fondo.material = .popover; fondo.state = .active; fondo.blendingMode = .behindWindow
        fondo.maskImage = { let r: CGFloat = 18, i = NSImage(size: NSSize(width: r * 2 + 1, height: r * 2 + 1), flipped: false) { NSColor.black.setFill(); NSBezierPath(roundedRect: $0, xRadius: r, yRadius: r).fill(); return true }
            i.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r); i.resizingMode = .stretch; return i }()
        for v in [ic, pila, x] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; fondo.addSubview(v) }
        NSLayoutConstraint.activate([
            fondo.widthAnchor.constraint(equalToConstant: L), ic.widthAnchor.constraint(equalToConstant: 42), ic.heightAnchor.constraint(equalToConstant: 42),
            ic.leadingAnchor.constraint(equalTo: fondo.leadingAnchor, constant: 14), ic.topAnchor.constraint(equalTo: fondo.topAnchor, constant: 14),
            pila.leadingAnchor.constraint(equalTo: ic.trailingAnchor, constant: 12), pila.topAnchor.constraint(equalTo: fondo.topAnchor, constant: 13),
            fondo.bottomAnchor.constraint(greaterThanOrEqualTo: pila.bottomAnchor, constant: 13), fondo.bottomAnchor.constraint(greaterThanOrEqualTo: ic.bottomAnchor, constant: 14),
            x.trailingAnchor.constraint(equalTo: fondo.trailingAnchor, constant: -8), x.topAnchor.constraint(equalTo: fondo.topAnchor, constant: 8), x.widthAnchor.constraint(equalToConstant: 18), x.heightAnchor.constraint(equalToConstant: 18)])
        fondo.clic = { [weak self] in self?.chiudi(); Avvisi.apri(chat) }
        p.contentView = fondo; fondo.layoutSubtreeIfNeeded(); p.setContentSize(NSSize(width: L, height: fondo.fittingSize.height))
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true; p.level = .statusBar; p.isReleasedWhenClosed = false; p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    }
    static func togli(_ titolo: String) { for c in aperti where c.titolo == titolo { c.chiudi() } }
    @objc func premiAnnulla() { let a = annulla; chiudi(); a?() }
    static func mostra(_ titolo: String, _ testo: String, chat: String?, lavoro: String?, copia: String? = nil, annulla: (() -> Void)? = nil) {
        if aperti.count >= 4 { aperti[0].chiudi() }
        let c = Cartello(titolo, testo, chat: chat, lavoro: lavoro, copia: copia, annulla: annulla); aperti.append(c); sistema(); c.p.orderFrontRegardless()
        c.scade(annulla != nil ? 75 : lavoro == nil && copia == nil ? 8 : 30)
    }
    func scade(_ s: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in
            guard let self, Self.aperti.contains(where: { $0 === self }) else { return }
            if self.fondo.sopra { self.scade(3) } else if Ritorno.fermoDa > s + 20 { self.scade(10) } else { self.chiudi() }      // non sei al Mac: aspetta
        }
    }
    /// Uno sotto l'altro in alto a destra.
    static func sistema() {
        guard let s = NSScreen.screens.first?.visibleFrame else { return }
        var y = s.maxY - 10
        for c in aperti { y -= c.p.frame.height; c.p.setFrameOrigin(NSPoint(x: s.maxX - largo - 12, y: y)); y -= 10 }
    }
    @objc func chiudi() { p.orderOut(nil); Self.aperti.removeAll { $0 === self }; Self.sistema() }
    /// Non invia niente: copia il comando e apre la chat, l'invio resta a te.
    static var compatta: (String?, String) -> Void = { _, _ in }
    @objc func premiCopia() { chiudi(); if let copia { Self.compatta(chat, copia) } }
    @objc func premiRiprendi() { let l = lavoro; chiudi(); if let l { Avvisi.riprendi(l) } }
}

final class Avvisi: NSObject, UNUserNotificationCenterDelegate {
    static let io = Avvisi()
    static func prepara() {
        let c = UNUserNotificationCenter.current(); c.delegate = io
        let b = UNNotificationAction(identifier: "riprendi", title: "Ferma e fai riprendere", options: [], icon: UNNotificationActionIcon(systemImageName: "arrow.clockwise"))
        c.setNotificationCategories([UNNotificationCategory(identifier: "ferma", actions: [b], intentIdentifiers: [])])
        c.requestAuthorization(options: [.alert]) { _, _ in }
    }
    static func aspetto(_ titolo: String) -> (String, NSColor) {
        // conta come comincia l'avviso, non il nome del lavoro che viene dopo
        let t = titolo.lowercased()
        if t.hasPrefix("impegno consigliato") || t.hasPrefix("impegno automatico"), let l = livelliImpegno.first(where: { t.hasSuffix(": " + $0.nome.lowercased()) }) { return aspettoImpegno(l.id) }
        let tipi: [(String, String, NSColor)] = [("ultracode", "atomo", NSColor(srgbRed: 0.72, green: 0.42, blue: 0.96, alpha: 1)), 
            ("disco con errori", "externaldrive.fill.trianglebadge.exclamationmark", .systemRed), ("disco bloccato", "externaldrive.fill.badge.xmark", .systemRed),
            ("disco scollegato", "externaldrive.fill.badge.minus", .systemOrange), ("spazio", "externaldrive.fill", .systemRed), ("attacca il caricatore", "battery.25percent", .systemOrange),
            ("internet è tornato", "wifi", .systemGreen), ("internet", "wifi.slash", .systemRed), ("sembra ferma", "pause.fill", .systemOrange), ("interrotta", "stop.fill", .systemOrange), ("rallentata", "tortoise.fill", .systemOrange), ("non si ferma", "exclamationmark.octagon.fill", .systemRed),
            ("export fermo", "pause.fill", .systemOrange), ("export interrotto", "stop.fill", .systemOrange), ("export non riuscit", "film.fill", .systemRed), ("export finit", "checkmark", .systemGreen), ("export con problemi", "exclamationmark.triangle.fill", .systemOrange), ("export: spazio", "externaldrive.fill", .systemRed),
            ("stop tra", "luna", .systemIndigo), ("ho finito", "checklist.checked", .systemGreen), ("contesto", "bubble.left.fill", .systemOrange), ("punto salvato", "bubble.left.fill", bluContesto), ("compatt", "arrow.down.right.and.arrow.up.left", bluContesto), ("comando copiato", "doc.on.clipboard.fill", .systemBlue),
            ("impegno", "gauge.with.dots.needle.50percent", .systemBlue), ("errore in", "exclamationmark.triangle.fill", .systemOrange), ("finita con un errore", "xmark", .systemRed)]
        return tipi.first { t.hasPrefix($0.0) }.map { ($0.1, $0.2) } ?? ("bell.fill", .systemBlue)
    }
    /// Quadrato colorato con angoli tondi e simbolo bianco, come le icone di iOS.
    static func disegna(_ titolo: String) -> NSBitmapImageRep? {
        let (nome, tinta) = aspetto(titolo), L = 256
        guard let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: L, pixelsHigh: L, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
        let q = NSRect(x: 0, y: 0, width: L, height: L)
        NSGradient(starting: tinta.blended(withFraction: 0.18, of: .white) ?? tinta, ending: tinta)?.draw(in: NSBezierPath(roundedRect: q, xRadius: 58, yRadius: 58), angle: -90)
        if nome == "bubble.left.fill" { fumetto(q, salvato: titolo.lowercased().hasPrefix("punto")); NSGraphicsContext.restoreGraphicsState(); return r }
        let s = simbolo(nome, .white, 110), d = disegnoVero(s), k = min(160 / d.width, 130 / d.height)
        let su: CGFloat = titolo.lowercased().hasPrefix(titolo.hasPrefix("Export") ? "export: spazio" : "spazio") ? 28 : 0
        s.draw(in: NSRect(x: q.midX - d.width * k / 2, y: q.midY - d.height * k / 2 + su, width: d.width * k, height: d.height * k), from: d, operation: .sourceOver, fraction: 1)
        if titolo.lowercased().hasPrefix(titolo.hasPrefix("Export") ? "export: spazio" : "spazio") {      // la barra dello spazio, quasi piena
            let b = NSRect(x: 48, y: 50, width: 160, height: 30)
            NSColor(white: 1, alpha: 0.35).setFill(); NSBezierPath(roundedRect: b, xRadius: 15, yRadius: 15).fill()
            NSColor.white.setFill(); NSBezierPath(roundedRect: NSRect(x: b.minX, y: b.minY, width: b.width * 0.88, height: b.height), xRadius: 15, yRadius: 15).fill()
        }
        NSGraphicsContext.restoreGraphicsState(); return r
    }
    /// Il fumetto del contesto: quasi vuoto con il punto esclamativo, oppure pieno con il segnalibro del punto salvato.
    static func fumetto(_ q: NSRect, salvato: Bool) {
        let largo: CGFloat = 176, s = simbolo("bubble.left.fill", .white, 130), d = disegnoVero(s), k = largo / d.width
        let r = NSRect(x: q.midX - largo / 2, y: q.midY - d.height * k / 2 - 2, width: largo, height: d.height * k)
        s.draw(in: r, from: d, operation: .sourceOver, fraction: salvato ? 1 : 0.3)
        if !salvato {      // resta solo il fondo, come nella barra
            NSGraphicsContext.saveGraphicsState(); NSRect(x: r.minX, y: r.minY, width: r.width, height: r.height * 0.33).clip()
            s.draw(in: r, from: d, operation: .sourceOver, fraction: 1); NSGraphicsContext.restoreGraphicsState()
        }
        if !salvato {      // punto esclamativo bello spesso: si legge anche in piccolo
            NSColor.white.setFill()
            NSBezierPath(roundedRect: NSRect(x: q.midX - 9, y: r.maxY - 60, width: 18, height: 46), xRadius: 9, yRadius: 9).fill()
            NSBezierPath(ovalIn: NSRect(x: q.midX - 10, y: r.maxY - 86, width: 20, height: 20)).fill(); return
        }
        let i = simbolo("bookmark.fill", bluContesto.blended(withFraction: 0.25, of: .black) ?? bluContesto, 90), v = disegnoVero(i), alto: CGFloat = 78, w = v.width * alto / v.height
        i.draw(in: NSRect(x: q.midX - w / 2, y: r.minY + r.height * 0.58 - alto / 2, width: w, height: alto), from: v, operation: .sourceOver, fraction: 1)
    }
    /// Qualcosa è andato a buon fine = Glass, come "ho finito"; punto salvato = Bottle; errori e avvisi = Sosumi.
    static func suono(_ titolo: String) -> String {
        let t = titolo.lowercased()
        if t.hasPrefix("punto salvato") { return "Bottle" }      // tutto suo: non si confonde con "ho finito"
        return ["export finit", "internet è tornato"].contains { t.hasPrefix($0) } ? "Glass" : "Sosumi"
    }
    static func mostra(_ titolo: String, _ testo: String, chat: String? = nil, lavoro: String? = nil, copia: String? = nil, muto: Bool = false, annulla: (() -> Void)? = nil) {
        if !muto, !inSilenzio() { NSSound(named: suono(titolo))?.play() }
        DispatchQueue.main.async { Cartello.mostra(titolo, testo, chat: chat, lavoro: lavoro, copia: copia, annulla: annulla) }
        // copia silenziosa per il Centro Notifiche
        let c = UNUserNotificationCenter.current()
        c.getNotificationSettings { st in
            guard st.authorizationStatus == .authorized || st.authorizationStatus == .provisional else { return }
            DispatchQueue.main.async {
                let n = UNMutableNotificationContent(); n.title = titolo; n.body = testo; n.interruptionLevel = .passive; if let chat { n.userInfo["chat"] = chat }
                if let lavoro { n.userInfo["lavoro"] = lavoro; n.categoryIdentifier = "ferma" }
                let f = FileManager.default.temporaryDirectory.appendingPathComponent("avviso-" + UUID().uuidString + ".png")
                if let png = disegna(titolo)?.representation(using: .png, properties: [:]), (try? png.write(to: f)) != nil,
                   let a = try? UNNotificationAttachment(identifier: "icona", url: f) { n.attachments = [a] }
                c.add(UNNotificationRequest(identifier: UUID().uuidString, content: n, trigger: nil))
            }
        }
    }
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification, withCompletionHandler f: @escaping (UNNotificationPresentationOptions) -> Void) { f([.list]) }
    /// Cliccando l'avviso si apre la chat che lo riguarda (o Claude, se riguarda tutto il Mac).
    static var apri: (String?) -> Void = { _ in }
    static var riprendi: (String) -> Void = { _ in }
    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse, withCompletionHandler f: @escaping () -> Void) {
        let i = r.notification.request.content.userInfo, chat = i["chat"] as? String
        DispatchQueue.main.async { if r.actionIdentifier == "riprendi", let l = i["lavoro"] as? String { Self.riprendi(l) } else { Self.apri(chat) } }
        f()
    }
}

// MARK: - Stop a fine sessione

/// Il Mac va in stop appena finisce la sessione scelta. Vale una volta sola: poi si spegne da solo.
struct Riposo {
    enum Fai: Equatable { case niente, avvisa, annulla, dormi, lascia }
    static let calma = 8.0, conto = 60.0
    var sid = "", finitaDa: Double?, scade: Double?
    /// finita = la sessione non lavora più e non aspetta te; altro = c'è ancora qualcosa che lo stop interromperebbe.
    mutating func giro(finita: Bool, altro: Bool, ora: Double) -> Fai {
        guard !sid.isEmpty else { return .niente }
        if !finita || altro { finitaDa = nil; if scade != nil { scade = nil; return .annulla }; return .niente }
        if let s = scade {
            if ora > s + 45 { self = Riposo(); return .lascia }      // il Mac ha già dormito per conto suo: non si rimanda in stop al risveglio
            if ora >= s { self = Riposo(); return .dormi }
            return .niente
        }
        finitaDa = finitaDa ?? ora
        if ora - finitaDa! >= Self.calma { scade = ora + Self.conto; return .avvisa }
        return .niente
    }
}

// MARK: - Custode: Mac sveglio, batteria, Internet, dischi in uso

final class Custode {
    var blocco: IOPMAssertionID = 0
    var sveglio: Bool { blocco != 0 }
    /// Finché c'è del lavoro e il caricatore è attaccato il Mac non va in stop da solo (lo schermo si spegne come sempre).
    func tieniSveglio(_ si: Bool) {
        if si && blocco == 0 {
            var id: IOPMAssertionID = 0
            if IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                           "Semaforo: Claude sta lavorando" as CFString, &id) == kIOReturnSuccess { blocco = id }
        } else if !si && blocco != 0 { IOPMAssertionRelease(blocco); blocco = 0 }
    }

    /// Secondi di batteria che restano secondo macOS (nil = col caricatore, o non lo sa ancora). Prova: defaults provaAutonomia.
    var autonomia: Double? {
        if let p = UserDefaults.standard.object(forKey: "provaAutonomia") as? Double { return p }
        let t = IOPSGetTimeRemainingEstimate()
        return t > 0 ? t : nil
    }
    var avvisati = Set<String>()
    func batteria(_ lavori: [Lavoro], avvisa: (String, String) -> Void) {
        guard let a = autonomia else { if !aBatteria { avvisati = [] }; return }     // riattaccato: la prossima volta riavvisa
        for l in lavori where !avvisati.contains(l.id) {
            guard let m = l.mancano, m > a else { continue }
            avvisati.insert(l.id)
            avvisa("Attacca il caricatore", l.titolo + ": mancano \(minuti(m)), la batteria ne dura \(minuti(a))")
        }
    }

    let rete = NWPathMonitor()
    var internet = true, cadutoAlle: Double? = nil, reteAvvisata = false
    func ascoltaRete() {
        rete.pathUpdateHandler = { [weak self] p in self?.reteCambiata(p.status == .satisfied) }
        rete.start(queue: .main)
    }
    func reteCambiata(_ c: Bool) { internet = c; cadutoAlle = c ? nil : (cadutoAlle ?? Date().timeIntervalSince1970) }
    /// Un'interruzione sotto i 10 secondi (cambio di rete) non conta.
    func controllaRete(alLavoro: Bool, avvisa: (String, String) -> Void) {
        if let d = cadutoAlle, !reteAvvisata, alLavoro, Date().timeIntervalSince1970 - d > 10 {
            reteAvvisata = true; avvisa("Internet non va", "Claude stava lavorando e non può continuare finché non torna.")
        } else if internet, reteAvvisata { reteAvvisata = false; avvisa("Internet è tornato", "Se Claude si è fermato, scrivigli di continuare.") }
    }
}

/// Elenco dei dischi montati, ogni volta in una memoria sua. Mai getmntinfo: ne usa una sola per tutti, e due controlli insieme facevano chiudere l'app (24/12/2026).
func montaggi() -> [statfs] {
    let n = getfsstat(nil, 0, MNT_NOWAIT); guard n > 0 else { return [] }
    var v = Array<statfs>(repeating: statfs(), count: Int(n) + 4)                  // qualche posto in più: un disco può arrivare nel frattempo
    let k = getfsstat(&v, Int32(v.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
    return k > 0 ? Array(v.prefix(Int(k))) : []
}
/// Dischi collegati, chiesti al sistema senza toccarli: se uno è bloccato le altre domande resterebbero appese.
func volumi() -> [(nome: String, via: String, dev: String, libero: Double, totale: Double)] {
    let p = montaggi()
    func testo<T>(_ t: T) -> String { withUnsafeBytes(of: t) { b in String(decoding: b.prefix { $0 != 0 }, as: UTF8.self) } }
    return p.indices.compactMap { k in
        let via = testo(p[k].f_mntonname); guard via.hasPrefix("/Volumes/") else { return nil }
        return (String(via.dropFirst(9)), via, testo(p[k].f_mntfromname).replacingOccurrences(of: "/dev/", with: ""), Double(p[k].f_bavail) * Double(p[k].f_bsize), Double(p[k].f_blocks) * Double(p[k].f_bsize))
    }
}
/// Errori e byte passati su un disco, dai contatori del Mac: non legge niente dal disco.
func contatoriDisco(_ dev: String) -> (errori: Int, byte: Int, id: UInt64, scritti: Int, esterno: Bool)? {
    guard let d = cerca(#"^disk\d+"#, dev)?[0], let m = IOBSDNameMatching(kIOMainPortDefault, 0, d) else { return nil }
    let s = IOServiceGetMatchingService(kIOMainPortDefault, m); guard s != 0 else { return nil }
    defer { IOObjectRelease(s) }
    guard let o = IORegistryEntrySearchCFProperty(s, kIOServicePlane, "Statistics" as CFString, kCFAllocatorDefault, IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? [String: Any] else { return nil }
    func v(_ k: String) -> Int { (o[k] as? NSNumber)?.intValue ?? 0 }
    var id: UInt64 = 0; IORegistryEntryGetRegistryEntryID(s, &id)
    let p = IORegistryEntrySearchCFProperty(s, kIOServicePlane, "Protocol Characteristics" as CFString, kCFAllocatorDefault, IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? [String: Any]
    return (v("Errors (Read)") + v("Errors (Write)"), v("Bytes (Read)") + v("Bytes (Write)"), id, v("Bytes (Write)"), p?["Physical Interconnect Location"] as? String == "External")
}

/// Su quale disco esterno Claude sta trasferendo dei file, o ci scrive un'operazione lunga in background. Quanto si scrive lo dicono i contatori del Mac; chi scrive, i processi: il disco non viene toccato.
/// Non compaiono: le copie fatte da te, gli export di Final Cut (hanno già la loro barra), i render e quello che gli altri programmi scrivono in sottofondo.
struct Scrittura {
    static let soglia = 3e6, attesa = 2.5, resta = 6.0, minimo = 50e6      // byte al secondo; da quanto scrive prima di comparire; quanto dev'essere fermo per dire "finito"; sotto 50 MB non è un trasferimento da segnalare
    enum Esito: String { case finita = "disco-ok", annullata = "disco-x", errore = "disco-err" }
    struct Lettura { var nome: String, scritti: Int, errori = 0, libero = 0.0 }
    struct Disco { var byte: Int, ora: Double, dal = 0.0, ultima = 0.0, vel = 0.0, errori = 0, minimo = 0.0, veloce = false, passati = 0.0, prove = 0, vista = 0.0
        var mostrato: Bool { dal > 0 && ultima - dal >= Scrittura.attesa && passati >= Scrittura.minimo } }
    var dischi: [String: Disco] = [:]
    /// Com'è andata l'ultima scrittura. La spunta si vede per poco; annullata ed errore restano finché non espelli il disco o non ci si scrive di nuovo.
    static let spunta = 15.0      // secondi
    var esiti: [String: (esito: Esito, quando: Double)] = [:]
    /// Restituisce i dischi che scrivono, dal più veloce. `operazioni` = quelle di Claude finite male: se una finisce insieme alla scrittura, l'esito è il suo.
    mutating func guarda(_ v: [Lettura], ora: Double, operazioni: [(fine: Double, interrotta: Bool)] = [], suo: (_ disco: String) -> Bool = { _ in true }) -> [(disco: String, vel: Double)] {
        var n: [String: Disco] = [:]
        for x in v {
            guard var p = dischi[x.nome], x.scritti >= p.byte, ora > p.ora else { n[x.nome] = Disco(byte: x.scritti, ora: ora, errori: x.errori, minimo: x.libero); continue }
            if ora - p.ora < 0.7 { n[x.nome] = p; continue }      // due giri ravvicinati: si aspetta il prossimo
            let nuovi = Double(x.scritti - p.byte), vel = nuovi / (ora - p.ora); p.veloce = false
            if vel >= Self.soglia {
                if ora - p.vista > Self.resta { p.prove = 0 }
                p.vista = ora; p.prove += 1
                // si ricontrolla a ogni giro: finito il trasferimento, se scrive ancora qualcun altro l'icona non resta. Dopo 10 volte che non è Claude, più di rado
                if p.dal > 0 || p.prove <= 10 || p.prove % 5 == 0, suo(x.nome) {
                    if p.dal == 0 { p.dal = p.ora; p.minimo = x.libero; p.passati = 0 }
                    p.veloce = true; p.ultima = ora; p.vel = vel; p.passati += nuovi; p.prove = 0
                }
            }
            if p.dal > 0 { p.minimo = min(p.minimo, x.libero) }
            if x.errori > p.errori, p.mostrato { esiti[x.nome] = (.errore, ora) }
            if !p.veloce, p.dal > 0, ora - p.ultima > Self.resta {
                // copia annullata: il pezzo di file già scritto viene tolto, e lo spazio libero torna su
                if p.mostrato, esiti[x.nome] == nil { esiti[x.nome] = (x.libero - p.minimo >= 5e6 ? .annullata : .finita, p.ultima) }
                p.dal = 0; p.vel = 0; p.passati = 0
            }
            p.byte = x.scritti; p.ora = ora; p.errori = x.errori; n[x.nome] = p
        }
        // sparito mentre scriveva, senza essere stato espulso: errore, per 10 minuti o finché non torna
        for (k, p) in dischi where n[k] == nil { esiti[k] = p.mostrato && p.veloce ? (.errore, ora) : nil }
        dischi = n
        let scrivono = n.filter { $0.value.mostrato }
        esiti = esiti.filter { k, e in e.esito == .errore ? (n[k] != nil || ora - e.quando < 600) && !(n[k]?.dal ?? 0 > e.quando) : n[k] != nil && scrivono[k] == nil && (e.esito != .finita || ora - e.quando < Self.spunta + Self.resta) }
        for (k, e) in esiti where e.esito == .finita { if let o = operazioni.first(where: { abs($0.fine - e.quando) < 8 }) { esiti[k] = (o.interrotta ? .annullata : .errore, e.quando) } }
        return scrivono.filter { esiti[$0.key] == nil }.map { ($0.key, $0.value.vel) }.sorted { $0.1 > $1.1 }
    }
    var scrivonoOra: [String] { dischi.filter { $0.value.mostrato }.map { $0.key } }
    func ferma(_ ora: Double) -> Bool { dischi.values.allSatisfy { ora - $0.vista > 60 } }
    mutating func espulso(_ nome: String) { dischi[nome] = nil; esiti[nome] = nil }
    /// Programmi che spostano file. Gli altri contano solo se stanno copiando: lo stesso file aperto in lettura da una parte e in scrittura sul disco.
    static let copiatori: Set<String> = ["cp", "mv", "ditto", "rsync", "tar", "bsdtar", "unzip", "dd", "scp", "sftp", "rclone", "curl", "wget", "aria2c", "yt-dlp", "gdown", "Finder"]
    static let mai: Set<String> = ["ffmpeg", "ffprobe", "HandBrakeCLI"]
    static let minori: Set<String> = ["log", "txt", "json", "db", "sqlite", "jrn", "tmp"]      // registri e archivi: non sono il lavoro
    /// `sfondo`: il processo fa parte di un'operazione in background che il semaforo sta seguendo. Allora conta qualsiasi file che crea sul disco.
    static func trasferisce(_ chi: String, _ aperti: [Trasferimenti.Aperto], verso disco: String, sfondo: Bool = false) -> Bool {
        let qui = aperti.filter { $0.scrive && $0.via.hasPrefix(disco + "/") && !($0.via as NSString).deletingLastPathComponent.contains("/.") && !minori.contains(($0.via as NSString).pathExtension.lowercased()) }; guard !qui.isEmpty else { return false }
        if sfondo || copiatori.contains(chi) { return true }
        guard !mai.contains(chi) else { return false }
        func nome(_ v: String) -> String { (v as NSString).lastPathComponent }
        let letti = Set(aperti.filter { !$0.scrive }.map { nome($0.via) }); return qui.contains { letti.contains(nome($0.via)) }
    }
    /// Il Finder conta solo se la copia l'ha avviata Claude col suo mouse: comincia mentre lo usa, o entro un minuto. `iniziate`: da quando il Finder copia su quel disco.
    var iniziate: [String: (dal: Double, visto: Double)] = [:]
    mutating func colFinder(_ disco: String, copia: Bool, ora: Double, alPosto: Double) -> Bool {
        guard copia else { return false }
        if let i = iniziate[disco], ora - i.visto < 30 { iniziate[disco]!.visto = ora } else { iniziate[disco] = (ora, ora) }
        return alPosto > 0 && iniziate[disco]!.dal <= alPosto + 60
    }
    /// `alPosto`: l'ultima volta che Claude ha usato il Finder col suo mouse.
    mutating func guarda(operazioni: [(fine: Double, interrotta: Bool)], alPosto: Double, uscite: [String: String]) -> [(disco: String, vel: Double)] {
        let v = volumi(), ora = Date().timeIntervalSince1970; var chi: Set<String>? = nil, copia = self      // i processi si guardano una volta sola, e solo se qualcuno sta scrivendo
        func suoi() -> Set<String> {
            if let chi { return chi }
            var t = Sentinella.trasferisceClaude(v, altri: Set(processiDi(uscite).values.joined()))
            if let f = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier {
                let a = Trasferimenti.aperti(f)
                for d in v where copia.colFinder(d.nome, copia: Self.trasferisce("Finder", a, verso: d.via), ora: ora, alPosto: alPosto) { t.insert(d.nome) }
            }
            chi = t; return t
        }
        let r = guarda(v.compactMap { v in contatoriDisco(v.dev).flatMap { $0.esterno ? Lettura(nome: v.nome, scritti: $0.scritti, errori: $0.errori, libero: v.libero) : nil } }, ora: ora, operazioni: operazioni, suo: { suoi().contains($0) })
        iniziate = copia.iniziate; return r
    }
}

/// Salute dei dischi esterni nel tempo (salute-dischi.json). Solo contatori del Mac e problemi visti: i dischi non vengono mai letti.
final class Salute {
    static let io = Salute()
    struct Evento: Codable { let quando: Double, tipo: String; var quanti = 1, lavoro = "" }      // tipo: errori, sparito, bloccato, lettura
    struct Disco: Codable { var errori = 0, contatore = 0, visto = 0.0, libero = 0.0, totale = 0.0; var collegamento: UInt64 = 0; var eventi: [Evento] = [] }
    enum Voto { case bene, occhio, male }
    var file = cartellaLavori.deletingLastPathComponent().appendingPathComponent("salute-dischi.json")
    var dischi: [String: Disco] = [:]
    init(_ f: URL? = nil) {
        if let f { file = f }
        if let d = try? Data(contentsOf: file), let v = try? JSONDecoder().decode([String: Disco].self, from: d) { dischi = v }
    }
    func salva() { if let d = try? JSONEncoder().encode(dischi) { try? d.write(to: file, options: .atomic) } }
    /// Il contatore riparte da zero quando il disco si ricollega: lo riconosco dal numero del collegamento.
    func conta(_ n: String, errori: Int, collegamento: UInt64, ora: Double) -> Bool {
        var d = dischi[n] ?? Disco()
        let nuovi = d.collegamento == collegamento ? max(0, errori - d.contatore) : errori
        let cambia = nuovi > 0 || d.collegamento != collegamento
        d.errori += nuovi; d.contatore = errori; d.collegamento = collegamento; d.visto = ora; dischi[n] = d
        return cambia
    }
    func recenti(_ n: String, _ dal: Double) -> Bool { dischi[n]?.eventi.contains { $0.quando > dal } ?? false }
    func segna(_ n: String, _ e: Evento) {
        var d = dischi[n] ?? Disco()
        if let u = d.eventi.last, e.quando - u.quando < 300 { return }      // stesso guaio visto da due parti
        d.eventi = Array((d.eventi + [e]).suffix(50)); dischi[n] = d; salva()
    }
    /// Ogni 5 minuti e quando apri il menu: meno di un millesimo di secondo.
    func guarda() {
        let ora = Date().timeIntervalSince1970; var cambia = false
        for v in volumi() {
            guard let c = contatoriDisco(v.dev) else { continue }
            if conta(v.nome, errori: c.errori, collegamento: c.id, ora: ora) { cambia = true }
            dischi[v.nome]?.libero = v.libero; dischi[v.nome]?.totale = v.totale
        }
        if cambia { salva() }
    }
    static func recenti(_ d: Disco, _ ora: Double) -> [Evento] { d.eventi.filter { ora - $0.quando < 60 * 86400 } }
    static func voto(_ d: Disco, _ ora: Double) -> Voto {
        let gravi = recenti(d, ora).filter { $0.tipo != "sparito" }.count
        if gravi >= 2 { return .male }
        return gravi == 1 || recenti(d, ora).count >= 2 || (d.totale > 0 && d.libero / d.totale < 0.05) ? .occhio : .bene
    }
    static func aspetto(_ v: Voto) -> (String, NSColor) {
        v == .bene ? ("checkmark.circle.fill", .systemGreen) : v == .occhio ? ("exclamationmark.circle.fill", aranciaAvviso) : ("xmark.circle.fill", rossoErrore)
    }
    static func nome(_ e: Evento) -> String {
        switch e.tipo {
        case "errori": return e.quanti == 1 ? "1 errore di lettura o scrittura" : "\(e.quanti) errori di lettura o scrittura"
        case "sparito": return "Si è scollegato durante il lavoro"
        case "bloccato": return "Si è bloccato: non rispondeva più"
        default: return "Un'operazione si è fermata perché non riusciva a leggerlo"
        }
    }
    static func byte(_ b: Double) -> String { ByteCountFormatter.string(fromByteCount: Int64(b), countStyle: .file) }
    /// Riga corta per il menu.
    static func riassunto(_ d: Disco, _ ora: Double, collegato: Bool) -> String {
        let r = recenti(d, ora)
        let p = r.isEmpty ? "nessun problema" : (r.count == 1 ? "1 problema" : "\(r.count) problemi") + ", ultimo \(giornoEOra(r.last!.quando))"
        return (!collegato ? "non collegato · " : d.totale > 0 ? "\(byte(d.libero)) liberi · " : "") + p
    }
    static func spiega(_ d: Disco, _ ora: Double) -> (cosa: String, fare: String) {
        let r = recenti(d, ora)
        switch voto(d, ora) {
        case .male: return ("Negli ultimi due mesi ha avuto \(r.count) problemi. Può essere il disco, ma anche il cavo, la presa o l'alimentazione.",
                            "Tieni una seconda copia di quello che contiene. Prova un altro cavo e collegalo direttamente al Mac: se i problemi continuano, il disco va sostituito.")
        case .occhio where r.isEmpty: return ("È quasi pieno: resta meno del 5% dello spazio.", "Libera un po' di spazio prima di usarlo per un lavoro lungo.")
        case .occhio: return ("Ha avuto \(r.count == 1 ? "un problema" : "\(r.count) problemi") negli ultimi due mesi. Uno solo può capitare, per esempio per un cavo mosso.", "Controlla cavo e alimentazione. Se ricapita, qui diventerà rosso.")
        case .bene: return ("Nessun problema registrato finora.", "Non devi fare niente.")
        }
    }
}

/// Mentre Claude lavora controlla i dischi esterni ogni 30 secondi: errori di lettura, disco sparito, disco che non risponde.
final class Sentinella {
    /// cpu = secondi di lavoro dei comandi di Claude che usano il disco; appeso = uno è bloccato in attesa del disco.
    struct Foto { var errori: Int, byte: Int, inUso: Bool, cpu = 0.0, appeso = false }
    struct Stato { var foto: Foto, fermoDal: Double, mosso = false, detto = false }
    enum Guaio { case errori(Int), sparito, muto(Double) }
    var noti: [String: Stato] = [:]
    var avvisati: [String: Double] = [:]
    var inCorso = false
    let coda = DispatchQueue(label: "semaforo.dischi", qos: .utility)

    /// Le regole, separate dai dischi veri così si possono provare.
    /// Bloccato = un comando di Claude ha file aperti lì ma non passa più niente: da un minuto se è appeso al disco, da due e mezzo se stava copiando e si è fermato.
    func valuta(_ ora: Double, _ adesso: [String: Foto]) -> [(String, Guaio)] {
        var guai: [(String, Guaio)] = []
        for (n, f) in adesso {
            guard var s = noti[n] else { noti[n] = Stato(foto: f, fermoDal: ora); continue }
            if f.errori > s.foto.errori { guai.append((n, .errori(f.errori - s.foto.errori))) }
            let passati = abs(f.byte - s.foto.byte)      // macOS scrive qualche byte per conto suo: sotto 1 MB è fermo
            if !f.inUso { s.fermoDal = ora; s.mosso = false; s.detto = false }
            else if passati >= 1_000_000 || f.cpu - s.foto.cpu > 1 { if passati >= 1_000_000 { s.mosso = true }; s.fermoDal = ora; s.detto = false }
            else if !s.detto, (f.appeso && ora - s.fermoDal >= 55) || (s.mosso && ora - s.fermoDal >= 145) { s.detto = true; guai.append((n, .muto(ora - s.fermoDal))) }
            s.foto = f; noti[n] = s
        }
        for (n, s) in noti where adesso[n] == nil { noti[n] = nil; if s.foto.inUso { guai.append((n, .sparito)) } }
        guai = guai.filter { g in let ok = ora - (avvisati[g.0] ?? -9999) > 600; if ok { avvisati[g.0] = ora }; return ok }
        // una copia tra due dischi si ferma su tutti e due: un avviso solo. Se uno ha dato errori il colpevole è lui
        let muti = guai.filter { if case .muto = $0.1 { return true }; return false }
        guard !muti.isEmpty else { return guai }
        let altri = guai.filter { g in !muti.contains { $0.0 == g.0 } }
        if !altri.isEmpty || avvisati.contains(where: { n, t in ora - t < 600 && !muti.contains { $0.0 == n } }) { return altri }
        return [(muti.map { $0.0 }.sorted().joined(separator: " o "), muti[0].1)]
    }
    /// Tutti i processi con il loro genitore, e quali sono Claude Code.
    static func deiClaude() -> (padre: [Int32: Int32], radici: Set<Int32>) {
        var padre: [Int32: Int32] = [:], radici = Set<Int32>()
        for p in tuttiIProcessi() {
            var b = proc_bsdshortinfo(); let n = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            guard proc_pidinfo(p, PROC_PIDT_SHORTBSDINFO, 0, &b, n) == n else { continue }
            padre[p] = Int32(bitPattern: b.pbsi_ppid)
            var via = [CChar](repeating: 0, count: 4096)
            if withUnsafeBytes(of: b.pbsi_comm, { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }) == "claude", proc_pidpath(p, &via, 4096) > 0, String(cString: via).contains("claude-code") { radici.insert(p) }
        }
        return (padre, radici)
    }
    static func discende(_ p: Int32, _ padre: [Int32: Int32], _ radici: Set<Int32>) -> Bool {
        var q = p, k = 0; while let x = padre[q], x > 1, !radici.contains(q), k < 20 { q = x; k += 1 }
        return radici.contains(q)
    }
    /// I dischi su cui i comandi di Claude stanno trasferendo file. `altri`: i processi delle operazioni in background, anche se staccati da Claude.
    static func trasferisceClaude(_ v: [(nome: String, via: String, dev: String, libero: Double, totale: Double)], altri: Set<Int32> = []) -> Set<String> {
        let (padre, radici) = deiClaude(); var t = Set<String>()
        for p in padre.keys where !radici.contains(p) && (altri.contains(p) || discende(p, padre, radici)) {
            let a = Trasferimenti.aperti(p), n = Trasferimenti.nome(p)
            for d in v where Scrittura.trasferisce(n, a, verso: d.via, sfondo: altri.contains(p)) { t.insert(d.nome) }
        }
        return t
    }
    /// I dischi usati dai comandi lanciati da Claude (Final Cut e gli altri programmi non contano). Guarda i processi, mai i dischi.
    static func usatiDaClaude(_ v: [(nome: String, via: String, dev: String, libero: Double, totale: Double)]) -> [String: (cpu: Double, appeso: Bool)] {
        let (padre, radici) = deiClaude()
        guard !radici.isEmpty else { return [:] }
        var usi: [String: (cpu: Double, appeso: Bool)] = [:]
        let passo = MemoryLayout<proc_fdinfo>.stride
        for p in padre.keys where !radici.contains(p) {
            guard discende(p, padre, radici) else { continue }
            let quanto = proc_pidinfo(p, PROC_PIDLISTFDS, 0, nil, 0); guard quanto > 0 else { continue }
            var fd = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(quanto) / passo + 8)
            let letto = proc_pidinfo(p, PROC_PIDLISTFDS, 0, &fd, Int32(fd.count * passo)); guard letto > 0 else { continue }
            var suoi = Set<String>()
            for f in fd.prefix(Int(letto) / passo) where f.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
                if let file = fileAperto(p, f.proc_fd), let d = v.first(where: { file.hasPrefix($0.via + "/") }) { suoi.insert(d.nome) }
            }
            guard !suoi.isEmpty else { continue }
            var t = proc_taskinfo(); let nt = Int32(MemoryLayout<proc_taskinfo>.size)
            var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
            let cpu = proc_pidinfo(p, PROC_PIDTASKINFO, 0, &t, nt) == nt ? Double(t.pti_total_user + t.pti_total_system) * Double(tb.numer) / Double(tb.denom) / 1e9 : 0
            var fili = [UInt64](repeating: 0, count: 128), appeso = false
            let nf = proc_pidinfo(p, PROC_PIDLISTTHREADS, 0, &fili, Int32(fili.count * 8)) / 8
            for h in fili.prefix(Int(max(0, nf))) {
                var i = proc_threadinfo(); let ni = Int32(MemoryLayout<proc_threadinfo>.size)
                if proc_pidinfo(p, PROC_PIDTHREADINFO, h, &i, ni) == ni, i.pth_run_state == TH_STATE_UNINTERRUPTIBLE { appeso = true }
            }
            for d in suoi { let x = usi[d] ?? (0, false); usi[d] = (x.cpu + cpu, x.appeso || appeso) }
        }
        return usi
    }
    static func testo(_ n: String, _ g: Guaio, _ lavoro: String) -> (String, String) {
        let chi = lavoro.isEmpty ? "" : " Operazione: \(lavoro)."
        switch g {
        case .errori(let k): return ("Disco con errori: " + n, "\(k == 1 ? "1 errore" : "\(k) errori") mentre Claude lo usava. Controlla cavo e alimentazione e non cancellare le altre copie.\(chi)")
        case .sparito: return ("Disco scollegato: " + n, "Claude lo stava usando. Ricollegalo e digli di riprendere.\(chi)")
        case .muto(let s): return ("Disco bloccato: " + n, "Non legge e non scrive più niente da \(minuti(max(60, s))). Controlla cavo e alimentazione.\(chi)")
        }
    }
    /// `lavori`: titolo e chat di quello che è in corso, per dire di chi è il problema e aprire la chat giusta.
    func guarda(_ lavori: [(titolo: String, chat: String)], avvisa: @escaping (String, String, String?) -> Void) {
        guard !lavori.isEmpty else { if !noti.isEmpty && !inCorso { noti = [:] }; return }
        guard !inCorso else { return }      // sta ancora aspettando un disco
        inCorso = true
        coda.async {
            let v = volumi(); var foto: [String: Foto] = [:]
            if !v.isEmpty || !self.noti.isEmpty {
                let usi = Self.usatiDaClaude(v)
                for x in v { if let c = contatoriDisco(x.dev) { foto[x.nome] = Foto(errori: c.errori, byte: c.byte, inUso: usi[x.nome] != nil, cpu: usi[x.nome]?.cpu ?? 0, appeso: usi[x.nome]?.appeso ?? false) } }
            }
            let guai = self.valuta(Date().timeIntervalSince1970, foto)
            DispatchQueue.main.async {
                self.inCorso = false
                for (n, g) in guai {
                    let l = lavori.first { $0.titolo.localizedCaseInsensitiveContains(n) } ?? lavori[0]
                    let (t, s) = Self.testo(n, g, l.titolo); avvisa(t, s, l.chat)
                    if !n.contains(" o ") || v.contains(where: { $0.nome == n }) {      // due dischi insieme: non si sa di chi è la colpa
                        let ora = Date().timeIntervalSince1970
                        switch g {
                        case .errori(let k): Salute.io.segna(n, .init(quando: ora, tipo: "errori", quanti: k, lavoro: l.titolo))
                        case .sparito: Salute.io.segna(n, .init(quando: ora, tipo: "sparito", lavoro: l.titolo))
                        case .muto: Salute.io.segna(n, .init(quando: ora, tipo: "bloccato", lavoro: l.titolo))
                        }
                    }
                }
            }
        }
    }
}

/// Dischi esterni con file aperti in questo momento, e da quali programmi. Solo quando apri il menu: pochi millisecondi.
/// Letture tenute da parte. Dentro un tipo, mai come variabili sciolte: quelle dichiarate dopo l'avvio dell'app non vengono mai preparate e la fanno chiudere.
enum Pronte {
    static var icone: [String: NSImage] = [:]
    static let misure = NSMapTable<NSImage, NSValue>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
    static var dischi: (alle: Double, v: [(disco: String, chi: [String])]) = (0, [])
}
func dischiInUso() -> [(disco: String, chi: [String])] {
    let montati = volumi().map { $0.via }
    guard !montati.isEmpty else { return [] }
    var usi: [String: Set<String>] = [:]
    let passo = MemoryLayout<proc_fdinfo>.stride
    for p in tuttiIProcessi() where p != getpid() {
        let quanto = proc_pidinfo(p, PROC_PIDLISTFDS, 0, nil, 0)
        guard quanto > 0 else { continue }
        var fd = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(quanto) / passo + 8)
        let letto = proc_pidinfo(p, PROC_PIDLISTFDS, 0, &fd, Int32(fd.count * passo))
        guard letto > 0 else { continue }
        var nome: String? = nil
        for f in fd.prefix(Int(letto) / passo) where f.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
            guard let file = fileAperto(p, f.proc_fd), file.hasPrefix("/Volumes/"), let v = montati.first(where: { file == $0 || file.hasPrefix($0 + "/") }) else { continue }
            if nome == nil { var b = [CChar](repeating: 0, count: 256); proc_name(p, &b, 256); nome = String(cString: b) }
            let n = nome ?? ""
            if n.hasPrefix("Finder") || n.hasPrefix("QuickLook") || n.hasPrefix("mds") || n.hasPrefix("mdworker") { continue }      // solo consultazione
            usi[v, default: []].insert(n.hasPrefix("python") ? "Claude" : n)
        }
    }
    return usi.map { (String($0.key.dropFirst("/Volumes/".count)), $0.value.sorted()) }.sorted { $0.0 < $1.0 }
}

// MARK: - Elenco delle skill

/// Le skill che Claude può usare, lette dalle loro cartelle solo quando apri il menu.
struct SkillMac {
    let nome: String, comando: String, cosa: String, cartella: String, tua: Bool
    var problema = ""      // perché non funziona ("" = a posto)
    /// Per il menu, che si aggiorna ogni 2 secondi: i file si rileggono al massimo ogni 10.
    static var pronte: (progetto: String?, alle: Double, v: [SkillMac]) = (nil, 0, [])
    static func recente(progetto: String?) -> [SkillMac] {
        let ora = Date().timeIntervalSince1970
        if pronte.progetto != progetto || ora - pronte.alle > 10 { pronte = (progetto, ora, elenco(progetto: progetto)) }
        return pronte.v
    }
    static func elenco(casa: String = NSHomeDirectory(), progetto: String? = nil) -> [SkillMac] {
        let fm = FileManager.default, base = casa + "/.claude/skills"
        var v: [SkillMac] = []
        let falliti = (try? Data(contentsOf: URL(fileURLWithPath: casa + "/.claude/semaforo/skill-errori.json"))).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: String] } ?? [:]
        func cerca(_ dir: String, tua: Bool) {
            for n in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where !n.hasPrefix(".") && !(tua && n == "synced") {
                var cart: ObjCBool = false; guard fm.fileExists(atPath: "\(dir)/\(n)", isDirectory: &cart), cart.boolValue else { continue }
                let h = FileHandle(forReadingAtPath: "\(dir)/\(n)/SKILL.md"), d = (try? h?.read(upToCount: 6000)) ?? Data()
                try? h?.close()
                let (nome, cosa) = testata(String(decoding: d, as: UTF8.self)), k = nome.isEmpty ? n : nome
                if !v.contains(where: { $0.nome == k && $0.tua == tua }) { v.append(SkillMac(nome: k, comando: (tua ? "/" : "/anthropic-skills:") + k, cosa: cosa, cartella: "\(dir)/\(n)", tua: tua,
                    problema: h == nil ? "Manca il file SKILL.md" : nome.isEmpty && cosa.isEmpty ? "Il file SKILL.md non ha l'intestazione" : cosa.isEmpty ? "Manca la descrizione: Claude non sa quando usarla" : falliti[k].map { "L'ultima volta non si è aperta: " + $0 } ?? "")) }
            }
        }
        cerca(base, tua: true)
        if let progetto, progetto != casa { cerca(progetto + "/.claude/skills", tua: true) }
        for g in (try? fm.contentsOfDirectory(atPath: base + "/synced")) ?? [] where !g.hasPrefix(".") { cerca(base + "/synced/" + g, tua: false) }
        return v.sorted { $0.nome.localizedStandardCompare($1.nome) == .orderedAscending }
    }
    /// Nome e descrizione dalle prime righe del file, anche se la descrizione va a capo.
    static func testata(_ t: String) -> (String, String) {
        var nome = "", cosa = "", dentro = false
        let righe = t.components(separatedBy: "\n"); guard righe.first?.hasPrefix("---") == true else { return ("", "") }
        for r in righe.dropFirst() {
            if r.hasPrefix("---") { break }
            if dentro, r.hasPrefix(" ") { cosa += (cosa.isEmpty ? "" : " ") + r.trimmingCharacters(in: .whitespaces); continue }
            dentro = false
            if r.hasPrefix("name:") { nome = String(r.dropFirst(5)) }
            if r.hasPrefix("description:") { cosa = r.dropFirst(12).trimmingCharacters(in: .whitespaces); dentro = true; if [">", "|", ">-", "|-"].contains(cosa) { cosa = "" } }
        }
        func pulita(_ x: String) -> String { x.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
        return (pulita(nome), pulita(cosa))
    }
    /// Poche parole, tagliate a fine parola.
    static func breve(_ t: String, _ n: Int) -> String {
        guard t.count > n else { return t }
        let p = t.prefix(n); return (p.lastIndex(of: " ").map { String(p[..<$0]) } ?? String(p)).trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:(-")) + "…"
    }
}

// MARK: - File che passano tra Claude e il Mac

/// Giù = Claude sta salvando un file sul Mac (l'app, Cowork nella sua macchina virtuale, o un suo comando che scarica).
/// Su = il Mac sta mandando un file a Claude (anteprime, immagini, allegati). Guarda solo i file già aperti dai programmi: non legge niente dai dischi.
final class Trasferimenti {
    struct Aperto { let via: String, byte: Double, posto: Int64, scrive: Bool, scritti: Double }      // scritti = spazio già riempito davvero
    struct Arrivo { var nome: String, byte: Double, velocita: Double, quando: Double, parte: Double? = nil, via = "", lavoro = false }      // parte = 0…1, se si sa quanto pesa il file intero
    var giu: Arrivo?, su: (nome: String, quando: Double, parte: Double?, byte: Double)?
    private let coda = DispatchQueue(label: "semaforo.file", qos: .utility)
    private var inCorso = false, ultimo = 0.0
    private var macchine: [Int32] = [], cercate = 0.0      // solo dalla coda
    private var prima: [String: (byte: Double, t: Double)] = [:], letti: [String: (posto: Int64, t: Double)] = [:], pieni: [String: (byte: Double, t: Double)] = [:]
    static let scaricatori: Set<String> = ["curl", "wget", "yt-dlp", "aria2c", "rclone", "gdown"]
    static let resta = 7.0      // dopo l'ultimo movimento: così non lampeggia tra un pezzo e l'altro

    // Fine di un trasferimento: un suono solo, quando il file è davvero chiuso (solo dal filo principale)
    var suona: (() -> Void)?
    var attesi: [String: (pid: Int32, comando: Bool, chiuso: Int)] = [:]
    private var ultimoInvio = 0.0
    /// `aperti`: i file che in questo controllo sono ancora aperti in scrittura. I comandi finiscono quando si chiudono loro;
    /// per l'app e Cowork servono due controlli di fila, così un file scritto a pezzi non suona ogni volta.
    func guardaFine(aperti: Set<String>, ora: Double = Date().timeIntervalSince1970, vivo: (Int32) -> Bool = { kill($0, 0) == 0 }, esiste: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) {
        for (via, a) in attesi {
            if aperti.contains(via) { attesi[via]!.chiuso = 0; continue }
            if a.comando ? vivo(a.pid) : a.chiuso < 1 { attesi[via]!.chiuso += 1; continue }
            attesi[via] = nil
            // sparito = annullato (se ha solo perso ".part" invece è arrivato)
            guard esiste(via) || ["part", "crdownload", "download"].contains((via as NSString).pathExtension) && esiste((via as NSString).deletingPathExtension) else { continue }
            if giu?.via == via { giu!.parte = 1; giu!.quando = ora }
            suona?()
        }
    }

    /// Solo i file tuoi: le cartelle di servizio delle app non contano.
    static func tuo(_ via: String, casa: String = NSHomeDirectory()) -> Bool {
        if via.hasPrefix("/Volumes/") { return !via.contains("/.") }
        return via.hasPrefix(casa + "/") && !via.hasPrefix(casa + "/Library/") && !via.dropFirst(casa.count).contains("/.")
    }
    static func aperti(_ p: Int32) -> [Aperto] {
        let passo = MemoryLayout<proc_fdinfo>.stride, quanto = proc_pidinfo(p, PROC_PIDLISTFDS, 0, nil, 0); guard quanto > 0 else { return [] }
        var fd = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(quanto) / passo + 8)
        let letto = proc_pidinfo(p, PROC_PIDLISTFDS, 0, &fd, Int32(fd.count * passo)); guard letto > 0 else { return [] }
        let n = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        return fd.prefix(Int(letto) / passo).compactMap { f in
            guard f.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) else { return nil }
            var i = vnode_fdinfowithpath()
            guard proc_pidfdinfo(p, f.proc_fd, PROC_PIDFDVNODEPATHINFO, &i, n) == n, i.pvip.vip_vi.vi_stat.vst_mode & S_IFMT == S_IFREG else { return nil }
            let via = withUnsafeBytes(of: &i.pvip.vip_path) { b in String(decoding: b.prefix { $0 != 0 }, as: UTF8.self) }
            return Aperto(via: via, byte: Double(i.pvip.vip_vi.vi_stat.vst_size), posto: i.pfi.fi_offset, scrive: i.pfi.fi_openflags & 2 != 0, scritti: Double(i.pvip.vip_vi.vi_stat.vst_blocks) * 512)
        }
    }
    /// La percentuale che un comando sta scrivendo (curl: prima colonna; gli altri: "45%"), dalla fine della sua uscita.
    static func percento(_ t: String, curl: Bool = false) -> Double? {
        let riga = t.components(separatedBy: CharacterSet(charactersIn: "\r\n")).last { cerca(#"\d"#, $0) != nil } ?? ""
        let g = curl ? cerca(#"^\s*(\d{1,3})\s+[\d.]+[kMGT]?\s+\d{1,3}\s"#, riga) : cerca(#"(\d{1,3}(?:[.,]\d+)?)\s?%"#, riga, ultimo: true)      // nello stesso registro possono esserci percentuali d'altro
        return g.flatMap { Double($0[1].replacingOccurrences(of: ",", with: ".")) }.flatMap { $0 <= 100 ? $0 / 100 : nil }
    }
    static func percento(di p: Int32) -> Double? {
        for c: Int32 in [2, 1] {
            guard let f = fileAperto(p, c), f.hasPrefix("/private/tmp/") || f.hasPrefix(NSHomeDirectory() + "/"), let h = FileHandle(forReadingAtPath: f) else { continue }
            defer { try? h.close() }
            let fine = (try? h.seekToEnd()) ?? 0; try? h.seek(toOffset: fine > 600 ? fine - 600 : 0)
            if let d = try? h.readToEnd(), let x = percento(String(decoding: d, as: UTF8.self), curl: nome(p) == "curl") { return x }
        }
        return nil
    }
    static func nome(_ p: Int32) -> String { var b = [CChar](repeating: 0, count: 256); proc_name(p, &b, 256); return String(cString: b) }

    /// `app`: il processo di Claude. `comandi`: una chat sta lavorando, quindi guarda anche i suoi comandi che scaricano.
    func controlla(app: Int32?, comandi: Bool, fatto: @escaping () -> Void) {
        let ora = Date().timeIntervalSince1970
        guard !inCorso, ora - ultimo >= 2.9 else { return }
        guard let app else { giu = nil; attesi = [:]; return }
        inCorso = true; ultimo = ora
        coda.async {
            // la macchina virtuale di Cowork: si cerca ogni 30 secondi, poi basta controllare quella
            if ora - self.cercate > 30 || self.macchine.contains(where: { kill($0, 0) != 0 }) {
                self.cercate = ora
                self.macchine = tuttiIProcessi().filter { Self.nome($0).hasPrefix("com.apple.Virtualiz") && Self.aperti($0).contains { $0.via.contains("/Claude/vm_bundles/") } }
            }
            let suoi = [app] + figliDi(app)
            var scrivono = self.macchine + suoi
            if comandi {
                var c = suoi, i = 0
                while i < c.count, c.count < 400 { let f = figliDi(c[i]); if i > 0 { c += f }; i += 1 }
                scrivono += Set(c).filter { Self.scaricatori.contains(Self.nome($0)) }
            }
            var trovato: Arrivo?, chi: Int32 = 0, mandaParte: Double?, adesso: [String: (byte: Double, t: Double)] = [:], manda: String?, mandaByte = 0.0, lettiOra: [String: (posto: Int64, t: Double)] = [:], pieniOra: [String: (byte: Double, t: Double)] = [:]
            for p in Set(scrivono) {
                for a in Self.aperti(p) where Self.tuo(a.via) {
                    let nome = (a.via as NSString).lastPathComponent
                    if a.scrive {
                        adesso[a.via] = (a.byte, ora)
                        // alcuni programmi creano subito il file intero e poi lo riempiono: lì la percentuale è lo spazio riempito
                        if let v = self.pieni[a.via], a.byte > 5e6, a.scritti < a.byte * 0.99, a.scritti - v.byte > 200_000 {
                            trovato = Arrivo(nome: nome, byte: a.scritti, velocita: (a.scritti - v.byte) / (ora - v.t), quando: ora, parte: a.scritti / a.byte, via: a.via); chi = p
                        }
                        pieniOra[a.via] = (a.scritti, ora)
                        if let v = self.prima[a.via], a.byte - v.byte > 200_000, a.byte - v.byte > (trovato?.velocita ?? 0) * (ora - v.t) {
                            trovato = Arrivo(nome: nome, byte: a.byte, velocita: (a.byte - v.byte) / (ora - v.t), quando: ora, via: a.via); chi = p
                        }
                    } else if suoi.contains(p), a.byte > 200_000 {
                        let v = self.letti[a.via]; lettiOra[a.via] = (a.posto, v?.t ?? ora)
                        if v == nil || v!.posto != a.posto || ora - v!.t < 10 { manda = nome; mandaByte = a.byte; mandaParte = a.posto > 0 ? min(1, Double(a.posto) / a.byte) : nil }      // aperto adesso, o lo sta ancora leggendo
                    }
                }
            }
            if trovato != nil, trovato!.parte == nil, chi != 0, Self.scaricatori.contains(Self.nome(chi)) { trovato!.parte = Self.percento(di: chi) }
            let comando = chi != 0 && Self.scaricatori.contains(Self.nome(chi))
            self.prima = adesso; self.letti = lettiOra; self.pieni = pieniOra
            DispatchQueue.main.async {
                self.inCorso = false
                let c = self.chiave
                if let t = trovato { self.giu = t; self.attesi[t.via] = (chi, comando, 0) }
                self.guardaFine(aperti: Set(adesso.keys))
                if let m = manda, self.su?.nome == m, self.su?.parte != 1 { self.su = (m, ora, mandaParte, mandaByte) }      // solo il file che sta mandando apposta: così si vede a che punto è
                if self.chiave != c { fatto() }
            }
        }
    }
    func pulisci(_ ora: Double = Date().timeIntervalSince1970) {
        if let g = giu, ora - g.quando > Self.resta { giu = nil }
        if let s = su, ora - s.quando > Self.resta { su = nil }
    }
    /// Accanto all'icona: la percentuale se si sa, altrimenti quanto è già arrivato.
    var testoGiu: String { giu.map { g in g.parte.map { "\(Int(g.lavoro ? ($0 * 100).rounded() : $0 * 100))%" } ?? (g.lavoro ? "" : Self.peso(g.byte)) } ?? "" }
    var testoSu: String { su.map { u in u.parte.map { "\(Int($0 * 100))%" } ?? (u.byte >= 500_000 ? Self.peso(u.byte) : "") } ?? "" }
    /// Un'operazione di Claude sta scaricando, con qualunque programma e in qualunque cartella: si vede finché va, poi sparisce subito.
    /// Se il file si vede davvero mentre arriva, vale quello: è più preciso.
    func daLavoro(_ l: (nome: String, parte: Double?)?, ora: Double = Date().timeIntervalSince1970) {
        guard let l else { if giu?.lavoro == true { giu = nil }; return }
        if giu == nil || giu!.lavoro { giu = Arrivo(nome: l.nome, byte: 0, velocita: 0, quando: ora, parte: l.parte, lavoro: true) }
    }
    /// Un invio segnato da una chat: finché non è finito resta acceso (col peso), poi 100% e dopo poco sparisce.
    func daChat(nome: String, byte: Double, iniziato t: Double, finito: Bool, alLavoro: Bool, conSuono: Bool = false, ora: Double = Date().timeIntervalSince1970) {
        if finito, conSuono, t > ultimoInvio, ora - t < Self.resta { ultimoInvio = t; suona?() }
        if finito { if ora - t < Self.resta, su == nil || su!.quando < t + 3 { su = (nome, t, 1, byte) } }
        else if alLavoro, ora - t < 600 { su = (nome, ora, nil, byte) }
    }
    var chiave: String { (giu == nil ? "" : "G" + testoGiu) + (su == nil ? "" : "S" + testoSu) }
    static func icona(giu: Bool, testo: String = "") -> NSImage {
        let c: NSColor = giu ? .systemOrange : .systemGreen, s = simbolo(giu ? "arrow.down.doc.fill" : "arrow.up.doc.fill", c, 12.5), d = disegnoVero(s)
        let a: [NSAttributedString.Key: Any] = [.font: fontStretto(10.5, .semibold), .foregroundColor: c], t = NSAttributedString(string: testo, attributes: a)
        // il posto è quello del testo più lungo: mentre i numeri corrono non si sposta niente
        let posto = testo.isEmpty ? 0 : ceil(NSAttributedString(string: testo.hasSuffix("%") ? "100%" : testo.hasSuffix("GB") ? "88,8 GB" : "888 MB", attributes: a).size().width) + 2.5
        let sx: CGFloat = 5, w = ceil(d.width), f = fontStretto(10.5, .semibold)
        return NSImage(size: NSSize(width: sx + w + posto, height: 22), flipped: false) { _ in
            s.draw(in: NSRect(x: sx + (w - d.width) / 2, y: 11 - d.height / 2, width: d.width, height: d.height), from: d, operation: .sourceOver, fraction: 1)
            t.draw(at: NSPoint(x: sx + w + 2.5, y: 11 - f.capHeight / 2 + f.descender - 0.875)); return true      // centrato con l'icona: 0,875 misurato sui disegni
        }
    }
    /// Tutti e due insieme: uno sopra l'altro, sulle stesse righe di crediti e contesto. Occupa quasi lo spazio di uno solo.
    static func doppia(giu: String, su: String) -> NSImage {
        let f = fontStretto(9, .semibold), sx: CGFloat = 5
        func largo(_ t: String) -> CGFloat { t.isEmpty ? 0 : ceil(NSAttributedString(string: t.hasSuffix("%") ? "100%" : t.hasSuffix("GB") ? "88,8 GB" : "888 MB", attributes: [.font: f]).size().width) + 2 }
        let righe = [("arrow.down.doc.fill", giu, NSColor.systemOrange, CGFloat(5.25)), ("arrow.up.doc.fill", su, NSColor.systemGreen, CGFloat(16.25))]
        let w: CGFloat = 8
        return NSImage(size: NSSize(width: sx + w + max(largo(giu), largo(su)), height: 22), flipped: false) { _ in
            for (n, t, c, y) in righe {
                let s = simbolo(n, c, 9), d = disegnoVero(s)
                s.draw(in: NSRect(x: sx + (w - d.width) / 2, y: y - d.height / 2, width: d.width, height: d.height), from: d, operation: .sourceOver, fraction: 1)
                NSAttributedString(string: t, attributes: [.font: f, .foregroundColor: c]).draw(at: NSPoint(x: sx + w + 2, y: y - f.capHeight / 2 + f.descender))
            }
            return true
        }
    }
    var icone: [NSImage] {
        if giu != nil, su != nil { return [Self.doppia(giu: testoGiu, su: testoSu)] }
        return giu != nil ? [Self.icona(giu: true, testo: testoGiu)] : su != nil ? [Self.icona(giu: false, testo: testoSu)] : []
    }
    static func peso(_ b: Double) -> String { (b >= 1e9 ? String(format: "%.1f GB", b / 1e9) : String(format: "%.0f MB", b / 1e6)).replacingOccurrences(of: ".", with: ",") }
    /// Le righe per il menu e per il suggerimento.
    var righe: [(giu: Bool, testo: String)] {
        (giu.map { [(true, $0.lavoro ? $0.nome + ($0.parte.map { " · \(Int(($0 * 100).rounded()))%" } ?? "") : "Claude salva sul Mac: \($0.nome) · \($0.parte.map { "\(Int($0 * 100))% · " } ?? "")\(Self.peso($0.byte)) · \(velocitaLeggibile($0.velocita))")] } ?? []) + (su.map { [(false, "Mandato a Claude: \($0.nome)" + ($0.parte.map { " · \(Int($0 * 100))%" } ?? "") + ($0.byte >= 500_000 ? " · " + Self.peso($0.byte) : ""))] } ?? [])
    }
}

// MARK: - App

final class Semaforo: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    var passo = 0
    var elenco: [Sessione] = []
    var generale: Stato = .fermo
    var riquadriPrima = Data(), riquadriVisti = (fino: 0.0, scritto: 0.0)
    let trasferimenti = Trasferimenti()
    var suonoFile = 0.0, squillo: NSSound?, squilloOk = false
    /// Claude è la finestra che stai usando? (no = altra app davanti, o Claude rimpicciolito)
    var davanti = true
    /// Il semaforo si vede sempre quando ha qualcosa da dire: lavoro, permesso, finito e non ancora visto, crediti finiti.
    /// Da fermo restano solo crediti e contesto.
    var siVede: Bool { Self.siVede(elenco.map { $0.stato }, davanti: davanti) }
    static func siVede(_ s: [Stato], davanti: Bool) -> Bool { davanti || s.contains { $0 != .fermo } }
    /// Hai visto che ha finito? Claude davanti, aperta proprio quella chat (saputo dopo la fine) e tu al Mac: hai mosso o premuto qualcosa dopo la fine.
    static func preso(fine ts: Double, ora: Double, davanti: Bool, aperta: Bool, saputo: Double, mani: Double) -> Bool {
        davanti && aperta && ora - ts >= 3 && saputo > ts + 1 && ora - mani > ts + 1
    }
    func segnaVisti() {
        let ora = Date().timeIntervalSince1970
        let finite = elenco.filter { [.finito, .operazione, .errore].contains($0.stato) }
        if finite.isEmpty { desktop.fretta = false; return }
        desktop.fretta = davanti && finite.contains { $0.stato != .operazione && (guardati[$0.id] ?? 0) < $0.ts }
        let v = visti
        for s in finite where max(v[s.id] ?? 0, guardati[s.id] ?? 0) < s.ts && Self.preso(fine: s.ts, ora: ora, davanti: davanti, aperta: s.id == desktop.corrente, saputo: desktop.letto, mani: Ritorno.fermoDa) {
            if s.stato == .errore { visti[s.id] = s.ts } else { guardati[s.id] = s.ts }      // il rosso fisso si spegne appena apri la chat
        }
    }
    /// Finché resti su Claude il verde rimane; quando ne esci (altra app, o finestra rimpicciolita) quelli guardati si spengono.
    var guardati: [String: Double] = [:]
    func uscito() {
        guard !davanti, !guardati.isEmpty else { return }
        visti = visti.merging(guardati) { max($0, $1) }; guardati = [:]
    }
    /// `finestre`: Claude ne ha almeno una sullo schermo. Se davanti c'è il semaforo stesso (una sua finestra) vale quello di prima.
    static func seDavanti(_ app: String?, finestre: () -> Bool, prima: Bool) -> Bool {
        app == nil || app == Bundle.main.bundleIdentifier ? prima : app == idClaude && finestre()
    }
    func guardaDavanti() {
        let a = NSWorkspace.shared.frontmostApplication
        davanti = Self.seDavanti(pref.string(forKey: "provaFronte") ?? a?.bundleIdentifier, finestre: {
            // l'elenco delle finestre si chiede solo con un verde acceso: negli altri casi non cambia niente
            guard let pid = a?.processIdentifier, a?.bundleIdentifier == idClaude, elenco.contains(where: { $0.stato == .finito || $0.stato == .errore }) else { return true }
            let v = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            return v.contains { w in
                w[kCGWindowOwnerPID as String] as? Int32 == pid && w[kCGWindowLayer as String] as? Int == 0
                    && ((w[kCGWindowBounds as String] as? [String: Any])?["Width"] as? Double ?? 0) > 200
            }
        }, prima: davanti)
    }
    /// Cambio di app o di scrivania: subito, e di nuovo a finestra ferma (quando si riapre dal Dock ci mette un attimo).
    func osservaDavanti() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.willUnmountNotification, object: nil, queue: .main) { [weak self] n in
            if let u = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL { self?.scrittura.espulso(u.lastPathComponent) }
        }
        for n in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification] {
            nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                for t in [0, 0.6] { DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                    guard let s = self, !s.schermoSpento else { return }
                    let prima = s.davanti; s.guardaDavanti(); if s.davanti != prima { s.giro() }
                } }
            }
        }
    }
    var chiaveIcona = ""
    var precedenti: [String: Stato] = [:]
    var barraLavori: BarraLavori?
    let consumi = Consumi()
    var animaOcchio = false
    /// Un giro chiesto subito (Claude ha scritto qualcosa, hai aperto il menu…): parte entro 3 decimi, e più richieste insieme ne fanno uno solo.
    var sveglia = false {
        didSet { if sveglia && !oldValue { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in if self?.sveglia == true { self?.giro() } } } }
    }
    var timerGiro: Timer?
    func giro() {
        sveglia = false
        barraLavori?.aggiorna()
        aggiorna()
        programma()
    }
    /// Il prossimo giro: la sveglia suona solo quando serve, a secondi "tondi" dell'orologio così le luci vanno regolari.
    func programma() {
        timerGiro?.invalidate()
        let ogni: Double = schermoSpento ? 10 : !qualcosaInCorso ? 4 : !siVede ? 2 : (generale == .rosso || generale == .giallo ? 0.5 : 1) * (aBatteria ? 2 : 1)
        let ora = Date().timeIntervalSinceReferenceDate
        let t = Timer(fire: Date(timeIntervalSinceReferenceDate: (floor(ora / ogni + 0.05) + 1) * ogni + 0.01), interval: 0, repeats: false) { [weak self] _ in self?.giro() }
        t.tolerance = ogni * 0.1
        RunLoop.main.add(t, forMode: .common); timerGiro = t
    }
    var schermoSpento = false
    var scrittura = Scrittura(), scritturaVista = 0.0, alPostoTuo = 0.0
    var qualcosaInCorso = true
    var letti: [String: (mod: Double, o: [String: Any])] = [:]     // file delle sessioni già letti
    var timerAnima: Timer?
    var timerMouse: Timer?      // esiste solo mentre si vede la freccia del mouse: ogni mezzo secondo tondo (a batteria ogni secondo)
    var pronte: [String: NSImage] = [:]      // icone già disegnate mentre la freccia lampeggia: si scambiano, non si ridisegnano
    var base = (alle: 0.0, chiave: "")
    /// Cambia solo la fase della freccia; se l'icona di quella fase non è ancora pronta la disegna.
    func lampeggia() {
        let t = Date().timeIntervalSince1970, vale = generale == .pausa ? 9.0 : 2.2
        let k = base.chiave + (generale == .pausa ? "\(fasePausa)" : "\(Int(aBatteria ? t : t * 2) % 2 == 0)")
        if k == chiaveIcona && t - base.alle < vale { return }
        if t - base.alle < vale, let i = pronte[k] { chiaveIcona = k; item.button?.image = i } else { disegna() }
    }
    /// Il timer veloce esiste solo mentre c'è una dissolvenza, l'occhio o le onde.
    func regolaAnimazione() {
        if desktop.lampeggia && (siVede || desktop.scrive) && !schermoSpento && generale != .pausa {
            let ogni = aBatteria ? 1.0 : 0.5
            if timerMouse?.timeInterval != ogni {
                timerMouse?.invalidate()
                let ora = Date().timeIntervalSinceReferenceDate
                let t = Timer(fire: Date(timeIntervalSinceReferenceDate: (floor(ora / ogni) + 1) * ogni + 0.02), interval: ogni, repeats: true) { [weak self] _ in self?.lampeggia() }
                t.tolerance = 0.05
                RunLoop.main.add(t, forMode: .common); timerMouse = t
            }
        } else if let t = timerMouse { t.invalidate(); timerMouse = nil }
        if generale == .pausa && siVede && !schermoSpento {
            if timerPausa == nil {
                let ora = Date().timeIntervalSinceReferenceDate
                let t = Timer(fire: Date(timeIntervalSinceReferenceDate: (floor(ora / 0.6) + 1) * 0.6 + 0.02), interval: 0.6, repeats: true) { [weak self] _ in self?.lampeggia() }
                t.tolerance = 0.05; RunLoop.main.add(t, forMode: .common); timerPausa = t
            }
        } else if let t = timerPausa { t.invalidate(); timerPausa = nil }
        let serve = (animaVeloce || animaOcchio) && !schermoSpento
        if serve, timerAnima == nil {
            let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.disegna() }
            t.tolerance = 0.04
            RunLoop.main.add(t, forMode: .common); timerAnima = t
        } else if !serve, let t = timerAnima { t.invalidate(); timerAnima = nil }
    }
    let pref = UserDefaults.standard
    var rcFino = Date.distantPast      // attivazione del Remote Control in attesa della tua conferma

    var visti: [String: Double] {
        get { pref.dictionary(forKey: "visti") as? [String: Double] ?? [:] }
        set { pref.set(newValue, forKey: "visti") }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        pref.register(defaults: ["suono": true, "consumi": true, "dissolvenze": false, "guardiaAuto": true, "telefono": true, "avvisoFinito": true, "avvisoImpegno": true])
        item.button?.target = self; item.button?.action = #selector(apriChiudi); item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        item.button?.imagePosition = .imageOnly
        // si riapre da solo a ogni accensione del Mac (a meno che non lo si tolga dal menu)
        pref.register(defaults: ["loginVoluto": true])
        if pref.bool(forKey: "loginVoluto") && SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
        Pausa.io.liberaTutto()
        signal(SIGTERM, SIG_IGN)      // chiuso da un comando: prima libera quello che era in pausa
        let s = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main); s.setEventHandler { Pausa.io.liberaTutto(); exit(0) }; s.resume(); chiusura = s
        barraLavori = BarraLavori()
        desktop.quandoCambia = { [weak self] in self?.aggiorna() }
        desktop.quandoScrive = { [weak self] in self?.sveglia = true }
        ascoltaSpazio()
        // avvisi mandati da "Export Final Cut": titolo, a capo, testo
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.semaforo.semaforo.avviso"), object: nil, queue: .main) { [weak self] n in
            let v = (n.object as? String ?? "").split(separator: "\n", maxSplits: 1).map(String.init)
            if let t = v.first { self?.barraLavori?.ultimoAvviso = t; Avvisi.mostra(t, v.count > 1 ? v[1] : "") }
        }
        Avvisi.riprendi = { [weak self] in self?.barraLavori?.riprendi($0) }
        Storico.io.nomeChat = { [weak self] id in self?.desktop.titoli[id] }; Storico.io.cambiato = { FinestraStorico.io.aggiorna() }
        Storico.io.suDisco = { [weak self] f in
            let nomi = volumi().map { $0.nome }.filter { (f.titolo + " " + (f.coda ?? "")).localizedCaseInsensitiveContains($0) }
            if nomi.count == 1 { Salute.io.segna(nomi[0], .init(quando: f.fine, tipo: "lettura", lavoro: f.titolo)) }
            self?.barraLavori?.avvisa("Disco con errori" + (nomi.isEmpty ? "" : ": " + nomi.joined(separator: " o ")), "\(f.titolo) si è fermata: il disco non si legge. Non cancellare le altre copie.", chat: f.sessione)
        }
        barraLavori?.internet = { [weak self] in self?.custode.internet ?? true }
        barraLavori?.guardata = { [weak self] l in
            guard let self, let f = l.fine else { return false }
            return Self.preso(fine: f, ora: Date().timeIntervalSince1970, davanti: self.davanti, aperta: l.sessione == self.desktop.corrente, saputo: self.desktop.letto, mani: Ritorno.fermoDa)
        }
        Cartello.compatta = { [weak self] in self?.compatta($0, comando: $1) }
        Avvisi.apri = { [weak self] in self?.apriChat($0) }
        desktop.osserva()
        osservaDavanti()
        custode.ascoltaRete()
        Avvisi.prepara()
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { riaccendiCompagne() }
        ascoltaProve()
        pulisciVecchi()
        aggiorna()
        // .common: continuano a girare anche mentre un menu è aperto
        // Impatto minimo: giro ogni mezzo secondo solo se c'è qualcosa in corso; se è tutto fermo ogni 3 s,
        // a schermo spento ogni 5 s e senza disegnare. Un segnale di Claude (file cambiato) sveglia subito.
        programma()
        let nc = NSWorkspace.shared.notificationCenter
        for (n, spento) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false),
                            (NSWorkspace.sessionDidResignActiveNotification, true), (NSWorkspace.sessionDidBecomeActiveNotification, false)] {
            nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                self?.schermoSpento = spento; self?.sveglia = true
            }
        }
        let t2 = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            self?.pulisciVecchi(); self?.barraLavori?.pulisciVecchi()
        }
        RunLoop.main.add(t2, forMode: .common)
    }

    func applicationWillTerminate(_ n: Notification) { Pausa.io.liberaTutto() }
    var chiusura: DispatchSourceSignal?
    var pauseRiprese: [String: Double] {      // "pausa" scritte in chat e poi riprese dal menu
        get { pref.dictionary(forKey: "pauseRiprese") as? [String: Double] ?? [:] }
        set { pref.set(newValue.filter { $0.value > Date().timeIntervalSince1970 - 86400 }, forKey: "pauseRiprese") }
    }
    func detta(_ chat: String) -> Double? { letti[cartellaSessioni.appendingPathComponent(chat + ".json").path]?.o["pausa_detta"] as? Double }
    var timerPausa: Timer?      // esiste solo mentre lampeggia la pausa
    var fasePausa: Bool { Int(Date().timeIntervalSince1970 / 0.6) % 2 == 0 }
    @objc func mettiInPausa(_ v: NSMenuItem) { if let id = v.representedObject as? String { pausa(id) } }
    @objc func riprendiPausa(_ v: NSMenuItem) { 
        guard let id = v.representedObject as? String else { return }
        if detta(id) != nil { pauseRiprese[id] = Date().timeIntervalSince1970; apriChat(id) }      // Claude aveva già risposto: per farlo ripartire serve un tuo messaggio
        finePausa(id)
    }
    func pausa(_ chat: String) {
        let op = barraLavori?.lavori.values.filter { $0.attivo && !$0.guardia && $0.sessione == chat }.map { (id: $0.id, titolo: $0.titolo, uscita: $0.uscita, finalCut: $0.diFinalCut || $0.fuoriBarra) } ?? []
        Pausa.io.metti(chat, op) { [weak self] in self?.chiaveIcona = ""; self?.aggiorna() }
        chiaveIcona = ""; aggiorna()
    }
    func finePausa(_ chat: String) { barraLavori?.scongelate(Pausa.io.togli(chat)); chiaveIcona = ""; aggiorna() }
    /// La pausa finisce da sola con Stop, con un tuo messaggio, chiudendo Claude, o se non c'è più niente da trattenere.
    func guardaPause() {
        for s in elenco where s.stato == .pausa && Pausa.io.attive[s.id] == nil && detta(s.id) != nil { let id = s.id; DispatchQueue.main.async { if Pausa.io.attive[id] == nil, self.detta(id) != nil { self.pausa(id) } } }
        for (c, u) in Pausa.io.attive {
            let o = letti[cartellaSessioni.appendingPathComponent(c + ".json").path]?.o, ferma = o?["base"] as? String != "lavorando" && (o?["pausa_detta"] == nil || pauseRiprese[c] != nil && detta(c)! <= pauseRiprese[c]!) && u.ferme.isEmpty && Date().timeIntervalSince1970 - u.dal > 5
            if !claudeAperto() || ferma || !FileManager.default.fileExists(atPath: cartellaSessioni.appendingPathComponent(c + ".json").path) || !FileManager.default.fileExists(atPath: Pausa.io.segno(c).path) { barraLavori?.scongelate(Pausa.io.togli(c)) }
        }
    }

    func claudeAperto() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: idClaude).isEmpty
    }

    func leggi() -> [Sessione] {
        let ora = Date().timeIntervalSince1970
        let aperto = claudeAperto()
        let v = visti
        var out: [Sessione] = []
        for f in fileJson(cartellaSessioni) {
            let mod = modificato(f.path)
            let o: [String: Any]
            if let l = letti[f.path], l.mod == mod { o = l.o }
            else {
                guard let d = try? Data(contentsOf: f), let x = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { continue }
                o = x; letti[f.path] = (mod, x)
            }
            let id = f.deletingPathExtension().lastPathComponent
            let ts = o["ts"] as? Double ?? 0
            let eta = ora - ts
            if eta > oreElenco * 3600 { continue }
            let base = o["base"] as? String ?? "fermo"
            let attesa = o["attesa"] as? String ?? ""
            let motivo = o["motivo"] as? String ?? ""
            var titolo = o["titolo"] as? String ?? ""
            if titolo.isEmpty { titolo = URL(fileURLWithPath: o["cwd"] as? String ?? "Sessione").lastPathComponent }
            var stato: Stato
            var dettaglio: String
            if !aperto {
                stato = .fermo; dettaglio = "Claude è chiuso"
            } else if eta > oreScadenza * 3600 {
                stato = .fermo; dettaglio = "nessun segnale da ore"
            } else if attesa == "rosso" {
                stato = .rosso; dettaglio = motivo.isEmpty ? "mi serve il Mac" : motivo
            } else if attesa == "giallo" {
                stato = .giallo; dettaglio = motivo.isEmpty ? "mi serve un'autorizzazione" : motivo
            } else if consumi.esauriti && eta < 5 * 3600
                        && (o["stop_crediti"] as? Bool == true || (base == "lavorando" && eta > 60) || (base == "fermo" && motivo.contains("errore"))) {
                stato = .crediti; dettaglio = "fermo: crediti finiti, ripartono " + consumi.quandoRipartono
            } else if o["stop_crediti"] as? Bool == true {
                stato = .fermo; dettaglio = "si era fermato per i crediti: ora puoi farlo ripartire"
            } else if base == "lavorando" {
                if eta > minutiBlocco * 60 { stato = .fermo; dettaglio = "nessun segnale da \(Int(eta / 60)) min: forse bloccato" }
                else { stato = .lavorando; dettaglio = "sto lavorando" }
            } else if base == "finito" {
                if let t = v[id], t >= ts { stato = .fermo; dettaglio = "ha finito (già visto)" }
                else { stato = .finito; dettaglio = "ho finito, tocca a te" }
            } else if base == "fermo", motivo.contains("errore"), (v[id] ?? 0) < ts {
                stato = .errore; dettaglio = motivo      // resta acceso finché non apri la chat o Claude non riparte
            } else {
                stato = .fermo; dettaglio = motivo.isEmpty ? "fermo" : motivo
            }
            // blu: la chat ha risposto, ma una sua operazione gira ancora (le guardie non contano). Resta blu 6 secondi dopo la fine,
            // perché di solito Claude riparte subito: così non c'è un lampo di verde in mezzo
            var muta = false
            if aperto, stato == .finito || stato == .fermo, base != "lavorando", o["stop_crediti"] as? Bool != true,
               let op = barraLavori?.lavori.values.filter({ $0.sessione == id && !$0.guardia && ($0.attivo || ora - ($0.fine ?? 0) < 6) }), !op.isEmpty {
                muta = stato == .fermo
                stato = .operazione
                dettaglio = "puoi scrivermi; in corso: " + op.map { $0.titolo }.joined(separator: ", ")
            }
            if aperto, attesa.isEmpty, let p = Pausa.io.attive[id], base == "lavorando" || !p.ferme.isEmpty { stato = .pausa; muta = false; dettaglio = "in pausa da te" }
            // "pausa" scritto in chat: vale quando Claude ha finito di rispondere, fino al tuo prossimo messaggio
            else if aperto, attesa.isEmpty, base != "lavorando", o["stop_crediti"] as? Bool != true, let d = o["pausa_detta"] as? Double, ora - d < 12 * 3600, d > (pauseRiprese[id] ?? 0) { stato = .pausa; muta = false; dettaglio = "in pausa da te" }
            out.append(Sessione(id: id, stato: stato, titolo: titolo, dettaglio: dettaglio, ts: ts, transcript: o["transcript"] as? String ?? "", promptTs: o["prompt_ts"] as? Double ?? 0,
                                passi: (o["passi"] as? [[String: Any]] ?? []).map {
                                    Passo(testo: $0["testo"] as? String ?? "", stato: $0["stato"] as? String ?? "",
                                          dal: $0["dal"] as? Double, fatto: $0["fatto"] as? Double) },
                                inizioTurno: o["inizio_turno"] as? Double ?? 0,
                                mouse: o["mouse"] as? Double ?? 0, mouseApp: o["mouse_app"] as? String ?? "", muta: muta))
        }
        return out.sorted { $0.stato != $1.stato ? $0.stato > $1.stato : $0.ts > $1.ts }
    }

    @objc func apriRitorno() {
        guard let u = ritorno.ultima else { return }
        let pronte = elenco.filter { $0.stato == .finito && $0.ts >= u.da && $0.ts <= u.a }.map { desktop.titoli[$0.id] ?? $0.titolo }
        FinestraRitorno.io.apri = { [weak self] in self?.apriChat($0) }
        FinestraRitorno.io.mostra(Storico.io.fatte.filter { $0.fine >= u.da && $0.fine <= u.a }, chat: pronte, titolo: "Mentre non c'eri",
                                  sopra: "Quello che è successo \(tra(u.da, u.a)).")
    }
    @objc func fermaERiprendi(_ v: NSMenuItem) { if let id = v.representedObject as? String { barraLavori?.riprendi(id) } }
    @objc func cambiaGuardiaAuto() { pref.set(!pref.bool(forKey: "guardiaAuto"), forKey: "guardiaAuto"); barraLavori?.ultimoGiro = 0; barraLavori?.sorveglia(); chiaveIcona = ""; aggiorna() }
    @objc func cambiaTelefono() { pref.set(!pref.bool(forKey: "telefono"), forKey: "telefono"); if pref.bool(forKey: "telefono") { Telefono.manda("Avvisi sull'iPhone accesi", "Li ricevi quando non sei al Mac.", subito: true) } }
    @objc func apriICloud() { if let u = URL(string: "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings") { NSWorkspace.shared.open(u) } }
    @objc func apriDisco(_ v: NSMenuItem) {
        guard let n = v.representedObject as? String, let d = Salute.io.dischi[n] else { return }
        FinestraRitorno.io.mostraDisco(n, d, collegato: volumi().contains { $0.nome == n })
    }
    @objc func apriFatta(_ v: NSMenuItem) {
        guard let f = Storico.io.fatte.first(where: { $0.id == v.representedObject as? String }) else { return }
        FinestraRitorno.io.apri = { [weak self] in self?.apriChat($0) }
        FinestraRitorno.io.mostra([f], titolo: "Storico", sopra: "")
    }
    @objc func nientedafare() {}      // riga solo da leggere, ma a colore pieno
    let custode = Custode()
    var custodeAlle = 0.0, spazioAlle = 0.0
    var ritorno = Ritorno()
    let spazio = Spazio()
    /// Ogni 5 secondi: Mac sveglio, batteria e Internet.
    let sentinella = Sentinella(); var saluteAlle = 0.0
    // Stop a fine sessione: resta segnato se il Semaforo si riavvia, ma non oltre un giorno
    lazy var riposo: Riposo = { let v = pref.stringArray(forKey: "stopDopo") ?? []; return v.count == 2 && Date().timeIntervalSince1970 - (Double(v[1]) ?? 0) < 86400 ? Riposo(sid: v[0]) : Riposo() }()
    /// La sessione a cui si può legare lo stop: quella aperta se è viva, altrimenti l'unica o la prima che lavora.
    var perLoStop: Sessione? {
        let v = elenco.filter { [.lavorando, .operazione, .giallo, .rosso].contains($0.stato) }
        return v.first { $0.id == riposo.sid } ?? v.first { $0.id == desktop.corrente } ?? v.first { $0.stato == .lavorando } ?? v.first
    }
    func segnaStop(_ id: String?) {
        riposo = Riposo(sid: id ?? ""); if let id { pref.set([id, String(Date().timeIntervalSince1970)], forKey: "stopDopo") } else { pref.removeObject(forKey: "stopDopo"); Cartello.togli("Stop tra un minuto") }
        riquadriVisti.scritto = 0; perIRiquadri()
    }
    @objc func cambiaStop(_ v: NSMenuItem) { segnaStop(riposo.sid.isEmpty ? v.representedObject as? String : nil) }
    func guardaStop(_ ora: Double, op: [Lavoro]) {
        guard !riposo.sid.isEmpty else { return }
        let s = elenco.first { $0.id == riposo.sid }?.stato ?? .fermo, nome = desktop.titoli[riposo.sid] ?? "la sessione"
        // un'altra chat al lavoro, un'operazione, un export o una copia: lo stop li fermerebbe, quindi si aspetta anche loro
        let altro = !op.isEmpty || desktop.scrive || elenco.contains { $0.id != riposo.sid && $0.stato == .lavorando }
        switch riposo.giro(finita: [.finito, .errore, .fermo].contains(s), altro: altro, ora: ora) {
        case .niente: break
        case .avvisa: Avvisi.mostra("Stop tra un minuto", "Ho finito “" + nome + "”: metto il Mac in stop.", annulla: { [weak self] in self?.segnaStop(nil) })
        case .annulla: Cartello.togli("Stop tra un minuto")
        case .lascia: segnaStop(nil)
        case .dormi: segnaStop(nil)      // prima si azzera: al risveglio non deve ripartire
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset"); p.arguments = ["sleepnow"]; try? p.run()
        }
    }
    func sorvegliaMac() {
        let ora = Date().timeIntervalSince1970
        guard ora - custodeAlle >= 5 else { return }
        custodeAlle = ora
        let op = barraLavori?.attivi ?? [], chat = elenco.contains { $0.stato == .lavorando }
        custode.tieniSveglio((chat || !op.isEmpty) && !aBatteria)
        custode.batteria(op) { barraLavori?.avvisa($0, $1) }
        guardaStop(ora, op: op)
        custode.controllaRete(alLavoro: chat) { barraLavori?.avvisa($0, $1) }
        ritorno.guarda(fermoDa: Ritorno.fermoDa, ora: ora)
        if let l = barraLavori?.lavori.values { Storico.io.registra(Array(l)) }
        if ora - saluteAlle >= 300 { saluteAlle = ora; Salute.io.guarda() }
        if ora - spazioAlle >= 30 { spazioAlle = ora; spazio.guarda(op, alLavoro: chat || !op.isEmpty) { [weak self] in self?.barraLavori?.avvisa($0, $1) }
            sentinella.guarda(op.map { ($0.titolo, $0.sessione) } + elenco.filter { $0.stato == .lavorando }.map { (desktop.titoli[$0.id] ?? $0.titolo, $0.id) }) { [weak self] in self?.barraLavori?.avvisa($0, $1, chat: $2) } }
    }

    let desktop = DesktopClaude()
    var animaVeloce = false

    /// Accende il Remote Control, una chat alla volta. Claude chiede una conferma, e quella la premi tu:
    /// qui si apre la chat, si fa comparire la richiesta con Claude davanti e si aspetta (al massimo un minuto) prima di passare alla prossima.
    var rcInCorso: Bool { get { rcFino > Date() } set { rcFino = newValue ? Date() + 75 : .distantPast } }
    func accendiRC(_ chat: [String], tornaA: String) {
        guard let t = chat.first else { rcInCorso = false; if !tornaA.isEmpty { passiInterruttore(["premi:AXLink:" + tornaA]) { _ in } }; return }
        let resto = Array(chat.dropFirst())
        if desktop.remoto.contains(t) { accendiRC(resto, tornaA: tornaA); return }
        let prima = desktop.acceso[t]; rcInCorso = true
        let aperta = desktop.titoli[desktop.corrente] == t      // se la chat è già davanti non serve aprirla né aspettare
        passiInterruttore((aperta ? [] : ["premi:AXLink:" + t, "attendi:2.5"]) + ["premi:AXCheckBox:Remote Control"]) { r in
            guard r.contains("premuto: Remote Control") else {
                self.rcInCorso = false; let a = NSAlert()
                if r.contains("permesso") { a.messageText = "Serve il permesso Accessibilità"; a.informativeText = "Accendilo per \"Semaforo Interruttore\" in Impostazioni di Sistema → Privacy e sicurezza → Accessibilità." }
                else { a.messageText = "Non sono riuscito ad accendere il Remote Control"; a.informativeText = t + "\n\n" + r }
                NSApp.activate(ignoringOtherApps: true); a.runModal(); return
            }
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.anthropic.claudefordesktop").first?.activate()
            func aspetta(_ n: Int) {
                self.desktop.ultimo = 0; self.desktop.aggiorna()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    if let o = self.desktop.acceso[t], o.si, prima?.si != true || o.quando > (prima?.quando ?? 0) {
                        if let f = self.desktop.percorso[t] { self.desktop.spenti[f] = nil }
                        self.desktop.ultimo = 0; self.accendiRC(resto, tornaA: tornaA)
                    } else if n < 60 { aspetta(n + 1) } else { self.rcInCorso = false }      // annullato o ignorato: mi fermo qui, senza insistere
                }
            }
            aspetta(0)
        }
    }
    func passiInterruttore(_ passi: [String], _ poi: @escaping (String) -> Void) {
        let esito = NSTemporaryDirectory() + "interruttore-esito.txt"; try? FileManager.default.removeItem(atPath: esito)
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-n", "-W", NSHomeDirectory() + "/Applications/Semaforo Interruttore.app", "--args", "--passi", esito] + passi
        p.terminationHandler = { _ in let r = (try? String(contentsOfFile: esito, encoding: .utf8)) ?? "nessuna risposta"; DispatchQueue.main.async { poi(r) } }
        try? p.run()
    }

    /// Spegne il Remote Control di una chat: l'app "Semaforo Interruttore" (che ha il permesso Accessibilità)
    /// apre quella chat in Claude, spegne l'interruttore e torna alla chat di prima.
    func remoteControl(_ chat: [String], accendi: Bool) {
        guard !chat.isEmpty else { return }
        if accendi { guard !rcInCorso else { return }; rcInCorso = true; accendiRC(chat, tornaA: chat.count > 1 ? desktop.titoli[desktop.corrente] ?? "" : ""); return }
        let prima = desktop.titoli[desktop.corrente] ?? ""
        let esito = NSTemporaryDirectory() + "interruttore-esito.txt"
        try? FileManager.default.removeItem(atPath: esito)
        var passi: [String] = []
        for t in chat { passi += ["premi:AXLink:" + t, "attendi:2.5", (accendi ? "premi" : "spegni") + ":AXCheckBox:Remote Control"] }
        if !prima.isEmpty && chat != [prima] { passi += ["attendi:0.5", "premi:AXLink:" + prima] }
        let file = desktop.fileDi
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-n", "-W", NSHomeDirectory() + "/Applications/Semaforo Interruttore.app", "--args", "--passi", esito] + passi
        p.terminationHandler = { _ in
            let r = (try? String(contentsOfFile: esito, encoding: .utf8)) ?? "nessuna risposta"
            let righe = r.split(separator: "\n").map(String.init).filter { accendi ? $0 == "premuto: Remote Control" : $0.contains("spento") || $0.contains("premuto, stato") }
            DispatchQueue.main.async {
                var falliti: [String] = []
                for (k, t) in chat.enumerated() {
                    let riga = k < righe.count ? righe[k] : ""
                    if accendi { if riga.isEmpty { falliti.append(t) }; continue }
                    if riga.hasPrefix("spento") || riga.hasPrefix("già spento") || riga.hasPrefix("premuto, stato") {
                        if let f = file[t] { self.desktop.spenti[f.0] = f.1 }   // nascondila finché Claude non riscrive il file
                    } else { falliti.append(t) }
                }
                self.desktop.ultimo = 0
                if falliti.isEmpty { return }
                let a = NSAlert()
                if r.contains("permesso") { a.messageText = "Serve il permesso Accessibilità"; a.informativeText = "Accendilo per \"Semaforo Interruttore\" in Impostazioni di Sistema → Privacy e sicurezza → Accessibilità." }
                else { a.messageText = "Non sono riuscito " + (accendi ? "ad accendere" : "a spegnere") + " il Remote Control"; a.informativeText = falliti.joined(separator: "\n") + "\n\n" + r }
                NSApp.activate(ignoringOtherApps: true); a.runModal()
            }
        }
        try? p.run()
    }

    // Larghezza sempre giusta e subito: nessuno spazio di riserva, o l'icona accanto sembra staccata dalle altre.
    // A scatti di 8 punti, così una cifra in più non sposta tutto; i testi che si alternano tengono già il posto del più lungo.
    func stabile(_ i: NSImage) -> NSImage {
        let larga = ceil(i.size.width / 8) * 8
        // disegnata una volta sola nei pixel dello schermo: macOS altrimenti la ridisegna da capo più volte
        let w = larga, h = i.size.height, k = NSScreen.screens.map { $0.backingScaleFactor }.max() ?? 2
        guard let b = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(w * k), pixelsHigh: Int(h * k), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?.retagging(with: .sRGB) else { return i }
        b.size = NSSize(width: w, height: h)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: b)
        item.button?.effectiveAppearance.performAsCurrentDrawingAppearance { i.draw(in: NSRect(x: w - i.size.width, y: 0, width: i.size.width, height: h)) }
        NSGraphicsContext.restoreGraphicsState()
        let pronta = NSImage(size: b.size); pronta.addRepresentation(b)
        return pronta
    }

    /// "Compatta ora": apre la chat e preme "Comprimi sessione" nel riquadro del contesto di Claude. Se sta lavorando aspetta che finisca.
    /// La richiesta in attesa sta nelle preferenze: un riavvio del semaforo non la perde.
    var daCompattare: (chat: String, comando: String, dal: Double)? {
        get { (pref.array(forKey: "daCompattare")).flatMap { v in v.count == 3 ? (v[0] as? String).flatMap { c in (v[1] as? String).flatMap { k in (v[2] as? Double).map { (c, k, $0) } } } : nil } }
        set { if let n = newValue { pref.set([n.chat, n.comando, n.dal] as [Any], forKey: "daCompattare") } else { pref.removeObject(forKey: "daCompattare") }; attendeCompatta = newValue != nil }
    }
    lazy var attendeCompatta = pref.object(forKey: "daCompattare") != nil      // così a ogni giro non si rileggono le preferenze
    /// Che cosa è successo a ogni richiesta: ~/.claude/semaforo/compatta.log (ultime 60 righe).
    func segnaCompatta(_ t: String) {
        let f = cartellaSessioni.deletingLastPathComponent().appendingPathComponent("compatta.log"), d = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate, .withTime, .withColonSeparatorInTime, .withSpaceBetweenDateAndTime])
        let v = ((try? String(contentsOf: f, encoding: .utf8)) ?? "").split(separator: "\n").suffix(59).map(String.init) + [d + "  " + t.replacingOccurrences(of: "\n", with: " · ")]
        try? (v.joined(separator: "\n") + "\n").write(to: f, atomically: true, encoding: .utf8)
    }
    func compatta(_ chat: String?, comando: String) {
        guard let id = chat ?? (desktop.corrente.isEmpty ? nil : desktop.corrente) else {
            segnaCompatta("premuto, ma non so quale chat è aperta"); Cartello.mostra("Non so quale chat compattare", "Apri la chat in Claude e riprova.", chat: nil, lavoro: nil); return
        }
        let lavora = elenco.contains { $0.id == id && [.lavorando, .giallo, .rosso].contains($0.stato) }
        segnaCompatta("premuto per \(id.prefix(8)), " + (lavora ? "Claude lavora: aspetto" : "parto subito"))
        daCompattare = (id, comando, Date().timeIntervalSince1970)
        if lavora { Cartello.mostra("Compattazione in attesa", "Parte da sola appena Claude finisce di rispondere.", chat: id, lavoro: nil) } else { compattaSePronta() }
    }
    func compattaSePronta() {
        guard attendeCompatta, let d = daCompattare else { return }
        if Date().timeIntervalSince1970 - d.dal > 7200 { daCompattare = nil; segnaCompatta("scaduta dopo 2 ore"); return }
        // si è già compattata da sola mentre aspettava: non serve rifarlo
        if let q = letti[cartellaSessioni.appendingPathComponent(d.chat + ".json").path]?.o["compattata"] as? Double, q >= d.dal { daCompattare = nil; segnaCompatta("già compattata da Claude: annullo"); return }
        guard !elenco.contains(where: { $0.id == d.chat && [.lavorando, .giallo, .rosso].contains($0.stato) }) else { return }
        guard desktop.letto > 0 else { return }      // appena riavviato: non sa ancora quali chat ci sono
        daCompattare = nil
        Cartello.mostra("Compatto la chat…", "Apro la chat e premo \"Comprimi sessione\" in Claude.", chat: d.chat, lavoro: nil)
        lanciaCompatta(d.chat, d.comando)
    }
    /// finta = fa tutto tranne l'ultimo tasto (per le prove).
    func lanciaCompatta(_ chat: String, _ comando: String, finta: Bool = false, tentativo: Int = 1) {
        func aMano(_ perche: String) {
            segnaCompatta("non riuscita: " + perche); if finta { return }
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(comando, forType: .string)
            Cartello.mostra("Comando copiato", "Non sono riuscito a premere il tasto. Nella chat premi ⌘V e poi Invio.", chat: chat, lavoro: nil)
        }
        if desktop.corrente != chat { apriChat(chat) }
        // si preme solo quando la chat aperta è davvero quella giusta, mai su un'altra
        func quandoAperta(_ resta: Int) {
            guard desktop.corrente == chat else {
                if resta == 0 { aMano("la chat non si è aperta") } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { quandoAperta(resta - 1) } }; return
            }
            let esito = NSTemporaryDirectory() + "compatta-esito.txt"; try? FileManager.default.removeItem(atPath: esito)
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-g", "-n", "-W", NSHomeDirectory() + "/Applications/Semaforo Interruttore.app", "--args", "--passi", esito,
                           "premi:AXPopUpButton:Contesto ", "attendi:0.8"] + (finta ? [] : ["premi:AXButton:Comprimi sessione"])
            p.terminationHandler = { _ in DispatchQueue.main.async {
                let r = (try? String(contentsOfFile: esito, encoding: .utf8)) ?? "nessun esito"
                self.segnaCompatta("tentativo \(tentativo)\(finta ? " (prova)" : ""): " + r)
                if r.contains("premuto: Comprimi") { Cartello.mostra("Compattazione avviata", "Claude sta riassumendo la chat, poi rilegge il punto salvato.", chat: chat, lavoro: nil); return }
                if finta { return }
                // se il riquadro era già aperto, il primo clic lo ha chiuso: al secondo giro si riapre
                if tentativo == 1 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.lanciaCompatta(chat, comando, tentativo: 2) } } else { aMano(r) }
            } }
            do { try p.run() } catch { aMano("aiutante non partito") }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { quandoAperta(16) }
    }

    /// Cambia l'impegno della chat aperta: "Semaforo Interruttore" apre il pannello del modello in Claude e sceglie il livello.
    var impegnoInCorso = false
    @objc func cambiaImpegnoAuto() {
        if FileManager.default.fileExists(atPath: segnoImpegnoAuto.path) { try? FileManager.default.removeItem(at: segnoImpegnoAuto) }
        else { try? Data().write(to: segnoImpegnoAuto) }
    }
    var ultraDette: Set<String>?
    /// Una notifica quando per una richiesta conviene un altro impegno (una per livello e per chat ogni 3 ore) o quando l'ha cambiato l'automatico.
    func controllaImpegno() {
        let ora = Date().timeIntervalSince1970
        if desktop.letto > 0, desktop.ultra != ultraDette ?? Set(pref.stringArray(forKey: "ultraDette") ?? []) {      // una volta per ogni accensione
            for id in desktop.ultra.subtracting(ultraDette ?? Set(pref.stringArray(forKey: "ultraDette") ?? [])) {
                Avvisi.mostra("Ultracode acceso", "\(desktop.titoli[id] ?? "Una chat"): Claude può usare tanti aiutanti insieme e i crediti finiscono molto prima.", chat: id)
            }
            ultraDette = desktop.ultra; pref.set(Array(desktop.ultra), forKey: "ultraDette")
        }
        for s in elenco {
            guard let o = letti[cartellaSessioni.appendingPathComponent(s.id + ".json").path]?.o else { continue }
            guard ora - max(o["imp_ts"] as? Double ?? 0, o["imp_auto_ts"] as? Double ?? 0) < 90 else { continue }      // quasi sempre si ferma qui
            let nome = desktop.titoli[s.id] ?? s.titolo, dette = pref.dictionary(forKey: "impegnoAvvisato") as? [String: Double] ?? [:]
            func segna(_ k: String) { var n = dette.filter { ora - $0.value < 86400 }; n[k] = ora; pref.set(n, forKey: "impegnoAvvisato") }
            if let t = o["imp_auto_ts"] as? Double, ora - t < 60, let l = livelliImpegno.first(where: { $0.id == o["imp_auto"] as? String }), dette[s.id + "|auto"] ?? 0 < t {
                segna(s.id + "|auto"); Avvisi.mostra("Impegno automatico: " + l.nome, "\(nome). \(o["imp_perche"] as? String ?? "")", chat: s.id, muto: true); continue
            }
            // 4 secondi di attesa: se lo sta cambiando l'automatico, il consiglio non serve
            guard pref.bool(forKey: "avvisoImpegno"), let t = o["imp_ts"] as? Double, ora - t > 4, ora - t < 90, o["imp_mano"] == nil, o["imp_chiesto"] == nil,
                  let c = consiglioImpegno(o, adesso: desktop.impegno[s.id] ?? ""), ora - (dette[s.id + "|" + c.livello] ?? 0) > 3 * 3600 else { continue }
            segna(s.id + "|" + c.livello)
            Avvisi.mostra("Impegno consigliato: " + c.nome, "\(nome). \(c.perche)", chat: s.id, muto: true)
        }
    }
    @objc func cambiaAvvisoImpegno() { pref.set(!pref.bool(forKey: "avvisoImpegno"), forKey: "avvisoImpegno") }
    @objc func cambiaImpegno(_ s: NSMenuItem) { if let id = s.representedObject as? String { impostaImpegno(id) } }
    func impostaImpegno(_ id: String, riprova: Bool = true) {
        guard !impegnoInCorso, id != desktop.impegnoCorrente, let l = livelliImpegno.first(where: { $0.id == id }) else { return }
        impegnoInCorso = true
        let chat = desktop.corrente, esito = NSTemporaryDirectory() + "impegno-esito.txt"
        try? FileManager.default.removeItem(atPath: esito)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        // se "Impegno" non c'è l'interruttore si ferma lì: il livello si preme solo col pannello aperto
        p.arguments = ["-g", "-n", "-W", NSHomeDirectory() + "/Applications/Semaforo Interruttore.app", "--args", "--passi", esito,
                       "premi:AXPopUpButton:Modello:", "attendi:0.5", "premi:AXMenuItem:Impegno", "attendi:0.8", "premi:AXMenuItem:" + l.nome]
        p.terminationHandler = { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                self.impegnoInCorso = false
                if self.desktop.impegno[chat] == id { return }
                // a volte il pannello di Claude si apre in ritardo: un secondo tentativo, solo se la chat è ancora quella
                if riprova, self.desktop.corrente == chat, (try? String(contentsOfFile: esito, encoding: .utf8))?.contains("non trovato") == true { self.impostaImpegno(id, riprova: false); return }
                self.desktop.ultimo = 0
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    if self.desktop.impegno[chat] == id { return }
                    let r = (try? String(contentsOfFile: esito, encoding: .utf8)) ?? "nessuna risposta"
                    self.barraLavori?.avvisa("Impegno non cambiato", r.contains("permesso") ? "Serve il permesso Accessibilità per Semaforo Interruttore."
                        : "Guarda in Claude: forse ti chiede una conferma, o la chat non è aperta.")
                }
            }
        }
        do { try p.run() } catch { impegnoInCorso = false }
    }

    /// Solo per le prove (defaults write com.semaforo.semaforo-claude prove -bool true): gli stessi comandi del menu, da fuori.
    func ascoltaProve() {
        ascoltaRiquadri()
        guard pref.bool(forKey: "prove") else { return }
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.semaforo.semaforo.prova"), object: nil, queue: .main) { n in
            let p = (n.object as? String ?? "").split(separator: "=", maxSplits: 1).map(String.init)
            guard p.count == 2 else { return }
            switch p[0] {
            case "metti": self.barraLavori?.metti([p[1]])
            case "interrompi": self.barraLavori?.interrompi([p[1]])
            case "avviso": Avvisi.mostra(p[1], "Avviso di prova")
            case "ritorno": let o = Date().timeIntervalSince1970; self.ritorno.ultima = (o - (Double(p[1]) ?? 0), o)
            case "rete": self.custode.reteCambiata(p[1] == "si")
            case "apri": self.apriChat(p[1])
            case "consegnati": UNUserNotificationCenter.current().getDeliveredNotifications { v in
                let t = v.map { n in "\(n.date) | \(n.request.content.title) | allegati \(n.request.content.attachments.map { "\($0.type) \($0.url.path) \(FileManager.default.fileExists(atPath: $0.url.path))" }) | \(n.request.content.categoryIdentifier)" }.joined(separator: "\n")
                try? t.write(toFile: p[1], atomically: true, encoding: .utf8) }
            case "creaSkill": self.creaSkill()
            case "pausa": self.pausa(p[1])
            case "riprendi": self.finePausa(p[1])
            case "usaSkill": let v = NSMenuItem(); v.representedObject = p[1]; self.usaSkill(v)
            case "compatta": self.compatta(p[1], comando: "/compact")
            case "compattaFinta": self.lanciaCompatta(p[1], "/compact", finta: true)
            case "avvisoLavoro": Avvisi.mostra(p[1], "Avviso di prova", lavoro: "prova")
            case "riprendi": self.barraLavori?.riprendi(p[1])
            case "telefono": Telefono.manda(p[1], "Avviso di prova", subito: true)
            case "stato": try? (self.barraLavori?.seguiti.map { "\($0.key) dal \(Int(Date().timeIntervalSince1970 - $0.value.dal)) vivo \(Int(Date().timeIntervalSince1970 - $0.value.vivoAl)) attende \($0.value.vita?.attende ?? false) pid \($0.value.vita?.cpu.count ?? -1) tratti \($0.value.andatura.tratti.count) ferme \(self.barraLavori?.ferme[$0.key] ?? "-")" } ?? []).joined(separator: "\n").write(toFile: p[1], atomically: true, encoding: .utf8)
            case "disco": let v = NSMenuItem(); v.representedObject = p[1]; self.apriDisco(v)
            case "storico": let v = NSMenuItem(); v.representedObject = p[1]; self.apriFatta(v)
            case "assenza": self.ritorno.ultima = (Date().timeIntervalSince1970 - (Double(p[1]) ?? 0), Date().timeIntervalSince1970); self.apriRitorno()
            case "impegno": self.impostaImpegno(p[1])
            case "finestrapulizia":      // foto della finestra vera, o pulizia di una sola sessione di prova
                let f = FinestraPulizia.io
                if p[1] == "apri" { self.pulisci() } else if p[1] == "vuoto" { self.desktop.segna([]) } else if p[1] == "chiudi" { f.finestra?.close() }
                else if p[1].hasPrefix("tocca:") { let c = String(p[1].dropFirst(6)); if let x = f.sessioni?.first(where: { $0.percorsi.contains { $0.contains(c) } }) { let v = NSView(), g = NSClickGestureRecognizer(); v.identifier = .init(x.id); v.addGestureRecognizer(g); f.toccata(g) } }
                else if p[1] == "primo", let x = f.voci?.first { f.scelte = [x.percorso]; f.ridisegna(); if let b = f.tastoScelti { f.premuto(b) }; if let b = f.tastoScelti { f.premuto(b) } }
                else if p[1] == "rimetti" { f.rimettiAPosto() }
                else if p[1].hasPrefix("solo:") { let c = String(p[1].dropFirst(5)); f.pulisci(f.pulibili.filter { $0.percorsi.count == 1 && $0.percorsi[0].contains(c) }) }
                else if let v = f.finestra?.contentView, let b = v.bitmapImageRepForCachingDisplay(in: v.bounds) { v.cacheDisplay(in: v.bounds, to: b); try? b.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: p[1])) }
            case "menu":
                let m = NSMenu(); self.menuNeedsUpdate(m); var t: [String] = []
                for v in m.items { t.append(v.isSeparatorItem ? "---" : (v.attributedTitle?.string ?? v.title)); for k in v.submenu?.items ?? [] { t.append("        > " + (k.state == .on ? "✓ " : "  ") + k.title) } }
                try? t.joined(separator: "\n").write(toFile: p[1], atomically: true, encoding: .utf8)
            case "tendina": self.apriChiudi()
            case "premi":      // clic finto su una voce della tendina (inizio del titolo): prova che resti aperta
                for f in self.tendina.livelli.reversed() { if let r = f.righe.compactMap({ $0 as? RigaVoce }).first(where: { Tendina.nome($0.voce).hasPrefix(p[1]) }) {
                    let q = r.convert(NSPoint(x: r.bounds.midX, y: r.bounds.midY), to: nil)
                    for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { if let e = NSEvent.mouseEvent(with: t, location: q, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: f.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { f.sendEvent(e) } }
                    break
                } }
            case "foto":
                for f in self.tendina.livelli {
                    guard let v = f.contentView, let b = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                    v.cacheDisplay(in: v.bounds, to: b); try? b.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: p[1] + "-\(f.livello).png"))
                }
                try? self.tendina.livelli.map { "\($0.frame) visibile \($0.isVisible) voci \($0.righe.count) scelta \($0.scelta)" }.joined(separator: "\n").write(toFile: p[1] + ".txt", atomically: true, encoding: .utf8)
            default: break
            }
        }
    }

    /// Contesto quasi finito: il ricevitore ha chiesto a Claude di salvare il punto. Un avviso quando lo chiede e uno quando il file c'è.
    func controllaPunti() {
        for s in elenco {
            let f = cartellaSessioni.appendingPathComponent(s.id + ".json").path
            guard let o = letti[f]?.o, let chiesto = o["punto_chiesto"] as? Double, let punto = o["punto_file"] as? String else { continue }
            let fatti = pref.dictionary(forKey: "puntiAvvisati") as? [String: [Double]] ?? [:], mio = fatti[s.id] ?? [0, 0]
            func segna(_ v: [Double]) { var n = fatti.filter { Date().timeIntervalSince1970 - $0.value[0] < 7 * 86400 }; n[s.id] = v; pref.set(n, forKey: "puntiAvvisati") }
            let nome = desktop.titoli[s.id] ?? s.titolo
            if mio[0] != chiesto {
                segna([chiesto, 0]); Avvisi.mostra("Contesto quasi finito", "\(nome): resta circa il \(Int((o["ctx_resta"] as? Double ?? 0).rounded()))%. Claude sta salvando il punto.", chat: s.id)
            } else if mio[1] == 0, modificato(punto) >= chiesto {
                segna([chiesto, 1])
                Avvisi.mostra("Punto salvato", "\(nome): tra poco Claude compatta da solo. Per farlo subito premi qui sotto.", chat: s.id,
                              copia: "/compact Conserva tutto quello che serve per continuare. Il punto completo è in \(punto)")
            }
        }
    }

    func aggiorna() {
        passo = Int(Date().timeIntervalSince1970 * (aBatteria ? 1 : 2))      // legato all'orologio: le alternanze durano uguale anche se giro meno spesso
        desktop.aggiorna(); desktop.misuraTemporanei()
        if !schermoSpento { guardaDavanti() }      // rimpicciolire Claude non manda nessun segnale
        uscito()
        guardaPause()
        elenco = leggi()
        suonaSeServe()
        if !schermoSpento {
            segnaVisti()
            // file mandati a Claude da una chat: li segna il ricevitore
            for s in elenco { if let o = letti[cartellaSessioni.appendingPathComponent(s.id + ".json").path]?.o, let t = o["su"] as? Double {
                trasferimenti.daChat(nome: o["su_nome"] as? String ?? "un file", byte: o["su_byte"] as? Double ?? 0, iniziato: t, finito: o["su_finito"] as? Bool ?? true, alLavoro: s.stato == .lavorando || s.stato == .operazione, conSuono: true)
            } }
            if trasferimenti.suona == nil { trasferimenti.suona = { [weak self] in
                let ora = Date().timeIntervalSince1970
                guard let self, self.pref.bool(forKey: "suono"), ora - self.suonoFile > 4, !inSilenzio() else { return }
                self.suonoFile = ora; self.squillo = NSSound(named: "Hero"); self.squilloOk = self.squillo?.play() ?? false      // file arrivato
            } }
            trasferimenti.pulisci()
            trasferimenti.daLavoro(barraLavori?.lavori.values.filter { $0.scarica }.min { $0.inizio < $1.inizio }.map { ($0.titolo, $0.progresso.frazione) })
            trasferimenti.controlla(app: NSRunningApplication.runningApplications(withBundleIdentifier: idClaude).first?.processIdentifier,
                                    comandi: elenco.contains { $0.stato == .lavorando || $0.stato == .operazione }) { [weak self] in self?.disegna() }
        }
        if !schermoSpento { 
            let ora = Date().timeIntervalSince1970
            // al massimo ogni 2 secondi; se nessun disco scrive da un minuto, ogni 4
            if ora - scritturaVista >= (scrittura.ferma(ora) ? 3.8 : 1.8) {
                scritturaVista = ora
                let male = scrittura.esiti.isEmpty && desktop.scrivono.isEmpty ? [] : Storico.io.fatte.suffix(8).filter { $0.esito != "ok" && ora - $0.fine < 900 }.map { ($0.fine, $0.interrotta) }
                let suoi = barraLavori?.lavori.values.filter { $0.attivo && !$0.guardia } ?? []
                if elenco.contains(where: { $0.stato == .lavorando && ora - $0.mouse < 90 && ["com.apple.finder", "finder"].contains($0.mouseApp.lowercased()) }) { alPostoTuo = ora }
                desktop.scrivono = scrittura.guarda(operazioni: male, alPosto: alPostoTuo, uscite: Dictionary(suoi.map { ($0.id, $0.uscita) }, uniquingKeysWith: { a, _ in a }))
                desktop.esitiDisco = scrittura.esiti.map { ($0.key, $0.value.esito, $0.value.quando) }.sorted { $0.0 < $1.0 }
            }
        }
        desktop.ultraLavora = desktop.ultra.contains(desktop.corrente) && elenco.contains { $0.id == desktop.corrente && $0.stato == .lavorando }
        // la skill in uso: prima quella della chat che guardi, poi le altre che stanno lavorando
        let conSkill = elenco.filter { [.lavorando, .giallo, .rosso].contains($0.stato) }.compactMap { s -> (String, String, Bool)? in
            (letti[cartellaSessioni.appendingPathComponent(s.id + ".json").path]?.o).flatMap { o in (o["skill"] as? String).map { (s.id, $0, o["skill_rotta"] as? Bool ?? false) } } }
        let sk = conSkill.first { $0.0 == desktop.corrente } ?? conSkill.first
        desktop.skill = sk?.1; desktop.skillRotta = sk?.2 ?? false
        let conRicerca = elenco.filter { $0.stato == .lavorando }.compactMap { s -> (String, [Ricerca])? in
            (letti[cartellaSessioni.appendingPathComponent(s.id + ".json").path]?.o).map { (s.id, Ricerca.leggi($0, nomi: desktop.connettori)) } }.filter { !$0.1.isEmpty }
        var cose = (conRicerca.first { $0.0 == desktop.corrente } ?? conRicerca.first)?.1 ?? []
        // un export in background continua anche a chat ferma; e la ricerca puoi farla anche tu dalla finestra
        if !cose.contains(where: { $0.crea }), let l = barraLavori?.lavori.values.first(where: { $0.attivo && !$0.crea.isEmpty }) { cose.append(Ricerca(rete: false, cosa: l.crea, crea: true)) }
        // lo stesso per una trascrizione o un'analisi in background
        for k in ["guarda", "ascolta", "controlla"] where !cose.contains(where: { $0.media == k }) {
            if let c = barraLavori?.lavori.values.first(where: { $0.attivo && $0.media[k] != nil })?.media[k] { cose.insert(Ricerca(rete: false, cosa: c, media: k), at: cose.firstIndex { $0.crea || $0.agisce || k == "guarda" && $0.media == "ascolta" } ?? cose.count) }
        }
        if !cose.contains(where: { $0.indietro }), Date().timeIntervalSince1970 - FinestraRicerca.usata < 4 { cose.insert(Ricerca(rete: false, cosa: "", indietro: true), at: 0) }
        desktop.ricerche = cose
        controllaPunti(); controllaImpegno(); compattaSePronta()
        generale = elenco.first?.stato ?? .fermo
        // il bianco (sto lavorando) vince sul verde di altre chat: il verde torna quando il lavoro finisce
        if generale == .finito || generale == .operazione, elenco.contains(where: { $0.stato == .lavorando }) { generale = .lavorando }
        // la chat che guardi è in pausa: si vede quella, a meno che un'altra non aspetti te
        if generale < .crediti, elenco.contains(where: { $0.id == desktop.corrente && $0.stato == .pausa }) { generale = .pausa }
        barraLavori?.chatAperta = desktop.corrente
        barraLavori?.occupate = Set(elenco.filter { [.lavorando, .giallo, .rosso].contains($0.stato) }.map { $0.id })
        barraLavori?.aggiornaChat(elenco, titoli: desktop.titoli)
        consumi.aggiornaCrediti(attivo: elenco.contains { $0.stato > .pausa && $0.stato != .operazione })
        // sessione corrente = la chat che hai guardato per ultima nell'app Claude (se no: dove hai scritto per ultimo)
        if let c = elenco.first(where: { $0.id == desktop.corrente }) ?? elenco.max(by: { ($0.promptTs, $0.ts) < ($1.promptTs, $1.ts) }) {
            consumi.aggiornaContesto(sid: c.id, transcript: c.transcript, titolo: desktop.titoli[c.id] ?? c.titolo)
        }
        // freccia arancione: finché Claude usa un'app in sottofondo, e per 90 secondi dopo l'ultima azione
        let col = elenco.filter { $0.stato == .lavorando && Date().timeIntervalSince1970 - $0.mouse < 90 }.max { $0.mouse < $1.mouse }
        desktop.mouse = col.map { s in
            // il nome come lo vedi sul Mac, in italiano
            if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: s.mouseApp),
               let n = NSMetadataItem(url: u)?.value(forAttribute: NSMetadataItemDisplayNameKey) as? String { return n.replacingOccurrences(of: ".app", with: "") }
            guard let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: s.mouseApp) else { return s.mouseApp.contains(".") || s.mouseApp.isEmpty ? "un'app" : s.mouseApp }
            return FileManager.default.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: "")
        }
        cercaTelefono()
        sorvegliaMac()
        qualcosaInCorso = elenco.contains { ![.fermo, .pausa, .finito, .operazione, .errore].contains($0.stato) } || !(barraLavori?.testoBarra ?? "").isEmpty
            || barraLavori?.lavori.values.contains { $0.attivo } == true || barraLavori?.menuAperto == true || consumi.demo != nil
        if !schermoSpento { disegna() } else { regolaAnimazione() }
        perIRiquadri()
        barraLavori?.scriviRiepilogo(extra: "uso: " + consumi.riassunto + "\nclaude: " + desktop.riassunto + (desktop.onde ? " · comando dal telefono" : "") + (desktop.mouse.map { " · mouse in sottofondo: \($0)" } ?? "") + trasferimenti.righe.map { " · " + $0.testo }.joined() + (desktop.skill.map { " · skill " + $0 } ?? "") + (suonoFile > 0 ? " · squillo \(Int(suonoFile)) \(squilloOk ? "sì" : "no")" : "") + " · semaforo " + generale.frase + (siVede ? "" : " (nascosto: Claude non è davanti)") + " · Mac tenuto sveglio \(custode.sveglio), Internet \(custode.internet) · guardie: messe \(barraLavori?.messe.count ?? 0), qui \(barraLavori?.messaQui ?? false), di Claude \(barraLavori?.guardie.count ?? 0), ultimo avviso: \(barraLavori?.ultimoAvviso ?? "")" + "\nchat: " + elenco.prefix(6).map { "\($0.titolo.prefix(24)) = \($0.stato)" }.joined(separator: " | "))
    }

    /// C'è una chat che sta lavorando a un comando arrivato dal telefono? Claude segna da dove arriva ogni messaggio
    /// (clientPlatform): lo cerco una volta sola per comando, in fondo alla conversazione.
    var origini: [String: (prompt: Double, prove: Int, telefono: Bool, trovato: Bool, ultima: Double, alle: Double)] = [:]
    var pesiChat: [String: Int] = [:]
    func cercaTelefono() {
        let ora = Date().timeIntervalSince1970
        let alLavoro = elenco.filter { $0.stato == .lavorando && !$0.transcript.isEmpty }
        for s in alLavoro {
            var o = origini[s.id] ?? (0, 0, false, false, 0, 0)
            if o.prompt != s.promptTs {
                // messaggio aggiunto mentre lavora: finché non trovo da dove viene resta l'origine di prima
                let aggiunto = s.inizioTurno > 0 && s.inizioTurno < s.promptTs - 1
                o = (s.promptTs, 0, aggiunto && o.telefono, false, 0, s.promptTs)
            }
            // col Remote Control acceso può arrivare un messaggio in ogni momento: guardo in fondo alla chat ogni 3 secondi
            let remota = desktop.titoli[s.id].map { desktop.remoto.contains($0) } ?? false
            if ora - o.ultima >= (o.trovato ? 3 : 2), (!o.trovato && o.prove < 5) || remota {
                let primo = o.prove == 0
                o.ultima = ora
                var st = stat(); let peso = stat(s.transcript, &st) == 0 ? Int(st.st_size) : 0
                if peso == pesiChat[s.id], !primo { origini[s.id] = o; continue }      // la chat non è cresciuta: niente da rileggere
                pesiChat[s.id] = peso; o.prove += 1
                let id = s.id, path = s.transcript, dal = (s.inizioTurno > 0 ? s.inizioTurno : s.promptTs) - 10
                barraLavori?.coda.async {
                    guard let (tel, alle) = arrivaDalTelefono(path, dal: dal, quanta: primo ? 4_000_000 : 100_000) else { return }
                    DispatchQueue.main.async {
                        guard var x = self.origini[id], alle >= x.alle - 120 || !x.trovato else { return }
                        x.telefono = tel; x.trovato = true; x.alle = max(x.alle, alle); self.origini[id] = x
                    }
                }
            }
            origini[s.id] = o
        }
        // conta solo l'ultimo comando dato, in qualsiasi chat: se è partito dal Mac le onde spariscono
        let ultimo = elenco.compactMap { s in origini[s.id].map { (s.id, $0) } }.max { $0.1.alle < $1.1.alle }
        let onde = ultimo.map { u in u.1.telefono && alLavoro.contains { $0.id == u.0 } } ?? false
        if onde && !desktop.onde { desktop.ondeDal = ora }
        desktop.onde = onde
    }

    /// Lo spazio accanto alla tacca, diviso con "Export Final Cut": il semaforo decide e lo avvisa.
    var livello = 0, mia = (piena: 0.0, corta: 0.0), suo = (dx: 0.0, piena: 0.0, corta: 0.0), suoAlle = 0.0
    func ascoltaSpazio() {
        DistributedNotificationCenter.default().addObserver(forName: canaleSpazio, object: nil, queue: .main) { [weak self] n in
            let v = (n.object as? String ?? "").split(separator: "|").map(String.init)
            guard let s = self, v.count == 4, v[0] == "export" else { return }
            s.suo = (Double(v[1]) ?? 0, Double(v[2]) ?? 0, Double(v[3]) ?? 0); s.suoAlle = Date().timeIntervalSince1970
            if s.regolaSpazio(rispondi: true) { s.disegna() }
        }
        diSpazio("chiedi")
    }
    /// Vero se il semaforo deve ridisegnarsi.
    @discardableResult func regolaSpazio(rispondi: Bool = false) -> Bool {
        let w = item.button?.window, prima = livello
        if suo.piena > 0, Date().timeIntervalSince1970 - suoAlle > 15 { suo = (0, 0, 0) }      // l'export è chiuso
        if let tacca = (w?.screen ?? NSScreen.screens.first)?.auxiliaryTopRightArea?.minX, let f = w?.frame, f.maxX > tacca, mia.piena > 0 {
            livello = livelloSpazio(max(f.maxX, suo.dx) - tacca, export: (suo.piena, suo.corta), semaforo: mia, prima: prima)
        } else { livello = 0 }      // schermo senza tacca
        if livello != prima || rispondi { diSpazio("livello|\(livello)") }
        return (livello == 2) != (prima == 2)
    }

    /// Ricompone l'icona: ogni 0,5 s e, durante le dissolvenze, ogni 0,1 s.
    func disegna() {
        guard let b = item.button else { return }
        var colore = NSColor.labelColor
        b.effectiveAppearance.performAsCurrentDrawingAppearance {
            colore = NSColor(cgColor: NSColor.labelColor.cgColor) ?? .labelColor
        }
        let t = Date().timeIntervalSince1970
        let lavoro = barraLavori?.pezzo(passo: passo, tempo: t), doppio = lavoro?.chiave == "fine✗" && (barraLavori?.fallita(t)?.fine).map(desktop.loDiceIlDisco) == true, pezzo = siVede && generale != .pausa && !doppio ? lavoro : nil      // chiamato sempre: aggiorna anche il riepilogo
        // semaforo spento = non esiste: da fermo ci sono solo crediti e contesto (sempre, anche con "Mostra crediti e contesto" tolto)
        // la ✗ di un'operazione fallita, finché non la vedi
        let via = generale == .fermo || !siVede
        let stato = via || pref.bool(forKey: "consumi") ? consumi.stato : nil
        animaVeloce = siVede && desktop.ondeFluide || (pref.bool(forKey: "dissolvenze") && (pezzo?.alfa ?? 1) < 1)
        let animato = siVede && (generale == .rosso || generale == .giallo || generale == .lavorando)
        // occhio azzurro = una guardia sta tenendo d'occhio un'operazione
        let guardie = barraLavori?.guardieInVista ?? []
        let messa = barraLavori?.messaQui ?? false, auto = barraLavori?.conGuardia(desktop.corrente) ?? false, conOcchio = messa || auto || !guardie.isEmpty
        let sorveglia = siVede && (auto && !messa || !guardie.isEmpty || (messa && barraLavori?.attivi.contains { $0.sessione == desktop.corrente } == true))
        // l'occhio lampeggia piano: si abbassa e torna su in 3 secondi
        let alfaOcchio = !sorveglia || !pref.bool(forKey: "dissolvenze") ? 1 : CGFloat((8 * (0.25 + 0.75 * (0.5 + 0.5 * cos(t * 2 * .pi / 3)))).rounded() / 8)
        animaOcchio = sorveglia && pref.bool(forKey: "dissolvenze")
        regolaAnimazione()
        // la freccia del mouse lampeggia: mezzo secondo accesa, mezzo smorzata
        let inPausa = generale == .pausa && siVede
        let mouseAcceso = !desktop.lampeggia || !(siVede || desktop.scrive) || inPausa || Int(aBatteria ? t : t * 2) % 2 == 0
        regolaSpazio()
        let lampo = inPausa ? (fasePausa ? 0 : 1) : passo, fase = (inPausa ? "\(lampo == 0)" : "\(mouseAcceso)")
        let chiave = (desktop.cestino ? "P" : "") + (desktop.simboloDisco ?? "") + "s\(livello == 2)\(via)\(trasferimenti.chiave)|\(generale.rawValue)-\(animato ? passo % 6 : 0)|\(pezzo?.chiave ?? "")|\(stato == nil ? "" : consumi.chiave(passo: passo))|\(via ? "" : desktop.chiave + (desktop.skill == nil ? "" : desktop.skillRotta ? "K" : "k") + desktop.ricerche.map { $0.sigla }.joined())|g\(guardie.count)\(messa)\(auto)-\(Int(alfaOcchio * 8))|\(b.effectiveAppearance.name.rawValue)"
        if !desktop.lampeggia && !inPausa { if !pronte.isEmpty { pronte = [:] } } else { base = (t, chiave) }
        if chiave + fase != chiaveIcona {
            chiaveIcona = chiave + fase
            let img: NSImage
            if let i = pronte[chiaveIcona] { img = i } else {
                let destra = (via ? [] : desktop.icone(colore: colore, guardia: conOcchio, alfaOcchio: alfaOcchio, alfaMouse: mouseAcceso ? 1 : 0.2)) + trasferimenti.icone + (via ? desktop.simboloDisco.map { [DesktopClaude.iconaRicerca($0, colore, prima: false, alfa: $0 == "disco" && !mouseAcceso ? 0.2 : 1)] } ?? [] : []) + (desktop.cestino ? [DesktopClaude.iconaCestino(alfa: mouseAcceso ? 1 : 0.2)] : [])
                let sem = via ? nil : icona(per: generale, passo: lampo)
                let piena = iconaCompleta(sem, pezzo, consumi: stato, destra: destra, passo: passo, colore: colore)
                let corta = pezzo.map { iconaCompleta(sem, $0.corto, consumi: stato, destra: destra, passo: passo, colore: colore) } ?? piena
                mia = (ceil(piena.size.width / 8) * 8, ceil(corta.size.width / 8) * 8)
                if regolaSpazio() { chiaveIcona = ""; return disegna() }
                img = stabile(livello == 2 ? corta : piena)
                if desktop.lampeggia || inPausa { if pronte.count >= 16 { pronte = [:] }; pronte[chiaveIcona] = img }
            }
            b.image = img
            barraLavori?.larghezzaIcona = Double(img.size.width)
            let attivi = elenco.filter { $0.stato > .pausa }.count
            b.toolTip = "Claude: " + generale.frase.lowercased() + (attivi > 1 ? " (\(attivi) sessioni attive)" : "")
                + (pezzo.map { "\n" + $0.aiuto } ?? "")
                + trasferimenti.righe.map { "\n" + $0.testo }.joined() + (desktop.skill.map { (desktop.skillRotta ? "\nSkill non aperta: " : "\nSkill in uso: ") + $0 } ?? "") + desktop.ricerche.map { "\n" + $0.testo }.joined()
                + (desktop.mouse.map { "\nClaude usa \($0) in sottofondo, col suo cursore" } ?? "")
                + (messa ? "\nGuardia messa da te su questa chat" : auto && guardie.isEmpty ? "\nGuardia automatica su questa chat" : "") + (guardie.isEmpty ? "" : "\nSotto controllo: " + guardie.map { $0.titolo }.joined(separator: ", "))
                + "\nCrediti: 5 ore " + (consumi.cinqueOre.map { "\($0.rimasti)%" } ?? "?") + ", settimana " + (consumi.settimana.map { "\($0.rimasti)%" } ?? "?")
                + " · contesto: " + (consumi.contesto.map { "\($0)%" } ?? "?")
        }
    }

    /// "4 passi completati in 6 min"
    static func riassunto(_ s: Sessione, ora: Double = Date().timeIntervalSince1970) -> String {
        let fatti = s.passi.filter { $0.stato == "completed" }.count, tempo = s.inizioTurno > 0 && ora - s.inizioTurno < 86400 ? minuti(ora - s.inizioTurno) : ""
        let p = s.passi.isEmpty ? "Lavoro completato" : fatti >= s.passi.count - 1 ? (s.passi.count == 1 ? "1 passo completato" : "\(s.passi.count) passi completati") : "\(fatti) passi su \(s.passi.count)"
        return p + (tempo.isEmpty ? "" : tempo.hasPrefix("<") ? " in meno di un minuto" : " in " + tempo) + ". Clicca per aprire la chat."
    }
    func suonaSeServe() {
        var adesso: [String: Stato] = [:]
        var daSuonare: Stato? = nil
        for s in elenco {
            adesso[s.id] = s.stato
            if s.stato >= .finito, let prima = precedenti[s.id], prima != s.stato, !s.muta, !(prima == .operazione && s.stato == .finito), !(prima == .pausa && s.stato == .operazione) {
                daSuonare = max(daSuonare ?? s.stato, s.stato)
                if s.stato == .finito, prima == .lavorando, pref.bool(forKey: "avvisoFinito") {      // il suono è già il vetro qui sotto
                    Avvisi.mostra("Ho finito: " + (desktop.titoli[s.id] ?? s.titolo), Self.riassunto(s), chat: s.id, muto: true)
                }
            }
        }
        precedenti = adesso
        // Suona sempre, qualunque app tu stia usando (anche quando sei dentro Claude).
        if pref.bool(forKey: "suono"), let s = daSuonare, !inSilenzio() {
            let nome: String
            switch s {
            case .rosso: nome = "Submarine"   // mi serve il Mac
            case .giallo: nome = "Ping"       // mi serve una risposta
            case .crediti, .errore: nome = "Basso"     // crediti finiti, o fermo per un errore
            default: nome = "Glass"           // ho finito
            }
            NSSound(named: nome)?.play()
        }
    }

    func pulisciVecchi() {
        let fm = FileManager.default
        guard let file = try? fm.contentsOfDirectory(at: cartellaSessioni, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for f in file {
            if let d = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               Date().timeIntervalSince(d) > 7 * 86400 { try? fm.removeItem(at: f) }
        }
    }

    // MARK: menu

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        // Menu corto: in vista solo quello che succede adesso, il resto nei sottomenu
        let adesso = Date().timeIntervalSince1970
        if let u = ritorno.ultima, adesso - u.a < 1800 {
            let f = Storico.io.fatte.filter { $0.fine >= u.da && $0.fine <= u.a }
            let pronte = elenco.filter { $0.stato == .finito && $0.ts >= u.da && $0.ts <= u.a }
            if let frase = Ritorno.frase(f, chat: pronte.count) {
                let v = NSMenuItem(title: "Mentre non c'eri: " + frase, action: #selector(apriRitorno), keyEquivalent: "")
                v.target = self; v.image = simbolo("figure.walk.arrival", f.contains { $0.esito == "errore" && !$0.interrotta } ? rossoErrore : .systemGreen, 11)
                v.toolTip = (f.map { "\(["errore": "✗", "interrotto": "!", "ripreso": "↻"][$0.esitoVisto] ?? "✓") \($0.titolo) · " + orario(Date(timeIntervalSince1970: $0.fine)) }
                    + pronte.map { "Chat pronta: " + (desktop.titoli[$0.id] ?? $0.titolo) }).joined(separator: "\n")
                m.addItem(v); m.addItem(.separator())
            }
        }
        let inPausa = elenco.filter { Pausa.io.attive[$0.id] != nil }
        for s in inPausa {
            let u = Pausa.io.attive[s.id]!, nome = desktop.titoli[s.id] ?? s.titolo
            let v = NSMenuItem(title: "Riprendi: " + nome, action: #selector(riprendiPausa(_:)), keyEquivalent: ""); v.target = self; v.representedObject = s.id; v.image = simbolo("play.fill", .systemGreen, 11)
            let t = NSMutableAttributedString(string: "Riprendi: " + corto(nome), attributes: [.font: NSFont.menuFont(ofSize: 0)])
            t.append(NSAttributedString(string: "  in pausa da " + minuti(adesso - u.dal), attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])); v.attributedTitle = t
            v.toolTip = (detta(s.id) != nil ? "Si apre la chat: scrivi \"riprendi\" e Claude riparte da dov'era" : "Claude riparte dallo stesso punto") + (u.ferme.isEmpty ? "" : u.ferme.count == 1 ? ", e anche l'operazione congelata" : ", e anche le \(u.ferme.count) operazioni congelate"); m.addItem(v)
            for c in u.continua.prefix(4) { let w = NSMenuItem(title: "Questa continua: " + corto(c), action: nil, keyEquivalent: ""); w.isEnabled = false; w.image = simbolo("arrow.right", .secondaryLabelColor, 10); w.toolTip = "Copie, trasferimenti ed export di Final Cut non si fermano: a metà si rovinerebbero"; m.addItem(w) }
        }
        let righe = barraLavori?.aggiungiVoci(m, bersaglio: self) ?? false
        // si può mettere in pausa una chat al lavoro; per prima quella che guardi
        let daFermare = elenco.filter { ($0.stato == .lavorando || $0.stato == .operazione) && Pausa.io.attive[$0.id] == nil }
        for s in (daFermare.filter { $0.id == desktop.corrente } + daFermare.filter { $0.id != desktop.corrente }).prefix(4) {
            let v = NSMenuItem(title: "Metti in pausa: " + corto(desktop.titoli[s.id] ?? s.titolo), action: #selector(mettiInPausa(_:)), keyEquivalent: ""); v.target = self; v.representedObject = s.id; v.image = simbolo("pause.fill", .labelColor, 11)
            v.toolTip = "Claude finisce l'azione che sta facendo e aspetta, senza annullare niente. Per fermare subito il mouse usa Stop in Claude."; m.addItem(v)
        }
        let conStop = perLoStop
        if conStop != nil || !riposo.sid.isEmpty {
            let id = riposo.sid.isEmpty ? conStop!.id : riposo.sid
            let v = NSMenuItem(title: "Metti in stop il Mac a fine sessione", action: #selector(cambiaStop(_:)), keyEquivalent: ""); v.target = self; v.representedObject = id; v.image = simboloMenu("luna", .labelColor); v.state = riposo.sid.isEmpty ? .off : .on
            v.toolTip = "Quando finisce “" + (desktop.titoli[id] ?? "questa sessione") + "”. Vale solo per questa volta. Se ci sono altri lavori in corso aspetta anche loro, e un minuto prima ti avvisa: puoi annullare."; m.addItem(v)
        }
        if !inPausa.isEmpty || !daFermare.isEmpty || conStop != nil || !riposo.sid.isEmpty { m.addItem(.separator()) }
        // le altre chat che aspettano qualcosa da te. Quelle al lavoro sono già nelle righe sopra; le finite si tolgono da sole dopo 10 minuti
        let ora = Date().timeIntervalSince1970
        let altre = elenco.filter { $0.stato > .operazione || ($0.stato == .finito && ora - $0.ts < 600) }
        for s in altre.prefix(6) {
            let nome = desktop.titoli[s.id] ?? s.titolo
            let mi = NSMenuItem(title: nome, action: #selector(apriSessione(_:)), keyEquivalent: "")
            mi.target = self; mi.representedObject = s.id; mi.image = pallino(s.stato.colore)
            let t = NSMutableAttributedString(string: corto(nome), attributes: [.font: NSFont.menuFont(ofSize: 0)])
            t.append(NSAttributedString(string: "  " + (s.stato == .finito ? "finita" : s.stato == .crediti ? "crediti finiti" : s.stato == .errore ? "ferma per un errore" : "ti aspetta") + " · " + quando(s.ts),
                                        attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
            mi.attributedTitle = t; mi.toolTip = s.dettaglio
            m.addItem(mi)
        }
        for t in trasferimenti.righe where !(t.giu && trasferimenti.giu?.lavoro == true) {      // lo dice già la riga dell'operazione, con la stessa icona
            let v = NSMenuItem(title: t.testo.count > 60 ? String(t.testo.prefix(59)) + "…" : t.testo, action: #selector(nientedafare), keyEquivalent: ""); v.target = self; v.toolTip = t.testo
            v.image = simbolo(t.giu ? "arrow.down.doc.fill" : "arrow.up.doc.fill", t.giu ? .systemOrange : .systemGreen, 11); m.addItem(v)
        }
        if let k = desktop.skill {
            let v = NSMenuItem(title: (desktop.skillRotta ? "Skill non aperta: " : "Skill in uso: ") + k, action: #selector(nientedafare), keyEquivalent: ""); v.target = self
            v.image = puzzleMenu(DesktopClaude.disegnoSkill(11, rotta: desktop.skillRotta), rotto: desktop.skillRotta); m.addItem(v)
        }
        for r in desktop.ricerche where r.media != "controlla" {      // che cosa monitora lo dice già la riga dell'operazione
            let v = NSMenuItem(title: r.testo, action: #selector(nientedafare), keyEquivalent: ""); v.target = self
            v.image = simboloMenu(r.simbolo, r.colore(.labelColor)); m.addItem(v)
        }
        let oraDischi = Date().timeIntervalSince1970; if oraDischi - Pronte.dischi.alle > 5 { Pronte.dischi = (oraDischi, dischiInUso()) }      // a menu aperto si aggiorna ogni 2 secondi
        var dischi = Pronte.dischi.v; let vel = Dictionary(desktop.scrivono.map { ($0.disco, $0.vel) }, uniquingKeysWith: max)
        for x in desktop.scrivono where !dischi.contains(where: { $0.disco == x.disco }) { dischi.append((x.disco, [])) }      // per esempio una copia fatta dal Finder
        func conVelocita(_ d: String) -> String { d + (vel[d].map { " · scrive \(Int(($0 / 1e6).rounded())) MB/s" } ?? "") }
        if !dischi.isEmpty {
            let v = NSMenuItem(title: "Non staccare: " + dischi.map { $0.disco }.joined(separator: ", "), action: #selector(nientedafare), keyEquivalent: "")
            v.image = desktop.scrive ? simbolo("disco", .labelColor, 11) : simbolo("externaldrive.fill", .systemOrange, 11); v.target = self
            let t = NSMutableAttributedString(string: "Non staccare: ", attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: NSColor.systemOrange])
            t.append(NSAttributedString(string: dischi.map { conVelocita($0.disco) }.joined(separator: ", "), attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: NSColor.labelColor]))
            v.attributedTitle = t
            v.toolTip = dischi.map { $0.chi.isEmpty ? "\($0.disco): ci si sta scrivendo" : "\($0.disco): lo usa " + $0.chi.joined(separator: ", ") }.joined(separator: "\n")
            m.addItem(v)
        }
        for e in desktop.esitiDisco {
            let v = NSMenuItem(title: (e.esito == .finita ? "Scrittura finita: " : e.esito == .annullata ? "Copia annullata: " : "Errore di scrittura: ") + e.disco, action: #selector(nientedafare), keyEquivalent: ""); v.target = self
            v.image = simbolo(e.esito.rawValue, .labelColor, 11)
            v.toolTip = e.esito == .finita ? "Espellilo prima di staccarlo: quando lo espelli l'icona sparisce." : e.esito == .annullata ? "La copia si è fermata prima della fine: il file incompleto è stato tolto." : "Il disco ha dato un errore o si è scollegato mentre ci si scriveva: controlla gli ultimi file copiati."
            m.addItem(v)
        }
        if !righe && altre.isEmpty && inPausa.isEmpty && daFermare.isEmpty && trasferimenti.chiave.isEmpty && desktop.skill == nil {
            let v = NSMenuItem(title: "Niente in corso", action: nil, keyEquivalent: ""); v.image = pallino(generale.colore); v.isEnabled = false; m.addItem(v)
        }
        m.addItem(.separator())

        func pigro(_ titolo: String, _ img: NSImage?, _ riempi: @escaping (NSMenu) -> Void) {      // mai vuoti e lunghi da preparare
            let sub = MenuPigro(); sub.riempi = riempi
            let mi = NSMenuItem(title: titolo, action: nil, keyEquivalent: ""); mi.image = img; mi.submenu = sub; m.addItem(mi)
        }
        func sottomenu(_ titolo: String, _ img: NSImage?, _ riempi: (NSMenu) -> Void) {
            let sub = NSMenu(); riempi(sub)
            while sub.items.last?.isSeparatorItem == true { sub.removeItem(at: sub.items.count - 1) }
            guard !sub.items.isEmpty else { return }
            let mi = NSMenuItem(title: titolo, action: nil, keyEquivalent: ""); mi.image = img; mi.submenu = sub; m.addItem(mi)
        }
        sottomenu(consumi.inBreve, simbolo("circle.circle.fill", coloreCrediti(consumi.crediti, .labelColor), 11)) {
            consumi.aggiungiVoci($0, bersaglio: self)
            let v = NSMenuItem(title: "Compatta la chat aperta", action: #selector(compattaAperta), keyEquivalent: ""); v.target = self; v.image = iconaMenu("arrow.down.right.and.arrow.up.left"); $0.addItem(.separator()); $0.addItem(v)
        }
        if desktop.ultra.contains(desktop.corrente) {
            let v = NSMenuItem(title: "Ultracode acceso: consuma molti più crediti", action: #selector(nientedafare), keyEquivalent: ""); v.target = self; v.image = simbolo("atomo", violaAtomo, 11)
            v.toolTip = "In questa chat Claude può dividere i lavori grossi tra tanti aiutanti. Si spegne in Claude, dal menu dell'impegno."; m.addItem(v)
        }
        desktop.aggiungiImpegno(m, dati: letti[cartellaSessioni.appendingPathComponent(desktop.corrente + ".json").path]?.o, bersaglio: self)
        // le chat delle ultime 24 ore, più quelle col Remote Control acceso; quella aperta per prima e già spuntata
        func conAperta(_ v: [RigaChat]) -> [RigaChat] { v.filter { $0.aperta } + v.filter { !$0.aperta } }
        var nomi: [String] = []
        for n in elenco.compactMap({ desktop.titoli[$0.id] }) + desktop.remoto where !n.isEmpty && !nomi.contains(n) { nomi.append(n) }
        let remote = conAperta(nomi.map { RigaChat(id: $0, nome: $0, attiva: desktop.remoto.contains($0), aperta: $0 == desktop.titoli[desktop.corrente]) })
        sottomenu("Remote Control: " + (desktop.remoto.isEmpty ? "spento" : "\(desktop.remoto.count)"), simbolo("iphone", .labelColor, 11)) { sub in
            guard !remote.isEmpty else { return }
            let mi = NSMenuItem()
            mi.view = PannelloChat(remote, metti: rcInCorso ? "Conferma in Claude" : "Attiva", togli: "Interrompi", colore: .systemBlue, simboloSi: "iphone",
                                   suMetti: { [weak self] in self?.remoteControl($0, accendi: true) }, suTogli: { [weak self] in self?.remoteControl($0, accendi: false) })
            sub.addItem(mi)
        }
        // per la guardia: la chat aperta, quelle al lavoro o con operazioni, quelle che hanno già la guardia
        if let bl = barraLavori {
            let scelte = elenco.filter { s in s.id == desktop.corrente || (s.stato > .pausa && s.stato != .finito) || bl.conGuardia(s.id) }
                .sorted { ($0.id == desktop.corrente ? 0 : 1) < ($1.id == desktop.corrente ? 0 : 1) }
            let n = scelte.filter { bl.conGuardia($0.id) }.count
            sottomenu(n == 0 ? "Guardia: nessuna" : "Guardia: \(n) chat", simbolo(n == 0 ? "eye.slash" : "eye.fill", n == 0 ? .labelColor : .systemTeal, 11)) {
                guard !scelte.isEmpty else { return }
                let mi = NSMenuItem()
                mi.view = PannelloChat(scelte.map { RigaChat(id: $0.id, nome: desktop.titoli[$0.id] ?? $0.titolo, attiva: bl.conGuardia($0.id), aperta: $0.id == desktop.corrente) },
                                       metti: "Metti guardia", togli: "Togli guardia", colore: NSColor(srgbRed: 0.05, green: 0.55, blue: 0.62, alpha: 1), simboloSi: "eye.fill",
                                       suMetti: { [weak self] in self?.barraLavori?.metti($0); self?.aggiorna() }, suTogli: { [weak self] in self?.barraLavori?.interrompi($0); self?.aggiorna() })
                $0.addItem(mi)
                // gli export di Final Cut li controlla "Export Final Cut", che poi manda qui gli avvisi
                if let t = try? String(contentsOfFile: NSHomeDirectory() + "/Library/Application Support/Export Final Cut/stato.txt", encoding: .utf8), !t.hasPrefix("nessun"), !NSRunningApplication.runningApplications(withBundleIdentifier: "com.exportfinalcut.app").isEmpty {
                    let v = NSMenuItem(title: "Export di Final Cut sotto controllo", action: nil, keyEquivalent: ""); v.image = simbolo("film", .systemTeal, 11); $0.addItem(v)
                }
                for (id, come) in bl.ferme { if let l = bl.lavori[id], l.attivo {
                    let v = NSMenuItem(title: "Ferma e fai riprendere: " + corto(l.titolo), action: #selector(fermaERiprendi(_:)), keyEquivalent: "")
                    v.target = self; v.representedObject = id; v.image = simbolo("arrow.clockwise", .systemOrange, 11); v.toolTip = come == "lenta" ? "È molto più lenta del solito" : "Non avanza più"
                    $0.addItem(v)
                } }
            }
        }
        m.addItem(.separator())
        Salute.io.guarda()
        let adessoD = Date().timeIntervalSince1970, presenti = Set(volumi().map { $0.nome })
        // collegati, più quelli staccati che hanno avuto problemi
        let mostrati = Salute.io.dischi.filter { presenti.contains($0.key) || !Salute.recenti($0.value, adessoD).isEmpty }.sorted { ($0.key) < ($1.key) }
        if !mostrati.isEmpty {
            sottomenu("Dischi", iconaMenu("externaldrive")) { sub in
                for (n, d) in mostrati {
                    let (ic, c) = Salute.aspetto(Salute.voto(d, adessoD))
                    let v = NSMenuItem(title: n, action: #selector(apriDisco(_:)), keyEquivalent: ""); v.target = self; v.representedObject = n; v.image = simbolo(ic, c, 11)
                    let t = NSMutableAttributedString(string: n + "\n", attributes: [.font: NSFont.menuFont(ofSize: 0)])
                    t.append(NSAttributedString(string: Salute.riassunto(d, adessoD, collegato: presenti.contains(n)), attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
                    v.attributedTitle = t; sub.addItem(v)
                }
            }
        }
        let skill = SkillMac.recente(progetto: letti[cartellaSessioni.appendingPathComponent(desktop.corrente + ".json").path]?.o["cwd"] as? String)
        pigro("Skill", puzzleMenu(iconaMenu("puzzlepiece.extension")!)) { [unowned self] sub in
            guard !skill.isEmpty else { return }
            func riga(_ t: String, _ ic: String) { let v = NSMenuItem(title: t, action: nil, keyEquivalent: ""); if ic == "sparkles" { let i = simboloMenu("stelle", .black); i.isTemplate = true; v.image = i } else { v.image = iconaMenu(ic) }; v.isEnabled = false; sub.addItem(v) }
            riga("Clicca una skill: nuova chat col comando già scritto, premi Invio", "hand.point.up.left")
            for (tue, titolo, ic) in [(true, "Le tue", "person"), (false, "Di Claude", "sparkles")] {
                let v = skill.filter { $0.tua == tue }; guard !v.isEmpty else { continue }
                sub.addItem(.separator()); riga(titolo, ic)
                for k in v {
                    let mi = NSMenuItem(title: k.nome, action: #selector(usaSkill(_:)), keyEquivalent: ""); mi.target = self; mi.representedObject = k.comando; mi.toolTip = (k.problema.isEmpty ? "" : k.problema + "\n\n") + k.cosa
                    mi.image = k.problema.isEmpty ? puzzleMenu(simbolo("puzzlepiece.extension.fill", k.nome == desktop.skill ? .systemGreen : DesktopClaude.lilla, 11)) : puzzleMenu(DesktopClaude.disegnoSkill(11, rotta: true), rotto: true)
                    let t = NSMutableAttributedString(string: k.nome, attributes: [.font: NSFont.menuFont(ofSize: 0)])
                    if k.nome == desktop.skill { t.append(NSAttributedString(string: "  in uso", attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.systemGreen])) }
                    if !k.problema.isEmpty { t.append(NSAttributedString(string: "\n" + SkillMac.breve(k.problema, 58), attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.systemOrange])) }
                    else if tue, !k.cosa.isEmpty { t.append(NSAttributedString(string: "\n" + SkillMac.breve(k.cosa, 58), attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])) }
                    mi.attributedTitle = t; sub.addItem(mi)
                }
            }
            sub.addItem(.separator())
            let n = NSMenuItem(title: "Crea una skill…", action: #selector(creaSkill), keyEquivalent: ""); n.target = self; n.image = iconaMenu("plus.circle"); n.toolTip = "Apre una nuova chat: descrivi il lavoro da ripetere e Claude scrive la skill"; sub.addItem(n)
            let a = NSMenuItem(title: "Apri la cartella delle skill", action: #selector(apriCartellaSkill), keyEquivalent: ""); a.target = self; a.image = iconaMenu("folder"); sub.addItem(a)
        }
        sottomenu("Storico", iconaMenu("clock.arrow.circlepath")) { sub in
            let tutto = NSMenuItem(title: "Apri lo storico…", action: #selector(apriStorico), keyEquivalent: ""); tutto.target = self; tutto.image = iconaMenu("list.bullet"); sub.addItem(tutto); sub.addItem(.separator())
            for f in Storico.io.fatte.suffix(10).reversed() {
                let (nome, c) = Storico.segno(f.esitoVisto)
                let v = NSMenuItem(title: f.titolo, action: #selector(apriFatta(_:)), keyEquivalent: "")
                v.target = self; v.representedObject = f.id; v.image = simbolo(nome, c, 11)
                let t = NSMutableAttributedString(string: corto(f.titolo), attributes: [.font: NSFont.menuFont(ofSize: 0)])
                t.append(NSAttributedString(string: "  \(quando(f.fine)) · " + (f.fine - f.inizio < 60 ? "\(Int(max(1, f.fine - f.inizio))) sec" : minuti(f.fine - f.inizio)),
                                            attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
                v.attributedTitle = t; v.toolTip = f.titolo + (f.problema.isEmpty ? "" : "\n" + f.problema)
                sub.addItem(v)
            }
        }
        do { let v = NSMenuItem(title: "Sessioni e ricerca…", action: #selector(apriRicerca), keyEquivalent: ""); v.target = self; v.image = iconaMenu("arrow.counterclockwise")
            v.toolTip = "Le sessioni recenti coi loro dati, e la ricerca di una cosa fatta in un'altra chat. Tutto resta sul Mac e non usa crediti."; m.addItem(v) }
        if FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.claude/skills/pulizia-file-claude/SKILL.md") {
            let v = NSMenuItem(title: "Pulisci i dati temporanei" + desktop.quantoSiToglie, action: #selector(pulisci), keyEquivalent: "")
            desktop.misuraTemporanei(ogni: 600)      // col menu aperto il peso è di adesso
            v.target = self; v.image = desktop.eliminabili > 0 ? simbolo("trash.fill", .systemOrange, 11) : iconaMenu("trash.fill")
            v.toolTip = "Mostra quanto spazio occupa ogni chat, con un tasto per pulirla. Va tutto nel Cestino."
            m.addItem(v)
        }
        pigro("Impostazioni", iconaMenu("gearshape")) { [unowned self] in impostazioni($0) }
    }

    func corto(_ t: String) -> String { t.count > 34 ? String(t.prefix(33)) + "…" : t }

    func impostazioni(_ m: NSMenu) {
        let apri = NSMenuItem(title: "Apri Claude", action: #selector(apriClaude), keyEquivalent: "")
        apri.image = iconaMenu("arrow.up.right.square"); apri.target = self; m.addItem(apri)
        m.addItem(.separator())

        let leg = NSMenuItem(title: "Guida ai simboli…", action: #selector(apriGuida), keyEquivalent: "")
        leg.image = iconaMenu("questionmark.circle"); leg.target = self
        let suono = NSMenuItem(title: "Suono quando ho finito o ti cerco", action: #selector(cambiaSuono), keyEquivalent: "")
        suono.image = iconaMenu("bell")
        suono.target = self; suono.state = pref.bool(forKey: "suono") ? .on : .off
        m.addItem(suono)
        let av = NSMenuItem(title: "Notifica quando ho finito", action: #selector(cambiaAvvisoFinito), keyEquivalent: "")
        av.image = iconaMenu("checklist.checked"); av.target = self; av.state = pref.bool(forKey: "avvisoFinito") ? .on : .off
        m.addItem(av)
        let ai = NSMenuItem(title: "Notifica quando conviene un altro impegno", action: #selector(cambiaAvvisoImpegno), keyEquivalent: "")
        ai.image = iconaMenu("flame"); ai.target = self; ai.state = pref.bool(forKey: "avvisoImpegno") ? .on : .off
        m.addItem(ai)
        let sil = NSMenuItem(title: "Silenzio mentre registri o sei in chiamata", action: #selector(cambiaSilenzio), keyEquivalent: "")
        sil.image = iconaMenu("mic.slash"); sil.target = self; sil.state = pref.bool(forKey: "silenzioAuto") ? .on : .off
        sil.toolTip = "Quando un'app usa il microfono il semaforo non suona: restano la luce e gli avvisi."
        m.addItem(sil)
        let ga = NSMenuItem(title: "Guardia automatica oltre 10 minuti", action: #selector(cambiaGuardiaAuto), keyEquivalent: "")
        ga.image = iconaMenu("eye"); ga.target = self; ga.state = pref.bool(forKey: "guardiaAuto") ? .on : .off
        m.addItem(ga)
        if Telefono.cEra {
            let te = NSMenuItem(title: "Avvisi sull'iPhone se non sei al Mac", action: #selector(cambiaTelefono), keyEquivalent: "")
            te.image = iconaMenu("iphone"); te.target = self; te.state = pref.bool(forKey: "telefono") ? .on : .off
            m.addItem(te)
            if pref.bool(forKey: "telefono"), Telefono.esito.hasPrefix("#") {
                let v = NSMenuItem(title: Telefono.esito.contains("iCloud") ? "Non arrivano: accendi Promemoria in iCloud" : "Non arrivano: controlla il permesso Promemoria", action: #selector(apriICloud), keyEquivalent: "")
                v.image = simbolo("exclamationmark.triangle.fill", .systemOrange, 11); v.target = self; m.addItem(v)
            }
        }
        let mc = NSMenuItem(title: "Mostra crediti e contesto nella barra", action: #selector(cambiaConsumi), keyEquivalent: "")
        mc.image = iconaMenu("chart.bar")
        mc.toolTip = "Vale mentre il semaforo si vede. Quando non c'è niente in corso ci sono sempre solo crediti e contesto."
        mc.target = self; mc.state = pref.bool(forKey: "consumi") ? .on : .off
        m.addItem(mc)
        let login = NSMenuItem(title: "Apri all'accensione del Mac", action: #selector(cambiaLogin), keyEquivalent: "")
        login.image = iconaMenu("power")
        login.target = self; login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        m.addItem(login)
        m.addItem(leg)
        m.addItem(.separator())
        let esci = NSMenuItem(title: "Chiudi il semaforo", action: #selector(esci), keyEquivalent: "")
        esci.image = iconaMenu("xmark.circle")
        esci.target = self; m.addItem(esci)
    }

    @objc func apriSessione(_ s: NSMenuItem) {
        if let id = s.representedObject as? String, let ses = elenco.first(where: { $0.id == id }), [.finito, .operazione, .errore].contains(ses.stato) {
            var v = visti; v[id] = ses.ts; visti = v
        }
        apriChat(s.representedObject as? String)
        aggiorna()
    }

    /// Apre proprio quella chat in Claude, col suo collegamento interno; se non la conosco apre Claude e basta.
    /// Quello che serve ai riquadri sulla scrivania (Riquadri.app). Lo dicono loro quando si vedono ("vede=1", ripetuto ogni 30 secondi) e quando no.
    static let datiRiquadri = cartellaLavori.deletingLastPathComponent().appendingPathComponent("riquadri.json")
    func ascoltaRiquadri() {
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.semaforo.semaforo.riquadri"), object: nil, queue: .main) { [weak self] n in
            guard let self else { return }; let p = (n.object as? String ?? "").split(separator: "=", maxSplits: 1).map(String.init), id = p.count > 1 ? p[1] : ""
            switch p.first ?? "" {
            case "vede": let prima = self.riquadriVisti.fino > Date().timeIntervalSince1970; self.riquadriVisti = (id == "1" ? Date().timeIntervalSince1970 + 45 : 0, 0); if id == "1", !prima { self.riquadriPrima = Data(); self.perIRiquadri() }
            case "pausa": if self.elenco.contains(where: { $0.id == id && $0.stato == .lavorando }) { self.pausa(id) }
            case "riprendi": if self.elenco.contains(where: { $0.id == id && $0.stato == .pausa }) { self.finePausa(id) }
            case "apri": if self.desktop.locale[id] != nil { self.apriChat(id) }
            case "nuova": self.nuovaChat("")
            case "skill": self.creaSkill()
            case "cerca": self.apriRicerca()
            case "storico": self.apriStorico()
            case "pulizia": self.pulisci()
            default: break
            }
        }
    }
    func perIRiquadri() {
        let ora = Date().timeIntervalSince1970
        guard ora < riquadriVisti.fino, ora - riquadriVisti.scritto >= 0.9 else { return }      // solo mentre si guardano, al massimo una volta al secondo
        riquadriVisti.scritto = ora
        func nome(_ s: Sessione) -> String { desktop.titoli[s.id] ?? s.titolo }
        func corto(_ t: String, _ n: Int = 90) -> String { let u = t.replacingOccurrences(of: "\n", with: " "); return u.count > n ? String(u.prefix(n - 1)) + "…" : u }
        func passo(_ s: Sessione) -> String { s.passi.first { $0.stato == "in_progress" }?.testo ?? "" }
        func opera(_ l: Lavoro) -> [String: Any] {
            var v: [String: Any] = ["t": corto(l.nome), "d": corto(l.progresso.dettaglio, 40), "n": corto(l.progresso.nota)]; if l.media["controlla"] != nil { v["c"] = true; v["n"] = ""; v["d"] = "" }; if l.scarica { v["s"] = true }
            if let f = l.progresso.frazione { v["f"] = (f * 100).rounded() / 100 }; if let m = l.mancano { v["m"] = m < 60 ? "meno di 1 min" : minuti((m / 60).rounded() * 60) }; return v
        }
        let vive = elenco.filter { $0.stato != .fermo }.sorted { $0.stato != $1.stato ? $0.stato > $1.stato : $0.ts > $1.ts }, s = vive.first { $0.stato == generale } ?? vive.first
        var o: [String: Any] = ["stato": "\(generale)", "frase": generale.frase]
        if let s { o["id"] = s.id; o["chat"] = corto(nome(s), 60); o["dal"] = (s.stato == .lavorando && s.inizioTurno > 0 ? s.inizioTurno : s.ts).rounded()
            o["azione"] = corto(s.stato == .lavorando ? passo(s) : s.dettaglio.isEmpty ? s.titolo : s.dettaglio)
            if s.stato == .lavorando, !s.passi.isEmpty, let c = barraLavori?.chat["chat-" + s.id] { var v = opera(c); v["passo"] = min(s.passi.count, s.passi.filter { $0.stato == "completed" }.count + 1); v["passi"] = s.passi.count; v["t"] = corto(passo(s)); o["piano"] = v } }
        o["lavori"] = (barraLavori?.lavori.values.filter { $0.attivo && !$0.guardia }.sorted { $0.inizio < $1.inizio } ?? []).prefix(3).map(opera)
        // ogni icona con accanto che cosa sta succedendo, preciso
        var ic: [[String: String]] = []; func icona(_ i: String, _ t: String, _ d: String) { ic.append(["i": i, "t": t, "d": corto(d, 70)]) }
        if let k = desktop.skill { let f = elenco.compactMap { letti[cartellaSessioni.appendingPathComponent($0.id + ".json").path]?.o }.first { $0["skill"] as? String == k }?["skill_file"] as? String; icona("skill", desktop.skillRotta ? "Skill non aperta" : "Skill in uso", k + (f.map { " · " + $0 } ?? "")) }
        if let m = desktop.mouse { icona("cursore", "Usa un'app", m) }
        for r in desktop.ricerche { var e = r; e.cosa = ""; let t = r.media == "controlla" ? "Monitora" : r.media == "guarda" ? "Guarda" : r.media == "ascolta" ? "Analizza l'audio" : r.crea ? "Crea" : r.indietro ? "Cerca nelle sessioni" : e.testo; icona(r.simbolo, t, r.cosa) }
        if desktop.scrive { icona("disco", "Non staccare", desktop.scrivono.map { $0.disco }.joined(separator: ", ")) }
        for t in trasferimenti.righe { icona(t.giu ? "giu" : "su", t.giu ? trasferimenti.giu?.lavoro == true ? "Scarica" : "Salva un file" : "Ti manda un file", t.giu && trasferimenti.giu?.lavoro == true ? Lavoro.cosaScarica(t.testo) : t.testo) }
        // l'impegno è quello della sessione mostrata, non della chat aperta; sotto al titolo si vede sempre, tra le icone solo se non è medio
        let di = s?.id ?? desktop.corrente, imp = desktop.impegno[di] ?? ""
        if let (i, t) = ["low": ("leaf.fill", "Impegno basso"), "medium": ("gauge.with.dots.needle.50percent", "Impegno medio"), "high": ("fiamma", "Impegno alto"), "xhigh": ("bolt.fill", "Impegno Extra"), "max": ("bolt.fill", "Impegno Max")][imp] { o["impegno"] = desktop.ultra.contains(di) ? ["i": "atomo", "t": t + " · Ultracode"] : ["i": i, "t": t] }
        if let (i, t) = ["low": ("leaf.fill", "Impegno basso"), "high": ("fiamma", "Impegno alto"), "xhigh": ("bolt.fill", "Impegno Extra"), "max": ("bolt.fill", "Impegno Max")][imp] { icona(i, t, desktop.titoli[di] ?? "") }
        if desktop.ultra.contains(di) { icona("atomo", "Ultracode", "consuma molti più crediti") }
        // messa a mano, accesa da sola o lanciata da Claude, in una qualsiasi delle chat vive (come la barra, ma senza dipendere dalla chat aperta)
        if let b = barraLavori { let con = vive.filter { b.conGuardia($0.id) }; if !con.isEmpty || b.messaQui || b.conGuardia(desktop.corrente) || !b.guardie.isEmpty { icona("eye.fill", "Guardia", con.isEmpty ? "avvisa se un'operazione si blocca" : con.map { nome($0) }.joined(separator: ", ")) } }
        if !desktop.remoto.isEmpty { icona("telefono", "Remote Control", desktop.remoto.joined(separator: ", ")) }
        if !riposo.sid.isEmpty { icona("luna", riposo.scade != nil ? "Stop tra un minuto" : "Stop a fine sessione", riposo.sid == s?.id ? "" : "Dopo " + (desktop.titoli[riposo.sid] ?? "l'altra sessione")) }
        o["icone"] = ic
        func lim(_ l: Limite?, _ k: String) { if let l { o[k] = l.rimasti; if let r = l.reset, r > Date() { o[k + "R"] = r.timeIntervalSince1970.rounded() } } }
        lim(consumi.cinqueOre, "ore5"); lim(consumi.settimana, "sett"); if let c = consumi.contesto { o["contesto"] = c }
        o["sessioni"] = vive.prefix(12).map { s in var v = ["id": s.id, "n": corto(nome(s), 60), "s": "\(s.stato)", "d": corto(s.stato == .lavorando ? passo(s) : s.dettaglio, 60), "ts": s.ts.rounded()] as [String: Any]; v["dal"] = (s.stato == .lavorando && s.inizioTurno > 0 ? s.inizioTurno : s.ts).rounded()
            if s.stato == .lavorando, !s.passi.isEmpty, let c = barraLavori?.chat["chat-" + s.id] { for (k, x) in opera(c) where k == "f" || k == "m" { v[k] = x }; v["passi"] = s.passi.count; v["passo"] = min(s.passi.count, s.passi.filter { $0.stato == "completed" }.count + 1) }
            return v }
        o["eliminabili"] = desktop.eliminabili.rounded(); o["pulizia"] = desktop.pesanti.prefix(8).map { ["n": corto(desktop.titoli[$0.id] ?? $0.nome, 40), "b": $0.byte.rounded()] as [String: Any] }
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: .sortedKeys), d != riquadriPrima else { return }
        riquadriPrima = d; try? d.write(to: Self.datiRiquadri, options: .atomic)
    }
    func apriChat(_ id: String?) {
        guard let id, let file = desktop.locale[id], let u = URL(string: "claude://code/continue?session=" + file), let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: idClaude) else { apriClaude(); return }
        NSWorkspace.shared.open([u], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
    @objc func usaSkill(_ v: NSMenuItem) {
        guard let k = v.representedObject as? String else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(k + " ", forType: .string)
        nuovaChat(k + " ")
    }
    @objc func apriStorico() {
        let f = FinestraStorico.io
        f.nomeDi = { [weak self] x in self?.desktop.titoli[x.sessione ?? ""] ?? x.chat ?? "Sessione non più presente" }
        f.siApre = { [weak self] in self?.desktop.locale[$0] != nil }; f.apriChat = { [weak self] in self?.apriChat($0) }
        f.apri()
    }
    @objc func apriRicerca() {
        let f = FinestraRicerca.io
        f.chiedi = { [weak self] in self?.nuovaChat($0) }
        f.occupate = { [weak self] in guard let self else { return [] }; return Set(self.elenco.filter { [.lavorando, .giallo, .rosso, .operazione].contains($0.stato) }.map { $0.id }).union([self.desktop.corrente]).union(self.barraLavori?.lavori.values.filter { $0.attivo }.map { $0.sessione } ?? []) }
        f.pulizia = { [weak self] id in FinestraPulizia.io.daAprire = id; self?.pulisci() }
        f.apriChat = { file in if let u = URL(string: "claude://code/continue?session=" + file), let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: idClaude) { NSWorkspace.shared.open([u], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) } }
        f.apri()
    }
    /// Apre una nuova chat con la skill di pulizia: è lei che controlla Final Cut e chiede cosa spostare nel Cestino.
    @objc func pulisci() {
        let f = FinestraPulizia.io; f.titoli = desktop.titoli
        f.cambiato = { [weak self] in self?.desktop.segna($0); self?.desktop.misurato = Date().timeIntervalSince1970 }
        f.apri()
    }
    @objc func apriGuida() { FinestraGuida.io.apri() }
    @objc func creaSkill() { nuovaChat("Crea una nuova skill con skill-creator. Il lavoro che voglio ripetere è: ") }
    /// Nuova chat nella stessa cartella, col testo già scritto: l'invio resta a te (l'app non lo permette da un collegamento).
    func nuovaChat(_ testo: String) {
        var c = URLComponents(string: "claude://code/new")!; c.queryItems = [URLQueryItem(name: "q", value: testo)]
        if let d = letti[cartellaSessioni.appendingPathComponent(desktop.corrente + ".json").path]?.o["cwd"] as? String { c.queryItems!.append(URLQueryItem(name: "folder", value: d)) }
        if let u = c.url, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: idClaude) { NSWorkspace.shared.open([u], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) }
    }
    @objc func compattaAperta() { compatta(nil, comando: "/compact") }
    @objc func apriCartellaSkill() { NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/.claude/skills")) }
    @objc func apriClaude() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: idClaude) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    @objc func cambiaAvvisoFinito() { pref.set(!pref.bool(forKey: "avvisoFinito"), forKey: "avvisoFinito") }
    @objc func cambiaSilenzio() { pref.set(!pref.bool(forKey: "silenzioAuto"), forKey: "silenzioAuto") }
    @objc func cambiaSuono() { pref.set(!pref.bool(forKey: "suono"), forKey: "suono") }

    @objc func cambiaLogin() {
        if SMAppService.mainApp.status == .enabled { try? SMAppService.mainApp.unregister(); pref.set(false, forKey: "loginVoluto") }
        else { try? SMAppService.mainApp.register(); pref.set(true, forKey: "loginVoluto") }
    }

    @objc func esci() { NSApp.terminate(nil) }

    @objc func cambiaConsumi() { pref.set(!pref.bool(forKey: "consumi"), forKey: "consumi"); chiaveIcona = ""; aggiorna() }
    @objc func aggiornaCreditiOra() { consumi.aggiornaCrediti(attivo: true, forza: true) }
    @objc func togliFinite() { barraLavori?.togliFinite(); chiaveIcona = ""; aggiorna() }
    lazy var tendina = Tendina({ [unowned self] in let m = NSMenu(); self.menuNeedsUpdate(m); return prepara(m) },
                               tieni: { [unowned self] in let r = self.barraLavori?.righe ?? [:]; return { self.barraLavori?.righe = r } })
    /// L'icona apre la tendina, e solo l'icona la chiude.
    @objc func apriChiudi() {
        if tendina.aperta { tendina.chiudi(); barraLavori?.menuAperto = false }
        else if let b = item.button, let w = b.window {
            tendina.chiusa = { [weak self] in self?.barraLavori?.menuAperto = false; self?.item.button?.highlight(false) }
            tendina.apri(sotto: w.convertToScreen(b.convert(b.bounds, to: nil)), schermo: w.screen); barraLavori?.menuAperto = true; sveglia = true }
        let si = tendina.aperta; DispatchQueue.main.async { self.item.button?.highlight(si) }
    }
}

/// Grigio per dettagli, note e voci spente: si distingue dal testo ma si legge bene, in chiaro e in scuro.
let grigioLeggibile = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.72) : NSColor(white: 0, alpha: 0.66) }

// MARK: - Tendina
//
// Il menu di macOS si chiude a ogni clic. Questa tendina mostra le stesse voci ma resta aperta:
// si apre e si chiude solo dall'icona nella barra. I sottomenu si aprono passandoci sopra.

/// Un sottomenu che si riempie solo quando lo apri.
final class MenuPigro: NSMenu {
    var riempi: ((NSMenu) -> Void)?
    func pronto() { if let r = riempi { riempi = nil; r(self) } }
}
/// Voci e icone di un solo livello: i sottomenu chiusi non si toccano.
@discardableResult func prepara(_ m: NSMenu) -> NSMenu { (m as? MenuPigro)?.pronto(); iconeNelTesto(m); return m }

final class Tendina {
    var chiusa: () -> Void = {}      // si è chiusa da sola: l'icona nella barra torna normale
    /// Le voci che aprono una finestra, un'altra app o una chat. Interruttori e spunte la lasciano aperta.
    static func apreFinestra(_ a: Selector) -> Bool {
        let n = NSStringFromSelector(a)
        return n.hasPrefix("apri") || ["pulisci", "usaSkill:", "creaSkill", "compattaAperta"].contains(n)
    }
    let costruisci: () -> NSMenu, tieni: () -> (() -> Void)      // tieni: salva le righe vive, da rimettere se non è cambiato niente
    var livelli: [FinestraTendina] = [], timer: Timer?, attesa: Timer?
    var aperta: Bool { !livelli.isEmpty }
    init(_ c: @escaping () -> NSMenu, tieni t: @escaping () -> (() -> Void)) { costruisci = c; tieni = t }

    func apri(sotto r: NSRect, schermo: NSScreen?) {
        chiudi()
        let f = FinestraTendina(self, 0); f.schermo = schermo ?? NSScreen.main; f.riempi(costruisci())
        f.posa(x: r.minX, alto: r.minY - 5); livelli = [f]; f.orderFrontRegardless()
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.aggiorna() }
        t.tolerance = 0.4; RunLoop.main.add(t, forMode: .common); timer = t
    }
    func chiudi() { timer?.invalidate(); timer = nil; attesa?.invalidate(); for f in livelli { f.orderOut(nil) }; livelli = [] }
    func chiudiDa(_ n: Int) { while livelli.count > n { livelli.removeLast().orderOut(nil) } }

    func apriSotto(_ v: RigaVoce, subito: Bool) {
        attesa?.invalidate()
        guard let sub = v.voce.submenu, let f = v.window as? FinestraTendina else { return }
        let fai = { [weak self, weak v, weak f] in
            guard let self, let v, let f, v.window != nil, self.livelli.count > f.livello else { return }
            if self.livelli.count > f.livello + 1, f.scelta == Tendina.radice(v.voce) { return }
            self.chiudiDa(f.livello + 1); f.scelta = Tendina.radice(v.voce); f.ridisegna()
            let g = FinestraTendina(self, f.livello + 1); g.schermo = f.schermo; g.riempi(prepara(sub))
            let q = f.convertToScreen(v.convert(v.bounds, to: nil)), v0 = f.schermo?.visibleFrame ?? .zero
            let destra = f.frame.maxX + 2
            g.posa(x: destra + g.frame.width <= v0.maxX ? destra : f.frame.minX - g.frame.width - 2, alto: q.maxY + 5)
            self.livelli.append(g); g.orderFrontRegardless()
        }
        if subito { fai() } else { let t = Timer(timeInterval: 0.18, repeats: false) { _ in fai() }; RunLoop.main.add(t, forMode: .common); attesa = t }
    }
    func premi(_ v: NSMenuItem) {
        guard let a = v.action else { return }
        if Tendina.apreFinestra(a) { chiudi(); chiusa() }      // prima di agire, così non copre quello che si apre
        NSApp.sendAction(a, to: v.target, from: v)
        dopoClic()
    }
    func dopoClic() { for s in [0.05, 0.7] { DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in self?.aggiorna() } } }

    /// Rilegge le voci; ridisegna solo i livelli cambiati, senza spostarli.
    func aggiorna() {
        guard aperta, NSEvent.pressedMouseButtons == 0 else { return }
        let rimetti = tieni()
        var m: NSMenu? = costruisci(), menu: [NSMenu] = []
        for f in livelli { guard let x = m else { break }; menu.append(prepara(x)); m = x.items.first { $0.submenu != nil && Tendina.radice($0) == f.scelta }?.submenu }
        chiudiDa(menu.count)
        for (n, x) in menu.enumerated() {
            if Tendina.chiave(x) != livelli[n].chiave { livelli[n].riempi(x) } else { if n == 0 { rimetti() }; livelli[n].voci(x) }
        }
    }
    /// "Remote Control: 2" e "Remote Control: 3" sono lo stesso sottomenu.
    static func radice(_ v: NSMenuItem) -> String { String(nome(v).prefix { $0 != ":" && !$0.isNumber }) }
    static func nome(_ v: NSMenuItem) -> String { v.title.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FFFC} ")) }      // senza il posto dell'icona
    static func chiave(_ m: NSMenu) -> String {
        m.items.map { v in
            if let p = v.view as? PannelloChat { return "C" + p.metti + p.chat.map { $0.id + ($0.attiva ? "+" : "-") + ($0.aperta ? "*" : "") }.joined(separator: ",") }
            if let r = v.view as? RigaLavoro { return "L" + r.titolo.stringValue }
            if let p = v.view as? PannelloConsumi { return "P\(p.righe)" }
            return v.isSeparatorItem ? "-" : (v.attributedTitle?.string ?? v.title) + "\(v.state.rawValue)\(v.isEnabled)"
        }.joined(separator: "\n")
    }
}

final class FinestraTendina: NSPanel {
    unowned let tendina: Tendina
    let livello: Int, sfondo = NSVisualEffectView()
    var schermo: NSScreen?, scelta = "", chiave = "", righe: [NSView] = [], alto: CGFloat = 0
    init(_ t: Tendina, _ n: Int) {
        tendina = t; livello = n
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .popUpMenu; hidesOnDeactivate = false; isReleasedWhenClosed = false; hasShadow = true; isOpaque = false; backgroundColor = .clear; animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        sfondo.material = .menu; sfondo.blendingMode = .behindWindow; sfondo.state = .active
        let r: CGFloat = 10, i = NSImage(size: NSSize(width: 2 * r + 1, height: 2 * r + 1), flipped: false) { NSColor.black.setFill(); NSBezierPath(roundedRect: $0, xRadius: r, yRadius: r).fill(); return true }
        i.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r); i.resizingMode = .stretch; sfondo.maskImage = i
        contentView = sfondo
    }
    override var canBecomeKey: Bool { false }
    func ridisegna() { for r in righe { r.needsDisplay = true } }

    func riempi(_ m: NSMenu) {
        let prima = righe.compactMap { $0 as? PannelloChat }.first
        for r in righe { r.removeFromSuperview() }
        chiave = Tendina.chiave(m)
        let spunte = m.items.contains { $0.action.map { NSStringFromSelector($0).hasPrefix("cambia") } ?? false }
        righe = m.items.map { v in
            if let w = v.view { v.view = nil; return w }
            return RigaVoce(v, tendina, spunte: spunte)
        }
        // le spunte messe a mano restano anche quando l'elenco cambia
        if let prima, let p = righe.compactMap({ $0 as? PannelloChat }).first { p.scelte = prima.scelte.intersection(p.chat.map { $0.id }); p.sopra = prima.sopra }
        let w = ceil(righe.map { ($0 as? RigaVoce)?.largo ?? $0.frame.width }.max() ?? 200), h = righe.reduce(10) { $0 + $1.frame.height }
        setContentSize(NSSize(width: w, height: h))
        var y = h - 5
        for r in righe { y -= r.frame.height; r.autoresizingMask = []; r.frame = NSRect(x: 0, y: y, width: w, height: r.frame.height); sfondo.addSubview(r) }
        if alto != 0 { posa(x: frame.minX, alto: alto) }
    }
    /// Stesse voci di prima: aggiorno solo a cosa puntano, così suggerimenti e clic restano validi.
    func voci(_ m: NSMenu) { for (r, v) in zip(righe, m.items) { (r as? RigaVoce)?.voce = v } }
    func posa(x: CGFloat, alto a: CGFloat) {
        let v = (schermo ?? NSScreen.main)?.visibleFrame ?? .zero, h = frame.height
        alto = a
        setFrameOrigin(NSPoint(x: max(v.minX + 4, min(x, v.maxX - frame.width - 4)), y: max(v.minY + 4, a - h)))
        invalidateShadow()
    }
}

final class RigaVoce: NSView {
    var voce: NSMenuItem
    let tendina: Tendina, spunte: Bool, testo: NSAttributedString
    var sopra = false
    var x0: CGFloat { spunte ? 28 : 14 }
    var viva: Bool { voce.isEnabled && (voce.action != nil || voce.submenu != nil) }
    var largo: CGFloat { voce.isSeparatorItem ? 0 : x0 + ceil(testo.size().width) + (testo.string.contains("\n") ? 26 : 0) + (voce.submenu != nil ? 36 : 18) }
    init(_ v: NSMenuItem, _ t: Tendina, spunte s: Bool) {
        voce = v; tendina = t; spunte = s
        testo = RigaVoce.leggibile(v)
        super.init(frame: NSRect(x: 0, y: 0, width: 10, height: v.isSeparatorItem ? 11 : max(24, ceil(testo.size().height) + 8)))
        toolTip = v.toolTip
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        setAccessibilityElement(!v.isSeparatorItem); setAccessibilityRole(.menuItem); setAccessibilityLabel(Tendina.nome(v)); setAccessibilityEnabled(viva)
    }
    /// Le scritte senza colore qui verrebbero nere (nel menu di macOS no) e i grigi di sistema troppo scuri.
    static func leggibile(_ v: NSMenuItem) -> NSAttributedString {
        let t = NSMutableAttributedString(attributedString: v.attributedTitle ?? NSAttributedString(string: v.title, attributes: [.font: NSFont.menuFont(ofSize: 0)]))
        let tutto = NSRange(location: 0, length: t.length), grigi: [NSColor] = [.secondaryLabelColor, .tertiaryLabelColor, .disabledControlTextColor]
        t.enumerateAttribute(.foregroundColor, in: tutto) { c, r, _ in
            let c = c as? NSColor
            if c == nil || c.map(grigi.contains) == true { t.addAttribute(.foregroundColor, value: !v.isEnabled || c != nil ? grigioLeggibile : NSColor.labelColor, range: r) }
        }
        let capo = (t.string as NSString).range(of: "\n")
        if capo.location != NSNotFound {      // seconda riga sotto al nome, non sotto all'icona
            let p = NSMutableParagraphStyle(); p.firstLineHeadIndent = 24.5; p.headIndent = 24.5
            t.addAttribute(.paragraphStyle, value: p, range: NSRange(location: NSMaxRange(capo), length: t.length - NSMaxRange(capo)))
        }
        return t
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ r: NSRect) {
        if voce.isSeparatorItem { NSColor.separatorColor.setFill(); NSRect(x: 14, y: 5, width: bounds.width - 28, height: 1).fill(); return }
        let scelto = voce.submenu != nil && (window as? FinestraTendina).map { $0.scelta == Tendina.radice(voce) && tendina.livelli.count > $0.livello + 1 } == true
        if viva && (sopra || scelto) { NSColor.labelColor.withAlphaComponent(0.1).setFill(); NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 0), xRadius: 6, yRadius: 6).fill() }
        let h = testo.size().height; testo.draw(in: NSRect(x: x0, y: (bounds.height - h) / 2, width: bounds.width - x0 - 8, height: h))
        func segno(_ n: String, _ x: CGFloat, _ c: NSColor) { let i = simbolo(n, c, 10); i.draw(in: NSRect(x: x - i.size.width / 2, y: bounds.midY - i.size.height / 2, width: i.size.width, height: i.size.height)) }
        if voce.state == .on { segno("checkmark", 17, .labelColor) }
        if voce.submenu != nil { segno("chevron.right", bounds.width - 15, .secondaryLabelColor) }
    }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func mouseEntered(with e: NSEvent) { sopra = true; needsDisplay = true; tendina.attesa?.invalidate(); if voce.submenu != nil { tendina.apriSotto(self, subito: false) } }
    override func mouseExited(with e: NSEvent) { sopra = false; needsDisplay = true }
    override func mouseDown(with e: NSEvent) { }
    override func mouseUp(with e: NSEvent) { if bounds.contains(convert(e.locationInWindow, from: nil)) { premi() } }
    func premi() { guard viva else { return }; if voce.submenu != nil { tendina.apriSotto(self, subito: true) } else { tendina.premi(voce) } }
    override func accessibilityPerformPress() -> Bool { premi(); return viva }
}

// MARK: - Operazioni in background (barra di avanzamento)
//
// Il ricevitore segna in ~/.claude/semaforo/lavori/<id>.json ogni comando che Claude lancia
// in background. Qui, ogni 3 secondi, controllo se il comando è ancora vivo (chi tiene aperto
// il suo file di uscita) e leggo l'avanzamento dal file di uscita e dai log che il comando scrive:
//   AVANZAMENTO 3/12 clip · nota     (righe stampate apposta dagli script)
//   ffmpeg (Duration + time=)        tqdm / percentuali / [3/12]
// Durante il lavoro: righe di errore = ✗ rossa, avvertimenti = ! arancione.
// A fine lavoro l'esito (codice di uscita) lo leggo dalla notifica che Claude scrive nella sessione.
// La barra non ha un'icona sua: si disegna dentro l'icona del semaforo, alla sua sinistra.

let cartellaLavori = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/semaforo/lavori")
let rossoErrore = NSColor.systemRed
let aranciaAvviso = NSColor.systemOrange
let verdeOk = NSColor.systemGreen

/// "18 MB/s", "6,4 MB/s", "1,2 GB/s"
func velocitaLeggibile(_ b: Double) -> String {
    let (v, u) = b >= 1e9 ? (b / 1e9, "GB/s") : b >= 1e6 ? (b / 1e6, "MB/s") : (b / 1e3, "KB/s")
    return (v < 10 && u != "KB/s" ? String(format: "%.1f", v).replacingOccurrences(of: ".", with: ",") : "\(Int(v.rounded()))") + " " + u
}
let pesoUnita: [String: Double] = ["KB": 1e3, "MB": 1e6, "GB": 1e9, "TB": 1e12]

struct Progresso {
    var frazione: Double? = nil
    var dettaglio = ""
    var nota = ""
    var file: (breve: String, pct: Int, velocita: String)? = nil   // file in corso: "2/208" e la sua percentuale (righe FILE)
    var velocita = ""      // "24 MB/s", se il comando la scrive
    var byte: Double? = nil   // quanto ha già trasferito, se conta in KB/MB/GB/TB: da qui ricavo la velocità
    var fonte = 0          // 2 = righe AVANZAMENTO, 1 = altro, 0 = niente
    var errori: [String] = []
    var avvisi: [String] = []
}

final class Lavoro {
    let id: String
    var titolo: String
    var inizio: Double
    var uscita: String
    var transcript: String
    var fine: Double?
    var esito: String?          // "ok", "errore", "interrotto"
    var codice: Int?
    var errori = 0
    var avvisi = 0
    var ultimoProblema = ""
    var ripresa = false, tsDopo: Double?      // interrotta, ma poi la chat è andata avanti
    var fermata: Bool { esito == "interrotto" || (esito == "errore" && [130, 137, 143, 144].contains(codice ?? 0)) }
    var righeProblemi = Set<String>()
    var progresso = Progresso()
    var fileDettagli: String
    var primoCampione: (t: Double, f: Double)? = nil
    var ultimaFrazione: Double? = nil
    var finePrevista: Double? = nil
    var campioni: [(t: Double, b: Double)] = []   // byte trasferiti negli ultimi 30 secondi
    var velocita = ""            // velocità del trasferimento, "" = non è un trasferimento
    var ultimoControllo: Double = 0
    var inControllo = false
    var freno = ""               // perché rallenta ("" = va al suo passo)
    var ritmo = Andatura()       // a tratti di 20 secondi: colora di giallo la barra quando rallenta (l'avviso usa la sua, più prudente)
    var perSessione = false      // true = una chat di Claude che sta lavorando (non un comando)
    var breve = ""               // per la barra: "passo 2/3"
    var sessione = ""            // la chat che ha lanciato il comando
    var diFinalCut = false       // segue un export di Final Cut
    var media: [String: String] = [:]      // "guarda" o "ascolta" → su che file sta lavorando
    var crea = ""                // che cosa di visivo sta creando ("un video"), "" = altro
    var fuoriBarra = false       // lo mostra già "Export Final Cut": nella barra del semaforo non compare
    var pctPasso: Int?           // chat: percentuale del passo in corso
    var passoMisurato = false    // true = misurata da un'operazione, false = stimata dal tempo

    /// Dal titolo: Claude sta tenendo d'occhio batteria, prestazioni, memoria o dischi? La guardia no: ha già l'occhio.
    static func controlla(_ t: String) -> Bool {
        func c(_ x: String) -> Bool { t.range(of: x, options: [.regularExpression, .caseInsensitive]) != nil }
        let cose = #"(batteria|cpu|gpu|ram|memoria|temperatur\w+|consum[io]|prestazioni|spazio|disco|dischi|archivi\w*)\b"#
        return !c("^guardia") && (c(#"\bmonitor|\bsorvegli|\btengo d.occhio|^(seguo|osservo)\b"#) || c(#"^(batteria|cpu|gpu|ram|memoria|temperatur\w+|consum[io]|prestazioni)\b"#) || c(#"^(controll|misur|seguo)"#) && c(#"\b"# + cose))
    }

    /// Dal titolo, o da quello che il comando scrive adesso ("AVANZAMENTO 12% · scarico la voce"): sta scaricando da Internet?
    /// Aspettare non conta, e lo scarico di una scheda è una copia.
    static func scarica(_ t: String) -> Bool {
        cerca(#"(?i)^\W*(sto )?((ri)?scaric(o|a|are|ando|amento|hiamo)|download(ing)?)\b"#, t) != nil && cerca(#"(?i)\b(sched[ae]|sd|batteria)\b"#, t) == nil
    }
    /// "Scarico il generatore di voci" → "generatore di voci": davanti c'è già scritto Scarica.
    static func cosaScarica(_ t: String) -> String {
        let r = t.replacingOccurrences(of: #"^\W*(sto )?((ri)?scaric\w+|download\w*)\s+((di|del|dello|della|dei|degli|delle|il|lo|la|i|gli|le|un|uno|una)\s+|(dell|l|un)['’])?"#, with: "", options: [.regularExpression, .caseInsensitive]); return r.isEmpty ? t : r
    }
    private lazy var daTitolo = Self.scarica(titolo)
    private var daNota = (nota: "", si: false)
    var scarica: Bool {
        guard attivo, !perSessione, !guardia else { return false }
        if progresso.nota != daNota.nota { daNota = (progresso.nota, Self.scarica(progresso.nota)) }
        return daTitolo || daNota.si
    }

    /// "Monitoraggio della CPU" → "CPU": davanti c'è già scritto Monitora.
    static func cosaMonitora(_ t: String) -> String {
        let r = t.replacingOccurrences(of: #"^(monitoraggio|monitoro|monitora|controllo|sorveglio|sorveglianza|seguo|tengo d.occhio)\s+((di|del|dello|della|dei|degli|delle|il|lo|la|i|gli|le)\s+|(dell|l).)?"#, with: "", options: [.regularExpression, .caseInsensitive])
        guard let a = r.first else { return t }; return r.dropFirst().first?.isUppercase == true ? r : a.lowercased() + r.dropFirst()
    }
    /// Nel menu e nei riquadri si legge che cosa sta monitorando.
    var nome: String { media["controlla"].map { "Monitora: " + $0 } ?? titolo }

    init(id: String, o: [String: Any]) {
        self.id = id
        titolo = o["titolo"] as? String ?? "Operazione"; crea = o["crea"] as? String ?? ""
        for k in ["guarda", "ascolta", "controlla"] { media[k] = o[k] as? String }
        if media["controlla"] == nil, Self.controlla(titolo) { media["controlla"] = titolo }
        if let t = media["controlla"] { media["controlla"] = Self.cosaMonitora(t) }
        inizio = o["inizio"] as? Double ?? 0
        uscita = o["uscita"] as? String ?? ""
        transcript = o["transcript"] as? String ?? ""
        fine = o["fine"] as? Double
        esito = o["esito"] as? String
        codice = o["codice"] as? Int
        errori = o["errori"] as? Int ?? 0
        avvisi = o["avvisi"] as? Int ?? 0
        ultimoProblema = o["ultimo_problema"] as? String ?? ""
        ripresa = o["ripresa"] as? Bool ?? false
        fileDettagli = uscita
        sessione = o["sessione"] as? String ?? ""
        diFinalCut = o["final_cut"] as? Bool ?? false; fuoriBarra = diFinalCut
    }
    /// Il comando sta solo seguendo un export di Final Cut? Lo dice la nota ("Final Cut esporta…") o il titolo.
    /// Gli export fatti da Claude senza Final Cut (ffmpeg) restano nella barra.
    static func segueFinalCut(_ titolo: String, _ nota: String) -> Bool {
        [titolo, nota].contains { cerca(#"(?i)final ?cut\b.*\b(ri)?e[sx]port|e[sx]port.*\b(da|di|in|con) final ?cut"#, $0) != nil }
    }
    /// `inCorso`: Final Cut sta esportando adesso; `file`: cosa sta esportando, da stato.txt.
    /// Intanto un comando che parla di export è un doppione, anche se non nomina Final Cut, salvo quelli di ffmpeg (proxy, clip in serie).
    func guardaFinalCut(nota: String, compagna: Bool, inCorso: Bool, file: String = "") {
        if Self.segueFinalCut(titolo, nota) { diFinalCut = true }
        let tutto = titolo + " " + nota
        let export = inCorso && cerca(#"(?i)\b(ri)?e[sx]port"#, tutto) != nil && (nota.isEmpty || cerca(#"(?i)ffmpeg|\bproxy\b|\bclip\b"#, tutto) == nil)
        // stesso nome del file: è proprio quello, e resta fuori anche quando finisce
        if export, !Self.parole(tutto).isDisjoint(with: Self.parole(file)) { diFinalCut = true }
        fuoriBarra = compagna && (diFinalCut || export)
    }
    static func parole(_ s: String) -> Set<String> {
        Set(s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 3 && Int($0) == nil })
            .subtracting(["export", "esporta", "esportazione", "riesportazione", "final", "video", "progetto", "corso"])
    }
    var attivo: Bool { fine == nil }
    /// Una "guardia" non è un lavoro: tiene d'occhio un'altra operazione (il titolo comincia con "Guardia").
    var guardia: Bool { !perSessione && titolo.lowercased().hasPrefix("guardia") }
    var mancano: Double? {
        guard let p = finePrevista else { return nil }
        return max(0, p - Date().timeIntervalSince1970)
    }
    /// ✗ rossa = errore, ! arancione = avvertimento o interrotta, ✓ verde = finita bene (nil = in corso senza problemi)
    var segno: (String, NSColor)? {
        if ripresa { return ("↻", grigioLeggibile) }
        if errori > 0 || esito == "errore" { return ("✗", rossoErrore) }
        if avvisi > 0 || esito == "interrotto" { return ("!", aranciaAvviso) }
        return attivo ? nil : ("✓", verdeOk)
    }
    var gravita: Int { segno?.0 == "✗" ? 2 : (segno?.0 == "!" ? 1 : 0) }
}

var schemiPronti: [String: NSRegularExpression] = [:]      // prepararli ogni volta costa più che usarli
let schemiChiusi = NSLock()
func cerca(_ schema: String, _ s: String, ultimo: Bool = false) -> [String]? {
    schemiChiusi.lock()
    let pronto = schemiPronti[schema] ?? (try? NSRegularExpression(pattern: schema))
    schemiPronti[schema] = pronto
    schemiChiusi.unlock()
    guard let re = pronto else { return nil }
    let ns = s as NSString
    let tutte = re.matches(in: s, range: NSRange(location: 0, length: ns.length))
    guard let m = ultimo ? tutte.last : tutte.first else { return nil }
    return (0..<m.numberOfRanges).map { i in
        let r = m.range(at: i); return r.location == NSNotFound ? "" : ns.substring(with: r)
    }
}
func numero(_ s: String) -> Double? { Double(s.replacingOccurrences(of: ",", with: ".")) }
func bello(_ x: Double) -> String {
    x.rounded() == x ? String(Int(x)) : String(format: "%.1f", x).replacingOccurrences(of: ".", with: ",")
}
func orologio(_ s: Double) -> String {
    let t = Int(s); let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}
/// Tempo che manca: "<1 min" sotto il minuto, altrimenti "~3 min".
func stima(_ s: Double) -> String { s < 60 ? "<1 min" : "~" + minuti(s) }
/// Tempo che manca e ora di fine: "7 h 30 min · 01:50" (col giorno se è oltre le 24 ore).
func conOra(_ s: Double) -> String {
    let fine = Date().addingTimeInterval(s)
    let f = DateFormatter(); f.locale = Locale(identifier: "it_IT"); f.dateFormat = s > 86400 ? "EEE HH:mm" : "HH:mm"
    return minuti(s) + (s < 60 ? "" : " · " + f.string(from: fine))
}
func minuti(_ s: Double) -> String {
    if s < 60 { return "<1 min" }
    let m = Int((s / 60).rounded())
    return m < 60 ? "\(m) min" : "\(m / 60) h \(m % 60) min"
}

/// Data di modifica chiesta direttamente al sistema: molto più leggera di FileManager.
func modificato(_ path: String) -> Double {
    var x = stat(); guard stat(path, &x) == 0 else { return 0 }
    return Double(x.st_mtimespec.tv_sec) + Double(x.st_mtimespec.tv_nsec) / 1e9
}
/// I .json di una cartella, rileggendo l'elenco solo quando la cartella è cambiata.
var elenchi: [String: (mod: Double, file: [URL])] = [:]
func fileJson(_ c: URL) -> [URL] {
    let m = modificato(c.path)
    if let e = elenchi[c.path], e.mod == m, Date().timeIntervalSince1970 - m > 2 { return e.file }
    let f = ((try? FileManager.default.contentsOfDirectory(at: c, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
    elenchi[c.path] = (m, f); return f
}

func leggiPezzi(_ path: String, coda quanta: UInt64 = 16384) -> (testa: String, coda: String, modificato: Double) {
    guard let h = FileHandle(forReadingAtPath: path) else { return ("", "", 0) }
    defer { try? h.close() }
    let testa = String(decoding: (try? h.read(upToCount: 32768)) ?? Data(), as: UTF8.self)
    let fine = (try? h.seekToEnd()) ?? 0
    try? h.seek(toOffset: fine > quanta ? fine - quanta : 0)
    let coda = String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)
    let mod = modificato(path)
    return (testa, coda, mod)
}

func èErrore(_ r: String) -> Bool {
    cerca(#"(?i)^\s*(\[[^\]]*\]\s*)*(error|errore|fatal|fatale)\b"#, r) != nil
        || cerca(#"(?i)\b(error|errore)\s*:"#, r) != nil
        || r.contains("Traceback (most recent call last)")
        || r.contains("No such file or directory") || r.contains("Permission denied")
}
func èAvviso(_ r: String) -> Bool {
    if r.contains("DeprecationWarning") || r.contains("FutureWarning") { return false }
    return cerca(#"(?i)^\s*(\[[^\]]*\]\s*)*(warning|avviso|attenzione)\b"#, r) != nil
        || cerca(#"(?i)(warning|avviso|attenzione)\s*:"#, r) != nil
}

func analizza(testa: String, coda: String) -> Progresso {
    var p = Progresso()
    let tutteLeRighe = coda.components(separatedBy: CharacterSet(charactersIn: "\r\n"))
        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    // righe FILE 2/208 79% · nome: a che punto è il file in corso (la barra lo alterna al totale)
    let schemaFile = #"^FILE\s+(\d+)\s*/\s*(\d+)\s+(\d{1,3})%(?:\s+([0-9]+(?:[.,][0-9]+)?\s*[KMG]B/s))?"#
    if let u = tutteLeRighe.last(where: { $0.hasPrefix("FILE ") }), let g = cerca(schemaFile, u), let q = Int(g[3]) {
        p.file = ("\(g[1])/\(g[2])", min(100, q), g[4])
    }
    // velocità scritta dal comando (righe FILE, rsync, curl…): l'ultima, solo tra le righe più recenti
    for r in tutteLeRighe.suffix(6).reversed() {
        if let g = cerca(#"([0-9]+(?:[.,][0-9]+)?)\s*([KkMG])i?B/s"#, r, ultimo: true), let v = numero(g[1]), v > 0 {
            p.velocita = velocitaLeggibile(v * (pesoUnita[g[2].uppercased() + "B"] ?? 1)); break
        }
    }
    let righe = tutteLeRighe.filter { cerca(schemaFile, $0) == nil }
    for r in righe where !r.hasPrefix("AVANZAMENTO") {
        if èErrore(r) { p.errori.append(String(r.prefix(100))) }
        else if èAvviso(r) { p.avvisi.append(String(r.prefix(100))) }
    }
    if let ultima = righe.last(where: { !$0.hasPrefix("AVANZAMENTO") }) { p.nota = String(ultima.prefix(80)) }

    // 1. righe AVANZAMENTO a/b [unità] [· nota]  oppure  AVANZAMENTO 45% [nota]
    //    (se dopo l'ultima riga AVANZAMENTO il comando ha scritto altro, la nota è quell'altro)
    let dopo = righe.last.map { !$0.hasPrefix("AVANZAMENTO") } ?? false
    for r in righe.reversed() where r.hasPrefix("AVANZAMENTO") {
        if let g = cerca(#"^AVANZAMENTO\s+([0-9]+(?:[.,][0-9]+)?)\s*/\s*([0-9]+(?:[.,][0-9]+)?)\s*(.*)$"#, r),
           let a = numero(g[1]), let b = numero(g[2]), b > 0 {
            p.frazione = min(1, max(0, a / b)); p.fonte = 2
            var resto = g[3].trimmingCharacters(in: .whitespaces)
            var unita = ""
            if let sep = resto.range(of: "·") {
                unita = resto[..<sep.lowerBound].trimmingCharacters(in: .whitespaces)
                resto = resto[sep.upperBound...].trimmingCharacters(in: .whitespaces)
            } else if !resto.contains(" ") && resto.count <= 10 { unita = resto; resto = "" }
            if let peso = pesoUnita[unita.uppercased()] { p.byte = a * peso }
            p.dettaglio = "\(bello(a)) di \(bello(b))" + (unita.isEmpty ? "" : " \(unita)")
            if !resto.isEmpty && !dopo { p.nota = String(resto.prefix(80)) }
            return p
        }
        if let g = cerca(#"^AVANZAMENTO\s+([0-9]+(?:[.,][0-9]+)?)\s*%\s*·?\s*(.*)$"#, r), let a = numero(g[1]) {
            p.frazione = min(1, max(0, a / 100)); p.fonte = 2
            if !g[2].isEmpty && !dopo { p.nota = String(g[2].prefix(80)) }
            return p
        }
    }
    // 2. ffmpeg: durata del file (l'ultima letta) e time= più recente
    let durata = cerca(#"Duration:\s*(\d+):(\d+):(\d+(?:\.\d+)?)"#, coda, ultimo: true)
              ?? cerca(#"Duration:\s*(\d+):(\d+):(\d+(?:\.\d+)?)"#, testa, ultimo: true)
    if let d = durata, let dh = numero(d[1]), let dm = numero(d[2]), let ds = numero(d[3]) {
        let tot = dh * 3600 + dm * 60 + ds
        for r in righe.reversed() {
            if let g = cerca(#"(?:out_)?time=(\d+):(\d+):(\d+(?:\.\d+)?)"#, r, ultimo: true),
               let h = numero(g[1]), let m = numero(g[2]), let s = numero(g[3]), tot > 0 {
                let t = h * 3600 + m * 60 + s
                p.frazione = min(1, t / tot); p.fonte = 1
                p.dettaglio = "\(orologio(t)) di \(orologio(tot))"
                if let v = cerca(#"speed=\s*([0-9.]+)x"#, r, ultimo: true) { p.dettaglio += " · \(v[1])x" }
                if p.nota.contains("time=") { p.nota = "" }   // la riga grezza di ffmpeg non serve
                return p
            }
        }
    }
    // 3. conteggi [3/12], "3 di 12" e percentuali, dalla riga più recente
    for r in righe.reversed() {
        if let g = cerca(#"\[\s*(\d+)\s*/\s*(\d+)\s*\]"#, r, ultimo: true) ?? cerca(#"\b(\d+)\s+(?:di|of|su)\s+(\d+)\b"#, r, ultimo: true),
           let a = numero(g[1]), let b = numero(g[2]), b > 1, a <= b {
            p.frazione = a / b; p.fonte = 1; p.dettaglio = "\(Int(a)) di \(Int(b))"
            return p
        }
        if let g = cerca(#"(\d{1,3}(?:[.,]\d+)?)\s?%"#, r, ultimo: true), let a = numero(g[1]), a <= 100 {
            p.frazione = a / 100; p.fonte = 1
            return p
        }
    }
    return p
}

/// Il file aperto da un processo su un canale (1 = uscita, 2 = errori). Chiamata diretta al sistema: niente lsof.
func fileAperto(_ pid: Int32, _ fd: Int32) -> String? {
    var i = vnode_fdinfowithpath()
    let n = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
    guard proc_pidfdinfo(pid, fd, PROC_PIDFDVNODEPATHINFO, &i, n) == n else { return nil }
    let p = withUnsafeBytes(of: &i.pvip.vip_path) { b in String(decoding: b.prefix { $0 != 0 }, as: UTF8.self) }
    return p.isEmpty ? nil : p
}
/// Quel file è aperto per scriverci? (FWRITE = 2)
func apertoInScrittura(_ pid: Int32, _ fd: Int32) -> Bool {
    var i = vnode_fdinfowithpath(); let n = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
    return proc_pidfdinfo(pid, fd, PROC_PIDFDVNODEPATHINFO, &i, n) == n && i.pfi.fi_openflags & 2 != 0
}
func tuttiIProcessi() -> [Int32] {
    var v = [Int32](repeating: 0, count: 8192)
    let n = proc_listallpids(&v, Int32(v.count * 4))
    return n > 0 ? v.prefix(Int(n)).filter { $0 > 0 } : []
}
func figliDi(_ pid: Int32) -> [Int32] {
    var v = [Int32](repeating: 0, count: 512)
    let n = proc_listchildpids(pid, &v, Int32(v.count * 4))
    return n > 0 ? v.prefix(Int(n)).filter { $0 > 0 } : []
}
/// Chi scrive in ogni uscita, trovato la volta prima: così non ripasso tutti i processi.
var scrittori: [String: [Int32]] = [:]

/// Il comando è ancora vivo? E in quali file (log) scrivono lui e i suoi sottoprocessi? (solo dalla coda dei lavori)
func controllaComando(uscita: String) -> (vivo: Bool, file: [String]) {
    guard !uscita.isEmpty, let vero = realpath(uscita, nil) else { scrittori[uscita] = nil; return (false, []) }
    let file = String(cString: vero); free(vero)
    func scrive(_ p: Int32) -> Bool { fileAperto(p, 1) == file || fileAperto(p, 2) == file }
    var pids = (scrittori[uscita] ?? []).filter(scrive)
    if pids.isEmpty { pids = tuttiIProcessi().filter(scrive) }
    scrittori[uscita] = pids.isEmpty ? nil : pids
    if pids.isEmpty { return (false, []) }
    var tutti = Set(pids); var daVedere = pids
    while let x = daVedere.popLast() {
        for f in figliDi(x) where !tutti.contains(f) { tutti.insert(f); daVedere.append(f) }
    }
    var log: [String] = []
    for p in tutti { for fd in [Int32(1), 2] {
        guard let f = fileAperto(p, fd), f != file, !f.hasPrefix("/dev/"), !log.contains(f) else { continue }
        var cartella: ObjCBool = false
        if FileManager.default.fileExists(atPath: f, isDirectory: &cartella), !cartella.boolValue { log.append(f) }
    } }
    return (true, log)
}

// MARK: - Pausa data da te (Pausa / Riprendi nel menu)

/// Il segno in pause/<chat>.json trattiene Claude: il ricevitore dei segnali aspetta lì prima della prossima azione.
/// Le operazioni in background si congelano (SIGSTOP) e ripartono dallo stesso punto (SIGCONT).
/// Se il semaforo si chiude o si riapre, tutto riparte: niente resta bloccato.
final class Pausa {
    static let io = Pausa()
    struct Una { var dal: Double; var ferme: [String: [Int32]] = [:]; var continua: [String] = [] }
    var attive: [String: Una] = [:]
    let cartella: URL
    init(_ c: URL = cartellaSessioni.deletingLastPathComponent().appendingPathComponent("pause")) { cartella = c }
    func segno(_ chat: String) -> URL { cartella.appendingPathComponent(chat + ".json") }
    var elenco: URL { cartella.appendingPathComponent("congelati.txt") }
    func congelata(_ id: String) -> Bool { attive.values.contains { $0.ferme[id] != nil } }

    /// Copie, trasferimenti ed export di Final Cut continuano: a metà si rovinano, o cade il collegamento.
    static let daNonFermare: Set = ["cp", "mv", "ditto", "rsync", "dd", "tar", "hdiutil", "diskutil", "asr", "curl", "wget", "scp", "sftp", "ssh", "rclone", "aws", "yt-dlp", "git", "gh"]
    static func siFerma(titolo: String, finalCut: Bool, nomi: [String], rete: Bool, disco: Bool) -> Bool {
        !finalCut && !nomi.isEmpty && !rete && !nomi.contains { daNonFermare.contains($0) } && !(disco && titolo.lowercased().contains("copi"))
    }
    static func nome(_ p: Int32) -> String { var b = [CChar](repeating: 0, count: 256); proc_name(p, &b, 256); return String(cString: b) }
    static func rete(_ p: Int32) -> Bool {
        let passo = MemoryLayout<proc_fdinfo>.stride, quanto = proc_pidinfo(p, PROC_PIDLISTFDS, 0, nil, 0); guard quanto > 0 else { return false }
        var fd = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(quanto) / passo + 8)
        let letto = proc_pidinfo(p, PROC_PIDLISTFDS, 0, &fd, Int32(fd.count * passo)), n = Int32(MemoryLayout<socket_fdinfo>.size)
        for f in fd.prefix(Int(max(0, letto)) / passo) where f.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var s = socket_fdinfo()
            if proc_pidfdinfo(p, f.proc_fd, PROC_PIDFDSOCKETINFO, &s, n) == n, s.psi.soi_kind == Int32(SOCKINFO_TCP), s.psi.soi_proto.pri_tcp.tcpsi_state > 0 { return true }
        }
        return false
    }
    static func disco(_ p: Int32) -> Bool { (0..<64).contains { fileAperto(p, Int32($0))?.hasPrefix("/Volumes/") == true } }

    func metti(_ chat: String, _ op: [(id: String, titolo: String, uscita: String, finalCut: Bool)], poi: @escaping () -> Void = {}) {
        guard attive[chat] == nil, !chat.isEmpty, !chat.contains("/") else { return }
        let ora = Date().timeIntervalSince1970
        try? FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
        guard let d = try? JSONSerialization.data(withJSONObject: ["app": Int(getpid()), "dal": ora]), (try? d.write(to: segno(chat), options: .atomic)) != nil else { return }
        attive[chat] = Una(dal: ora)
        guard !op.isEmpty else { return poi() }
        DispatchQueue.global(qos: .userInitiated).async {
            let uscite = Dictionary(op.map { ($0.id, $0.uscita) }, uniquingKeysWith: { x, _ in x })
            var fermati: [String: [Int32]] = [:], continua: [String] = []
            let pid = processiDi(uscite)
            for o in op {
                let p = pid[o.id] ?? []
                if Self.siFerma(titolo: o.titolo, finalCut: o.finalCut, nomi: p.map { Self.nome($0) }, rete: p.contains(where: Self.rete), disco: p.contains(where: Self.disco)) {
                    for x in p { kill(x, SIGSTOP) }; fermati[o.id] = p      // prima chi comanda, poi i figli
                } else { continua.append(o.titolo) }
            }
            if !fermati.isEmpty {      // un figlio nato proprio in quel momento
                let dopo = processiDi(uscite.filter { fermati[$0.key] != nil })
                for (id, p) in dopo { let nuovi = p.filter { !(fermati[id] ?? []).contains($0) }; for x in nuovi { kill(x, SIGSTOP) }; fermati[id]! += nuovi }
            }
            DispatchQueue.main.async {
                guard self.attive[chat] != nil else { for p in fermati.values { for x in p.reversed() { kill(x, SIGCONT) } }; return poi() }      // hai già ripreso
                self.attive[chat]!.ferme = fermati; self.attive[chat]!.continua = continua; self.annota(); poi()
            }
        }
    }
    /// Restituisce le operazioni ripartite.
    @discardableResult func togli(_ chat: String) -> [String] {
        guard let u = attive.removeValue(forKey: chat) else { return [] }
        for p in u.ferme.values { for x in p.reversed() { kill(x, SIGCONT) } }
        try? FileManager.default.removeItem(at: segno(chat)); annota()
        return Array(u.ferme.keys)
    }
    func annota() {
        let p = attive.values.flatMap { $0.ferme.values.flatMap { $0 } }
        if p.isEmpty { try? FileManager.default.removeItem(at: elenco) } else { try? p.map(String.init).joined(separator: "\n").write(to: elenco, atomically: true, encoding: .utf8) }
    }
    /// All'accensione (e alla chiusura) non resta niente di fermo.
    func liberaTutto() {
        for c in Array(attive.keys) { togli(c) }
        for x in ((try? String(contentsOf: elenco, encoding: .utf8)) ?? "").split(separator: "\n").compactMap({ Int32($0) }) where x > 1 { kill(x, SIGCONT) }
        for f in (try? FileManager.default.contentsOfDirectory(at: cartella, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: f) }
    }
}

// MARK: - Guardia: come capisce se un'operazione è viva, ferma o rallentata

/// I processi di ogni operazione: chi scrive nel suo file di uscita e tutti i suoi figli, dal primo all'ultimo.
func processiDi(_ uscite: [String: String]) -> [String: [Int32]] {
    var file: [String: String] = [:]
    for (id, u) in uscite where !u.isEmpty { if let v = realpath(u, nil) { file[String(cString: v)] = id; free(v) } }
    guard !file.isEmpty else { return [:] }
    var figli: [Int32: [Int32]] = [:], capi: [String: [Int32]] = [:]
    let n = Int32(MemoryLayout<proc_bsdshortinfo>.size)
    for p in tuttiIProcessi() where p > 1 && p != getpid() {
        var b = proc_bsdshortinfo()
        guard proc_pidinfo(p, PROC_PIDT_SHORTBSDINFO, 0, &b, n) == n else { continue }
        figli[Int32(bitPattern: b.pbsi_ppid), default: []].append(p)
        if let id = (fileAperto(p, 1).flatMap { file[$0] }) ?? (fileAperto(p, 2).flatMap { file[$0] }) { capi[id, default: []].append(p) }
    }
    return capi.mapValues { c in
        var v: [Int32] = [], visti = Set<Int32>(), coda = c.sorted()
        while !coda.isEmpty { let p = coda.removeFirst(); if visti.insert(p).inserted { v.append(p); coda += figli[p] ?? [] } }
        return v
    }
}

/// Quanto hanno lavorato i processi di un'operazione fino a questo momento.
struct Vita {
    var cpu: [Int32: Double] = [:], byte: [Int32: Double] = [:], scritto = 0.0
    var attende = false      // c'è uno "sleep" o un server in ascolto: sta fermo apposta
    init(_ pid: [Int32], uscita: String) {
        scritto = ((try? FileManager.default.attributesOfItem(atPath: uscita))?[.size] as? NSNumber)?.doubleValue ?? 0
        var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
        for p in pid {
            var r = rusage_info_v2()
            let ok = withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(p, RUSAGE_INFO_V2, $0) } }
            guard ok == 0 else { continue }
            cpu[p] = Double(r.ri_user_time + r.ri_system_time) * Double(tb.numer) / Double(tb.denom) / 1e9
            byte[p] = Double(r.ri_diskio_bytesread + r.ri_diskio_byteswritten)
            var nome = [CChar](repeating: 0, count: 64); proc_name(p, &nome, 64)
            if String(cString: nome) == "sleep" { attende = true; cpu[p] = nil; byte[p] = nil }
            else if !attende { attende = Self.ascolta(p) }
        }
    }
    static func ascolta(_ p: Int32) -> Bool {
        let passo = MemoryLayout<proc_fdinfo>.stride, quanto = proc_pidinfo(p, PROC_PIDLISTFDS, 0, nil, 0); guard quanto > 0 else { return false }
        var fd = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(quanto) / passo + 8)
        let letto = proc_pidinfo(p, PROC_PIDLISTFDS, 0, &fd, Int32(fd.count * passo)), n = Int32(MemoryLayout<socket_fdinfo>.size)
        for f in fd.prefix(Int(max(0, letto)) / passo) where f.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var s = socket_fdinfo()
            if proc_pidfdinfo(p, f.proc_fd, PROC_PIDFDSOCKETINFO, &s, n) == n, s.psi.soi_kind == Int32(SOCKINFO_TCP), s.psi.soi_proto.pri_tcp.tcpsi_state == 1 { return true }
        }
        return false
    }
    /// Ha fatto qualcosa da `prima` a adesso?
    func lavorato(da prima: Vita) -> Bool {
        if scritto != prima.scritto { return true }
        let c = cpu.reduce(0.0) { $0 + max(0, $1.value - (prima.cpu[$1.key] ?? 0)) }, b = byte.reduce(0.0) { $0 + max(0, $1.value - (prima.byte[$1.key] ?? 0)) }
        return c > 0.1 || b >= 1_000_000 || cpu.keys.contains { prima.cpu[$0] == nil }
    }
}

/// Perché un'operazione rallenta: la causa più probabile, in parole semplici. Si misura solo con la barra gialla (un secondo, in disparte).
struct Freno {
    var internet = true, usaRete = false, disco = "", errori = false, altriSulDisco: [String] = []
    var calore = 0, memoria = 1, risparmio = false      // risparmio = acceso DOPO l'inizio dell'operazione: se c'era già, non è lui
    var sua = 0.0, altri = 0.0, piuPesante = "", core = 14.0      // processori usati: dall'operazione, da tutto il resto
    var frase: String {
        if !internet && usaRete { return "internet non c'è" }
        if errori { return "il disco \(disco) sta dando errori" }
        if calore >= 2 { return "il Mac è troppo caldo e va più piano da solo" }
        if memoria >= 2 { return "la memoria del Mac è quasi piena" }
        if risparmio { return "è attivo il risparmio energetico" }
        if altri >= core * 0.6 { return piuPesante.isEmpty ? "il processore è occupato da altri programmi" : "\(piuPesante) sta usando molto il processore" }
        if sua < 0.3, !disco.isEmpty { return altriSulDisco.isEmpty ? "il disco \(disco) risponde piano" : "il disco \(disco) è usato anche da \(altriSulDisco[0])" }
        if sua < 0.3, usaRete { return "internet è lento, o è lento il sito" }
        return "causa non chiara, forse è una parte più pesante"
    }
    static func processori() -> [Int32: Double] {
        var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb); var v: [Int32: Double] = [:]
        for p in tuttiIProcessi() {
            var i = rusage_info_v2()
            if withUnsafeMutablePointer(to: &i, { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(p, RUSAGE_INFO_V2, $0) } }) == 0 { v[p] = Double(i.ri_user_time + i.ri_system_time) * Double(tb.numer) / Double(tb.denom) / 1e9 }
        }
        return v
    }
    static func nome(_ p: Int32) -> String { var b = [CChar](repeating: 0, count: 256); proc_name(p, &b, 256); return String(cString: b) }
    /// Dura un secondo: mai sul filo principale.
    static func misura(uscita: String, internet: Bool, risparmio: Bool) -> Freno {
        var f = Freno(); f.internet = internet; f.risparmio = risparmio
        f.calore = ProcessInfo.processInfo.thermalState.rawValue; f.core = Double(ProcessInfo.processInfo.activeProcessorCount)
        var m: Int32 = 1, n = 4; if sysctlbyname("kern.memorystatus_vm_pressure_level", &m, &n, nil, 0) == 0 { f.memoria = Int(m) }
        let suoi = Set(processiDi(["x": uscita])["x"] ?? []), t = Date(), prima = processori(); Thread.sleep(forTimeInterval: 1)
        let dopo = processori(), dt = -t.timeIntervalSinceNow; var top = 0.0
        for (p, c) in dopo { guard let a = prima[p] else { continue }; let u = max(0, c - a) / dt; if suoi.contains(p) { f.sua += u } else { f.altri += u; if u > top { top = u; f.piuPesante = nome(p) } } }
        let passo = MemoryLayout<proc_fdinfo>.stride
        for p in suoi {
            let q = proc_pidinfo(p, PROC_PIDLISTFDS, 0, nil, 0); guard q > 0 else { continue }
            var fd = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(q) / passo + 8)
            let l = proc_pidinfo(p, PROC_PIDLISTFDS, 0, &fd, Int32(fd.count * passo)), k = Int32(MemoryLayout<socket_fdinfo>.size)
            for x in fd.prefix(Int(max(0, l)) / passo) {
                if x.proc_fdtype == UInt32(PROX_FDTYPE_VNODE), f.disco.isEmpty, let file = fileAperto(p, x.proc_fd), file.hasPrefix("/Volumes/") { f.disco = file.split(separator: "/").dropFirst().first.map(String.init) ?? "" }
                if x.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET), !f.usaRete { var s = socket_fdinfo(); if proc_pidfdinfo(p, x.proc_fd, PROC_PIDFDSOCKETINFO, &s, k) == k, s.psi.soi_kind == Int32(SOCKINFO_TCP), s.psi.soi_proto.pri_tcp.tcpsi_state == 4 { f.usaRete = true } }
            }
        }
        if !f.disco.isEmpty { let miei = Set(suoi.map(nome) + ["Claude"]); f.altriSulDisco = (dischiInUso().first { $0.disco == f.disco }?.chi ?? []).filter { !miei.contains($0) } }
        return f
    }
}

/// L'andatura di un'operazione, un tratto al minuto: serve a capire se va molto più piano del suo solito.
struct Andatura {
    var tratti: [Double] = [], t0 = 0.0, x0 = -1.0, ultimo = 0.0, tipo = "", detto = false
    /// Torna (adesso, di solito) quando gli ultimi 5 minuti stanno sotto la metà. Se avanza a scatti non è misurabile: meglio zitta che sbagliata.
    mutating func segna(_ ora: Double, _ x: Double, tipo t: String, tratto: Double = 60, ancheFerma: Bool = false) -> (Double, Double)? {
        if t != tipo || x < ultimo || x0 < 0 || ora - t0 > tratto * 3 { self = Andatura(t0: ora, x0: x, ultimo: x, tipo: t); return nil }
        ultimo = x
        guard ora - t0 >= tratto else { return nil }
        tratti.append((x - x0) / (ora - t0)); t0 = ora; x0 = x
        if tratti.count > 40 { tratti.removeFirst() }
        guard tratti.count >= 13 else { return nil }
        let prima = tratti.dropLast(5).sorted(), dopo = tratti.suffix(5), normale = prima[prima.count / 2], adesso = dopo.reduce(0, +) / 5
        guard normale > 0, prima.filter({ $0 > 0 }).count * 10 >= prima.count * 8 else { return nil }
        if adesso > normale * 0.8 { detto = false }
        guard !detto, adesso > 0 || ancheFerma, adesso < normale / 2, dopo.allSatisfy({ $0 < normale * 0.7 }) else { return nil }
        detto = true; return (adesso, normale)
    }
}

struct Seguito {
    var segno: String, dal: Double, errori: Int, avvisato = false
    var vivoAl: Double, vita: Vita? = nil, vitaAlle = 0.0, erroreAl = 0.0, andatura = Andatura()
    /// Da quanto è ferma, se è il caso di avvisare. `muta` = non scrive a che punto è, quindi contano solo i processi.
    func ferma(_ ora: Double, muta: Bool, soglia: Double) -> (da: Double, lavora: Bool)? {
        if avvisato { return nil }
        if muta { return vita == nil || vita!.attende || vita!.cpu.isEmpty || ora - vivoAl < soglia * 2 ? nil : (ora - vivoAl, false) }
        if ora - max(dal, vivoAl) >= soglia { return (ora - max(dal, vivoAl), false) }
        return ora - dal >= soglia * 6 ? (ora - dal, true) : nil      // i processi lavorano ma non avanza da mezz'ora
    }
}

/// Avviso sull'iPhone: un promemoria iCloud creato da "Avviso Telefono", l'app che ha il permesso Promemoria. Solo se non sei al Mac.
enum Telefono {
    static let app = URL(fileURLWithPath: NSHomeDirectory() + "/Applications/Avviso Telefono.app")
    static var cEra: Bool { FileManager.default.fileExists(atPath: app.path) }
    static var esito: String { (try? String(contentsOf: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    static let file = cartellaLavori.deletingLastPathComponent().appendingPathComponent("telefono.txt")
    static var mandati: [String: Double] = [:]
    static func manda(_ titolo: String, _ testo: String, subito: Bool = false) {
        let t = titolo.lowercased(), ora = Date().timeIntervalSince1970
        guard cEra, UserDefaults.standard.bool(forKey: "telefono") else { return }
        if !subito, t.hasPrefix("internet") || t.hasPrefix("impegno") || Ritorno.fermoDa < 120 || ora - (mandati[titolo] ?? 0) < 600 { return }
        mandati = mandati.filter { ora - $0.value < 600 }; mandati[titolo] = ora
        try? FileManager.default.removeItem(at: file)
        let c = NSWorkspace.OpenConfiguration(); c.arguments = [file.path, titolo, testo, "15"]
        c.createsNewApplicationInstance = true; c.activates = false; c.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: app, configuration: c) { _, _ in }
    }
}

/// Ferma un comando in background: solo i processi che scrivono proprio nel suo file di uscita.
func fermaComando(uscita: String) {
    guard !uscita.isEmpty, let vero = realpath(uscita, nil) else { return }
    let file = String(cString: vero); free(vero)
    for p in tuttiIProcessi() where p > 1 && p != getpid() && (fileAperto(p, 1) == file || fileAperto(p, 2) == file) { kill(p, SIGTERM) }
}

/// Esito scritto da Claude nella sessione quando il comando finisce: (stato, codice di uscita).
func cercaEsito(id: String, transcript: String) -> (String, Int?)? {
    guard !transcript.isEmpty else { return nil }
    let (_, coda, _) = leggiPezzi(transcript, coda: 1_000_000)
    guard let r = coda.range(of: "<task-id>\(id)</task-id>", options: .backwards) else { return nil }
    let pezzo = String(coda[r.lowerBound...].prefix(900))
    guard let stato = cerca(#"<status>(\w+)</status>"#, pezzo)?[1] else { return nil }
    let codice = cerca(#"exit code (-?\d+)"#, pezzo).flatMap { Int($0[1]) }
    return (stato, codice)
}

func iconaBarra(_ f: Double?, passo: Int, colore: NSColor, pieno: NSColor? = nil, dentroColore: NSColor? = nil, larghezza: CGFloat = 30) -> NSImage {
    NSImage(size: NSSize(width: larghezza, height: 12), flipped: false) { _ in
        let corpo = NSRect(x: 0.75, y: 2.25, width: larghezza - 1.5, height: 7.5)
        let bordo = NSBezierPath(roundedRect: corpo, xRadius: 3.75, yRadius: 3.75)
        colore.setStroke(); bordo.lineWidth = 1.2; bordo.stroke()
        let dentro = corpo.insetBy(dx: 2, dy: 2)
        (pieno ?? dentroColore ?? colore).setFill()
        if pieno != nil || f != nil {
            let w = pieno != nil ? dentro.width : max(dentro.height, dentro.width * CGFloat(f ?? 0))
            NSBezierPath(roundedRect: NSRect(x: dentro.minX, y: dentro.minY, width: w, height: dentro.height),
                         xRadius: dentro.height / 2, yRadius: dentro.height / 2).fill()
        } else {
            let w = dentro.width * 0.35
            let fase = passo % 16
            let pos = CGFloat(fase < 8 ? fase : 16 - fase) / 8
            NSBezierPath(roundedRect: NSRect(x: dentro.minX + (dentro.width - w) * pos, y: dentro.minY, width: w, height: dentro.height),
                         xRadius: dentro.height / 2, yRadius: dentro.height / 2).fill()
        }
        return true
    }
}

/// Quanto accorciare le icone vicino alla tacca: 0 = tutto intero, 1 = Export corto, 2 = corto anche il Semaforo.
/// spazio = dalla tacca al bordo destro delle due icone; macOS aggiunge 8 punti a ognuna. Per tornare larghe servono 12 punti in più, così non ballano.
func livelloSpazio(_ spazio: Double, export e: (piena: Double, corta: Double), semaforo s: (piena: Double, corta: Double), prima: Int) -> Int {
    func posto(_ w: Double) -> Double { w > 0 ? w + 8 : 0 }
    func cista(_ l: Int, _ w: Double) -> Bool { spazio - w >= (l < prima ? 16 : 4) }
    if cista(0, posto(e.piena) + posto(s.piena)) { return 0 }
    if e.piena > e.corta, cista(1, posto(e.corta) + posto(s.piena)) { return 1 }
    return 2
}
let canaleSpazio = Notification.Name("com.semaforo.barre.spazio")
func diSpazio(_ s: String) { DistributedNotificationCenter.default().postNotificationName(canaleSpazio, object: s, userInfo: nil, deliverImmediately: true) }

/// "62% · ~2 h 48 min" → "62%": quando lo spazio è poco il tempo che manca resta solo nel menu.
func senzaTempo(_ s: String) -> String {
    guard let r = s.range(of: " · ", options: .backwards), s[r.upperBound...].hasPrefix("~") || s[r.upperBound...].hasPrefix("<") || s[r.upperBound...] == "quasi" else { return s }
    return String(s[..<r.lowerBound])
}

/// Quello che va disegnato a sinistra del semaforo.
struct PezzoBarra {
    var frazione: Double?
    var pieno: NSColor?          // barra piena colorata a lavoro finito
    var testo: String
    var segno: (String, NSColor)?
    var chiave: String
    var aiuto: String
    var alfa: CGFloat = 1        // < 1 = grigia: è solo il passo o il file in corso
    var testoMinimo = ""         // quando il testo alterna: lo spazio per il più lungo, così l'icona non cambia larghezza
    var lenta = false            // va molto più piano del suo solito: riempimento giallo
    var minimoCorto = ""         // lo stesso, per la versione corta
    var corto: PezzoBarra { var p = self; p.testo = senzaTempo(testo); p.testoMinimo = minimoCorto; return p }
}

/// Font di sistema stretto (condensed), con le cifre tutte della stessa larghezza così il testo non balla.
var fontPronti: [CGFloat: NSFont] = [:]      // sono una decina in tutto: crearli costava più che usarli
func fontStretto(_ corpo: CGFloat, _ peso: NSFont.Weight) -> NSFont {
    guard Thread.isMainThread else { return nuovoFontStretto(corpo, peso) }
    let k = corpo * 100 + peso.rawValue
    if let f = fontPronti[k] { return f }
    let f = nuovoFontStretto(corpo, peso); fontPronti[k] = f; return f
}
func nuovoFontStretto(_ corpo: CGFloat, _ peso: NSFont.Weight) -> NSFont {
    let f = NSFont.systemFont(ofSize: corpo, weight: peso, width: .condensed)
    let d = f.fontDescriptor.addingAttributes([.featureSettings: [[
        NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
        NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector]]])
    return NSFont(descriptor: d, size: corpo) ?? f
}

/// Riga delle operazioni: [barra] 62% · ~3 min !   (piccola = quando sotto c'è la mini barra)
var barrettaPiccola: CGFloat = 24
/// La barra di avanzamento resta: solo crediti e contesto sono diventati icone. false = solo la scritta.
let conBarretta = true
func rigaBarra(_ p: PezzoBarra, passo: Int, colore: NSColor, piccola: Bool) -> NSImage {
    let font = fontStretto(piccola ? 9.5 : 12.5, piccola ? .medium : .regular)
    let testo = NSAttributedString(string: p.testo, attributes: [.font: font, .foregroundColor: colore])
    // il segno ✓ ✗ ! è disegnato a parte: così non sposta i numeri
    let segno = p.segno.map { NSAttributedString(string: $0.0, attributes: [.font: fontStretto(piccola ? 10.5 : 14, .heavy), .foregroundColor: $0.1]) }
    let xSegno = p.testo.isEmpty ? 0 : testo.size().width + (piccola ? 2.5 : 3.5)
    let minimo = NSAttributedString(string: p.testoMinimo, attributes: [.font: font]).size().width
    let tw = ceil(max(segno.map { xSegno + $0.size().width } ?? testo.size().width, minimo))
    let bw: CGFloat = !conBarretta ? 0 : piccola ? barrettaPiccola : 34, bh: CGFloat = piccola ? font.capHeight * 12 / 8.3 : 12   // circa 8,3 su 12 = la parte disegnata: alta come le cifre
    let dopo: CGFloat = !conBarretta ? 0 : piccola ? 4 : 5
    let alt = max(bh, ceil(NSAttributedString(string: "0", attributes: [.font: font]).size().height))
    let centro = piccola ? alt - 5.4 : alt / 2      // barra, numeri e segno sono tutti centrati su questa linea
    return NSImage(size: NSSize(width: bw + (tw > 0 ? dopo + tw : 0), height: alt), flipped: false) { _ in
        let cg = NSGraphicsContext.current!.cgContext
        cg.setAlpha(p.alfa)
        if conBarretta { iconaBarra(p.frazione, passo: passo, colore: colore, pieno: p.pieno, dentroColore: p.lenta ? Colori.giallo : nil, larghezza: bw * 12 / bh)
            .draw(in: NSRect(x: 0, y: centro - bh / 2, width: bw, height: bh)) }
        cg.textMatrix = .identity
        cg.textPosition = CGPoint(x: bw + dopo, y: centro - font.capHeight / 2)
        CTLineDraw(CTLineCreateWithAttributedString(testo), cg)
        if let segno {
            let l = CTLineCreateWithAttributedString(segno), r = CTLineGetBoundsWithOptions(l, .useGlyphPathBounds)
            cg.textPosition = CGPoint(x: bw + dopo + xSegno, y: centro - r.midY)
            CTLineDraw(l, cg)
        }
        return true
    }
}

/// Crediti e contesto. Primo posto: crediti, alterna ogni 3,5 s le 5 ore (bianca) e la settimana (verde).
/// Secondo posto: contesto (blu). Rossa/gialla quando ne resta meno del 20%. A zero: al posto della barretta
/// la sua icona (gettone bianco, gettone verde, memoria blu) e quando si ricarica.
struct StatoConsumi {
    var ore5: Int?
    var sett: Int?
    var contesto: Int?
    var reset5: Date?
    var resetSett: Date?
    var riassuntoTra: Double? = nil
}

let verdeSettimana = Colori.verde
let sogliaContestoPieno = 3      // contesto che resta prima del riassunto automatico: sotto il 3% = finito
let puntoRiassunto = 0.92         // al 92% della finestra Claude riassume la chat: è il "reset" del contesto

/// Quanto manca al riassunto della chat (stimato dalla velocità con cui si riempie): "~4 min", "~40 sec".
func tempoRiassunto(_ secondi: Double?) -> String {
    guard let s = secondi else { return "a breve" }
    if s <= 0 { return "ora" }
    if s < 60 { return "~\(Int(s)) sec" }
    if s < 3600 { return "~\(max(1, Int(s / 60))) min" }
    return "~\(Int(s / 3600)) h"
}

/// SF Symbol colorato.
/// L'ultimo messaggio scritto da una persona dopo "dal" viene dal telefono? nil = non trovato.
/// All'inizio di un turno Claude scrive da dove arriva (clientPlatform). Per quelli mandati mentre lavora no, ma si riconoscono:
/// dal telefono il testo è un elenco di pezzi con un codice diverso (non "versione 4"), e la riga di arrivo in coda non ha il testo.
func arrivaDalTelefono(_ path: String, dal: Double, quanta: UInt64) -> (telefono: Bool, alle: Double)? {
    // si guardano i byte: diventano testo solo le poche righe che servono
    guard let h = FileHandle(forReadingAtPath: path) else { return nil }; defer { try? h.close() }
    guard let peso = try? h.seekToEnd() else { return nil }; try? h.seek(toOffset: peso > quanta ? peso - quanta : 0)
    guard let d = try? h.readToEnd() else { return nil }
    let segni = ["\"clientPlatform\"", "\"queued_command\"", "\"enqueue\""].map { Array($0.utf8) }; var buone: [String] = []
    d.withUnsafeBytes { b in guard let base = b.baseAddress else { return }; var i = 0
        while i < b.count { let n = memchr(base + i, 10, b.count - i).map { base.distance(to: UnsafeRawPointer($0)) - i } ?? b.count - i
            if n > 0, segni.contains(where: { memmem(base + i, n, $0, $0.count) != nil }) { buone.append(String(decoding: UnsafeRawBufferPointer(start: base + i, count: n), as: UTF8.self)) }; i += n + 1 } }
    var meglio: (telefono: Bool, alle: Double)? = nil, righe = 0
    for r in buone.reversed() {
        let utente = r.contains("\"clientPlatform\"") && r.contains("\"type\":\"user\""), aggiunto = r.contains("\"queued_command\"")
        guard utente || aggiunto || (r.count < 400 && r.contains("\"enqueue\"")) else { continue }
        guard let o = (try? JSONSerialization.jsonObject(with: Data(r.utf8))) as? [String: Any], let t = (o["timestamp"] as? String).map(Archivio.dataISO), t > 0 else { continue }
        var tel: Bool? = nil
        if o["type"] as? String == "user", (o["origin"] as? [String: Any])?["kind"] as? String == "human", let da = o["clientPlatform"] as? String { tel = ["ios", "android"].contains(da) }
        else if let a = o["attachment"] as? [String: Any], a["type"] as? String == "queued_command", (a["origin"] as? [String: Any])?["kind"] as? String == "human" {
            tel = a["prompt"] is [Any] && (a["source_uuid"] as? String ?? "").dropFirst(14).first != "4"
        } else if o["type"] as? String == "queue-operation", o["operation"] as? String == "enqueue", o["content"] == nil { tel = true }      // appena arrivato: provvisorio
        guard let tel else { continue }
        // la riga certa e quella di arrivo hanno quasi la stessa ora: vince la certa
        let certa = o["type"] as? String != "queue-operation"
        if meglio == nil || t > meglio!.alle + 0.2 || (certa && abs(t - meglio!.alle) <= 0.2) { meglio = (tel, t) }
        righe += 1; if righe >= 12 || (o["type"] as? String == "user") { break }
    }
    return meglio.flatMap { $0.alle < dal ? nil : $0 }
}

/// Il telefono del Remote Control: a riposo è al centro; con un comando dal telefono scende in basso e tre ondine salgono.
/// Il numero sta sempre al centro, quindi non si sposta mai.
/// I simboli di sistema crescono a scatti: per le misure intermedie li scalo io.
func ingrandita(_ i: NSImage, _ k: CGFloat) -> NSImage {
    NSImage(size: NSSize(width: i.size.width * k, height: i.size.height * k), flipped: false) { r in i.draw(in: r); return true }
}
func iconaTelefono(_ colore: NSColor, numero: Int, fase: Double?, accese: Int = 0, onde: Bool = false) -> NSImage {
    let ic = ingrandita(simbolo("iphone", colore, 9.5), 1.035)      // riempie quanto la foglia dell'impegno
    let n = NSAttributedString(string: numero > 1 ? "\(numero)" : "", attributes: [
        .font: fontStretto(10, .semibold), .foregroundColor: colore])
    let w: CGFloat = 13
    return NSImage(size: NSSize(width: w + (numero > 1 ? ceil(n.size().width) - 0.5 : 0), height: 22), flipped: false) { _ in
        ic.draw(in: NSRect(x: (w - ic.size.width) / 2, y: onde ? 0 : 11.51 - ic.size.height / 2, width: ic.size.width, height: ic.size.height))
        n.draw(at: NSPoint(x: w - 0.5, y: 4.4))      // misurato (--misura)
        if onde { for i in 0..<3 {
            let f = (fase ?? 0) - Double(i) * 0.16
            let a = fase == nil ? (i < accese ? 1 : 0) : f < 0 ? 0 : (f < 0.12 ? f / 0.12 : max(0, 1 - (f - 0.12) / 0.42))
            let p = NSBezierPath(); p.lineWidth = 1.2; p.lineCapStyle = .round
            p.appendArc(withCenter: NSPoint(x: w / 2, y: ic.size.height - 1.5), radius: 2.4 + CGFloat(i) * 2.5, startAngle: 48, endAngle: 132)
            colore.withAlphaComponent(CGFloat(a)).setStroke(); p.stroke()
        } }
        return true
    }
}

/// Il cursore di Claude: freccia arancione, alta "alto" punti e centrata in "centro".
func disegnaCursore(alto: CGFloat, centro: NSPoint, alfa: CGFloat = 1) {
    let p = NSBezierPath(), k = (alto - 0.8) / 10.6; p.lineJoinStyle = .round; p.lineWidth = 0.8
    for (n, q) in [(0, 0), (0, 9.4), (2.2, 7.4), (3.7, 10.6), (5.3, 9.9), (3.9, 6.8), (6.9, 6.8)].enumerated() {
        let z = NSPoint(x: centro.x + (CGFloat(q.0) - 3.45) * k, y: centro.y + (5.3 - CGFloat(q.1)) * k); n == 0 ? p.move(to: z) : p.line(to: z)
    }
    p.close()
    // riempimento e bordo insieme, così da smorzata non si vede il contorno doppio
    let g = NSGraphicsContext.current?.cgContext; g?.saveGState(); g?.setAlpha(alfa); g?.beginTransparencyLayer(auxiliaryInfo: nil)
    NSColor.systemOrange.setFill(); NSColor.systemOrange.setStroke(); p.fill(); p.stroke()
    g?.endTransparencyLayer(); g?.restoreGState()
}
/// Da solo: grande come l'icona dell'impegno.
func iconaCursore(alfa: CGFloat = 1) -> NSImage {
    NSImage(size: NSSize(width: 9, height: 22), flipped: false) { _ in disegnaCursore(alto: 11.8, centro: NSPoint(x: 4.5, y: 11), alfa: alfa); return true }
}

var simboliPronti: [String: NSImage] = [:]      // già preparati: cercarli ogni volta costa
func simbolo(_ nome: String, _ colore: NSColor, _ punti: CGFloat, peso: NSFont.Weight = .semibold) -> NSImage {
    let k = "\(nome)|\(colore)|\(punti)|\(peso.rawValue)"
    if let i = simboliPronti[k] { return i }
    let i = nuovoSimbolo(nome, colore, punti, peso: peso)
    if simboliPronti.count > 100 { simboliPronti = [:] }
    simboliPronti[k] = i; return i
}
let violaAtomo = NSColor(srgbRed: 0.83, green: 0.56, blue: 1, alpha: 1)
/// La luna dello stop a fine sessione, alta quanto le altre icone.
func disegnoLuna(_ colore: NSColor, _ punti: CGFloat) -> NSImage {
    let u = punti * 1.18 / 28
    return NSImage(size: NSSize(width: 28 * u, height: 28 * u), flipped: false) { q in
        colore.set(); let fuori = NSBezierPath(rect: q); fuori.append(NSBezierPath(ovalIn: NSRect(x: 10.5 * u, y: 8 * u, width: 23 * u, height: 23 * u))); fuori.windingRule = .evenOdd; fuori.addClip()
        NSBezierPath(ovalIn: q).fill(); return true
    }
}
/// L'atomo di Ultracode, disegnato: due orbite spesse e il nucleo pieno, staccati tra loro così si legge anche in piccolo.
func disegnoAtomo(_ colore: NSColor, _ punti: CGFloat) -> NSImage {
    let L = ceil(punti * 1.27)
    return NSImage(size: NSSize(width: L, height: L), flipped: false) { _ in
        let u = L / 28
        colore.set()
        for g in [45.0, -45.0] {
            let t = NSAffineTransform(); t.translateX(by: L / 2, yBy: L / 2); t.rotate(byDegrees: g)
            let o = NSBezierPath(ovalIn: NSRect(x: -14.2 * u, y: -5.9 * u, width: 28.4 * u, height: 11.8 * u)); o.transform(using: t as AffineTransform); o.lineWidth = 2.5 * u; o.stroke()
        }
        NSBezierPath(ovalIn: NSRect(x: L / 2 - 3.1 * u, y: L / 2 - 3.1 * u, width: 6.2 * u, height: 6.2 * u)).fill()
        return true
    }
}
/// Battito: Claude sta monitorando qualcosa. Quello di Apple è sottile e piccolo: questo ha il tratto delle altre icone e la riga a metà esatta.
func disegnoBattito(_ colore: NSColor, _ punti: CGFloat) -> NSImage {
    let k = punti / 11.5
    return NSImage(size: NSSize(width: 14 * k, height: 12 * k), flipped: false) { _ in
        guard let g = NSGraphicsContext.current?.cgContext else { return false }
        g.scaleBy(x: k, y: k); colore.set()
        let q = NSBezierPath(); q.lineWidth = 1.9; q.lineCapStyle = .round; q.lineJoinStyle = .round
        q.move(to: NSPoint(x: 1, y: 6))
        for (x, y) in [(3.4, 6), (5.4, 10.9), (8.6, 1.1), (10.6, 6), (13, 6)] as [(CGFloat, CGFloat)] { q.line(to: NSPoint(x: x, y: y)) }
        q.stroke(); return true
    }
}
/// Freccia circolare all'indietro: Claude cerca nelle sessioni precedenti. Il cerchio sta al centro esatto, grande come il globo (nel simbolo di Apple la punta lo spinge in basso).
func disegnoRitroso(_ colore: NSColor, _ punti: CGFloat) -> NSImage {
    let k = punti / 11.5
    return NSImage(size: NSSize(width: 13 * k, height: 13 * k), flipped: false) { _ in
        guard let g = NSGraphicsContext.current?.cgContext else { return false }
        g.scaleBy(x: k, y: k); colore.set()
        let c = NSPoint(x: 6.5, y: 6.5), r: CGFloat = 4.95, fine: CGFloat = 118
        let q = NSBezierPath(); q.lineWidth = 2; q.lineCapStyle = .round
        q.appendArc(withCenter: c, radius: r, startAngle: 192, endAngle: 360 + fine - 4); q.stroke()
        let a = fine * .pi / 180, d = NSPoint(x: -sin(a), y: cos(a)), n = NSPoint(x: cos(a), y: sin(a)), b = NSPoint(x: c.x + r * n.x, y: c.y + r * n.y)      // d = verso della freccia, n = verso l'esterno
        let p = NSBezierPath(); p.lineJoinStyle = .round; p.lineWidth = 0.8
        p.move(to: NSPoint(x: b.x + 2.3 * n.x, y: b.y + 2.3 * n.y)); p.line(to: NSPoint(x: b.x - 2.6 * n.x, y: b.y - 2.6 * n.y)); p.line(to: NSPoint(x: b.x + 4 * d.x - 0.7 * n.x, y: b.y + 4 * d.y - 0.7 * n.y)); p.close(); p.fill(); p.stroke()
        return true
    }
}
/// Due stelline: Claude crea qualcosa da vedere. In piccolo (due righe) le punte sono un filo più piene, se no sparivano.
func disegnoStelle(_ colore: NSColor, _ punti: CGFloat) -> NSImage {
    let k = punti / 11.5, pieno: CGFloat = punti < 9 ? 0.21 : 0.16
    return NSImage(size: NSSize(width: 13.6 * k, height: 13.6 * k), flipped: false) { _ in
        colore.set()
        for s in [(5.7, 5.7, 5.6), (10.1, 10.0, 3.4)] {
            let x = CGFloat(s.0) * k, y = CGFloat(s.1) * k, r = CGFloat(s.2) * k, m = r * pieno, q = NSBezierPath()
            q.move(to: NSPoint(x: x, y: y + r))
            for (p, z) in [(NSPoint(x: x + r, y: y), NSPoint(x: x + m, y: y + m)), (NSPoint(x: x, y: y - r), NSPoint(x: x + m, y: y - m)), (NSPoint(x: x - r, y: y), NSPoint(x: x - m, y: y - m)), (NSPoint(x: x, y: y + r), NSPoint(x: x - m, y: y + m))] { q.curve(to: p, controlPoint1: z, controlPoint2: z) }
            q.close(); q.fill()
        }
        return true
    }
}
/// Il segno del terminale ">_": Claude agisce sul Mac. Senza trattino è la metà spenta del lampeggio, grande uguale: così il resto non si muove.
func disegnoTerminale(_ colore: NSColor, _ punti: CGFloat, trattino: Bool) -> NSImage {
    let k = punti / 11.5
    return NSImage(size: NSSize(width: 13 * k, height: 11 * k), flipped: false) { _ in
        colore.set()
        func linea(_ p: [(CGFloat, CGFloat)]) {
            let q = NSBezierPath(); q.lineWidth = 2.1 * k; q.lineCapStyle = .round; q.lineJoinStyle = .round
            for (i, x) in p.enumerated() { let z = NSPoint(x: x.0 * k, y: x.1 * k); if i == 0 { q.move(to: z) } else { q.line(to: z) } }
            q.stroke()
        }
        linea([(1.2, 9.8), (5.7, 5.5), (1.2, 1.2)])
        if trattino { linea([(7.6, 1.2), (11.8, 1.2)]) }
        return true
    }
}
/// Disco esterno con la freccia che ci scrive dentro. Senza freccia è la metà spenta del lampeggio.
func disegnoDisco(_ colore: NSColor, _ punti: CGFloat, segno: String) -> NSImage {
    let k = punti / 12.3      // largo e alto come lente, globo e terminale
    return NSImage(size: NSSize(width: 14 * k, height: 11.5 * k), flipped: false) { _ in
        guard let c = NSGraphicsContext.current else { return false }
        c.cgContext.scaleBy(x: k, y: k); colore.set()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: 14, height: 4.6), xRadius: 1.6, yRadius: 1.6).fill()
        c.saveGraphicsState(); c.compositingOperation = .destinationOut
        NSBezierPath(ovalIn: NSRect(x: 10.2, y: 1.5, width: 1.7, height: 1.7)).fill(); c.restoreGraphicsState()
        let q = NSBezierPath(); q.lineWidth = 1.8; q.lineCapStyle = .round; q.lineJoinStyle = .round
        func linea(_ p: (CGFloat, CGFloat)...) { q.move(to: NSPoint(x: p[0].0, y: p[0].1)); p.dropFirst().forEach { q.line(to: NSPoint(x: $0.0, y: $0.1)) } }
        switch segno {
        case "disco": NSColor.systemOrange.set(); linea((7, 10.6), (7, 6.5)); linea((4.7, 8.8), (7, 6.5), (9.3, 8.8))
        case "disco-ok": NSColor.systemGreen.set(); linea((4.2, 8.4), (6.2, 6.5), (10, 10.6))
        case "disco-x": NSColor.systemGray.set(); linea((5, 10.6), (9, 6.6)); linea((5, 6.6), (9, 10.6))
        case "disco-err": rossoErrore.set(); linea((7, 10.6), (7, 8.5)); NSBezierPath(ovalIn: NSRect(x: 6, y: 5.3, width: 2, height: 2)).fill()
        default: break      // metà spenta del lampeggio
        }
        q.stroke()
        return true
    }
}
/// Nel menu i simboli di macOS sono più sottili e hanno aria intorno: i nostri si disegnano un filo più piccoli, nello stesso riquadro, se no sembrano più grandi.
func simboloMenu(_ nome: String, _ colore: NSColor) -> NSImage {
    if nome == "luna" || nome == "stelle" { let s = simbolo(nome, colore, 11), i = NSImage(size: s.size, flipped: false) { s.draw(in: $0); return true }; i.accessibilityDescription = nome; return i }
    guard ["terminale", "ritroso"].contains(nome) else { return simbolo(nome, colore, 11) }
    let s = simbolo(nome, colore, nome == "terminale" ? 9.8 : 10.1), d = disegnoVero(s)
    return NSImage(size: NSSize(width: 14, height: 14), flipped: false) { _ in s.draw(at: NSPoint(x: 7 - d.midX, y: 7 - d.midY), from: .zero, operation: .sourceOver, fraction: 1); return true }
}
func nuovoSimbolo(_ nome: String, _ colore: NSColor, _ punti: CGFloat, peso: NSFont.Weight = .semibold) -> NSImage {
    if nome == "atomo" { return disegnoAtomo(colore, punti) }
    if nome == "luna" { return disegnoLuna(colore, punti) }
    if nome.hasPrefix("disco") { return disegnoDisco(colore, punti, segno: nome) }
    if nome == "ritroso" { return disegnoRitroso(colore, punti) }
    if nome == "waveform.path.ecg" { return disegnoBattito(colore, punti) }
    if nome.hasPrefix("stelle") { return disegnoStelle(colore, punti) }
    if nome.hasPrefix("terminale") { return disegnoTerminale(colore, punti, trattino: nome == "terminale") }
    guard let s = NSImage(systemSymbolName: nome, accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: punti, weight: peso)) else {
        return NSImage(size: NSSize(width: punti, height: punti))
    }
    return NSImage(size: s.size, flipped: false) { r in
        s.draw(in: r)
        colore.set()
        r.fill(using: .sourceAtop)
        return true
    }
}

/// Quando si ricarica: "ven", "18:00", "tra 59 min", "tra 59 sec".
func tempoReset(_ d: Date?) -> String {
    guard let d else { return "" }
    let s = d.timeIntervalSinceNow
    if s <= 0 { return "ora" }
    if s < 60 { return "\(Int(s)) sec" }
    return (Calendar.current.isDateInToday(d) ? OreReset.oggi : OreReset.altro).string(from: d)
}
enum OreReset {
    static let oggi = nuovo("HH:mm"), altro = nuovo("EEE HH:mm")
    static func nuovo(_ f: String) -> DateFormatter { let d = DateFormatter(); d.locale = Locale(identifier: "it_IT"); d.dateFormat = f; return d }
}

/// Crediti o contesto: [icona] 28%, oppure, quando sono finiti, [icona] 18:00. I colori dicono lo stato.
/// Cambiano di rado: si tengono pronti gli ultimi, invece di ricomporre la scritta a ogni lampeggio.
var postiPronti: [String: NSImage] = [:]
func postoConsumo(_ v: Int?, ruolo: NSColor, basso: NSColor, esaurito: Bool, icona: String, dopo: String) -> NSImage {
    guard Thread.isMainThread else { return nuovoPosto(v, ruolo: ruolo, basso: basso, esaurito: esaurito, icona: icona, dopo: dopo) }
    let k = "\(v ?? -1)|\(esaurito ? dopo : "")|\(icona)|\(ruolo.hash)|\(basso.hash)|\(esaurito)"
    if let i = postiPronti[k] { return i }
    let i = nuovoPosto(v, ruolo: ruolo, basso: basso, esaurito: esaurito, icona: icona, dopo: dopo)
    if postiPronti.count >= 24 { postiPronti = [:] }
    postiPronti[k] = i; return i
}
func nuovoPosto(_ v: Int?, ruolo: NSColor, basso: NSColor, esaurito: Bool, icona: String, dopo: String) -> NSImage {
    let font = fontStretto(9, .semibold)
    let alt = ceil(font.ascender - font.descender)
    // il contesto resta giallo anche quando è finito (tornava blu); i crediti finiti riprendono il loro colore, perché mostrano quando tornano
    let c = (v ?? 100) < sogliaConsumi && (!esaurito || icona.hasPrefix("bubble")) ? basso : ruolo
    let ic = simbolo(icona, c, 9.5)
    let t = NSAttributedString(string: esaurito ? dopo : v.map { "\($0)%" } ?? "–", attributes: [.font: font, .foregroundColor: c])
    // stessa larghezza per gettone e fumetto: così le due percentuali, una sopra l'altra, partono dallo stesso punto
    let lw: CGFloat = 11.5, lh = lw * ic.size.height / ic.size.width, spazio: CGFloat = 1.5
    let m: CGFloat = 0.6      // margine vuoto del simbolo: tolto, così il bordo è in linea con la barra di avanzamento sopra
    // misurati (--misura): il fumetto ha più margine a sinistra, e va centrato sul corpo, senza contare la codina
    let fumetto = icona.hasPrefix("bubble"), dx: CGFloat = fumetto ? -0.28 : 0, dy: CGFloat = fumetto ? -0.2 : 0.45
    return NSImage(size: NSSize(width: lw - m + spazio + ceil(t.size().width), height: alt), flipped: false) { _ in
        let f = esaurito ? (fumetto ? 0.01 : 0) : CGFloat(min(100, max(0, v ?? 0))) / 100      // il fumetto finito tiene colorato il fondo
        if fumetto {
            // fumetto pieno, senza cornici: il colore scende col livello, sopra resta la stessa sagoma in grigio
            // alto quanto il gettone (9,28 punti, codina compresa): il simbolo di suo si ferma a 8,78
            let y0 = -font.descender + font.capHeight / 2 - lh / 2 + dy, k: CGFloat = 9.28 / 8.78
            let q = NSRect(x: dx - m, y: 0.1 - (0.28 - y0) * k, width: lw, height: lh * k)
            if f < 1 { simbolo(icona, NSColor(white: 0.66, alpha: 1), 9.5).draw(in: q) }
            if f > 0 {
                let cg = NSGraphicsContext.current!.cgContext; cg.saveGState()
                cg.clip(to: CGRect(x: -2, y: -2, width: lw + 4, height: 2 + 1.81 + 7.57 * f))
                ic.draw(in: q, from: .zero, operation: .sourceOver, fraction: 1)
                cg.restoreGState()
            }
        } else {
            // il gettone è sempre il disegno originale: l'anello perde il colore man mano (dall'alto), il centro resta colorato
            let q = NSRect(x: dx - m, y: -font.descender + font.capHeight / 2 - lh / 2 + dy, width: lw, height: lh), o = NSPoint(x: q.midX, y: q.midY)
            if f < 1 {
                simbolo(icona, NSColor(white: 0.66, alpha: 1), 9.5).draw(in: q)
                let z = NSBezierPath(ovalIn: NSRect(x: o.x - 2, y: o.y - 2, width: 4, height: 4))
                if f > 0 { z.move(to: o); z.appendArc(withCenter: o, radius: 9, startAngle: 90, endAngle: 90 + 360 * f); z.close() }
                let cg = NSGraphicsContext.current!.cgContext; cg.saveGState(); z.windingRule = .nonZero; z.addClip(); ic.draw(in: q); cg.restoreGState()
            } else { ic.draw(in: q) }
        }
        t.draw(at: NSPoint(x: lw - m + spazio, y: 0))
        return true
    }
}

func rigaConsumi(_ s: StatoConsumi, colore: NSColor, inColonna: Bool, passo: Int) -> NSImage {
    let p5 = postoConsumo(s.ore5, ruolo: colore, basso: rossoErrore, esaurito: s.ore5 == 0,
                          icona: "circle.circle.fill", dopo: tempoReset(s.reset5))
    let pS = postoConsumo(s.sett, ruolo: verdeSettimana, basso: rossoErrore, esaurito: s.sett == 0,
                          icona: "circle.circle.fill", dopo: tempoReset(s.resetSett))
    let pC = postoConsumo(s.contesto, ruolo: bluContesto, basso: Colori.giallo, esaurito: (s.contesto ?? 100) <= sogliaContestoPieno,
                          icona: "bubble.left.fill", dopo: s.riassuntoTra == nil ? "\(s.contesto ?? 0)%" : tempoRiassunto(s.riassuntoTra))
    // crediti: 5 ore e settimana a turno (se la settimana non si sa ancora, solo le 5 ore)
    let crediti = (s.sett == nil || (passo / 7) % 2 == 0) ? p5 : pS
    let wCrediti = max(p5.size.width, s.sett == nil ? 0 : pS.size.width)   // larghezza fissa: niente salti
    let alt = p5.size.height
    if inColonna {
        let w = max(wCrediti, pC.size.width)
        return NSImage(size: NSSize(width: w, height: alt * 2 + 0.6), flipped: false) { _ in      // +0,6: numeri al centro esatto
            crediti.draw(at: NSPoint(x: 0, y: alt + 0.6), from: .zero, operation: .sourceOver, fraction: 1)
            pC.draw(at: NSPoint(x: 0, y: 0.6), from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
    }
    return NSImage(size: NSSize(width: wCrediti + 7 + pC.size.width, height: alt), flipped: false) { _ in
        crediti.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
        pC.draw(at: NSPoint(x: wCrediti + 7, y: 0), from: .zero, operation: .sourceOver, fraction: 1)
        return true
    }
}

/// I livelli come li chiama Claude: "nome" è la voce da premere nel suo pannello del modello.
/// Simbolo e colore di ogni livello: foglia, goccia, fiamma, fulmine. Uguali in barra (la goccia no: è il livello normale), menu e notifiche.
let ambra = NSColor(srgbRed: 1, green: 0.45, blue: 0.12, alpha: 1)
func aspettoImpegno(_ id: String) -> (String, NSColor) {
    switch id {
    case "low": return ("leaf.fill", .systemGreen)
    case "high": return ("flame.fill", ambra)
    case "xhigh", "max": return ("bolt.fill", NSColor(srgbRed: 0.93, green: 0.68, blue: 0, alpha: 1))
    default: return ("drop.fill", .systemBlue)
    }
}
func iconaImpegno(_ id: String) -> NSImage {
    let (n, c) = aspettoImpegno(id); return simbolo(n, n == "bolt.fill" ? Colori.giallo : n == "leaf.fill" ? Colori.verde : c, 11)
}
/// Il cambio da solo tra Medio e Alto: acceso se c'è questo file (lo legge il ricevitore a ogni tua richiesta).
let segnoImpegnoAuto = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/semaforo/impegno-automatico")
/// Il consiglio per una chat, dai dati del ricevitore: solo se è recente e diverso dal livello di adesso.
func consiglioImpegno(_ o: [String: Any]?, adesso: String, ora: Double = Date().timeIntervalSince1970) -> (livello: String, nome: String, perche: String)? {
    guard let o, let l = o["imp_consiglio"] as? String, l != adesso, !adesso.isEmpty, let t = o["imp_ts"] as? Double, ora - t < 12 * 3600,
          let x = livelliImpegno.first(where: { $0.id == l }) else { return nil }
    return (l, x.nome, o["imp_perche"] as? String ?? "")
}
let livelliImpegno = [(id: "low", nome: "Basso"), (id: "medium", nome: "Medio"), (id: "high", nome: "Alto"), (id: "xhigh", nome: "Extra"), (id: "max", nome: "Max")]

// MARK: - Dall'app Claude: titoli, impegno, chat guardata per ultima, Remote Control

final class DesktopClaude {
    var titoli: [String: String] = [:]        // id sessione Claude Code → titolo nella barra laterale
    var impegno: [String: String] = [:]       // id → low / medium / high / xhigh / max
    var ultraLavora = false                   // sta lavorando nella chat aperta con Ultracode: l'atomo lampeggia
    var ultra: Set<String> = []               // chat con Ultracode acceso (tanti aiutanti insieme: consuma molto)
    var corrente = ""                         // la chat che hai guardato per ultima
    var letto = 0.0, fretta = false           // quando l'ho saputo; fretta = c'è un verde da spegnere, controlla più spesso
    /// Spenta dal semaforo, ma Claude non ha ancora aggiornato il file: non si conta. Se però la chat torna a lavorare col Remote Control acceso, è di nuovo accesa davvero.
    static func nascosta(_ spenta: Double?, _ attivo: Double) -> Bool { spenta.map { attivo <= $0 + 60 } ?? false }
    var remoto: [String] = []                 // titoli delle chat con Remote Control acceso (ultime 24 ore)
    var locale: [String: String] = [:]               // chat → il nome che usa l'app di Claude ("local_…")
    var acceso: [String: (si: Bool, quando: Double)] = [:], percorso: [String: String] = [:]      // titolo → cosa dice il file di Claude, e dov'è
    var fileDi: [String: (String, Double)] = [:]   // titolo → (file, data di modifica)
    var spenti: [String: Double] = (UserDefaults.standard.dictionary(forKey: "rcSpenti") as? [String: Double]) ?? [:] {
        didSet { UserDefaults.standard.set(spenti, forKey: "rcSpenti") }   // ricordate anche dopo un riavvio
    }
    var ultimo: Double = 0
    var inCorso = false
    var cache: [String: (Double, [String: Any])] = [:]
    let coda = DispatchQueue(label: "semaforo.desktop", qos: .utility)
    let cartella = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")

    func aggiorna() {
        let ora = Date().timeIntervalSince1970
        guard !inCorso, ora - ultimo >= (fretta ? 4 : 15) else { return }
        inCorso = true; ultimo = ora
        coda.async {
            var tit: [String: String] = [:], loc: [String: String] = [:], imp: [String: String] = [:], rem: [String] = [], fd: [String: (String, Double)] = [:], acc: [String: (si: Bool, quando: Double)] = [:], per: [String: String] = [:]
            var ult: Set<String> = []
            let spentiOra = DispatchQueue.main.sync { self.spenti }
            var focus = (0.0, ""), con: [String: String] = [:]
            let fm = FileManager.default
            let e = fm.enumerator(at: self.cartella, includingPropertiesForKeys: [.contentModificationDateKey])
            while let f = e?.nextObject() as? URL {
                guard f.pathExtension == "json", f.lastPathComponent.hasPrefix("local_") else { continue }
                let mod = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970) ?? 0
                var o: [String: Any]
                if let c = self.cache[f.path], c.0 == mod { o = c.1 }
                else {
                    guard let d = try? Data(contentsOf: f), let x = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { continue }
                    o = [:]
                    for k in ["cliSessionId", "title", "effort", "ultracode", "isArchived", "remoteControlUserEnabled", "lastFocusedAt", "lastActivityAt"] { o[k] = x[k] }
                    var c: [String: String] = [:]
                    for s in x["remoteMcpServersConfig"] as? [[String: Any]] ?? [] { if let u = s["uuid"] as? String, let n = s["name"] as? String { c[u] = n } }
                    o["connettori"] = c
                    self.cache[f.path] = (mod, o)
                }
                con.merge(o["connettori"] as? [String: String] ?? [:]) { a, _ in a }
                guard o["isArchived"] as? Bool != true, let id = o["cliSessionId"] as? String else { continue }
                let titolo = o["title"] as? String ?? ""
                acc[titolo] = (o["remoteControlUserEnabled"] as? Bool == true, mod); per[titolo] = f.path
                tit[id] = titolo; loc[id] = f.deletingPathExtension().lastPathComponent
                if let ef = o["effort"] as? String { imp[id] = ef }
                if o["ultracode"] as? Bool == true { ult.insert(id) }
                let visto = (o["lastFocusedAt"] as? Double ?? 0) / 1000
                let attivo = (o["lastActivityAt"] as? Double ?? 0) / 1000
                if visto > focus.0 { focus = (visto, id) }
                // una chat vista spenta resta nascosta finché il file non dice "spento" (poi, se lo riaccendi, ricompare)
                if o["remoteControlUserEnabled"] as? Bool != true, spentiOra[f.path] != nil { DispatchQueue.main.async { self.spenti[f.path] = nil } }
                if o["remoteControlUserEnabled"] as? Bool == true, ora - max(visto, attivo) < 86400, !Self.nascosta(spentiOra[f.path], attivo) {
                    rem.append(titolo); fd[titolo] = (f.path, mod)
                }
            }
            DispatchQueue.main.async {
                let cambiata = self.corrente != focus.1
                self.connettori = con; self.titoli = tit; self.locale = loc; self.impegno = imp; self.ultra = ult; self.corrente = focus.1; self.letto = ora; self.remoto = rem.sorted(); self.fileDi = fd; self.acceso = acc; self.percorso = per; self.inCorso = false
                if cambiata { self.quandoCambia?() }
                if self.daRileggere { self.daRileggere = false; self.ultimo = 0; self.aggiorna() }
            }
        }
    }

    /// Avvisa appena Claude scrive che hai aperto un'altra chat (lo fa circa 1 secondo dopo il clic).
    var quandoCambia: (() -> Void)?
    var daRileggere = false
    var quandoScrive: (() -> Void)?
    var flusso: FSEventStreamRef?
    func osserva() {
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let avviso: FSEventStreamCallback = { _, info, quanti, percorsi, _, _ in
            guard let info else { return }
            let d = Unmanaged<DesktopClaude>.fromOpaque(info).takeUnretainedValue()
            d.quandoScrive?()
            // i segnali del ricevitore arrivano di continuo: l'elenco delle chat di Claude si rilegge solo se è cambiato quello
            let p = percorsi.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            guard (0..<quanti).contains(where: { strstr(p[$0], "/claude-code-sessions") != nil }) else { return }
            if d.inCorso { d.daRileggere = true } else { d.ultimo = 0; d.aggiorna() }
        }
        guard let f = FSEventStreamCreate(nil, avviso, &ctx, [cartella.path, cartellaSessioni.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                          0.05, FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)) else { return }
        FSEventStreamSetDispatchQueue(f, .main)
        FSEventStreamStart(f); flusso = f
    }

    var impegnoCorrente: String { impegno[corrente] ?? "" }

    /// Le icone a destra del semaforo: impegno (fulmine = Extra o Max, foglia = basso), poi guardia e cursore, poi Remote Control.
    /// Impegno sempre in grande. Accanto, grandi uguale, l'occhio o il cursore; se ci sono tutti e due, uno sopra l'altro.
    func icone(colore: NSColor, guardia: Bool = false, alfaOcchio: CGFloat = 1, alfaMouse: CGFloat = 1) -> [NSImage] {
        var v: [NSImage] = []
        // un simbolo alto quanto la barra, con il centro del disegno (non del riquadro) a metà: su = ritocco misurato
        func grande(_ o: NSImage, su: CGFloat, alfa: CGFloat = 1, scala: CGFloat = 1) -> NSImage {
            let i = scala == 1 ? o : ingrandita(o, scala)
            return NSImage(size: NSSize(width: i.size.width, height: 22), flipped: false) { _ in
                i.draw(in: NSRect(x: 0, y: 11 + su - i.size.height / 2, width: i.size.width, height: i.size.height), from: .zero, operation: .sourceOver, fraction: alfa)
                return true
            }
        }
        switch impegnoCorrente {
        case "xhigh", "max": v.append(grande(simbolo("bolt.fill", Colori.giallo, 11), su: 0.1))
        case "low": v.append(grande(simbolo("leaf.fill", Colori.verde, 11), su: 0.5))
        case "high": let i = iconaImpegno("high"), d = disegnoVero(i); v.append(grande(i, su: i.size.height / 2 - d.midY))
        default: break
        }
        // l'atomo sta sempre da solo, a tutta altezza: mai su due righe
        if ultra.contains(corrente) { v.append(grande(simbolo("atomo", violaAtomo, 11), su: 0, alfa: 1)) }
        let primarie = v.count      // impegno e atomo: dopo cominciano le secondarie
        // occhio, cursore, lente, globo, catena: da sola è grande; in due o più si impilano a coppie su due righe, l'eventuale dispari resta grande accanto
        var f: [(grande: NSImage, largo: CGFloat, piccola: (NSPoint) -> Void)] = []
        func centrato(_ o: NSImage, _ alfa: CGFloat = 1, come: NSImage? = nil) -> (NSPoint) -> Void {
            let d = disegnoVero(come ?? o)
            return { c in o.draw(in: NSRect(x: c.x - d.midX, y: c.y - d.midY, width: o.size.width, height: o.size.height), from: .zero, operation: .sourceOver, fraction: alfa) }      // intero: ritagliato sul disegno perdeva le punte
        }
        if guardia {
            let o = simbolo("eye.fill", .systemTeal, 8.5)
            f.append((grande(simbolo("eye.fill", .systemTeal, 10.5), su: 0.21, alfa: alfaOcchio, scala: 1.035), ceil(o.size.width), centrato(o, alfaOcchio)))
        }
        if mouse != nil { f.append((iconaCursore(alfa: alfaMouse), 9, { disegnaCursore(alto: 9.3, centro: NSPoint(x: $0.x + 0.8, y: $0.y), alfa: alfaMouse) })) }
        for r in ricerche {
            let o = simbolo(r.simbolo, r.colore(colore), 8.5, peso: .bold)
            let spenta = r.agisce && alfaMouse < 1      // del terminale lampeggia il trattino, come un cursore
            f.append((Self.iconaRicerca(r.simbolo, r.colore(colore), prima: v.isEmpty && f.isEmpty, alfa: spenta ? alfaMouse : 1), ceil(disegnoVero(o).width), spenta ? centrato(simbolo("terminale-spento", r.colore(colore), 8.5, peso: .bold), come: o) : centrato(o)))
        }
        if let n = simboloDisco {      // come le altre: da solo è grande, in compagnia va su due righe. Lampeggia solo la freccia
            let o = simbolo(n, colore, 8.5, peso: .bold), spenta = n == "disco" && alfaMouse < 1
            f.append((Self.iconaRicerca(n, colore, prima: v.isEmpty && f.isEmpty, alfa: spenta ? alfaMouse : 1), ceil(disegnoVero(o).width), spenta ? centrato(simbolo("disco-spento", colore, 8.5, peso: .bold), come: o) : centrato(o)))
        }
        for k in stride(from: 0, to: f.count, by: 2) {
            guard k + 1 < f.count else { v.append(f[k].grande); break }
            let a = f[k], b = f[k + 1], w = max(a.largo, b.largo), sx: CGFloat = v.isEmpty ? 3 : 0
            v.append(NSImage(size: NSSize(width: sx + w, height: 22), flipped: false) { _ in
                a.piccola(NSPoint(x: sx + w / 2, y: 16.7)); b.piccola(NSPoint(x: sx + w / 2, y: 5.5)); return true
            })
        }
        if skill != nil && !pulizia { v.append(Self.iconaSkill(alfa: 1, prima: v.isEmpty, rotta: skillRotta)) }
        // un po' d'aria ai lati del gruppo delle secondarie, verso l'impegno e verso il cellulare. Tra loro niente.
        let gruppo = v.count > primarie
        if gruppo && primarie > 0 { v[primarie] = Self.staccata(v[primarie]) }
        if !remoto.isEmpty || onde {
            let t = iconaTelefono(colore, numero: remoto.count, fase: ondeFluide ? faseOnde : nil, accese: onde ? ondeAccese : 0, onde: onde)
            v.append(gruppo ? Self.staccata(t) : t)
        }
        return v
    }

    var skill: String? = nil      // la skill che Claude sta usando: pezzo di puzzle che lampeggia
    var skillRotta = false        // non si è aperta: triangolo di pericolo al posto del puzzle
    var connettori: [String: String] = [:]      // sigla → nome ("Google Drive")
    var ricerche: [Ricerca] = []      // Claude cerca nel Mac (lente) e/o su Internet (globo): lampeggiano, al massimo una per tipo
    static func iconaRicerca(_ nome: String, _ colore: NSColor, prima: Bool = true, alfa: CGFloat = 1, punti: CGFloat = 11.5) -> NSImage {
        let term = nome == "terminale" || nome == "disco" || nome == "stelle", d = disegnoVero(simbolo(nome, colore, punti, peso: .bold)), sx: CGFloat = prima ? 5 : 1, w = ceil(d.width)
        // del terminale lampeggia solo il trattino, del disco solo la freccia: il resto sta fermo
        let s = simbolo(term && alfa < 1 ? nome + "-spento" : nome, colore, punti, peso: .bold), alfa = term ? 1 : alfa
        return NSImage(size: NSSize(width: sx + w, height: 22), flipped: false) { _ in
            s.draw(in: NSRect(x: sx + (w - d.width) / 2, y: 11 - d.height / 2, width: d.width, height: d.height), from: d, operation: .sourceOver, fraction: alfa); return true
        }
    }
    static let aria: CGFloat = 4
    static func staccata(_ i: NSImage) -> NSImage {
        NSImage(size: NSSize(width: aria + i.size.width, height: i.size.height), flipped: false) { _ in
            i.draw(in: NSRect(x: aria, y: 0, width: i.size.width, height: i.size.height)); return true
        }
    }
    static let lilla = NSColor(srgbRed: 0.60, green: 0.52, blue: 1, alpha: 1)
    /// Le icone che lampeggiano a mezzo secondo: cursore, skill, lente, globo, catena e cestino.
    /// Lampeggia solo quello che ti riguarda: il mouse usato da Claude e il disco da non staccare. In più il trattino del terminale, come un cursore. Il resto sta fermo.
    var lampeggia: Bool { mouse != nil || scrive || ricerche.contains { $0.agisce } }
    var scrivono: [(disco: String, vel: Double)] = []      // dischi esterni su cui si sta scrivendo adesso
    var esitiDisco: [(disco: String, esito: Scrittura.Esito, quando: Double)] = []      // com'è andata la scrittura: segno fisso finché non si espelle
    /// Un disco solo nella barra: prima gli errori, poi chi scrive, poi le annullate e le finite.
    var simboloDisco: String? {
        if esitiDisco.contains(where: { $0.esito == .errore }) { return "disco-err" }
        if scrive { return "disco" }
        return esitiDisco.contains { $0.esito == .annullata } ? "disco-x" : esitiDisco.isEmpty ? nil : "disco-ok"
    }
    /// La stessa cosa finita male la dice già il disco: la barra di avanzamento non la ripete.
    func loDiceIlDisco(_ fine: Double) -> Bool { esitiDisco.contains { $0.esito != .finita && abs($0.quando - fine) < 12 } }
    var scrive: Bool { !scrivono.isEmpty }
    /// Cestino: ci sono temporanei di Claude da togliere. Lampeggia per il primo minuto e mentre la pulizia è in corso, poi resta fermo.
    static let skillPulizia = "pulizia-file-claude"
    var temporanei = 0.0, cestinoDal = 0.0      // byte che si possono guardare; da quando l'icona c'è
    var pulizia: Bool { skill == Self.skillPulizia && !skillRotta || FinestraPulizia.io.occupato }
    var cestino: Bool { temporanei > 0 || pulizia }
    static var cestinoPronto: [String: NSImage] = [:]
    static func iconaCestino(alfa: CGFloat = 1) -> NSImage {
        if let i = cestinoPronto["\(alfa)"] { return i }
        let i = iconaRicerca("trash.fill", .systemOrange, prima: false, alfa: alfa, punti: 10.25); cestinoPronto["\(alfa)"] = i; return i
    }
    var misurato = 0.0, pesanti: [(id: String, nome: String, byte: Double)] = []      // cosa toglierebbe la pulizia, dalla più pesante
    /// Quanto pesano le cartelle temporanee delle chat ferme da 48 ore (la soglia della skill). Ogni 6 ore, a bassa priorità, e solo guardando.
    var eliminabili = 0.0      // byte delle chat ferme da 2 giorni: gli stessi di "Pulisci tutto"
    static func quanto(_ b: Double) -> String { b >= 1e9 ? String(format: "%.1f GB", b / 1e9).replacingOccurrences(of: ".", with: ",") : "\(Int((b / 1e6).rounded())) MB" }
    var quantoSiToglie: String { eliminabili > 0 ? " · " + Self.quanto(eliminabili) : "" }
    func misuraTemporanei(ogni: Double = 6 * 3600) {
        let ora = Date().timeIntervalSince1970
        guard ora - misurato > ogni else { return }
        misurato = ora
        guard Pulitore.pronto else { return }
        Pulitore.sessioni { if let s = $0 { self.segna(s) } }
    }
    func segna(_ s: [SessioneTemp], ora: Double = Date().timeIntervalSince1970) {
        eliminabili = s.filter { $0.ferma(ora) }.reduce(0) { $0 + $1.byte }; pesanti = s.filter { $0.ferma(ora) && $0.byte > 1e6 }.sorted { $0.byte > $1.byte }.map { ($0.id, $0.nome, $0.byte) }
        let b = s.filter { !$0.lavora && ora - $0.usata > 48 * 3600 }.reduce(0) { $0 + $1.byte }, n = b >= 1e9 ? b : 0
        if n > 0 && temporanei == 0 { cestinoDal = ora }
        temporanei = n
    }
    /// Il pezzo di puzzle; se la skill non funziona ha accanto, nell'angolo, il triangolo di pericolo (stesso spazio).
    static var skillPronte: [String: NSImage] = [:]
    static func disegnoSkill(_ punti: CGFloat, rotta: Bool) -> NSImage {
        if let i = skillPronte["\(punti)\(rotta)"] { return i }
        let i = nuovoDisegnoSkill(punti, rotta: rotta); skillPronte["\(punti)\(rotta)"] = i; return i
    }
    static func nuovoDisegnoSkill(_ punti: CGFloat, rotta: Bool) -> NSImage {
        let s = simbolo("puzzlepiece.extension.fill", lilla, punti), d = disegnoVero(s), w = ceil(d.width) + (rotta ? 2 : 0), h = ceil(d.height) + (rotta ? 2 : 0)
        return NSImage(size: NSSize(width: w, height: h), flipped: false) { _ in
            s.draw(in: NSRect(x: rotta ? 0 : (w - d.width) / 2, y: rotta ? h - d.height : (h - d.height) / 2, width: d.width, height: d.height), from: d, operation: .sourceOver, fraction: 1)
            guard rotta else { return true }
            let t = simbolo("exclamationmark.triangle.fill", .systemOrange, punti * 0.68, peso: .bold), e = disegnoVero(t), q = NSRect(x: w - e.width, y: 0, width: e.width, height: e.height)
            // un piccolo stacco trasparente tutto intorno, così i due disegni non si impastano
            for a in stride(from: 0.0, to: 2 * Double.pi, by: .pi / 6) { t.draw(in: q.offsetBy(dx: CGFloat(cos(a)) * 1.1, dy: CGFloat(sin(a)) * 1.1), from: e, operation: .destinationOut, fraction: 1) }
            NSGraphicsContext.saveGraphicsState(); let b = NSBezierPath(rect: q.insetBy(dx: e.width * 0.36, dy: e.height * 0.12)); b.setClip(); NSColor.black.setFill(); q.fill(using: .destinationOut); NSGraphicsContext.restoreGraphicsState()
            t.draw(in: q, from: e, operation: .sourceOver, fraction: 1); return true
        }
    }
    static func iconaSkill(alfa: CGFloat = 1, prima: Bool = true, rotta: Bool = false) -> NSImage {      // prima = subito dopo il semaforo: un po' più staccata
        let i = disegnoSkill(12, rotta: rotta), sx: CGFloat = prima ? 5 : 1
        return NSImage(size: NSSize(width: sx + i.size.width, height: 22), flipped: false) { _ in
            i.draw(in: NSRect(x: sx, y: 11 - i.size.height / 2, width: i.size.width, height: i.size.height), from: .zero, operation: .sourceOver, fraction: alfa); return true
        }
    }
    var mouse: String? = nil      // app che Claude sta usando in sottofondo col suo cursore
    var onde = false               // sta lavorando a un comando arrivato dal telefono
    var ondeDal = 0.0
    /// Onde fluide per i primi 8 secondi (il comando è appena arrivato), poi un'onda al secondo: non costa niente.
    var ondeFluide: Bool { onde && Date().timeIntervalSince1970 - ondeDal < 8 }
    var ondeAccese: Int { Int(Date().timeIntervalSince1970) % 4 }
    var faseOnde: Double { (Date().timeIntervalSince1970 / 2).truncatingRemainder(dividingBy: 1) }     // un giro ogni 2 secondi
    var chiave: String { impegnoCorrente + (ultra.contains(corrente) ? (ultraLavora ? "U" : "u") : "") + (mouse == nil ? "" : "|m") + "|\(remoto.count)" + (onde ? (ondeFluide ? "|o\(Int(faseOnde * 10))" : "|a\(ondeAccese)") : "") }
    var riassunto: String { "impegno \(impegnoCorrente.isEmpty ? "?" : impegnoCorrente) · remote control \(remoto.count): \(remoto.joined(separator: ", "))" }

    func aggiungiImpegno(_ m: NSMenu, dati: [String: Any]? = nil, bersaglio: AnyObject? = nil) {
        if !corrente.isEmpty {
            // il selettore: un sottomenu con la spunta sul livello della chat aperta
            let nome = livelliImpegno.first { $0.id == impegnoCorrente }?.nome ?? "?"
            let c = consiglioImpegno(dati, adesso: impegnoCorrente)
            let mi = NSMenuItem(title: "Impegno: " + nome + (c.map { " · consigliato " + $0.nome } ?? ""), action: nil, keyEquivalent: "")
            mi.image = impegnoCorrente.isEmpty ? iconaMenu("gauge.with.dots.needle.50percent") : iconaImpegno(impegnoCorrente)
            let sotto = NSMenu(); sotto.autoenablesItems = false
            for l in livelliImpegno {
                let v = NSMenuItem(title: l.nome + (l.id == c?.livello ? " · consigliato" : ""), action: #selector(Semaforo.cambiaImpegno(_:)), keyEquivalent: "")
                v.representedObject = l.id; v.target = bersaglio; v.image = iconaImpegno(l.id)
                v.state = l.id == impegnoCorrente ? .on : .off
                sotto.addItem(v)
            }
            sotto.addItem(.separator())
            if let c, !c.perche.isEmpty { let v = NSMenuItem(title: c.perche, action: nil, keyEquivalent: ""); v.isEnabled = false; v.image = iconaMenu("info.circle"); sotto.addItem(v) }
            let acceso = FileManager.default.fileExists(atPath: segnoImpegnoAuto.path)
            let a = NSMenuItem(title: "Automatico tra Medio e Alto", action: #selector(Semaforo.cambiaImpegnoAuto), keyEquivalent: "")
            a.target = bersaglio; a.state = acceso ? .on : .off; a.image = iconaMenu("arrow.up.arrow.down")
            a.toolTip = "Alza ad Alto le richieste impegnative e poi torna a Medio. Basso, Extra e Max li scegli sempre tu."
            sotto.addItem(a)
            if acceso, let t = dati?["imp_mano"] as? Double, t > modificato(segnoImpegnoAuto.path) {
                let v = NSMenuItem(title: "In questa chat hai scelto tu: l'automatico è fermo", action: nil, keyEquivalent: ""); v.isEnabled = false; v.image = iconaMenu("hand.raised"); sotto.addItem(v)
            }
            mi.submenu = sotto; mi.toolTip = "Della chat aperta: " + (titoli[corrente] ?? ""); m.addItem(mi)
        }
    }
}

/// Tutto insieme: in alto le operazioni, sotto crediti e contesto, poi il semaforo (nil = spento, non si disegna) e le icone (impegno, Remote Control).
func iconaCompleta(_ semaforo: NSImage?, _ p: PezzoBarra?, consumi: StatoConsumi?, destra: [NSImage], passo: Int, colore: NSColor) -> NSImage {
    let impilato = p != nil && consumi != nil
    let basso = consumi.map { rigaConsumi($0, colore: colore, inColonna: !impilato, passo: passo) }
    let alto = p.map { rigaBarra($0, passo: passo, colore: colore, piccola: impilato) }
    let w = max(alto?.size.width ?? 0, basso?.size.width ?? 0)
    let wDestra = destra.reduce(0) { $0 + 4 + $1.size.width }
    let sx = w > 0 ? ceil(w) + (semaforo == nil ? 0 : 6) : 0, wSem = semaforo?.size.width ?? 0
    let larghezza = sx + wSem + wDestra
    return NSImage(size: NSSize(width: larghezza, height: 22), flipped: false) { _ in
        if impilato, let alto, let basso {
            alto.draw(in: NSRect(x: 0, y: 22 - alto.size.height, width: alto.size.width, height: alto.size.height))
            basso.draw(in: NSRect(x: 0, y: 0, width: basso.size.width, height: basso.size.height))
        } else if let sola = alto ?? basso {
            sola.draw(in: NSRect(x: 0, y: (22 - sola.size.height) / 2, width: sola.size.width, height: sola.size.height))
        }
        semaforo?.draw(in: NSRect(x: sx, y: 0, width: wSem, height: semaforo?.size.height ?? 0))
        var x = sx + wSem
        for i in destra {
            x += 4
            i.draw(in: NSRect(x: x, y: (22 - i.size.height) / 2, width: i.size.width, height: i.size.height))
            x += i.size.width
        }
        return true
    }
}

struct RigaChat { let id: String, nome: String, attiva: Bool, aperta: Bool }

/// Dentro i sottomenu Remote Control e Guardia: due bottoni pieni in alto e sotto le chat da spuntare.
/// I bottoni agiscono solo sulle chat spuntate a cui serve (il numero accanto); spuntare non chiude il menu.
final class PannelloChat: NSView {
    let chat: [RigaChat], metti: String, togli: String, colore: NSColor, simboloSi: String
    let suMetti: ([String]) -> Void, suTogli: ([String]) -> Void
    var scelte: Set<String>, sopra = NSPoint(x: -1, y: -1), tutte: Bool
    let alta: CGFloat = 24, altre: Int      // altre = chat rimaste fuori dall'elenco
    init(_ c: [RigaChat], metti: String, togli: String, colore: NSColor, simboloSi: String, suMetti: @escaping ([String]) -> Void, suTogli: @escaping ([String]) -> Void) {
        // prima quella aperta, poi quelle già attive (si vedono sempre tutte), poi le altre fino a 10 in tutto
        let prime = c.filter { $0.aperta } + c.filter { !$0.aperta && $0.attiva }
        chat = Array((prime + c.filter { !$0.aperta && !$0.attiva }).prefix(max(10, prime.count))); altre = c.count - chat.count; self.metti = metti; self.togli = togli; self.colore = colore; self.simboloSi = simboloSi; self.suMetti = suMetti; self.suTogli = suTogli
        scelte = Set(chat.filter { $0.aperta }.map { $0.id }); tutte = chat.count > 1
        super.init(frame: NSRect(x: 0, y: 0, width: 310, height: 46 + CGFloat(chat.count + (chat.count > 1 ? 1 : 0)) * 24 + (altre > 0 ? 20 : 0)))
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    var daMettere: [String] { chat.filter { scelte.contains($0.id) && !$0.attiva }.map { $0.id } }
    var daTogliere: [String] { chat.filter { scelte.contains($0.id) && $0.attiva }.map { $0.id } }
    var bottoni: [NSRect] { let w = (bounds.width - 28 - 8) / 2; return [NSRect(x: 14, y: 6, width: w, height: 28), NSRect(x: 22 + w, y: 6, width: w, height: 28)] }
    func riga(_ n: Int) -> NSRect { NSRect(x: 5, y: 40 + CGFloat(n) * alta, width: bounds.width - 10, height: alta) }

    override func draw(_ r: NSRect) {
        for (n, (nome, tinta, quali)) in [(metti, colore, daMettere), (togli, NSColor.systemRed, daTogliere)].enumerated() {
            let b = bottoni[n], si = !quali.isEmpty
            (si ? tinta.withAlphaComponent(b.contains(sopra) ? 0.82 : 1) : NSColor.labelColor.withAlphaComponent(0.1)).setFill()
            NSBezierPath(roundedRect: b, xRadius: 7, yRadius: 7).fill()
            let t = NSAttributedString(string: nome + (quali.count > 1 ? " (\(quali.count))" : ""), attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                .foregroundColor: si ? NSColor.white : grigioLeggibile])
            let d = t.size(); t.draw(at: NSPoint(x: b.midX - d.width / 2, y: b.midY - d.height / 2))
        }
        let voci = (tutte ? [RigaChat(id: "", nome: altre > 0 ? "Tutte quelle in elenco" : "Tutte le chat", attiva: false, aperta: false)] : []) + chat
        for (n, c) in voci.enumerated() {
            let q = riga(n), si = c.id.isEmpty ? scelte.count == chat.count : scelte.contains(c.id)
            if q.contains(sopra) { NSColor.labelColor.withAlphaComponent(0.1).setFill(); NSBezierPath(roundedRect: q, xRadius: 5, yRadius: 5).fill() }
            metti(simbolo(si ? "checkmark.circle.fill" : "circle", si ? .controlAccentColor : grigioLeggibile, 13, peso: .regular), NSPoint(x: 23, y: q.midY))
            if c.attiva { metti(simbolo(simboloSi, simboloSi == "eye.fill" ? .systemTeal : .labelColor, 11), NSPoint(x: bounds.width - 24, y: q.midY)) }
            let p = NSMutableParagraphStyle(); p.lineBreakMode = .byTruncatingTail
            let t = NSAttributedString(string: c.nome + (c.aperta ? " (questa)" : ""), attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: NSColor.labelColor, .paragraphStyle: p])
            let h = t.size().height; t.draw(in: NSRect(x: 38, y: q.midY - h / 2, width: bounds.width - 38 - 40, height: h))
        }
        if altre > 0 {
            NSAttributedString(string: altre == 1 ? "e un'altra" : "e altre \(altre)", attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: grigioLeggibile])
                .draw(at: NSPoint(x: 38, y: riga(voci.count).minY + 2))
        }
    }
    private func metti(_ i: NSImage, _ c: NSPoint) {
        i.draw(in: NSRect(x: c.x - i.size.width / 2, y: c.y - i.size.height / 2, width: i.size.width, height: i.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    override func mouseMoved(with e: NSEvent) { sopra = convert(e.locationInWindow, from: nil); needsDisplay = true }
    override func mouseExited(with e: NSEvent) { sopra = NSPoint(x: -1, y: -1); needsDisplay = true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { }
    override func mouseUp(with e: NSEvent) { clic(convert(e.locationInWindow, from: nil)) }
    func clic(_ p: NSPoint) {
        for n in 0..<2 where bottoni[n].contains(p) {
            let quali = n == 0 ? daMettere : daTogliere
            guard !quali.isEmpty else { return }
            n == 0 ? suMetti(quali) : suTogli(quali); (window as? FinestraTendina)?.tendina.dopoClic(); return
        }
        for n in 0..<(chat.count + (tutte ? 1 : 0)) where riga(n).contains(p) {
            let k = tutte ? n - 1 : n
            if k < 0 { scelte = scelte.count == chat.count ? [] : Set(chat.map { $0.id }) }
            else if scelte.contains(chat[k].id) { scelte.remove(chat[k].id) } else { scelte.insert(chat[k].id) }
            needsDisplay = true
        }
    }
}

/// Barra di avanzamento senza animazioni: quella di macOS ridisegna di continuo finché il menu è aperto.
struct Ricerca {
    var rete: Bool, cosa: String, disco = "", servizio = "", agisce = false, indietro = false, crea = false, media = ""      // media = "guarda" (foto, video, grafiche) o "ascolta" (audio); servizio = connettore esterno (Google Drive, Docs…)
    static let acqua = NSColor(srgbRed: 0.16, green: 0.80, blue: 0.68, alpha: 1)
    static let celeste = NSColor(srgbRed: 0.25, green: 0.78, blue: 0.95, alpha: 1), fucsia = NSColor(srgbRed: 0.93, green: 0.25, blue: 0.85, alpha: 1)
    static let blu = NSColor(srgbRed: 0.38, green: 0.60, blue: 1, alpha: 1), rosa = NSColor(srgbRed: 1, green: 0.55, blue: 0.72, alpha: 1)
    func colore(_ base: NSColor) -> NSColor { !media.isEmpty ? base : indietro ? Self.blu : crea ? Self.rosa : agisce ? Self.acqua : !servizio.isEmpty ? Self.fucsia : rete ? Self.celeste : base }      // lente, foto e onda sono del colore della barra
    var simbolo: String { media == "controlla" ? "waveform.path.ecg" : media == "guarda" ? "photo.fill" : media == "ascolta" ? "waveform" : indietro ? "ritroso" : crea ? "stelle" : agisce ? "terminale" : !servizio.isEmpty ? "link" : rete ? "globe" : "magnifyingglass" }
    var sigla: String { media == "controlla" ? "M" : media == "guarda" ? "G" : media == "ascolta" ? "O" : indietro ? "I" : crea ? "C" : agisce ? "A" : !servizio.isEmpty ? "S" : rete ? "R" : "r" }
    var testo: String { media == "controlla" ? "Monitora" + (cosa.isEmpty ? " il Mac" : ": " + cosa) : !media.isEmpty ? (media == "guarda" ? "Guarda " + (cosa.isEmpty ? "foto, video o grafiche" : cosa) : "Analizza l'audio" + (cosa.isEmpty ? "" : ": " + cosa)) : indietro ? "Cerca nelle sessioni precedenti" + (cosa.isEmpty ? "" : ": " + String(cosa.prefix(40))) : crea ? "Crea " + (cosa.isEmpty ? "contenuti visivi" : cosa) : agisce ? "Agisce sul Mac" + (cosa.isEmpty ? "" : ": " + cosa) : (!servizio.isEmpty ? servizio : rete ? "Cerca su Internet" : disco.isEmpty ? "Cerca nel Mac" : "Cerca su " + disco) + (cosa.isEmpty ? "" : ": " + (cosa.count > 40 ? String(cosa.prefix(39)) + "…" : cosa)) }
    /// I connettori di Claude sono sigle: il nome vero lo scrive l'app nei file delle chat.
    static func nome(_ s: String, _ nomi: [String: String]) -> String {
        if let n = nomi[s] { return n }
        if s.range(of: "^[0-9a-fA-F-]{36}$", options: .regularExpression) != nil { return "Servizio esterno" }
        return (s.hasPrefix("claude_ai_") ? String(s.dropFirst(10)) : s).replacingOccurrences(of: "_", with: " ")
    }
    /// Durano spesso meno di un secondo: l'icona resta ancora 4 secondi dopo l'ultima, così si vede e non sfarfalla.
    /// Sempre nello stesso ordine: lente, freccia a ritroso, globo, catena, foto, onda, stelline, terminale.
    static func leggi(_ o: [String: Any], ora: Double = Date().timeIntervalSince1970, nomi: [String: String] = [:]) -> [Ricerca] {
        func ts(_ d: [String: Any]) -> Double { d["ts"] as? Double ?? 0 }
        func tipo(_ d: [String: Any]) -> Int { let v = d["dove"] as? String ?? ""; return v == "indietro" ? 4 : v == "crea" ? 5 : v == "guarda" ? 6 : v == "ascolta" ? 7 : v == "agisce" ? 3 : v == "rete" ? 1 : v.hasPrefix("servizio:") ? 2 : 0 }
        let tutte = (o["cerca"] as? [String: [String: Any]] ?? [:]).values.filter { ora - ts($0) < 600 }
            + (o["cercato"] as? [String: [String: Any]] ?? [:]).values.filter { ora - ts($0) < 4 }
        return [0, 4, 1, 2, 6, 7, 5, 3].compactMap { k in
            tutte.filter { tipo($0) == k }.max { ts($0) < ts($1) }.map { let d = $0["dove"] as? String ?? ""
                return Ricerca(rete: k == 1, cosa: $0["cosa"] as? String ?? "", disco: d.hasPrefix("disco:") ? String(d.dropFirst(6)) : "", servizio: k == 2 ? nome(String(d.dropFirst(9)), nomi) : "", agisce: k == 3, indietro: k == 4, crea: k == 5, media: k == 6 ? "guarda" : k == 7 ? "ascolta" : "") }
        }
    }
}
/// Barra senza animazioni.
final class BarraFerma: NSView {
    var doubleValue = 0.0 { didSet { if doubleValue != oldValue { needsDisplay = true } } }
    var isIndeterminate = false { didSet { if isIndeterminate != oldValue { needsDisplay = true } } }
    var lenta = false { didSet { if lenta != oldValue { needsDisplay = true } } }      // gialla quando rallenta
    override func draw(_ r: NSRect) {
        let b = NSRect(x: 0, y: bounds.midY - 3, width: bounds.width, height: 6)
        NSColor.labelColor.withAlphaComponent(0.13).setFill(); NSBezierPath(roundedRect: b, xRadius: 3, yRadius: 3).fill()
        guard !isIndeterminate, doubleValue > 0 else { return }
        (lenta ? Colori.giallo : NSColor.controlAccentColor).setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: b.minY, width: max(6, b.width * CGFloat(min(1, doubleValue))), height: 6), xRadius: 3, yRadius: 3).fill()
    }
}

final class RigaLavoro: NSView {
    let titolo = NSTextField(labelWithString: "")
    let barra = BarraFerma()
    let info = NSTextField(labelWithString: "")
    let nota = NSTextField(labelWithString: "")
    let pct = NSTextField(labelWithString: "")
    var file = ""

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 330, height: 56))
        autoresizingMask = .width
        pct.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold); pct.alignment = .right
        titolo.font = .menuFont(ofSize: 0)
        info.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular); info.textColor = grigioLeggibile
        nota.font = .systemFont(ofSize: 11); nota.textColor = grigioLeggibile
        for t in [titolo, info, nota, pct] { t.lineBreakMode = .byTruncatingTail; addSubview(t) }
        addSubview(barra)
        // stessi margini del pannello dei crediti: le etichette hanno 2 punti di bordo interno, la barra no
        let x = PannelloConsumi.margine, w = bounds.width - 2 * x
        titolo.frame = NSRect(x: x - 2, y: 32, width: w - 36, height: 17); titolo.autoresizingMask = .width
        pct.frame = NSRect(x: x + w - 46, y: 32, width: 48, height: 17); pct.autoresizingMask = .minXMargin
        barra.frame = NSRect(x: x, y: 20, width: w, height: 10); barra.autoresizingMask = .width
        info.frame = NSRect(x: x - 2, y: 5, width: w + 4, height: 14); info.autoresizingMask = .width
        nota.isHidden = true      // la nota si legge fermando il mouse sulla riga
    }
    required init?(coder: NSCoder) { fatalError() }

    func conSegno(_ l: Lavoro, _ testo: String) -> NSAttributedString {
        let t = NSMutableAttributedString()
        if let (s, c) = l.segno {
            t.append(NSAttributedString(string: s + " ", attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .heavy), .foregroundColor: c]))
        }
        t.append(NSAttributedString(string: testo.prefix(1).uppercased() + testo.dropFirst(), attributes: [.font: info.font!, .foregroundColor: grigioLeggibile]))
        return t
    }

    var apreClaude = false

    var monitora = ""
    static let battito = segnalino("waveform.path.ecg", .labelColor), freccia = segnalino("arrow.down.doc.fill", .systemOrange)
    static func segnalino(_ n: String, _ c: NSColor) -> NSTextAttachment {
        let i = simboloMenu(n, c), d = disegnoVero(i), a = NSTextAttachment()
        a.image = NSImage(size: NSSize(width: 14, height: d.height), flipped: false) { q in i.draw(in: NSRect(x: 7 - d.width / 2, y: 0, width: d.width, height: d.height), from: d, operation: .sourceOver, fraction: 1); return true }
        a.bounds = NSRect(x: 0, y: (NSFont.menuFont(ofSize: 0).capHeight - d.height) / 2, width: 14, height: d.height); return a      // stessa larghezza per tutte: i titoli partono allineati
    }

    func mostra(_ l: Lavoro) {
        defer { toolTip = l.titolo + (nota.stringValue.isEmpty ? "" : "\n" + nota.stringValue) }
        file = l.fileDettagli
        apreClaude = l.perSessione; barra.lenta = l.attivo && !l.freno.isEmpty
        if let g = l.media["controlla"] != nil ? Self.battito : l.scarica ? Self.freccia : nil {
            if monitora != l.nome {      // il titolo si compone una volta sola: a menu aperto questa funzione gira di continuo
                monitora = l.nome; let t = NSMutableAttributedString(attachment: g), p = NSMutableParagraphStyle(); p.lineBreakMode = .byTruncatingTail; p.allowsDefaultTighteningForTruncation = true
                t.append(NSAttributedString(string: "  " + l.nome)); t.addAttributes([.font: titolo.font ?? .menuFont(ofSize: 0), .foregroundColor: NSColor.labelColor, .paragraphStyle: p], range: NSRange(location: 0, length: t.length)); titolo.attributedStringValue = t
            }
        } else { monitora = ""; titolo.stringValue = l.titolo }
        pct.stringValue = (l.attivo ? l.progresso.frazione : nil).map { "\(Int(($0 * 100).rounded()))%" } ?? ""
        let ora = Date().timeIntervalSince1970
        if l.perSessione {
            if let f = l.progresso.frazione {
                barra.isIndeterminate = false; barra.doubleValue = f
            } else {
                barra.isIndeterminate = true
            }
            var s = "al lavoro \(minuti(ora - l.inizio))"
            if l.progresso.frazione != nil, !l.progresso.dettaglio.isEmpty {
                s = l.progresso.dettaglio
                s += Pausa.io.congelata(l.id) ? " · in pausa" : l.mancano.map { $0 > 0 ? " · " + conOra($0) : " · quasi finito" } ?? " · da \(minuti(ora - l.inizio))"
            }
            info.attributedStringValue = conSegno(l, s)
            nota.stringValue = l.progresso.nota + (l.pctPasso.map { " · questo passo al \($0)%" + (l.passoMisurato ? "" : " (stima)") } ?? "")
            nota.textColor = grigioLeggibile
            return
        }
        if let fine = l.fine {
            barra.isIndeterminate = false; barra.doubleValue = l.esito == "errore" || l.esito == "interrotto" ? l.progresso.frazione ?? 0 : 1
            var come: String
            switch l.esito {
            case "errore": come = "finita con un errore" + (l.codice.map { " (codice \($0))" } ?? "")
            case "interrotta", "interrotto": come = "interrotta prima della fine"
            default:
                if l.errori > 0 { come = "finita, ma con \(l.errori) \(l.errori == 1 ? "errore" : "errori")" }
                else if l.avvisi > 0 { come = "finita con \(l.avvisi) \(l.avvisi == 1 ? "avvertimento" : "avvertimenti")" }
                else { come = "finita" }
            }
            if l.ripresa { come = "interrotta, poi la chat è ripartita" }
            info.attributedStringValue = conSegno(l, "\(come) · è durata \(minuti(fine - l.inizio)) · \(quando(fine))")
        } else if let f = l.progresso.frazione {
            barra.isIndeterminate = false; barra.doubleValue = f
            let tempo = Pausa.io.congelata(l.id) ? "in pausa" : l.mancano.map { $0 > 0 ? conOra($0) : "quasi finito" } ?? "calcolo il tempo…"
            let s = [l.progresso.dettaglio, tempo].filter { !$0.isEmpty }.joined(separator: " · ")
            info.attributedStringValue = conSegno(l, s)
            if !l.freno.isEmpty { info.attributedStringValue = NSAttributedString(string: "Rallenta: " + l.freno, attributes: [.font: info.font!, .foregroundColor: grigioLeggibile]) }
        } else {
            barra.isIndeterminate = true
            info.attributedStringValue = conSegno(l, "in corso da \(minuti(ora - l.inizio))  ")
        }
        if !l.ultimoProblema.isEmpty {
            nota.stringValue = l.ultimoProblema
            nota.textColor = l.errori > 0 ? rossoErrore : aranciaAvviso
        } else {
            nota.stringValue = l.progresso.nota
            nota.textColor = grigioLeggibile
        }
    }

    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { }
    override func mouseUp(with event: NSEvent) {
        if apreClaude {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: idClaude) {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
            return
        }
        guard !file.isEmpty, FileManager.default.fileExists(atPath: file) else { return }
        NSWorkspace.shared.open([URL(fileURLWithPath: file)],
                                withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Console.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }
}

/// Le operazioni in background. Non ha un'icona sua: si disegna DENTRO l'icona del semaforo,
/// a sinistra delle luci, così sta sempre attaccata al semaforo.
var analisi: [String: (coda: String, p: Progresso)] = [:]      // usata solo nella coda dei lavori

final class BarraLavori {
    var lavori: [String: Lavoro] = [:]
    var righe: [String: RigaLavoro] = [:]
    var menuAperto = false
    var testoBarra = ""
    /// La chat aperta in Claude: la barra mostra il suo lavoro, non quello delle altre.
    var chatAperta = ""
    var larghezzaIcona = 0.0
    let coda = DispatchQueue(label: "semaforo.lavori", qos: .utility)

    func leggiFile() {
        if modificato(cartellaLavori.path) == 0 { try? FileManager.default.createDirectory(at: cartellaLavori, withIntermediateDirectories: true) }
        var visti = Set<String>()
        for f in fileJson(cartellaLavori) {
            let id = f.deletingPathExtension().lastPathComponent
            visti.insert(id)
            if lavori[id] != nil { continue }
            guard let d = try? Data(contentsOf: f), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { continue }
            lavori[id] = Lavoro(id: id, o: o)
        }
        for id in lavori.keys where !visti.contains(id) { lavori[id] = nil }
    }

    func salva(_ l: Lavoro) {
        let f = cartellaLavori.appendingPathComponent(l.id + ".json")
        guard let d = try? Data(contentsOf: f), var o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return }
        o["fine"] = l.fine; o["esito"] = l.esito; o["codice"] = l.codice
        o["errori"] = l.errori; o["avvisi"] = l.avvisi; o["ultimo_problema"] = l.ultimoProblema
        if l.diFinalCut { o["final_cut"] = true }
        if l.ripresa { o["ripresa"] = true }
        if let out = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) { try? out.write(to: f, options: .atomic) }
    }

    func controlla(_ l: Lavoro) {
        l.inControllo = true
        l.ultimoControllo = Date().timeIntervalSince1970
        let uscita = l.uscita, id = l.id, transcript = l.transcript
        coda.async {
            let (vivo, log) = controllaComando(uscita: uscita)
            var migliore = Progresso(); var fileMigliore = uscita; var modMigliore = -1.0; var notaRecente = ""; var modNota = -1.0
            var errori: [String] = [], avvisi: [String] = []
            for f in [uscita] + log {
                var (testa, codaTesto, mod) = leggiPezzi(f)
                // avanzamento scritto a parte da un osservatore: lavori/<id>.file (vale se è recente)
                if f == uscita {
                    let (_, extra, modExtra) = leggiPezzi(cartellaLavori.appendingPathComponent(id + ".file").path)
                    if !extra.isEmpty, Date().timeIntervalSince1970 - modExtra < 30 { codaTesto += "\n" + extra; mod = max(mod, modExtra) }
                }
                // niente di nuovo nel file: vale l'analisi di prima
                let p: Progresso
                if let g = analisi[f], g.coda == codaTesto { p = g.p } else { p = analizza(testa: testa, coda: codaTesto); if analisi.count > 60 { analisi = [:] }; analisi[f] = (codaTesto, p) }
                errori += p.errori; avvisi += p.avvisi
                if !p.nota.isEmpty && mod > modNota { notaRecente = p.nota; modNota = mod }
                if p.fonte > migliore.fonte || (p.fonte == migliore.fonte && p.fonte > 0 && mod > modMigliore) {
                    migliore = p; fileMigliore = f; modMigliore = mod
                }
            }
            if migliore.nota.isEmpty || migliore.fonte < 2 { migliore.nota = notaRecente }
            if migliore.fonte == 0 && !log.isEmpty { fileMigliore = log[0] }
            let esito = vivo ? nil : cercaEsito(id: id, transcript: transcript)
            let compagna = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.exportfinalcut.app").isEmpty
            let statoFC = compagna ? (try? String(contentsOfFile: NSHomeDirectory() + "/Library/Application Support/Export Final Cut/stato.txt", encoding: .utf8)) ?? "" : ""
            let esporta = statoFC.contains(" corso "), fileFC = esporta ? cerca(#"\| (.+?) corso "#, statoFC)?[1] ?? "" : ""
            DispatchQueue.main.async {
                l.inControllo = false
                l.guardaFinalCut(nota: migliore.nota, compagna: compagna, inCorso: esporta, file: fileFC)
                for r in errori where !l.righeProblemi.contains(r) { l.righeProblemi.insert(r); l.errori += 1; l.ultimoProblema = r }
                for r in avvisi where !l.righeProblemi.contains(r) {
                    l.righeProblemi.insert(r); l.avvisi += 1; if l.errori == 0 { l.ultimoProblema = r }
                }
                if !vivo {
                    if l.fine == nil { l.fine = Date().timeIntervalSince1970 }
                    if let (stato, codice) = esito { self.segnaEsito(l, stato, codice) }
                    self.salva(l)
                    return
                }
                l.progresso = migliore
                l.fileDettagli = fileMigliore
                self.calcolaTempo(l)
            }
        }
    }

    func segnaEsito(_ l: Lavoro, _ stato: String, _ codice: Int?) {
        l.codice = codice
        if stato == "killed" || stato == "stopped" { l.esito = "interrotto" }
        else if stato == "failed" || (codice ?? 0) != 0 { l.esito = "errore" }
        else { l.esito = "ok" }
    }

    /// L'esito può arrivare qualche secondo dopo la fine: lo cerco per 2 minuti.
    func cercaEsitoTardi(_ l: Lavoro) {
        l.inControllo = true
        l.ultimoControllo = Date().timeIntervalSince1970
        let id = l.id, transcript = l.transcript
        coda.async {
            let esito = cercaEsito(id: id, transcript: transcript)
            DispatchQueue.main.async {
                l.inControllo = false
                if let (stato, codice) = esito { self.segnaEsito(l, stato, codice); self.salva(l) }
            }
        }
    }

    /// La velocità scritta dal comando, oppure quella ricavata dai GB già passati (media degli ultimi 30 secondi).
    func calcolaVelocita(_ l: Lavoro, _ ora: Double) {
        if let b = l.progresso.byte {
            if let u = l.campioni.last, b < u.b { l.campioni = [] }       // ripartito da capo
            if l.campioni.last?.b != b { l.campioni.append((ora, b)) }
            while l.campioni.count > 2, ora - l.campioni[0].t > 30 { l.campioni.removeFirst() }
        } else { l.campioni = [] }
        l.velocita = l.progresso.velocita
        if l.velocita.isEmpty, let a = l.campioni.first, let z = l.campioni.last, z.t - a.t >= 2, ora - z.t < 60 {
            l.velocita = velocitaLeggibile((z.b - a.b) / (z.t - a.t))
        }
    }

    func calcolaTempo(_ l: Lavoro) {
        let ora = Date().timeIntervalSince1970
        calcolaVelocita(l, ora)
        guard let f = l.progresso.frazione else { l.primoCampione = nil; l.finePrevista = nil; l.ultimaFrazione = nil; return }
        if let prima = l.ultimaFrazione, f < prima - 0.02 { l.primoCampione = nil; l.finePrevista = nil }  // ripartito da capo
        if l.primoCampione == nil { l.primoCampione = (ora, f) }
        if f != l.ultimaFrazione, let p0 = l.primoCampione, f > p0.f, ora - p0.t >= 5 {
            let velocita = (f - p0.f) / (ora - p0.t)
            l.finePrevista = ora + (1 - f) / velocita
        }
        l.ultimaFrazione = f
    }

    var guardie: [Lavoro] { lavori.values.filter { $0.attivo && $0.guardia }.sorted { $0.inizio < $1.inizio } }
    /// Come la barra, l'occhio riguarda solo la chat aperta in Claude.
    var guardieInVista: [Lavoro] { guardie.filter { chatAperta.isEmpty || $0.sessione == chatAperta } }

    // MARK: guardia del semaforo, senza Claude e senza consumare crediti
    // Si accende da sola sulle operazioni oltre 10 minuti, o la metti tu dal menu. Avvisa se un'operazione dà errore, finisce male, rallenta molto o resta ferma.
    var messe = Set(UserDefaults.standard.stringArray(forKey: "guardieMesse") ?? []) {
        didSet { UserDefaults.standard.set(Array(messe), forKey: "guardieMesse") }
    }
    var escluse = Set<String>()      // operazioni a cui hai tolto tu la guardia automatica
    var ferme: [String: String] = [:]      // operazioni segnalate come ferme o lente: nel menu compare "Ferma e fai riprendere"
    var ripresi = Set<String>()
    var seguiti: [String: Seguito] = [:]
    var automatiche = Set<String>()      // chat con la guardia accesa da sola, ricalcolate ogni 3 secondi
    var ultimoGiro = 0.0, vitaInCorso = false
    var messaQui: Bool { messe.contains(chatAperta) }
    func daSola(_ l: Lavoro, _ ora: Double) -> Bool {
        let d = UserDefaults.standard
        return d.bool(forKey: "guardiaAuto") && !l.guardia && !escluse.contains(l.id) && (l.fine ?? ora) - l.inizio >= (d.object(forKey: "guardiaDopo") as? Double ?? 600)
    }
    func conGuardia(_ sid: String) -> Bool {
        messe.contains(sid) || automatiche.contains(sid) || lavori.values.contains { $0.attivo && $0.guardia && $0.sessione == sid }
    }
    func metti(_ sid: [String]) { messe.formUnion(sid); for l in lavori.values where sid.contains(l.sessione) { escluse.remove(l.id) } }
    /// Toglie la guardia del semaforo e ferma i comandi "Guardia" lanciati da Claude in quelle chat. Le altre operazioni non si toccano.
    func interrompi(_ sid: [String]) {
        messe.subtract(sid)
        for l in lavori.values where l.attivo && sid.contains(l.sessione) && !l.guardia { escluse.insert(l.id); automatiche.remove(l.sessione); seguiti[l.id] = nil; ferme[l.id] = nil }
        for g in guardie where sid.contains(g.sessione) { fermaComando(uscita: g.uscita) }
    }
    func sorveglia() {
        let ora = Date().timeIntervalSince1970
        guard ora - ultimoGiro >= 3 else { return }      // i dati cambiano ogni 3 secondi
        automatiche = Set(lavori.values.filter { $0.attivo && daSola($0, ora) }.map { $0.sessione })
        let soglia = UserDefaults.standard.object(forKey: "guardiaFerma") as? Double ?? 300
        if ora - ultimoGiro > 180 { for k in seguiti.keys { seguiti[k]!.dal = ora; seguiti[k]!.vivoAl = ora; seguiti[k]!.vita = nil; seguiti[k]!.andatura = Andatura() } }      // il Mac dormiva
        ultimoGiro = ora
        var daMisurare: [String: String] = [:]
        let solo = UserDefaults.standard.string(forKey: "guardiaSolo")      // per le prove: solo questa chat
        for l in lavori.values where !l.guardia && !Pausa.io.congelata(l.id) && (solo == nil || l.sessione == solo) && (seguiti[l.id] != nil || messe.contains(l.sessione) || daSola(l, ora)) {
            let p = l.progresso, segno = "\(p.frazione ?? -1)|\(p.dettaglio)|\(p.nota)|\(p.file?.pct ?? -1)", muta = p.frazione == nil && p.nota.isEmpty
            guard var v = seguiti[l.id] else { if l.attivo { seguiti[l.id] = Seguito(segno: segno, dal: ora, errori: l.errori, vivoAl: ora) }; continue }
            if l.attivo {
                if v.segno != segno { v.segno = segno; v.dal = ora; v.vivoAl = ora; v.vita = nil; v.avvisato = false; if !v.andatura.detto { ferme[l.id] = nil } }
                if l.errori > v.errori {
                    v.errori = l.errori
                    if ora - v.erroreAl > 600 { v.erroreAl = ora; avvisa("Errore in: " + l.titolo, l.ultimoProblema, chat: l.sessione) }
                }
                if let (da, lavora) = v.ferma(ora, muta: muta, soglia: soglia) {
                    v.avvisato = true; ferme[l.id] = "ferma"
                    avvisa("Sembra ferma: " + l.titolo, muta ? "Non usa processore né dischi da \(minuti(da))." : lavora ? "Il Mac ci sta lavorando, ma non avanza da \(minuti(da))." : "Nessun avanzamento da \(minuti(da)).", chat: l.sessione, lavoro: l.id)
                }
                if let x = p.byte ?? p.frazione, let (a, n) = v.andatura.segna(ora, x, tipo: p.byte != nil ? "b" : "f", tratto: soglia / 5) {
                    ferme[l.id] = "lenta"
                    avvisa("Rallentata: " + l.titolo, (p.byte != nil ? "Va a \(velocitaLeggibile(a)), di solito \(velocitaLeggibile(n))." : "Va a meno di metà della sua velocità normale.") + " Può essere un disco in difficoltà, o una parte con tanti file piccoli.", chat: l.sessione, lavoro: l.id)
                }
                // i processi si guardano solo se serve: quando non avanza da un po', o non dice mai a che punto è
                if !v.avvisato, muta || ora - v.dal >= soglia * 0.4, ora - v.vitaAlle >= soglia / 5 { v.vitaAlle = ora; daMisurare[l.id] = l.uscita }
                seguiti[l.id] = v
            } else if let e = l.esito {
                seguiti[l.id] = nil; ferme[l.id] = nil
                let fermata = e == "interrotto" || [130, 137, 143, 144].contains(l.codice ?? 0)      // chiusa da fuori: di solito l'hai voluto tu, o Claude
                let disco = Fatta(id: "", titolo: "", esito: e, problema: l.ultimoProblema, inizio: 0, fine: 0).diDisco      // per questa c'è già l'avviso del disco
                if e != "ok", !ripresi.contains(l.id), !disco, !fermata || messe.contains(l.sessione) { avvisa((fermata ? "Interrotta: " : "Finita con un errore: ") + l.titolo, l.ultimoProblema, chat: l.sessione) }
            } else if ora - (l.fine ?? ora) > 120 { seguiti[l.id] = nil; ferme[l.id] = nil }
        }
        misura(daMisurare)
    }
    func misura(_ u: [String: String]) {
        guard !u.isEmpty, !vitaInCorso else { return }
        vitaInCorso = true
        DispatchQueue.global(qos: .utility).async {
            let pid = processiDi(u), foto = u.reduce(into: [String: Vita]()) { $0[$1.key] = Vita(pid[$1.key] ?? [], uscita: $1.value) }
            DispatchQueue.main.async {
                self.vitaInCorso = false
                for (id, n) in foto where self.seguiti[id] != nil {
                    if let prima = self.seguiti[id]!.vita { if n.lavorato(da: prima) { self.seguiti[id]!.vivoAl = Date().timeIntervalSince1970 } }
                    self.seguiti[id]!.vita = n
                }
            }
        }
    }
    /// Finita la pausa: il tempo passato da ferme non conta come lentezza né come blocco.
    func scongelate(_ id: [String]) { for i in id { seguiti[i] = nil; ferme[i] = nil; if let l = lavori[i] { l.ritmo = Andatura(); l.freno = "" } } }
    /// "Ferma e fai riprendere": chiude l'operazione e tutti i suoi processi. Claude se ne accorge da solo, legge il perché nell'uscita e riparte.
    func riprendi(_ id: String) {
        guard let l = lavori[id], l.attivo, !l.guardia, !ripresi.contains(id) else { return }
        ripresi.insert(id)
        let uscita = l.uscita, titolo = l.titolo, chat = l.sessione, come = ferme[id] == "lenta" ? "andava molto più piano del solito" : "non avanzava più"
        DispatchQueue.global(qos: .userInitiated).async {
            let pid = processiDi([id: uscita])[id] ?? []
            if let h = FileHandle(forWritingAtPath: uscita) {
                h.seekToEndOfFile()
                h.write(Data("\nFERMATA DAL SEMAFORO: l'utente ha premuto \"Ferma e fai riprendere\" perché \"\(titolo)\" \(come). Ora va ripresa da dove era arrivata, senza rifare le parti già finite, dopo aver controllato che dischi e file siano raggiungibili.\n".utf8)); h.closeFile()
            }
            for p in pid { kill(p, SIGTERM) }      // prima chi comanda, poi i figli: così non passa al file successivo
            var vivi = pid
            for _ in 0..<20 { Thread.sleep(forTimeInterval: 0.5); vivi = Set(processiDi([id: uscita])[id] ?? []).intersection(pid).sorted(); if vivi.isEmpty { break } }
            if !vivi.isEmpty { DispatchQueue.main.async { self.ripresi.remove(id); self.avvisa("Non si ferma: " + titolo, "Probabilmente aspetta un disco che non risponde. Scollega e ricollega il disco.", chat: chat) } }
        }
        ferme[id] = nil
    }
    var ultimoAvviso = ""
    func avvisa(_ titolo: String, _ testo: String, chat: String? = nil, lavoro: String? = nil) { ultimoAvviso = titolo; Avvisi.mostra(titolo, testo, chat: chat, lavoro: lavoro); Telefono.manda(titolo, testo) }

    var attivi: [Lavoro] { lavori.values.filter { $0.attivo && !$0.guardia }.sorted { $0.inizio < $1.inizio } }

    // MARK: chat di Claude che stanno lavorando (avanzamento = la lista dei passi sotto il messaggio)
    var chat: [String: Lavoro] = [:]
    var titoliChat: [String: String] = [:]
    var ultimoTitolo: [String: Double] = [:]
    var chatOrdinate: [Lavoro] { chat.values.sorted { $0.inizio < $1.inizio } }

    /// Un'operazione interrotta smette di chiedere attenzione quando la sua chat torna a lavorare: Claude la rifà quasi sempre con un comando
    /// nuovo e un altro nome, quindi si guarda la chat. Servono più di 5 secondi di lavoro vero: un avviso automatico dura un attimo.
    func segnaRiprese(_ sessioni: [Sessione]) {
        for l in lavori.values where l.fermata && !l.ripresa && !l.guardia {
            guard let f = l.fine, let s = sessioni.first(where: { $0.id == l.sessione }), s.ts > f else { continue }
            var si = s.inizioTurno > f && s.ts - s.inizioTurno > 5
            if s.stato == .lavorando { let p = l.tsDopo ?? s.ts; l.tsDopo = p; si = si || s.ts - p > 5 } else { l.tsDopo = nil }
            if si { l.ripresa = true; salva(l); Storico.io.segnaRipresa(l.id) }
        }
    }

    func aggiornaChat(_ sessioni: [Sessione], titoli: [String: String] = [:]) {
        segnaRiprese(sessioni)
        let ora = Date().timeIntervalSince1970
        var viste = Set<String>()
        for s in sessioni where s.stato == .lavorando {
            let id = "chat-" + s.id
            let inizio = s.inizioTurno > 0 ? s.inizioTurno : s.ts
            let n = s.passi.count
            if n == 0 && ora - inizio < 30 && s.id != chatAperta { continue }      // risposte veloci: niente barra
            viste.insert(id)
            let l = chat[id] ?? Lavoro(id: id, o: ["inizio": inizio])
            l.perSessione = true
            l.inizio = inizio
            l.titolo = titoli[s.id] ?? titoloChat(s)
            l.fileDettagli = ""
            if n > 0 {
                let fatti = s.passi.filter { $0.stato == "completed" }.count
                let pendenti = s.passi.filter { $0.stato == "pending" }.count
                let corrente = s.passi.firstIndex { $0.stato == "in_progress" }
                let k = min(n, (corrente ?? fatti) + 1)
                // quanto dura in media un passo, dai passi già finiti in questo giro
                let durate = s.passi.compactMap { p -> Double? in
                    guard let a = p.dal, let b = p.fatto, b > a else { return nil }; return b - a
                }
                let media = durate.isEmpty ? nil : durate.reduce(0, +) / Double(durate.count)
                var fPasso = 0.0
                var restoPasso: Double? = nil
                l.passoMisurato = false
                l.velocita = ""
                if let ci = corrente {
                    let trascorso = max(0, ora - (s.passi[ci].dal ?? ora))
                    // se il passo sta facendo girare un'operazione che dà l'avanzamento, uso quella
                    let suoi = lavori.values.filter { $0.attivo && $0.sessione == s.id && !$0.fuoriBarra && $0.progresso.frazione != nil }
                    if let op = suoi.max(by: { ($0.progresso.frazione ?? 0) < ($1.progresso.frazione ?? 0) }), let f = op.progresso.frazione {
                        fPasso = f; restoPasso = op.mancano; l.passoMisurato = true
                        l.velocita = op.velocita
                    } else if let m = media {
                        // se il passo dura più della media non resto fermo a "<1 min": la durata prevista
                        // cresce con il tempo passato (1,3 volte), così percentuale e tempo continuano a muoversi
                        let previsto = max(m, trascorso * 1.3)
                        fPasso = trascorso / previsto; restoPasso = previsto - trascorso
                    } else {
                        fPasso = trascorso / (trascorso + 90)
                    }
                    l.pctPasso = Int((fPasso * 100).rounded())
                } else {
                    l.pctPasso = nil
                }
                l.progresso.frazione = min(1, (Double(fatti) + fPasso) / Double(n))
                if let r = restoPasso, let m = media ?? (pendenti == 0 ? 0 : nil) {
                    l.finePrevista = ora + r + m * Double(pendenti)
                } else {
                    l.finePrevista = nil
                }
                l.progresso.dettaglio = "passo \(k) di \(n)"
                l.progresso.nota = corrente.map { s.passi[$0].testo } ?? ""
                l.breve = "\(k)/\(n)"
            } else {
                l.progresso = Progresso()
                l.breve = ""
                l.pctPasso = nil
                l.finePrevista = nil
            }
            chat[id] = l
        }
        for id in chat.keys where !viste.contains(id) { chat[id] = nil }
    }

    /// Il nome della chat come lo vedi nella barra laterale di Claude (lo leggo dalla conversazione).
    func titoloChat(_ s: Sessione) -> String {
        let ora = Date().timeIntervalSince1970
        if !s.transcript.isEmpty, ora - (ultimoTitolo[s.id] ?? 0) > 15 {
            ultimoTitolo[s.id] = ora
            let path = s.transcript, sid = s.id
            coda.async {
                let (_, c, _) = leggiPezzi(path, coda: 600_000)
                if let g = cerca(#""customTitle":("(?:[^"\\]|\\.)*")"#, c, ultimo: true),
                   let t = (try? JSONSerialization.jsonObject(with: Data(g[1].utf8), options: .fragmentsAllowed)) as? String, !t.isEmpty {
                    DispatchQueue.main.async { self.titoliChat[sid] = t }
                }
            }
        }
        return titoliChat[s.id] ?? s.titolo
    }

    /// Controlli in background ogni 3 s e aggiornamento delle righe del menu se è aperto.
    func aggiorna() {
        leggiFile()
        let ora = Date().timeIntervalSince1970
        for l in lavori.values where !l.inControllo && ora - l.ultimoControllo >= (menuAperto || (!l.guardia && (chatAperta.isEmpty || l.sessione == chatAperta)) ? 3 : 8) {
            if l.attivo { controlla(l) }
            else if l.esito == nil, let f = l.fine, ora - f < 120 { cercaEsitoTardi(l) }
        }
        sorveglia()
        for l in lavori.values where l.attivo && !l.perSessione && !l.guardia && !Pausa.io.congelata(l.id) { if let x = l.progresso.byte ?? l.progresso.frazione { _ = l.ritmo.segna(ora, x, tipo: l.progresso.byte != nil ? "b" : "f", tratto: 20, ancheFerma: true) } }
        cercaFreni(ora)
        if menuAperto { for (id, r) in righe { if let l = lavori[id] ?? chat[id] { r.mostra(l) } } }
    }

    /// Regola fissa: la barra mostra solo la chat aperta in Claude (i suoi passi, oppure le sue operazioni
    /// in background). Il lavoro delle altre chat resta nell'elenco del menu.
    var daMostrare: [Lavoro] {
        let attivi = self.attivi.filter { !$0.fuoriBarra }      // gli export di Final Cut hanno già la loro barra
        if chatAperta.isEmpty { return attivi + chatOrdinate }      // non so ancora quale chat è aperta
        let sue = attivi.filter { $0.sessione == chatAperta }
        if let c = chat["chat-" + chatAperta], !c.breve.isEmpty || sue.isEmpty { return [c] }
        return sue
    }

    /// Nella barra c'è un solo segno: ✗, per un'operazione fallita con Claude fermo. Resta finché non la vedi, poi un altro minuto.
    /// Se Claude riprende a lavorare se ne occupa lui: non torna più. ✓ e ! stanno solo nel menu.
    var occupate: Set<String> = [], guardata: (Lavoro) -> Bool = { _ in false }
    var chiuse: Set<String> = [], vistaAlle: [String: Double] = [:]
    let accesa = Date().timeIntervalSince1970
    func fallita(_ ora: Double) -> Lavoro? {
        var v: Lavoro?
        for l in lavori.values where l.esito == "errore" && !l.guardia && !l.fuoriBarra && !chiuse.contains(l.id) {
            guard let f = l.fine, f > accesa else { continue }
            if occupate.contains(l.sessione) { chiuse.insert(l.id); continue }
            if let q = vistaAlle[l.id] { if ora - q > 60 { chiuse.insert(l.id); continue } }
            else if guardata(l) { vistaAlle[l.id] = ora }
            if ora - f >= 5, chatAperta.isEmpty || l.sessione == chatAperta, (l.fine ?? 0) > (v?.fine ?? 0) { v = l }
        }
        return v
    }

    var internet: () -> Bool = { true }, frenoAlle: [String: Double] = [:], frenoInCorso = false
    var risparmioDal: Double? = ProcessInfo.processInfo.isLowPowerModeEnabled ? 0 : nil
    /// Con la barra gialla cerca il motivo, e lo ricontrolla ogni 30 secondi. Se tutto va al suo passo non misura niente.
    func cercaFreni(_ ora: Double) {
        risparmioDal = ProcessInfo.processInfo.isLowPowerModeEnabled ? (risparmioDal ?? ora) : nil
        for l in lavori.values where !l.perSessione {
            guard l.attivo, l.ritmo.detto || ferme[l.id] != nil else { if !l.freno.isEmpty { l.freno = ""; frenoAlle[l.id] = nil }; continue }
            if l.freno.isEmpty { l.freno = "cerco il motivo…" }
            guard !frenoInCorso, ora - (frenoAlle[l.id] ?? 0) >= 30 else { continue }
            frenoInCorso = true; frenoAlle[l.id] = ora
            let u = l.uscita, rete = internet(), poco = (risparmioDal ?? 0) > l.inizio
            DispatchQueue.global(qos: .utility).async { [weak l] in
                var f = Freno.misura(uscita: u, internet: rete, risparmio: poco)
                DispatchQueue.main.async {
                    self.frenoInCorso = false
                    f.errori = !f.disco.isEmpty && Salute.io.recenti(f.disco, ora - 900)
                    if let l, !l.freno.isEmpty { l.freno = f.frase }
                }
            }
        }
    }

    /// Barra gialla: un'operazione della chat aperta va a meno di metà del suo passo normale (dopo circa 2 minuti), o è ferma. Torna bianca da sola.
    var rallenta: Bool {
        lavori.values.contains { $0.attivo && !$0.guardia && !$0.fuoriBarra && (chatAperta.isEmpty || $0.sessione == chatAperta) && ($0.ritmo.detto || ferme[$0.id] != nil) }
    }

    /// Il pezzo da disegnare a sinistra del semaforo (nil = niente da mostrare).
    func pezzo(passo: Int, tempo: Double = Date().timeIntervalSince1970) -> PezzoBarra? {
        let ora = Date().timeIntervalSince1970
        let attivi = daMostrare
        if attivi.isEmpty {
            guard fallita(ora) != nil else { testoBarra = ""; return nil }
            testoBarra = "✗"
            return PezzoBarra(frazione: 1, pieno: rossoErrore, testo: "", segno: ("✗", rossoErrore), chiave: "fine✗", aiuto: "Un'operazione in background è finita con un errore")
        }
        let frazioni = attivi.compactMap { $0.progresso.frazione }
        let media = frazioni.isEmpty ? nil : frazioni.reduce(0, +) / Double(frazioni.count)
        // il tempo che manca si mostra solo se si conosce per tutte le cose in corso che hanno una percentuale
        let tuttiNoti = attivi.allSatisfy { $0.mancano != nil || $0.progresso.frazione == nil }
        let mancano = tuttiNoti ? attivi.compactMap { $0.mancano }.max() : nil
        var s = attivi.count > 1 ? "\(attivi.count) · " : ""
        var minimoTesto = "", minimoCorto = ""
        var frazioneMostrata = media
        // bianco = tutto il lavoro, grigio = solo il passo o il file in corso
        var alfa: CGFloat = 1
        let grigio: CGFloat = UserDefaults.standard.bool(forKey: "dissolvenze") ? CGFloat(0.3 + 0.7 * (0.5 + 0.5 * cos(tempo * 2 * .pi / 2))) : 0.6
        if attivi.count == 1, let c = attivi.first, c.perSessione {
            // ogni 3 secondi: "2/3" e poi "48% · ~3 min" (percentuale di tutto il lavoro)
            if c.breve.isEmpty { s = minuti(ora - c.inizio) }
            else {
                var pct = "\(Int(((c.progresso.frazione ?? 0) * 100).rounded()))%"
                if let r = c.mancano { pct += r > 0 ? " · " + stima(r) : "" }
                let delPasso = c.breve + (c.pctPasso.map { " · \($0)%" } ?? "")
                // se il passo sta trasferendo file: "2/3 · 45%", poi "2/3 · 24 MB/s", poi il totale
                let delPassoVel = c.velocita.isEmpty ? "" : c.breve + " · " + c.velocita
                let giro = delPassoVel.isEmpty ? ((passo / 6) % 2) * 2 : (passo / 6) % 3
                if giro < 2 || c.progresso.frazione == nil {
                    // il passo in corso: barra e percentuale del passo
                    s = giro == 1 ? delPassoVel : delPasso
                    frazioneMostrata = c.pctPasso.map { Double($0) / 100 } ?? c.progresso.frazione
                    if c.progresso.frazione != nil { alfa = grigio }
                } else {
                    // tutto il lavoro: barra e percentuale totali
                    s = pct
                }
                minimoTesto = [delPasso, delPassoVel, pct].max { $0.count < $1.count } ?? pct
                minimoCorto = [delPasso, delPassoVel, senzaTempo(pct)].max { $0.count < $1.count } ?? ""
            }
        } else if let op = attivi.first(where: { !$0.perSessione && $0.progresso.file != nil }), let fl = op.progresso.file, let f = op.progresso.frazione,
                  attivi.filter({ $0.progresso.file != nil }).count == 1 {
            // ogni 3 secondi, a turno: il file in corso "2/208 · 79%", la velocità "24 MB/s", il totale "45% · ~2 h 10 min"
            let delFile = "\(fl.breve) · \(fl.pct)%"
            let giro = fl.velocita.isEmpty ? ((passo / 6) % 2) * 2 : (passo / 6) % 3
            var tot = "\(Int((f * 100).rounded()))%"
            if let r = op.mancano { tot += r > 0 ? " · " + stima(r) : "" }
            if giro == 1 {
                s = fl.velocita; frazioneMostrata = Double(fl.pct) / 100; alfa = grigio
            } else if giro == 0 {
                s = delFile; frazioneMostrata = Double(fl.pct) / 100; alfa = grigio
            } else {
                s = tot; frazioneMostrata = f
            }
            minimoTesto = [delFile, fl.velocita, tot].max { $0.count < $1.count } ?? tot
            minimoCorto = [delFile, fl.velocita, senzaTempo(tot)].max { $0.count < $1.count } ?? ""
        } else if let m = media {
            var pct = "\(Int((m * 100).rounded()))%"
            if let r = mancano { pct += r > 0 ? " · " + stima(r) : "" }
            let vel = attivi.count == 1 ? attivi[0].velocita : ""      // un trasferimento solo: alterna con la velocità
            s += !vel.isEmpty && (passo / 6) % 2 == 1 ? vel : pct
            if !vel.isEmpty { minimoTesto = pct.count > vel.count ? pct : vel; minimoCorto = vel }
        } else {
            s += "\(minuti(ora - (attivi.first?.inizio ?? ora)))"
        }
        testoBarra = s
        let aiuto = attivi.count == 1 ? (attivi[0].perSessione ? "Chat al lavoro: " : "In background: ") + attivi[0].titolo
                                      : "In corso: " + attivi.map { $0.titolo }.joined(separator: ", ")
        let lenta = rallenta
        let chiave = testoBarra + (lenta ? "L" : "") + (!conBarretta ? "" : media == nil ? "-\(passo % 16)" : "-\(Int((media ?? 0) * 200))") + "-\(Int(alfa * 20))" + (conBarretta ? "-\(Int((frazioneMostrata ?? 0) * 200))" : "")
        return PezzoBarra(frazione: frazioneMostrata, pieno: nil, testo: s, segno: nil, chiave: chiave, aiuto: aiuto + (lenta ? "\nRallenta: " + (lavori.values.first { !$0.freno.isEmpty && (chatAperta.isEmpty || $0.sessione == chatAperta) }?.freno ?? "va più piano del solito") : ""), alfa: alfa, testoMinimo: minimoTesto, lenta: lenta, minimoCorto: minimoCorto)
    }

    /// Aggiunge in cima al menu del semaforo le operazioni in background. Torna false se non ce ne sono.
    @discardableResult
    func aggiungiVoci(_ m: NSMenu, bersaglio: AnyObject) -> Bool {
        righe = [:]
        let ora = Date().timeIntervalSince1970
        let elenco = chatOrdinate + lavori.values.filter { !$0.guardia && ($0.attivo || (($0.fine ?? 0) > ora - 600 && $0.esito != nil && $0.esito != "ok" && !$0.ripresa)) }
            .sorted { ($0.attivo ? 0 : 1, -$0.inizio) < ($1.attivo ? 0 : 1, -$1.inizio) }
        for l in elenco.prefix(6) {
            let r = RigaLavoro(); r.mostra(l); righe[l.id] = r
            let mi = NSMenuItem(); mi.view = r; m.addItem(mi)
        }
        return !elenco.isEmpty
    }

    func togliFinite() {
        for l in lavori.values where !l.attivo {
            try? FileManager.default.removeItem(at: cartellaLavori.appendingPathComponent(l.id + ".json"))
            lavori[l.id] = nil
        }
    }

    func pulisciVecchi() {
        let ora = Date().timeIntervalSince1970
        for l in lavori.values where !l.attivo && ora - (l.fine ?? ora) > 86400 {
            try? FileManager.default.removeItem(at: cartellaLavori.appendingPathComponent(l.id + ".json"))
        }
    }

    /// ~/.claude/semaforo/barra-ora.txt: quello che mostra la barra, per controlli e per Claude.
    var ultimoRiepilogo = ""
    var riepilogoAlle = 0.0
    func scriviRiepilogo(extra: @autoclosure () -> String) {
        let ora = Date().timeIntervalSince1970
        guard ora - riepilogoAlle >= 10 else { return }
        riepilogoAlle = ora
        var righeTesto = ["barra: " + (testoBarra.isEmpty ? "(nascosta)" : testoBarra) + " | larga \(Int(larghezzaIcona)) pt"]
        righeTesto.append(extra())
        for l in lavori.values.sorted(by: { $0.inizio < $1.inizio }) where l.attivo || (l.fine ?? 0) > ora - 600 {
            let f = l.progresso.frazione.map { "\(Int(($0 * 100).rounded()))%" } ?? "?"
            let m = l.mancano.map { "mancano " + stima($0) } ?? "-"
            let stato = l.attivo ? "in corso" : "finita (\(l.esito ?? "esito ?")\(l.codice.map { ", codice \($0)" } ?? ""))"
            righeTesto.append("\(l.id) | \(l.titolo) | \(stato) | \(l.segno?.0 ?? "") | \(f) | \(l.progresso.dettaglio)\(l.velocita.isEmpty ? "" : " a " + l.velocita) | \(m) | errori \(l.errori) avvisi \(l.avvisi)\(l.freno.isEmpty ? "" : " | rallenta: " + l.freno) | \(l.ultimoProblema.isEmpty ? l.progresso.nota : l.ultimoProblema)\(l.fuoriBarra ? " | fuori dalla barra" : "")")
        }
        for c in chatOrdinate {
            let f = c.progresso.frazione.map { "\(Int(($0 * 100).rounded()))%" } ?? "?"
            righeTesto.append("\(c.id) | \(c.titolo) | chat al lavoro da \(minuti(ora - c.inizio)) | \(f) | \(c.progresso.dettaglio) | passo al \(c.pctPasso.map { "\($0)%" } ?? "?")\(c.passoMisurato ? " misurato" : " stimato") | \(c.mancano.map { "mancano " + stima($0) } ?? "-") | \(c.progresso.nota)")
        }
        let testo = righeTesto.joined(separator: "\n") + "\n"
        if testo != ultimoRiepilogo {
            ultimoRiepilogo = testo
            try? testo.write(to: cartellaLavori.deletingLastPathComponent().appendingPathComponent("barra-ora.txt"), atomically: true, encoding: .utf8)
        }
    }
}

// MARK: - Crediti e contesto (la mini barra sotto la barra)
//
// Crediti: ogni tanto chiedo a Claude Code "/usage" (claude -p /usage). È un comando locale:
// non parla con il modello, non consuma crediti, dura ~2 secondi.
// Contesto: lo leggo dalla conversazione della sessione corrente (l'ultimo messaggio di Claude
// dice quanti token occupa). Claude riassume da solo la conversazione al 92%.

struct Limite {
    var usato: Int
    var reset: Date?
    var rimasti: Int { (reset.map { $0 < Date() } ?? false) ? 100 : max(0, 100 - usato) }
}

/// Niente scritte, solo colori:
///   crediti  = bianchi (il colore del testo della barra), rossi quando ne resta meno del 20%
///   contesto = blu, giallo quando ne resta meno del 20%
let sogliaConsumi = 20
let bluContesto = NSColor(srgbRed: 0.35, green: 0.68, blue: 1.00, alpha: 1)
func coloreCrediti(_ r: Int?, _ normale: NSColor) -> NSColor { (r ?? 100) < sogliaConsumi ? rossoErrore : normale }
func coloreContesto(_ r: Int?) -> NSColor { (r ?? 100) < sogliaConsumi ? Colori.giallo : bluContesto }

func dataReset(_ testo: String, fuso: String?) -> Date? {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = fuso.flatMap { TimeZone(identifier: $0) } ?? .current
    var cal = Calendar(identifier: .gregorian); cal.timeZone = f.timeZone
    f.defaultDate = cal.startOfDay(for: Date())     // anno e giorno di oggi, minuti a zero se mancano
    let t = testo.replacingOccurrences(of: "am", with: "AM").replacingOccurrences(of: "pm", with: "PM")
        .trimmingCharacters(in: .whitespaces)
    for formato in ["MMM d 'at' h:mma", "MMM d 'at' ha", "MMM d, yyyy 'at' h:mma", "MMM d, yyyy 'at' ha", "h:mma", "ha", "MMM d"] {
        f.dateFormat = formato
        guard var d = f.date(from: t) else { continue }
        if formato.hasPrefix("h") { if d < Date().addingTimeInterval(-60) { d += 86400 } }
        else if !formato.contains("yyyy"), d < Date().addingTimeInterval(-2 * 86400),
                let dopo = Calendar.current.date(byAdding: .year, value: 1, to: d) { d = dopo }
        return d
    }
    return nil
}

func quandoReset(_ d: Date?) -> String {
    guard let d else { return "" }
    let cal = Calendar.current
    let ora = DateFormatter(); ora.locale = Locale(identifier: "it_IT"); ora.dateFormat = "HH:mm"
    if d < Date() { return "si sono ricaricati" }
    if cal.isDateInToday(d) { return "si ricaricano alle " + ora.string(from: d) }
    if cal.isDateInTomorrow(d) { return "si ricaricano domani alle " + ora.string(from: d) }
    let g = DateFormatter(); g.locale = Locale(identifier: "it_IT"); g.dateFormat = "EEEE d MMMM"
    return "si ricaricano " + g.string(from: d) + " alle " + ora.string(from: d)
}

func migliaia(_ n: Int) -> String { n >= 1000 ? "\(Int((Double(n) / 1000).rounded())) mila" : "\(n)" }

/// Chiede a Claude Code i limiti d'uso. Torna il testo del risultato (o un errore).
func chiediUso() -> (testo: String, errore: String) {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let candidati = [home.appendingPathComponent(".local/bin/claude").path, "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
    guard let claude = candidati.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
        return ("", "non trovo il programma claude")
    }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: claude)
    p.arguments = ["-p", "/usage", "--output-format", "json", "--no-session-persistence", "--strict-mcp-config"]
    p.currentDirectoryURL = home.appendingPathComponent(".claude/semaforo")
    p.environment = ["HOME": home.path, "USER": NSUserName(), "LOGNAME": NSUserName(),
                     "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8", "SEMAFORO_USO": "1"]
    let tubo = Pipe()
    p.standardOutput = tubo
    p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return ("", "non riesco ad avviare claude") }
    let guardia = DispatchWorkItem { if p.isRunning { p.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + 40, execute: guardia)
    let d = tubo.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guardia.cancel()
    guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let r = o["result"] as? String else {
        return ("", "risposta di claude non leggibile")
    }
    if o["is_error"] as? Bool == true { return ("", String(r.prefix(120))) }
    return (r, "")
}

/// Token occupati dalla conversazione (ultimo messaggio di Claude, o dopo un riassunto) e modello.
func leggiContesto(_ path: String) -> (token: Int, modello: String)? {
    // quasi sempre basta la fine del file; il resto solo se serve
    return leggiContesto(path, quanta: 100_000) ?? leggiContesto(path, quanta: 600_000) ?? leggiContesto(path, quanta: 3_000_000)
}
func leggiContesto(_ path: String, quanta: UInt64) -> (token: Int, modello: String)? {
    let (_, coda, _) = leggiPezzi(path, coda: quanta)
    var righe = coda.split(separator: "\n", omittingEmptySubsequences: true)
    if !righe.isEmpty { righe.removeFirst() }   // la prima può essere tagliata a metà
    for r in righe.reversed() {
        if r.contains("\"compact_boundary\"") || r.contains("\"compactMetadata\"") {
            if let o = (try? JSONSerialization.jsonObject(with: Data(r.utf8))) as? [String: Any],
               let m = o["compactMetadata"] as? [String: Any], let post = m["postTokens"] as? Int { return (post, "") }
            continue
        }
        guard r.contains("\"type\":\"assistant\""), r.contains("\"usage\""), !r.contains("\"isSidechain\":true"),
              let o = (try? JSONSerialization.jsonObject(with: Data(r.utf8))) as? [String: Any],
              let msg = o["message"] as? [String: Any], let u = msg["usage"] as? [String: Any] else { continue }
        let n = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "output_tokens"]
            .reduce(0) { $0 + (u[$1] as? Int ?? 0) }
        if n == 0 { continue }
        return (n, msg["model"] as? String ?? "")
    }
    return nil
}

/// Grandezza del contesto: 400 mila (autoCompactWindow) o meno se il modello ne ha meno.
func finestraContesto(modello: String) -> Int {
    let home = FileManager.default.homeDirectoryForCurrentUser
    var finestra = 400_000
    if let d = try? Data(contentsOf: home.appendingPathComponent(".claude/settings.json")),
       let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let w = o["autoCompactWindow"] as? Int, w > 0 {
        finestra = w
    }
    let cartella = home.appendingPathComponent(".claude/cache/model-catalog")
    for f in (try? FileManager.default.contentsOfDirectory(at: cartella, includingPropertiesForKeys: nil)) ?? [] where !modello.isEmpty {
        guard let d = try? Data(contentsOf: f), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let cat = o["catalog"] as? [String: Any], let conf = cat["config"] as? [String: Any],
              let modelli = conf["models"] as? [[String: Any]] else { continue }
        for m in modelli where modello.hasPrefix(m["id"] as? String ?? "§") {
            if let rt = m["runtime"] as? [String: Any], let max = rt["max_input_tokens"] as? Int, max > 0 { return min(finestra, max) }
        }
    }
    return finestra
}

final class Consumi {
    var cinqueOre: Limite?
    var settimana: Limite?
    var aggiornato: Date?
    var errore = ""
    var inCorso = false
    var ultimaRichiesta: Double = 0

    var token: Int?
    var finestra = 400_000
    var sid = ""
    var titoloSessione = ""
    var modTranscript: Double = -1
    var contestoInCorso = false
    var ultimoContesto: Double = 0
    let coda = DispatchQueue(label: "semaforo.consumi", qos: .utility)

    var crediti: Int? { [cinqueOre, settimana].compactMap { $0?.rimasti }.min() }
    /// Contesto che resta prima del riassunto automatico (0% = Claude riassume la chat).
    var contesto: Int? {
        token.map { t in
            let limite = Double(finestra) * puntoRiassunto
            return max(0, Int(((limite - Double(t)) / limite * 100).rounded()))
        }
    }
    var campioni: [(t: Double, n: Int)] = []
    /// Secondi che mancano al riassunto, dalla velocità con cui si è riempita la chat negli ultimi 15 minuti.
    var riassuntoTra: Double? {
        guard let t = token, let ultimo = campioni.last, let primo = campioni.first(where: { ultimo.t - $0.t <= 900 }),
              ultimo.t - primo.t >= 30, ultimo.n > primo.n else { return nil }
        let velocita = Double(ultimo.n - primo.n) / (ultimo.t - primo.t)
        return (Double(finestra) * puntoRiassunto - Double(t)) / velocita
    }

    /// Ogni 2 minuti mentre Claude lavora, ogni 10 quando è fermo, subito dopo una ricarica.
    func aggiornaCrediti(attivo: Bool, forza: Bool = false) {
        let ora = Date().timeIntervalSince1970
        let ricaricati = [cinqueOre, settimana].contains { l in l.map { $0.reset.map { $0 < Date() } ?? false } ?? false }
        let attesa: Double = forza ? 0 : (ricaricati ? 60 : (attivo ? ((crediti ?? 0) < 20 ? 120 : 300) : 1200) * (aBatteria ? 2 : 1))
        guard !inCorso, ora - ultimaRichiesta >= attesa else { return }
        inCorso = true; ultimaRichiesta = ora
        coda.async {
            let (testo, err) = chiediUso()
            DispatchQueue.main.async { self.inCorso = false; self.leggiUso(testo, err) }
        }
    }

    /// Previsione: dal ritmo dell'ultima ora, quando finiscono i crediti delle 5 ore (nil = non si sa ancora).
    var storia: [(t: Double, u: Int)] = []
    func previsione(_ ora: Double = Date().timeIntervalSince1970) -> String? {
        guard let l = cinqueOre, l.rimasti > 0, let reset = l.reset?.timeIntervalSince1970, reset > ora,
              let z = storia.last, let a = storia.first(where: { z.t - $0.t <= 3600 }), z.t - a.t >= 900 else { return nil }
        guard z.u > a.u else { return "a questo ritmo bastano fino alla ricarica" }
        let fine = z.t + Double(100 - z.u) / (Double(z.u - a.u) / (z.t - a.t))
        return fine >= reset ? "a questo ritmo bastano fino alla ricarica"
            : "a questo ritmo finiscono prima, alle " + orario(Date(timeIntervalSince1970: fine))
    }
    func ricorda() {
        guard let l = cinqueOre else { return }
        let ora = Date().timeIntervalSince1970
        if let u = storia.last, l.usato < u.u { storia = [] }        // ricaricati: si riparte
        storia.append((ora, l.usato)); storia.removeAll { ora - $0.t > 5400 }
        salvaValori()
    }
    /// Ultimi valori su disco: al riavvio crediti e contesto si vedono subito.
    func salvaValori() {
        func v(_ l: Limite?) -> [Double]? { l.map { [Double($0.usato), $0.reset?.timeIntervalSince1970 ?? 0] } }
        var o: [String: Any] = ["storia": storia.map { [$0.t, Double($0.u)] }, "sid": sid, "finestra": finestra]
        o["ore5"] = v(cinqueOre); o["sett"] = v(settimana); o["token"] = token
        UserDefaults.standard.set(o, forKey: "ultimiValori")
    }
    init() {
        guard let o = UserDefaults.standard.dictionary(forKey: "ultimiValori") else { return }
        func l(_ k: String) -> Limite? { (o[k] as? [Double]).flatMap { $0.count == 2 ? Limite(usato: Int($0[0]), reset: $0[1] > 0 ? Date(timeIntervalSince1970: $0[1]) : nil) : nil } }
        cinqueOre = l("ore5"); settimana = l("sett"); token = o["token"] as? Int; sid = o["sid"] as? String ?? ""; finestra = o["finestra"] as? Int ?? 400_000
        storia = (o["storia"] as? [[Double]] ?? []).filter { $0.count == 2 }.map { ($0[0], Int($0[1])) }
    }

    func leggiUso(_ testo: String, _ err: String) {
        guard err.isEmpty else { errore = err; return }
        var trovato = false
        for riga in testo.components(separatedBy: "\n") {
            let r = riga.trimmingCharacters(in: .whitespaces)
            guard let g = cerca(#"^Current (session|week \(all models\)):\s*(\d+)% used(?:.*?·\s*resets\s+(.+?))?\s*(?:\(([^)]+)\))?\s*$"#, r),
                  let usato = Int(g[2]) else { continue }
            let l = Limite(usato: usato, reset: g[3].isEmpty ? nil : dataReset(g[3], fuso: g[4].isEmpty ? nil : g[4]))
            if g[1] == "session" { cinqueOre = l } else { settimana = l }
            trovato = true
        }
        errore = trovato ? "" : "Claude non ha dato i limiti d'uso"
        if trovato { aggiornato = Date(); ricorda() }
    }

    func aggiornaContesto(sid nuovoSid: String, transcript: String, titolo: String) {
        guard !transcript.isEmpty, !contestoInCorso else { return }
        let ora = Date().timeIntervalSince1970
        let mod = modificato(transcript)
        if nuovoSid == sid && (mod == modTranscript || ora - ultimoContesto < (aBatteria ? 40 : 20)) { titoloSessione = titolo; return }
        contestoInCorso = true; ultimoContesto = ora
        coda.async {
            let r = leggiContesto(transcript)
            let w = finestraContesto(modello: r?.modello ?? "")
            DispatchQueue.main.async {
                self.contestoInCorso = false
                self.modTranscript = mod
                if nuovoSid != self.sid { self.token = nil; self.campioni = [] }
                self.sid = nuovoSid; self.titoloSessione = titolo
                if let r {
                    self.token = r.token; self.salvaValori(); if !r.modello.isEmpty || self.finestra == 0 { self.finestra = w }
                    let ora = Date().timeIntervalSince1970
                    if let u = self.campioni.last, r.token < u.n - 1000 { self.campioni = [] }   // riassunta: si riparte
                    if self.campioni.last?.n != r.token { self.campioni.append((ora, r.token)) }
                    self.campioni.removeAll { ora - $0.t > 1800 }
                }
            }
        }
    }

    /// Dimostrazione: se esiste ~/.claude/semaforo/demo.json la mini barra mostra quei valori finti.
    var demo: [String: Double]? {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: NSHomeDirectory() + "/.claude/semaforo/demo.json")) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Double]
    }
    var stato: StatoConsumi {
        if let d = demo {
            let ora = Date()
            return StatoConsumi(ore5: d["ore5"].map { Int($0) }, sett: d["sett"].map { Int($0) }, contesto: d["contesto"].map { Int($0) },
                                reset5: d["reset5"].map { ora.addingTimeInterval($0) }, resetSett: d["resetSett"].map { ora.addingTimeInterval($0) },
                                riassuntoTra: d["riassunto"])
        }
        return StatoConsumi(ore5: cinqueOre?.rimasti, sett: settimana?.rimasti, contesto: contesto, reset5: cinqueOre?.reset, resetSett: settimana?.reset,
                     riassuntoTra: riassuntoTra)
    }
    var esauriti: Bool { if let d = demo { return d["ore5"] == 0 || d["sett"] == 0 }; return cinqueOre?.rimasti == 0 || settimana?.rimasti == 0 }
    var quandoRipartono: String {
        let r = [cinqueOre, settimana].compactMap { $0 }.filter { $0.rimasti == 0 }.compactMap { $0.reset }.max()
        return r.map { tempoReset($0) } ?? "più tardi"
    }
    func chiave(passo: Int) -> String {
        let s = stato
        return "\(s.ore5 ?? -1)/\(s.sett ?? -1)/\(s.contesto ?? -1)/\((passo / 7) % 2)/" + (esauriti ? tempoReset(s.reset5) + tempoReset(s.resetSett) : "")
            + ((s.contesto ?? 100) <= sogliaContestoPieno ? tempoRiassunto(s.riassuntoTra) : "")
    }

    var riassunto: String {
        "crediti " + (crediti.map { "\($0)%" } ?? "?") + " (5 ore: usato \(cinqueOre?.usato ?? -1)%, \(quandoReset(cinqueOre?.reset)); settimana: usato \(settimana?.usato ?? -1)%, \(quandoReset(settimana?.reset)))"
            + " · contesto " + (contesto.map { "\($0)%" } ?? "?") + " (\(token ?? 0)/\(finestra), \(titoloSessione))"
            + (errore.isEmpty ? "" : " · errore: \(errore)")
    }

    /// Voci del menu: crediti delle 5 ore e della settimana, contesto della sessione corrente.
    var inBreve: String {
        guard let c = crediti else { return "Crediti e contesto" }
        return "Crediti \(c)%" + (contesto.map { " · Contesto \($0)%" } ?? "")
    }
    func aggiungiVoci(_ m: NSMenu, bersaglio: AnyObject) {
        var righe: [PannelloConsumi.Riga] = []
        if let l = cinqueOre {
            righe.append(.init(nome: "Crediti delle 5 ore", rimasti: l.rimasti, dettagli: [quandoReset(l.reset)] + (previsione().map { [$0] } ?? []), colore: coloreCrediti(l.rimasti, .labelColor)))
        }
        if let l = settimana { righe.append(.init(nome: "Crediti della settimana", rimasti: l.rimasti, dettagli: [quandoReset(l.reset)], colore: coloreCrediti(l.rimasti, verdeSettimana))) }
        if righe.isEmpty { righe.append(.init(nome: "Crediti", rimasti: nil, dettagli: [errore.isEmpty ? "li sto chiedendo a Claude…" : errore], colore: .labelColor)) }
        if let c = contesto, let t = token {
            righe.append(.init(nome: "Contesto", rimasti: c, dettagli: ["\(migliaia(t)) token su \(migliaia(finestra))"
                + (riassuntoTra.map { " · riassunto " + ($0 <= 0 ? "ora" : "tra " + tempoRiassunto($0).replacingOccurrences(of: "~", with: "circa ")) } ?? "")], colore: coloreContesto(c)))
        } else { righe.append(.init(nome: "Contesto", rimasti: nil, dettagli: ["nessuna chat aperta"], colore: bluContesto)) }
        let pannello = NSMenuItem(); pannello.view = PannelloConsumi(righe)
        pannello.view?.toolTip = "Percentuali che restano. Al 92% del contesto Claude riassume da solo la chat" + (titoloSessione.isEmpty ? "." : ": " + titoloSessione)
        m.addItem(pannello)
        m.addItem(.separator())
        let agg = NSMenuItem(title: aggiornato.map { "Crediti aggiornati alle " + orario($0) + " · aggiorna adesso" } ?? "Aggiorna i crediti adesso",
                             action: #selector(Semaforo.aggiornaCreditiOra), keyEquivalent: "")
        agg.target = bersaglio; agg.image = iconaMenu("arrow.clockwise")
        m.addItem(agg)
        m.addItem(.separator())
    }
}

/// Crediti e contesto nel sottomenu: nome a sinistra, quanto resta a destra, barra larga e dettagli, tutti sugli stessi margini.
final class PannelloConsumi: NSView {
    struct Riga { let nome: String; let rimasti: Int?; let dettagli: [String]; let colore: NSColor }
    let righe: [Riga]
    static let largo: CGFloat = 330, margine: CGFloat = 16, stacco: CGFloat = 12
    static func alta(_ r: Riga) -> CGFloat { 17 + 5 + 6 + 4 + CGFloat(r.dettagli.count) * 15 }
    init(_ r: [Riga]) {
        righe = r
        super.init(frame: NSRect(x: 0, y: 0, width: Self.largo, height: 14 + r.map(Self.alta).reduce(0, +) + CGFloat(max(0, r.count - 1)) * Self.stacco))
        autoresizingMask = .width
        setAccessibilityLabel(r.map { $0.nome + ($0.rimasti.map { " \($0)%" } ?? "") + ", " + $0.dettagli.joined(separator: ", ") }.joined(separator: ". "))
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func draw(_ q: NSRect) {
        let x = Self.margine, w = bounds.width - 2 * x; var y: CGFloat = 7
        let taglia = NSMutableParagraphStyle(); taglia.lineBreakMode = .byTruncatingTail
        for r in righe {
            let pct = NSAttributedString(string: r.rimasti.map { "\($0)%" } ?? "–", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold), .foregroundColor: r.colore])
            pct.draw(at: NSPoint(x: x + w - pct.size().width, y: y))
            NSAttributedString(string: r.nome, attributes: [.font: NSFont.menuFont(ofSize: 13), .foregroundColor: NSColor.labelColor]).draw(at: NSPoint(x: x, y: y))
            y += 22
            let b = NSRect(x: x, y: y, width: w, height: 6)
            NSColor.labelColor.withAlphaComponent(0.13).setFill(); NSBezierPath(roundedRect: b, xRadius: 3, yRadius: 3).fill()
            if let p = r.rimasti, p > 0 {
                r.colore.setFill(); NSBezierPath(roundedRect: NSRect(x: x, y: y, width: max(6, w * CGFloat(min(100, p)) / 100), height: 6), xRadius: 3, yRadius: 3).fill()
            }
            y += 10
            for d in r.dettagli {
                NSAttributedString(string: d.prefix(1).uppercased() + d.dropFirst(), attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: grigioLeggibile, .paragraphStyle: taglia])
                    .draw(in: NSRect(x: x, y: y, width: w, height: 15)); y += 15
            }
            y += Self.stacco
        }
    }
}

func orario(_ d: Date) -> String {
    let f = DateFormatter(); f.locale = Locale(identifier: "it_IT"); f.dateFormat = "HH:mm"; return f.string(from: d)
}

/// Barretta piccola: binario chiaro e riempimento.
func miniBarra(_ f: Double?, colore: NSColor, larghezza: CGFloat, altezza: CGFloat) -> NSImage {
    NSImage(size: NSSize(width: larghezza, height: altezza), flipped: false) { r in
        let raggio = altezza / 2
        colore.withAlphaComponent(0.28).setFill()
        NSBezierPath(roundedRect: r, xRadius: raggio, yRadius: raggio).fill()
        if let f {
            colore.setFill()
            let w = max(altezza, r.width * CGFloat(min(1, max(0, f))))
            NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: w, height: altezza), xRadius: raggio, yRadius: raggio).fill()
        }
        return true
    }
}

// MARK: - Avvio

let args = CommandLine.arguments
if args.count >= 3, args[1] == "--comando" { print(controllaComando(uscita: args[2])); exit(0) }
if args.count >= 4, args[1] == "--telefono" { print(arrivaDalTelefono(args[2], dal: Double(args[3]) ?? 0, quanta: 4_000_000) as Any); exit(0) }
if args.count >= 3, args[1] == "--avvisi" {
    for (n, t) in ["Attacca il caricatore", "Internet non va", "Internet è tornato", "Sembra ferma: x", "Interrotta: x", "Impegno non cambiato", "Errore in: x", "Spazio quasi finito: x", "Disco bloccato: x", "Disco con errori: x", "Disco scollegato: x", "Finita con un errore: spazio", "Rallentata: x", "Non si ferma: x", "Export fermo: x", "Export non riuscito: x", "Export finiti: 3", "Export: spazio"].enumerated() {
        try? Avvisi.disegna(t)?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[2] + "\(n).png"))
    }
    exit(0)
}
if args.count >= 2, args[1] == "--controlli" {
    for (d, e) in [(30.0, "ok"), (61, "ok"), (5, "errore"), (5, "interrotto"), (5, "")] { print("\(Int(d)) s", e, "->", Fatta(id: "", titolo: "", esito: e, problema: "", inizio: 0, fine: d).importante ? "si vede" : "nascosta") }
    print("storico vero:", Storico.io.fatte.map { "\($0.titolo) (\(Int($0.fine - $0.inizio)) s, \($0.esito))" })
    print("microfono:", microfonoInUso()); print("dischi:", Spazio.dischi().map { "\($0.nome) \(Int($0.libero / 1e9)) GB" })
    let s: [(t: Double, libero: Double)] = (0...10).map { (Double($0) * 30, 20e9 - Double($0) * 3e9 / 2) }      // 50 MB/s, restano 5 GB
    let p = Spazio.pienoTra(s, totale: 1e12); print("pieno tra", p ?? -1, "op 1 h:", Spazio.pericolo(pienoTra: p!, manca: 3600), "op 30 s:", Spazio.pericolo(pienoTra: p!, manca: 30))
    print("disco fermo:", Spazio.pienoTra(s.map { ($0.t, 20e9) }, totale: 1e12) as Any)
    var r = Ritorno(); r.guarda(fermoDa: 10, ora: 1000); r.guarda(fermoDa: 400, ora: 2000); r.guarda(fermoDa: 900, ora: 2500); r.guarda(fermoDa: 1, ora: 2600)
    print("via:", r.ultima as Any, "fermo da", Int(Ritorno.fermoDa))
    print(Ritorno.frase([Fatta(id: "a", titolo: "A", esito: "ok", problema: "", inizio: 0, fine: 1), Fatta(id: "b", titolo: "B", esito: "ok", problema: "", inizio: 0, fine: 1), Fatta(id: "c", titolo: "C", esito: "errore", problema: "", inizio: 0, fine: 1)], chat: 1) ?? "-"); exit(0)
}
if args.count >= 2, args[1] == "--previsione" {
    let c = Consumi(), ora = Date().timeIntervalSince1970
    for (nome, da, a, ore) in [("veloce", 40, 70, 3.0), ("lento", 40, 45, 3.0), ("fermo", 40, 40, 3.0)] {
        c.cinqueOre = Limite(usato: a, reset: Date().addingTimeInterval(ore * 3600)); c.storia = [(ora - 3600, da), (ora, a)]
        print(nome, "->", c.previsione() ?? "-")
    }
    c.storia = [(ora, 70)]; print("un dato solo ->", c.previsione() ?? "niente")
    let t = Date(); let d = dischiInUso(); print("dischi:", d, "in", Int(Date().timeIntervalSince(t) * 1000), "ms"); print(conOra(27000), "|", conOra(100000), "|", conOra(30)); exit(0)
}
if args.count >= 3, args[1] == "--crediti" {
    // Foto del pannello dei crediti, scuro e chiaro.
    _ = NSApplication.shared
    let r: [PannelloConsumi.Riga] = [.init(nome: "Crediti delle 5 ore", rimasti: 34, dettagli: ["si ricaricano alle 21:50", "a questo ritmo finiscono prima, alle 20:40"], colore: coloreCrediti(34, .labelColor)),
        .init(nome: "Crediti della settimana", rimasti: 75, dettagli: ["si ricaricano venerdì 25 dicembre alle 18:00"], colore: verdeSettimana),
        .init(nome: "Contesto", rimasti: 61, dettagli: ["144 mila token su 400 mila · riassunto tra circa 35 min"], colore: bluContesto)]
    var righe: [NSView] = []
    for (t, f, d, e) in [("Copia del progetto sul disco", 0.62, "128/208 file", nil as String?), ("Una operazione con il nome molto lungo che non ci sta", 1.0, "", nil), ("Export interrotto", 0.3, "", "errore")] {
        let l = Lavoro(id: "x", o: ["titolo": t, "inizio": Date().timeIntervalSince1970 - 600]); l.progresso.frazione = f; l.progresso.dettaglio = d
        if f < 1 { l.finePrevista = Date().timeIntervalSince1970 + 27000 }; if let e { l.esito = e; l.fine = Date().timeIntervalSince1970 }
        let x = RigaLavoro(); x.mostra(l); righe.append(x)
    }
    for (n, ap) in [("scuro", NSAppearance.Name.darkAqua), ("chiaro", .aqua)] {
        let crediti = PannelloConsumi(r), alto = crediti.frame.height + 56 * CGFloat(righe.count)
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 330, height: alto)); v.addSubview(crediti)
        for (k, x) in righe.enumerated() { x.setFrameOrigin(NSPoint(x: 0, y: alto - 56 * CGFloat(k + 1))); v.addSubview(x) }
        let w = NSWindow(contentRect: v.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: ap); w.contentView = v
        if let b = v.bitmapImageRepForCachingDisplay(in: v.bounds) { v.cacheDisplay(in: v.bounds, to: b); try? b.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[2] + n + ".png")) }
    }
    exit(0)
}
if args.count >= 2, args[1] == "--dischi" {
    for v in volumi() { print(v.nome, contatoriDisco(v.dev).map { "esterno \($0.esterno), scritti GB \($0.scritti / 1_000_000_000), errori \($0.errori), GB \($0.byte / 1_000_000_000)" } ?? "nessun contatore") }
    func f(_ e: Int, _ b: Int, _ u: Bool = true, cpu: Double = 0, appeso: Bool = false) -> Sentinella.Foto { .init(errori: e, byte: b * 1_000_000, inUso: u, cpu: cpu, appeso: appeso) }
    func prova(_ nome: String, atteso: String, _ passi: [(Double, Sentinella.Foto?)]) {
        let s = Sentinella(); var esiti: [String] = []
        for (t, x) in passi { for (n, g) in s.valuta(t, x.map { ["A": $0] } ?? [:]) { esiti.append(Sentinella.testo(n, g, "Copia").0 + " a \(Int(t))") } }
        print(esiti.joined(separator: ", ") == atteso ? "OK " : "ERR", nome, "->", esiti)
    }
    let giri = (0...12).map { Double($0) * 30 }
    prova("copia regolare", atteso: "", giri.map { ($0, f(0, Int($0))) })
    prova("errori nuovi", atteso: "Disco con errori: A a 60", [(0, f(2, 1)), (30, f(2, 2)), (60, f(5, 3)), (90, f(7, 4))])
    prova("errori vecchi", atteso: "", [(0, f(9, 1)), (30, f(9, 2))])
    prova("scollegato in uso", atteso: "Disco scollegato: A a 30", [(0, f(0, 1)), (30, nil), (60, nil)])
    prova("espulso da libero", atteso: "", [(0, f(0, 1)), (30, f(0, 1, false)), (60, nil)])
    prova("appeso al disco", atteso: "Disco bloccato: A a 60", giri.map { ($0, f(0, 1, appeso: true)) })
    prova("copia che si ferma", atteso: "Disco bloccato: A a 180", giri.map { ($0, f(0, min(Int($0), 30))) })
    prova("ferma con briciole di sistema", atteso: "Disco bloccato: A a 180", giri.map { t in (t, { var x = f(0, min(Int(t), 30)); x.byte += Int(t) * 20; return x }()) })
    prova("file aperto, mai letto", atteso: "", giri.map { ($0, f(0, 1)) })
    prova("legge, poi calcola a lungo", atteso: "", giri.map { ($0, f(0, min(Int($0), 30), cpu: $0)) })
    prova("non usato da Claude", atteso: "", giri.map { ($0, f(0, 1, false)) })
    let due = Sentinella(); var e2: [String] = []
    for t in giri { e2 += due.valuta(t, ["A": f(0, min(Int(t), 30)), "B": f(0, min(Int(t), 30))]).map { $0.0 } }
    print(e2 == ["A o B"] ? "OK " : "ERR", "copia tra due dischi ->", e2)
    let tre = Sentinella(); e2 = []
    for t in giri { e2 += tre.valuta(t, ["A": f(t > 30 ? 1 : 0, min(Int(t), 30)), "B": f(0, min(Int(t), 30))]).map { $0.0 } }
    print(e2 == ["A"] ? "OK " : "ERR", "due dischi, errori su uno ->", e2)
    let tu = Date(); let u = Sentinella.usatiDaClaude(volumi()); print("usati da Claude adesso:", u, "in", Int(Date().timeIntervalSince(tu) * 1000), "ms")
    let t = Date(); for _ in 0..<10 { for v in volumi() { _ = contatoriDisco(v.dev) } }; print("contatori:", Date().timeIntervalSince(t) * 100, "ms a giro"); exit(0)
}
if args.count >= 3, args[1] == "--cartelli" {
    let app = NSApplication.shared; app.setActivationPolicy(.accessory)
    for (j, ap) in [NSAppearance.Name.darkAqua, .aqua].enumerated() {
        NSApp.appearance = NSAppearance(named: ap)
        for (k, x) in [("Ho finito: Montaggio reel", "4 passi completati in 6 min. Clicca per aprire la chat.", ""), ("Contesto quasi finito", "Montaggio reel: resta circa il 12%. Claude sta salvando il punto.", ""), ("Punto salvato", "Montaggio reel: tra poco Claude compatta da solo. Per farlo subito premi qui sotto, poi incolla (⌘V) e Invio.", "c"), ("Sembra ferma: Copia verso Disco 2", "Nessun avanzamento da 5 min.", "l"), ("Rallentata: Copia verso Disco 2", "Va a 12 MB/s, di solito 80 MB/s. Può essere un disco in difficoltà, o una parte con tanti file piccoli.", ""), ("Export non riuscito: Reel finale.mov", "Spazio su disco insufficiente.", "")].enumerated() {
            let c = Cartello(x.0, x.1, chat: nil, lavoro: x.2 == "l" ? x.2 : nil, copia: x.2 == "c" ? "x" : nil), v = c.fondo
            v.appearance = NSApp.appearance; v.wantsLayer = true
            if let b = v.bitmapImageRepForCachingDisplay(in: v.bounds) { v.cacheDisplay(in: v.bounds, to: b); try? b.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[2] + "\(j)\(k).png")) }
        }
    }
    exit(0)
}
// prova: gli export di Final Cut restano fuori dalla barra, tutto il resto no
if args.count >= 2, args[1] == "--spazio" {
    func ok(_ n: String, _ b: Bool) { print(b ? "OK " : "ERR", n) }
    let e = (piena: 101.0, corta: 58.0), er = (piena: 120.0, corta: 77.0), s = (piena: 176.0, corta: 136.0), no = (piena: 0.0, corta: 0.0)
    func l(_ sp: Double, _ x: (piena: Double, corta: Double), _ p: Int = 0) -> Int { livelloSpazio(sp, export: x, semaforo: s, prima: p) }
    ok("tanto spazio: interi", l(300, e) == 0); ok("manca poco: si accorcia solo l'export", l(258, e) == 1); ok("manca di più: anche il semaforo", l(230, e) == 2)
    ok("caso con export fallito (258 punti): ci sta", { let k = l(258, er); let w = (k > 0 ? er.corta : er.piena) + (k > 1 ? s.corta : s.piena) + 16; return w <= 258 }())
    ok("senza export: basta il semaforo", l(190, no) == 0 && l(170, no) == 2); ok("torna largo solo con 12 punti in più", l(300, e, 1) == 1 && l(309, e, 1) == 0)
    ok("senza tempo: 62%", senzaTempo("62% · ~2 h 48 min") == "62%" && senzaTempo("5% · <1 min") == "5%" && senzaTempo("99% · quasi") == "99%")
    ok("passi, file e velocità restano", ["2/3 · 40%", "2/3 · 24 MB/s", "12/208 · 79%", "3 min"].allSatisfy { senzaTempo($0) == $0 }); exit(0)
}
if args.count >= 2, args[1] == "--riprese" {
    func ok(_ n: String, _ b: Bool) { print(b ? "OK " : "ERR", n) }
    let bl = BarraLavori()
    func caso(_ es: String, _ cod: Int?, _ giri: [(Stato, Double, Double)], chat: String = "c") -> Bool {      // (stato, inizio del giro, ultimo segnale); fine = 1000
        let l = Lavoro(id: "prova-finta", o: ["titolo": "Sync", "sessione": "c", "fine": 1000.0, "esito": es]); l.codice = cod; bl.lavori = [l.id: l]
        for g in giri { bl.segnaRiprese([Sessione(id: chat, stato: g.0, titolo: "", dettaglio: "", ts: g.2, inizioTurno: g.1)]) }
        return l.ripresa
    }
    ok("chat ferma: resta interrotta", !caso("interrotto", nil, [(.fermo, 500, 1000), (.fermo, 500, 1030)]))
    ok("chat ripartita e al lavoro", caso("interrotto", nil, [(.lavorando, 1010, 1010), (.lavorando, 1010, 1030)]))
    ok("chat ripartita e già finita", caso("interrotto", nil, [(.finito, 1010, 1090)]))
    ok("solo un avviso automatico", !caso("interrotto", nil, [(.lavorando, 1010, 1010.5), (.finito, 1010, 1011)]))
    ok("fermata da Claude a metà del giro (codice 143)", caso("errore", 143, [(.lavorando, 500, 1001), (.lavorando, 500, 1020)]))
    ok("riaperta senza scrivere", !caso("interrotto", nil, [(.fermo, 500, 1200)]))
    ok("un errore vero resta errore", !caso("errore", 2, [(.lavorando, 1010, 1100)]))
    ok("lavora un'altra chat", !caso("interrotto", nil, [(.lavorando, 1010, 1100)], chat: "d"))
    var a = Fatta(id: "", titolo: "", esito: "interrotto", problema: "", inizio: 0, fine: 9); let b = a; a.ripresa = true
    ok("frase", Ritorno.frase([a, a, b], chat: 0) == "1 interrotta, 2 riprese"); ok("vecchio storico leggibile", (try? JSONDecoder().decode(Fatta.self, from: Data(#"{"id":"","titolo":"","esito":"ok","problema":"","inizio":0,"fine":1}"#.utf8))) != nil)
    exit(0)
}
if args.count >= 2, args[1] == "--final-cut" {
    func ok(_ n: String, _ b: Bool) { print(b ? "OK " : "ERR", n) }
    func f(_ t: String, _ n: String, compagna: Bool = true, inCorso: Bool = true) -> Bool { let l = Lavoro(id: "x", o: ["titolo": t]); l.guardaFinalCut(nota: n, compagna: compagna, inCorso: inCorso); return l.fuoriBarra }
    ok("esporta", f("Export Rosa in 4K", "Final Cut esporta (batteria 17%)")); ok("riesporta", f("Riesportazione ep 2", "Final Cut riesporta ep 2 a 24 fps"))
    ok("sta esportando", f("Esportazione primo minuto", "Final Cut sta esportando")); ok("detto nel titolo", f("Export da Final Cut", ""))
    ok("appena partito, Final Cut esporta", f("Export Rosa in 4K", "")); ok("appena partito, Final Cut fermo: resta", !f("Export Rosa in 4K", "", inCorso: false))
    ok("export con ffmpeg: resta", !f("Export 79 clip proxy", "clip 12 di 79")); ok("trascrizione: resta", !f("Trascrizione CAM 1", ""))
    ok("senza Export Final Cut aperto: resta", !f("Export Rosa in 4K", "Final Cut esporta", compagna: false))
    ok("non nomina Final Cut, ma sta esportando", f("Export multicam intero ROSSI", "export multicam intero"))
    ok("stesso comando, Final Cut fermo: resta", !f("Export multicam intero ROSSI", "export multicam intero", inCorso: false))
    let q = Lavoro(id: "q", o: ["titolo": "Export multicam intero ROSSI"]); q.guardaFinalCut(nota: "export multicam intero", compagna: true, inCorso: true, file: "ROSSI 2026 - MULTICAM INTERO.mov")
    q.guardaFinalCut(nota: "export multicam intero", compagna: true, inCorso: false); ok("stesso nome del file: fuori anche alla fine", q.fuoriBarra)
    let bl = BarraLavori(); bl.chatAperta = "c"
    let e = Lavoro(id: "e", o: ["titolo": "Export Rosa", "sessione": "c"]); e.progresso.frazione = 0.8; e.guardaFinalCut(nota: "Final Cut esporta", compagna: true, inCorso: true)
    bl.lavori = ["e": e]; ok("solo l'export: barra vuota", bl.pezzo(passo: 0) == nil)
    let t = Lavoro(id: "t", o: ["titolo": "Trascrizione", "sessione": "c"]); t.progresso.frazione = 0.3
    bl.lavori["t"] = t; ok("export e trascrizione: solo il 30%", bl.pezzo(passo: 0)?.testo.hasPrefix("30%") == true)
    bl.lavori["t"] = nil; e.fine = Date().timeIntervalSince1970; e.esito = "ok"; ok("export finito: nessun segno", bl.pezzo(passo: 0) == nil)
    let o = Date().timeIntervalSince1970
    func finto(_ es: String) -> Lavoro { let l = Lavoro(id: "z", o: ["titolo": "Copia", "sessione": "c"]); l.esito = es; l.fine = o + 1; bl.lavori = ["z": l]; bl.chiuse = []; bl.vistaAlle = [:]; bl.occupate = []; bl.guardata = { _ in false }; return l }
    func segno(_ dopo: Double) -> Bool { bl.fallita(o + dopo) != nil }
    _ = finto("ok"); ok("finita bene: nessun segno", !segno(10)); _ = finto("interrotto"); ok("interrotta: nessun segno", !segno(10))
    _ = finto("errore"); ok("fallita, Claude fermo: ✗ dopo 5 secondi", !segno(3) && segno(10)); ok("non vista: resta", segno(3000))
    bl.guardata = { _ in true }; ok("vista: un altro minuto e via", segno(3100) && segno(3150) && !segno(3170) && !segno(3180))
    _ = finto("errore"); bl.occupate = ["c"]; ok("Claude lavora: nessun segno", !segno(10)); bl.occupate = []; ok("e non torna dopo", !segno(20))
    _ = finto("errore"); bl.chatAperta = "altra"; ok("di un'altra chat: nessun segno", !segno(10)); bl.chatAperta = "c"
    let av = Lavoro(id: "a", o: ["titolo": "Copia", "sessione": "c"]); av.errori = 3; av.avvisi = 2; av.progresso.frazione = 0.5; bl.lavori = ["a": av]; ok("in corso con errori: solo i numeri", bl.pezzo(passo: 0).map { $0.segno == nil } == true)
    exit(0)
}
if args.count >= 2, args[1] == "--skill" {
    func ok(_ n: String, _ b: Bool) { print(b ? "OK " : "ERR", n) }
    ok("descrizione su una riga", SkillMac.testata("---\nname: a\ndescription: \"Fa x\"\n---\n") == ("a", "Fa x"))
    ok("descrizione a capo", SkillMac.testata("---\nname: b\ndescription: >\n  Fa y\n  e z\nmodel: m\n---\nname: no") == ("b", "Fa y e z"))
    let cr: (String) -> [String: Any] = { ["dove": $0, "cosa": "x", "ts": 1000.0] }
    ok("ricerca: aperta, lente", Ricerca.leggi(["cerca": ["a": cr("mac")]], ora: 1100).map { $0.testo } == ["Cerca nel Mac: x"])
    ok("ricerca: disco esterno", Ricerca.leggi(["cercato": ["mac": cr("disco:Archivio 1")]], ora: 1001).map { $0.testo } == ["Cerca su Archivio 1: x"])
    ok("ricerca: tutte e due, prima la lente", Ricerca.leggi(["cerca": ["a": cr("rete")], "cercato": ["mac": cr("mac")]], ora: 1001).map { $0.simbolo } == ["magnifyingglass", "globe"])
    ok("ricerca: resta 4 secondi e poi via", Ricerca.leggi(["cercato": ["mac": cr("mac")]], ora: 1003).count == 1 && Ricerca.leggi(["cercato": ["mac": cr("mac")]], ora: 1005).isEmpty && Ricerca.leggi([:]).isEmpty)
    ok("ricerca: persa da 10 minuti, via", Ricerca.leggi(["cerca": ["a": cr("mac")]], ora: 1700).isEmpty)
    let dk = DesktopClaude(); dk.corrente = "x"; func quante(_ g: Bool, _ m: Bool, _ n: Int) -> Int { dk.mouse = m ? "A" : nil; dk.ricerche = Array([Ricerca(rete: false, cosa: ""), Ricerca(rete: true, cosa: "")].prefix(n)); return dk.icone(colore: .white, guardia: g).count }
    dk.mouse = nil; dk.skill = nil; dk.ricerche = []; let fermo = dk.lampeggia; dk.ricerche = [Ricerca(rete: true, cosa: "")]; ok("lente e globo restano fissi", !fermo && !dk.lampeggia)
    let cs = Ricerca.leggi(["cerca": ["a": cr("servizio:ab"), "b": cr("rete"), "c": cr("mac")]], ora: 1001, nomi: ["ab": "Google Drive"])
    ok("connettore: catena, per ultima, col nome", cs.map { $0.simbolo } == ["magnifyingglass", "globe", "link"] && cs.last?.testo == "Google Drive: x")
    ok("connettore senza nome", Ricerca.nome("00000000-0000-0000-0000-000000000000", [:]) == "Servizio esterno" && Ricerca.nome("claude_ai_Gmail", [:]) == "Gmail")
    ok("due righe: 1, 2, 3 e 4 insieme", quante(false, false, 1) == 1 && quante(false, false, 2) == 1 && quante(true, true, 1) == 2 && quante(true, true, 2) == 2)
    let tz = Ricerca.leggi(["cerca": ["a": cr("mac"), "a#": cr("agisce")]], ora: 1001); ok("agisce sul Mac: terminale, dopo la lente", tz.map { $0.simbolo } == ["magnifyingglass", "terminale"] && tz[1].testo.hasPrefix("Agisce sul Mac"))
    let ta = DesktopClaude.iconaRicerca("terminale", .white), tb = DesktopClaude.iconaRicerca("terminale", .white, alfa: 0.3), va = disegnoVero(ta), vb = disegnoVero(tb), vl = disegnoVero(DesktopClaude.iconaRicerca("magnifyingglass", .white)), vg = disegnoVero(DesktopClaude.iconaRicerca("globe", .white))
    print("misure terminale \(va) spento \(vb) lente \(vl) globo \(vg)")
    ok("terminale: centrato, stessa altezza delle altre, il segno non si muove", abs(va.midY - 11) < 0.6 && abs(va.height - vg.height) < 1.6 && ta.size == tb.size && abs(va.minX - vb.minX) < 0.3 && vb.width < va.width - 3)
    dk.mouse = nil; dk.ricerche = [Ricerca(rete: false, cosa: ""), Ricerca(rete: false, cosa: "", agisce: true)]; ok("terminale con la lente: due righe", dk.icone(colore: .white).count == 1); dk.ricerche = []
    ok("file senza testata", SkillMac.testata("# titolo") == ("", "")); ok("taglio a fine parola", SkillMac.breve("uno due tre quattro", 11) == "uno due…")
    let q = NSTemporaryDirectory() + "prova-skill-" + UUID().uuidString, g = FileManager.default
    for (n, x) in [("buona", "---\nname: buona\ndescription: Fa x\n---\n"), ("vuota", ""), ("muta", "---\nname: muta\n---\n"), ("caduta", "---\nname: caduta\ndescription: Fa y\n---\n")] { try? g.createDirectory(atPath: q + "/.claude/skills/" + n, withIntermediateDirectories: true); try? x.write(toFile: q + "/.claude/skills/" + n + "/SKILL.md", atomically: true, encoding: .utf8) }
    try? g.createDirectory(atPath: q + "/.claude/skills/senza", withIntermediateDirectories: true); try? g.createDirectory(atPath: q + "/.claude/semaforo", withIntermediateDirectories: true)
    try? "{\"caduta\":\"errore x\"}".write(toFile: q + "/.claude/semaforo/skill-errori.json", atomically: true, encoding: .utf8)
    let e = Dictionary(uniqueKeysWithValues: SkillMac.elenco(casa: q).map { ($0.nome, $0.problema) }); try? g.removeItem(atPath: q)
    ok("skill buona: nessun pericolo", e["buona"] == ""); ok("difettose segnalate", e.count == 5 && ["vuota", "muta", "senza", "caduta"].allSatisfy { !(e[$0] ?? "").isEmpty })
    let t = Date(), v = SkillMac.elenco(); print("difettose adesso:", v.filter { !$0.problema.isEmpty }.map { $0.nome + ": " + $0.problema }); print("lette \(v.count) in \(Int(Date().timeIntervalSince(t) * 1000)) ms"); for k in v { print(k.tua ? "tua   " : "Claude", k.comando, "·", SkillMac.breve(k.cosa, 58)) }
    exit(0)
}
if args.count >= 2, args[1] == "--file" {
    func ok(_ n: String, _ b: Bool) { print(b ? "OK " : "ERR", n) }
    func t(_ v: String) -> Bool { Trasferimenti.tuo(v, casa: "/Users/x") }
    ok("Download, Scrivania e dischi esterni", t("/Users/x/Downloads/a.mov") && t("/Users/x/Desktop/b.png") && t("/Volumes/Disco/c.mov"))
    ok("servizio, nascosti e sistema: no", !t("/Users/x/Library/Caches/a") && !t("/Users/x/.claude/a.json") && !t("/private/tmp/a") && !t("/Users/altro/a"))
    let q = NSTemporaryDirectory() + "prova-file.bin"; FileManager.default.createFile(atPath: q, contents: Data(count: 5000)); let h = FileHandle(forWritingAtPath: q)!
    let a = Trasferimenti.aperti(getpid()).first { $0.via.hasSuffix("prova-file.bin") }; ok("vede il file aperto in scrittura", a?.scrive == true && a?.byte == 5000); try? h.close()
    let l = FileHandle(forReadingAtPath: q)!; ok("vede il file aperto in lettura", Trasferimenti.aperti(getpid()).first { $0.via.hasSuffix("prova-file.bin") }?.scrive == false); try? l.close()
    ok("scarica: riconosce titoli e note", ["Scarico il generatore di voci", "Scarica il modello", "Download del font", "· scarico la voce (0.01 GB di 3,08)", "Riscarico la 1.1"].allSatisfy(Lavoro.scarica) && !["Aspetto che finisca lo scarico della scheda", "Scarico della scheda SD", "Aspetta le prove su Windows e scarica le foto", "Scarica la batteria", "Export 79 clip", "Scaricatore", ""].contains(where: Lavoro.scarica))
    do { let g = Trasferimenti(); g.daLavoro(("Scarico la voce", nil), ora: 10); ok("scarica: icona anche senza percentuale", g.icone.count == 1 && g.testoGiu == ""); g.daLavoro(("Scarico la voce", 0.12), ora: 11); ok("scarica: percentuale", g.testoGiu == "12%" && g.righe[0].testo == "Scarico la voce · 12%" && abs(disegnoVero(Trasferimenti.icona(giu: true)).midY - 11) < 0.3)
        g.pulisci(15); ok("scarica: resta", g.giu != nil); g.daLavoro(nil, ora: 16); ok("scarica: finito, sparisce", g.giu == nil); g.giu = .init(nome: "a.zip", byte: 3e8, velocita: 1, quando: 20); g.daLavoro(("Scarico", 0.5), ora: 21); g.daLavoro(nil, ora: 22); ok("scarica: che cosa", Lavoro.cosaScarica("Scarico il generatore di voci") == "generatore di voci" && Lavoro.cosaScarica("Download dell'archivio") == "archivio" && Lavoro.cosaScarica("Scarico") == "Scarico"); ok("scarica: il file vero vince", g.testoGiu == "300 MB") 
        let l = Lavoro(id: "x", o: ["titolo": "Genero le voci"]); ok("scarica: non mentre genera", !l.scarica); l.progresso.nota = "· scarico il modello"; ok("scarica: lo dice la nota", l.scarica); l.progresso.nota = "genero 1"; ok("scarica: nota cambiata", !l.scarica); l.progresso.nota = "scarico"; l.fine = 1; ok("scarica: operazione finita", !l.scarica) }
    let f = Trasferimenti(); ok("niente in corso: nessuna icona", f.icone.isEmpty); f.giu = .init(nome: "a.mov", byte: 1.5e9, velocita: 32e6, quando: 100); f.su = ("b.png", 104, nil, 0); ok("peso se non si sa il totale", f.testoGiu == "1,5 GB"); f.giu!.parte = 0.456; ok("percentuale se si sa", f.testoGiu == "45%")
    f.pulisci(106); ok("tutti e due: una sola immagine su due righe", f.icone.count == 1 && f.icone[0].size.width < 50); f.pulisci(108); ok("finito il primo: resta l'altro", f.chiave == "S"); ok("legge la percentuale di curl e yt-dlp", Trasferimenti.percento("  % Total    % Received\r 45 60.0M   45 27.1M    0     0  3071k      0  0:00:20\r", curl: true) == 0.45 && Trasferimenti.percento("altro lavoro 100%\n", curl: true) == nil && Trasferimenti.percento("[download]  12.5% of 80MiB\n") == 0.125 && Trasferimenti.percento("niente 2026") == nil); f.pulisci(112); ok("finiti: spariscono", f.icone.isEmpty)
    f.daChat(nome: "v.mp4", byte: 48e6, iniziato: 200, finito: false, alLavoro: true, ora: 230); ok("invio lungo: resta, col peso", f.testoSu == "48 MB")
    f.daChat(nome: "v.mp4", byte: 48e6, iniziato: 229, finito: true, alLavoro: true, ora: 231); ok("invio finito: 100%", f.testoSu == "100%"); f.pulisci(237); ok("e poi sparisce", f.su == nil)
    var suoni = 0; f.suona = { suoni += 1 }
    for o in [300.0, 301, 302] { f.daChat(nome: "v", byte: 1, iniziato: 300, finito: true, alLavoro: true, conSuono: true, ora: o) }; ok("invio finito: un suono solo", suoni == 1)
    f.daChat(nome: "v", byte: 1, iniziato: 310, finito: true, alLavoro: true, ora: 310); ok("senza suono se non richiesto", suoni == 1)
    f.attesi = ["/a": (1, true, 0)]; f.guardaFine(aperti: [], vivo: { _ in true }, esiste: { _ in true }); ok("comando ancora vivo: niente", suoni == 1)
    f.guardaFine(aperti: [], vivo: { _ in false }, esiste: { _ in true }); f.guardaFine(aperti: []); ok("scaricato: un suono solo", suoni == 2)
    f.attesi = ["/b": (1, false, 0)]; f.guardaFine(aperti: [], esiste: { _ in true }); f.guardaFine(aperti: ["/b"]); f.guardaFine(aperti: [], esiste: { _ in true }); ok("scritto a pezzi: aspetta", suoni == 2)
    f.guardaFine(aperti: [], esiste: { _ in true }); ok("Cowork ha finito: suona", suoni == 3)
    f.attesi = ["/c.part": (1, true, 0)]; f.guardaFine(aperti: [], vivo: { _ in false }, esiste: { _ in false }); ok("annullato: niente", suoni == 3)
    f.attesi = ["/c.part": (1, true, 0)]; f.guardaFine(aperti: [], vivo: { _ in false }, esiste: { $0 == "/c" }); ok("rinominato alla fine: suona", suoni == 4)
    exit(0)
}
if args.count >= 3, args[1] == "--elimina" {      // solo sessioni finte, in una cartella di prova
    let b = URL(fileURLWithPath: args[2]), fm = FileManager.default, a = Archivio(); a.cartella = b.appendingPathComponent("indice"); a.fonti = b.appendingPathComponent("projects"); a.app = b.appendingPathComponent("app")
    let id = ["11111111-aaaa-4aaa-8aaa-000000000001", "11111111-aaaa-4aaa-8aaa-000000000002"]; func scrivi(_ p: String, _ t: String) { let f = b.appendingPathComponent(p); try! fm.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true); try! t.write(to: f, atomically: true, encoding: .utf8) }
    for (k, i) in id.enumerated() { scrivi("projects/p/\(i).jsonl", "{\"type\":\"user\",\"timestamp\":\"2026-12-27T10:00:00.000Z\",\"message\":{\"role\":\"user\",\"content\":\"prova \(k)\"}}\n"); scrivi("projects/p/\(i)/tool-results/x.txt", "x"); scrivi("app/a/b/local_\(k).json", "{\"cliSessionId\":\"\(i)\",\"title\":\"Finta \(k)\"}"); scrivi("temp/\(i)/y.txt", "y") }
    func tutti() -> [String] { (fm.enumerator(atPath: b.path)?.allObjects as? [String] ?? []).filter { !$0.hasPrefix("indice") && $0.contains(".") }.sorted() }
    func ok(_ n: String, _ v: Bool) { print(v ? "OK" : "ERR", n) }
    a.carica(); let prima = tutti(); a.sposta([id[0]], in: "Prove"); ok("due sessioni, una cartella", a.chat.count == 2 && a.nome(id[0]) == "Finta 0" && a.cartelle.di[id[0]] == "Prove")
    ok("id strano: niente da toccare", a.file(di: "../..").isEmpty && a.file(di: "").isEmpty)
    let f = a.elimina([id[0]], temporanei: [id[0]: [b.path + "/temp/" + id[0]]]), dopo = tutti(); ok("tolta solo quella scelta", f == [id[0]] && !dopo.contains { $0.contains(id[0]) || $0.contains("local_0") } && dopo == prima.filter { !$0.contains(id[0]) && !$0.contains("local_0") })
    let (si, no) = a.rimetti(); a.carica(); ok("rimessa a posto identica: \(si) pezzi", no == 0 && si == 5 && tutti() == prima && a.chat.count == 2)
    let c = Archivio(); c.cartella = a.cartella; ok("cartelle ricordate", c.cartelle.nomi == ["Prove"] && c.cartelle.di[id[0]] == "Prove"); c.rinomina("Prove", "Nuova"); ok("rinomina", c.cartelle.di[id[0]] == "Nuova"); c.togliCartella("Nuova"); ok("cartella tolta, sessioni intatte", c.cartelle.nomi.isEmpty && c.cartelle.di.isEmpty && tutti() == prima); c.svuota(); let e2 = Archivio(); e2.cartella = a.cartella; e2.fonti = a.fonti; e2.app = a.app; e2.carica(); ok("indice svuotato e rifatto", e2.chat.count == 2 && tutti() == prima)
    exit(0)
}
if args.count >= 5, args[1] == "--cerca" {      // --cerca <cartella indice> <foto.png> <parole>
    _ = NSApplication.shared; let f = FinestraRicerca.io; f.archivio.cartella = URL(fileURLWithPath: args[2]); var t = Date(); f.archivio.carica(); print("carica", Date().timeIntervalSince(t))
    NSApp.appearance = NSAppearance(named: args.contains("chiaro") ? .aqua : .darkAqua); let w = f.costruisci(); f.pronto = true; f.campo.stringValue = args[4]; t = Date(); if args[4] == "-" { f.campo.stringValue = ""; for c in f.sessioni().prefix(5) { print(c.id.prefix(8), c.messaggi.count, c.nuovi, c.riletti, c.azione, f.archivio.pesi[c.id] ?? 0)}; Pulitore.sessioni { f.temporanei = Dictionary(($0 ?? []).map { ($0.id, $0.byte) }, uniquingKeysWith: +) }; let z = Date(); while f.temporanei.isEmpty, Date().timeIntervalSince(z) < 40 { RunLoop.main.run(until: Date() + 0.1) }; print("pesi in", Date().timeIntervalSince(z)) }; f.trovati = f.archivio.cerca(f.campo.stringValue); print("cerca", Date().timeIntervalSince(t)); f.domanda.isEnabled = true
    if args.contains("calendario") { f.calendario = true; f.vista.selectedSegment = 1 }
    if args.contains("aperto"), let x = f.trovati.first { f.aperto = f.chiave(x) }
    f.ridisegna(); print(f.stato.stringValue); for x in f.trovati.prefix(8) { print(x.tutte, FinestraRicerca.giorno.string(from: Date(timeIntervalSince1970: x.quando)), "|", f.archivio.nome(x.chat).prefix(30), "|", Archivio.frase(f.archivio.chat[x.chat]!.messaggi[x.indice].s, Archivio.parole(args[4]), attorno: 40).string) }
    w.appearance = NSAppearance(named: args.contains("chiaro") ? .aqua : .darkAqua); let v = w.contentView!; v.layoutSubtreeIfNeeded()
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(v.bounds.width) * 2, pixelsHigh: Int(v.bounds.height) * 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!; r.size = v.bounds.size
    v.cacheDisplay(in: v.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[3])); exit(0)
}
if args.count >= 3, args[1] == "--chiscrive" {
    let t = Date(), v = volumi(), a = Set(args.dropFirst(3).compactMap { Int32($0) }); print(args[2], Sentinella.trasferisceClaude(v, altri: a).contains(args[2]), "in", Int(Date().timeIntervalSince(t) * 1000), "ms"); exit(0)
}
if args.count >= 3, args[1] == "--impegno" {      // icone delle notifiche e regole del consiglio
    func ok(_ n: String, _ b: Bool) { print(b ? "OK " : "ERR", n) }
    let o: [String: Any] = ["imp_consiglio": "high", "imp_ts": 1000.0, "imp_perche": "x"]
    ok("diverso: consiglia", consiglioImpegno(o, adesso: "medium", ora: 1100)?.nome == "Alto"); ok("uguale: niente", consiglioImpegno(o, adesso: "high", ora: 1100) == nil)
    ok("vecchio: niente", consiglioImpegno(o, adesso: "medium", ora: 90000) == nil); ok("livello ignoto: niente", consiglioImpegno(o, adesso: "", ora: 1100) == nil); ok("senza dati: niente", consiglioImpegno(nil, adesso: "low") == nil)
    for (t, v) in [("Export finito: Reel", "Glass"), ("Punto salvato", "Bottle"), ("Internet è tornato", "Glass"), ("Internet non va", "Sosumi"), ("Contesto quasi finito", "Sosumi"), ("Spazio quasi finito: Disco", "Sosumi"), ("Errore in: Export finito", "Sosumi"), ("Export non riuscito", "Sosumi"), ("Export interrotto", "Sosumi"), ("Export con problemi", "Sosumi"), ("Export fermo", "Sosumi"), ("Sembra ferma: x", "Sosumi")] { ok("suono \(t): \(v)", Avvisi.suono(t) == v) }
    // il fumetto a ogni livello, in grande: il colore non deve mai tornare indietro
    for v in stride(from: 100, through: 0, by: -1) {
        let i = postoConsumo(v, ruolo: bluContesto, basso: Colori.giallo, esaurito: v <= sogliaContestoPieno, icona: "bubble.left.fill", dopo: "~4 min"), b = NSBitmapImageRep(data: i.tiffRepresentation!)!
        var blu = 0, gialli = 0
        for x in 0..<b.pixelsWide { for y in 0..<b.pixelsHigh { if let c = b.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.6 { if c.blueComponent > c.redComponent + 0.3 { blu += 1 }; if c.redComponent > c.blueComponent + 0.3 { gialli += 1 } } } }
        let bene = v < sogliaConsumi ? blu == 0 && gialli > 0 : gialli == 0 && blu > 0
        if !bene || v == 100 || v == 0 { ok("contesto \(v)%: blu \(blu), gialli \(gialli)", bene) }
    }
    let du = DesktopClaude(); du.corrente = "x"; du.impegno = ["x": "medium"]; let senza = du.icone(colore: .white).count; du.ultra = ["y"]; ok("Ultracode in un'altra chat: niente atomo", du.icone(colore: .white).count == senza)
    let k0 = du.chiave; du.ultra = ["x"]; ok("Ultracode qui: atomo", du.icone(colore: .white).count == senza + 1 && du.chiave != k0); du.ultraLavora = true; ok("Ultracode al lavoro: resta fermo", !du.lampeggia && du.icone(colore: .white, alfaMouse: 0.2).count == senza + 1); du.ultraLavora = false; ok("fermo: non lampeggia", !du.lampeggia)
    // mai su due righe: con qualsiasi altra icona l'atomo aggiunge sempre un posto intero, e le altre non cambiano
    for n in 0..<8 { du.mouse = n & 1 > 0 ? "A" : nil; du.ricerche = (n & 2 > 0 ? [Ricerca(rete: true, cosa: "")] : []) + (n & 4 > 0 ? [Ricerca(rete: false, cosa: "")] : [])
        for g in [false, true] { du.ultra = []; let a = du.icone(colore: .white, guardia: g).count; du.ultra = ["x"]; let b = du.icone(colore: .white, guardia: g); if b.count != a + 1 || abs(b[0].size.width - disegnoAtomo(violaAtomo, 11).size.width) > 0.1 { ok("atomo da solo, caso \(n) \(g)", false) } } }
    ok("atomo sempre da solo: 16 combinazioni", true); du.mouse = nil; du.ricerche = []
    ok("notifica Ultracode", Avvisi.aspetto("Ultracode acceso").0 == "atomo" && Avvisi.suono("Ultracode acceso") == "Sosumi")
    try? Avvisi.disegna("Ultracode acceso")?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[2] + "/ultra.png"))
    let adesso = Date().timeIntervalSince1970, d = DesktopClaude(); func se(_ g: Double, _ ore: Double, _ st: String = "aperta") -> SessioneTemp { SessioneTemp(id: "\(g)", nome: "", byte: g * 1e9, usata: adesso - ore * 3600, stato: st, percorsi: []) }
    ok("non misurato: niente numero", d.quantoSiToglie == ""); d.segna([]); ok("vuoto: niente numero", d.quantoSiToglie == "" && !d.cestino)
    d.segna([se(3, 0, "lavora")]); ok("solo al lavoro: niente numero", d.quantoSiToglie == ""); d.segna([se(12.5, 1), se(1, 0, "lavora")]); ok("recente: niente numero e niente cestino", d.quantoSiToglie == "" && !d.cestino); d.segna([se(12.5, 1), se(0.4, 60)]); ok("conta solo la ferma", d.quantoSiToglie == " · 400 MB" && !d.cestino)
    d.segna([se(2, 60, "chiusa")]); ok("2 GB fermi: cestino, fermo", d.cestino && !d.lampeggia); d.cestinoDal -= 61; ok("dopo un minuto resta fermo", d.cestino && !d.lampeggia); d.segna([]); ok("pulito: sparisce", !d.cestino); d.skill = DesktopClaude.skillPulizia; ok("domanda: Mac e cloud", { let t = FinestraRicerca.testoDomanda("reel & \"neve\""); var c = URLComponents(string: "claude://code/new")!; c.queryItems = [URLQueryItem(name: "q", value: t)]; return t.contains("cloud") && c.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first?.value } == t }()); ok("mentre pulisce resta fermo", d.cestino && !d.lampeggia)
    ok("esito dello script", { let e = Pulitore.esito(Data("x\nESITO [{\"percorso\": \"/a\", \"byte\": 5, \"motivo\": \"\"}]\ny".utf8)); return e?["/a"]?.byte == 5 && Pulitore.esito(Data("boh".utf8)) == nil }())
    ok("il menu si chiude solo se si apre una finestra", ["pulisci", "apriGuida", "apriRitorno", "apriDisco:", "apriSessione:", "apriClaude", "usaSkill:"].allSatisfy { Tendina.apreFinestra(NSSelectorFromString($0)) } && ["cambiaSuono", "cambiaImpegno:", "mettiInPausa:", "aggiornaCreditiOra"].allSatisfy { !Tendina.apreFinestra(NSSelectorFromString($0)) })
    ok("remoto: spenta dal semaforo non si conta", DesktopClaude.nascosta(1000, 900) && DesktopClaude.nascosta(1000, 1030)); ok("remoto: se torna a lavorare si conta di nuovo", !DesktopClaude.nascosta(1000, 2000) && !DesktopClaude.nascosta(nil, 0) && !DesktopClaude.nascosta(1, 1000))
    do { func cr(_ d: String) -> [String: Any] { ["dove": d, "cosa": "x", "ts": 1000.0] }
        let v = Ricerca.leggi(["cerca": ["a": cr("mac"), "a*": cr("crea"), "b": cr("indietro"), "c#": cr("agisce")]], ora: 1001).map { $0.simbolo }; ok("ordine: lente, freccia, stelline, terminale", v == ["magnifyingglass", "ritroso", "stelle", "terminale"])
        let md = Ricerca.leggi(["cerca": ["a%": cr("guarda"), "a~": cr("ascolta"), "a*": cr("crea"), "b": cr("mac")]], ora: 1001)
        ok("foto e onda: ordine, testo, colore", md.map { $0.simbolo } == ["magnifyingglass", "photo.fill", "waveform", "stelle"] && md[1].testo == "Guarda x" && md[2].testo == "Analizza l'audio: x" && md[1].colore(.white) == .white && Set(md.map { $0.sigla }).count == 4)
        ok("foto e onda: restano 4 secondi", Ricerca.leggi(["cercato": ["guarda": cr("guarda")]], ora: 1003).count == 1 && Ricerca.leggi(["cercato": ["guarda": cr("guarda")]], ora: 1005).isEmpty)
        ok("foto e onda: centrate, insieme su due righe, ferme", { let d = DesktopClaude(); func q(_ m: [String]) -> [NSImage] { d.ricerche = m.map { Ricerca(rete: false, cosa: "", media: $0) }; return d.icone(colore: .white) }
            return ["guarda", "ascolta"].allSatisfy { abs(disegnoVero(q([$0])[0]).midY - 11) < 0.3 } && q(["guarda", "ascolta"]).count == 1 && !d.lampeggia }())
        ok("controllo: riconosce i titoli giusti", ["Batteria che scende all'80%", "Monitoraggio CPU", "Controllo della memoria", "Misura i consumi del Semaforo", "Tengo d'occhio il disco"].allSatisfy(Lavoro.controlla) && ["Monitoraggio della CPU": "CPU", "Batteria che scende all'80%": "batteria che scende all'80%", "Controllo della memoria": "memoria", "Monitoro l'export": "export"].allSatisfy { Lavoro.cosaMonitora($0.key) == $0.value } && !["Guardia batteria", "Controllo dell'audio", "Trascrizione CAM 1", "Export 79 clip", "Copia sul disco", "Libera memoria nomi"].contains(where: Lavoro.controlla))
        ok("controllo: icona centrata, ferma, grande come l'onda", { let d = DesktopClaude(); d.ricerche = [Ricerca(rete: false, cosa: "x", media: "controlla")]; let a = disegnoVero(d.icone(colore: .white)[0]), b = disegnoVero(DesktopClaude.iconaRicerca("waveform", .white, prima: false)); return abs(a.midY - 11) < 0.3 && abs(a.height - b.height) < 1 && !d.lampeggia && d.ricerche[0].testo == "Monitora: x" }())
        for n in ["magnifyingglass", "ritroso", "globe", "stelle", "terminale", "link", "photo.fill", "waveform"] { let d = disegnoVero(DesktopClaude.iconaRicerca(n, .white, prima: false)); print("misure89", n, d, "centro", d.midY) }
        ok("stelline: grandi e centrate come le altre", [11.5, 8.5].allSatisfy { p in let a = disegnoVero(simbolo("stelle", .white, p, peso: .bold)), g = disegnoVero(simbolo("globe", .white, p, peso: .bold)); return a.height >= g.height - 0.3 && a.height <= 13.8 * p / 11.5 + 0.2 } && { let d = DesktopClaude(); d.ricerche = [Ricerca(rete: false, cosa: "", crea: true)]; return abs(disegnoVero(d.icone(colore: .white)[0]).midY - 11) < 0.3 }())
        ok("ricerca: parole inutili tolte", Archivio.parole("Ti ricordi quando hai fatto il flicker del neon?") == ["flicker", "neon"]); ok("ricerca: solo a inizio parola, accenti ignorati", Archivio.contiene(Array(Archivio.piatto("Più luce").utf8), Array("piu".utf8)) && !Archivio.contiene(Array("deledda".utf8), Array("led".utf8)))
        var ct = Archivio.Chat(id: "a"); let us: (Int) -> [String: Any] = { ["id": "m1", "usage": ["output_tokens": $0, "cache_read_input_tokens": 100]] }; ct.conta(us(5)); ct.conta(us(9)); ct.passa(100, lavoro: false); ct.passa(160, lavoro: true); ct.passa(9000, lavoro: false); ct.passa(9060, lavoro: true)
        ok("sessioni: token una volta sola, tempo senza attese", ct.nuovi == 9 && ct.riletti == 100 && ct.azione == 120 && FinestraRicerca.tempo(5400) == "1 h 30 min" && FinestraRicerca.migliaia(4_670_000) == "4,7 mln")
        ok("ricerca: avvisi automatici e riassunti fuori", Archivio.messaggio(["type": "user", "message": ["content": "<task-notification>x"]]) == nil && Archivio.messaggio(["type": "user", "isCompactSummary": true, "message": ["content": "x"]]) == nil && Archivio.messaggio(["type": "user", "message": ["content": "ciao"]])?.s == "ciao") }
    do { typealias L = Scrittura.Lettura; var w = Scrittura(); func g(_ mb: Double, _ t: Double, lib: Double = 0, err: Int = 0) -> Int { w.guarda([L(nome: "T", scritti: Int(mb * 1e6), errori: err, libero: lib * 1e6)], ora: t).count }
        func copia(lib: Double = 900) { w = Scrittura(); for i in 0...5 { _ = g(Double(i) * 100, Double(i), lib: lib + 500 - Double(i) * 100) } }
        ok("disco: una scrittura breve non compare", g(0, 0) == 0 && g(50, 1) == 0 && g(50, 2) == 0 && g(50, 9) == 0 && w.esiti.isEmpty)
        w = Scrittura(); ok("disco: compare dopo 2,5 secondi di fila", g(0, 10) == 0 && g(100, 11) == 0 && g(200, 12) == 0 && g(300, 13) == 1)
        copia(); ok("disco: regge una pausa breve", g(500, 9, lib: 900) == 1 && w.esiti.isEmpty); ok("disco: finito, spunta per poco", g(500, 12, lib: 900) == 0 && w.esiti["T"]?.esito == .finita && g(500, 22, lib: 900) == 0 && w.esiti["T"]?.esito == .finita && g(500, 28, lib: 900) == 0 && w.esiti.isEmpty)
        for i in 0...4 { _ = g(600 + Double(i) * 100, 100 + Double(i), lib: 500) }; ok("disco: ricomincia, torna la freccia", w.esiti.isEmpty)
        copia(); _ = g(500, 12, lib: 900); w.espulso("T"); _ = w.guarda([], ora: 13); ok("disco espulso: sparisce", w.esiti.isEmpty)
        copia(); _ = g(500, 8, lib: 1390); _ = g(500, 12, lib: 1390); ok("disco: spazio che torna su, annullata", w.esiti["T"]?.esito == .annullata)
        copia(); _ = g(520, 6, lib: 880, err: 2); ok("disco: errore del disco", w.esiti["T"]?.esito == .errore)
        copia(); _ = w.guarda([], ora: 6); ok("disco strappato mentre scrive: errore, 10 minuti", w.esiti["T"]?.esito == .errore && { _ = w.guarda([], ora: 700); return w.esiti.isEmpty }())
        copia(); _ = w.guarda([L(nome: "T", scritti: 500_000_000, libero: 9e8)], ora: 12, operazioni: [(6, false)]); ok("disco: operazione di Claude fallita", w.esiti["T"]?.esito == .errore)
        copia(); _ = w.guarda([L(nome: "T", scritti: 500_000_000, libero: 9e8)], ora: 12, operazioni: [(6, true)]); ok("disco: operazione di Claude interrotta", w.esiti["T"]?.esito == .annullata)
        do { var tuo = Scrittura(), chiesto = 0; func h(_ mb: Double, _ t: Double, _ suo: Bool) -> Int { tuo.guarda([L(nome: "T", scritti: Int(mb * 1e6))], ora: t, suo: { _ in chiesto += 1; return suo }).count }
            for i in 0...60 { _ = h(Double(i) * 100, Double(i), false) }; ok("disco: scrive un altro, non compare", h(6100, 61, false) == 0 && chiesto < 25); _ = h(6100, 75, false); ok("disco: scrive un altro, nessun segno alla fine", tuo.esiti.isEmpty)
            for i in 0...5 { _ = h(6100 + Double(i) * 100, 80 + Double(i), true) }; ok("disco: poi copia Claude, compare", h(6700, 86, true) == 1)
            for i in 1...8 { _ = h(6700 + Double(i) * 100, 86 + Double(i), false) }; ok("disco: Claude ha finito ma scrive un altro: spunta, niente freccia", tuo.scrivonoOra.isEmpty && tuo.esiti["T"]?.esito == .finita)
            tuo = Scrittura(); for i in 0...9 { _ = h(Double(i) * 4, Double(i), true) }; ok("disco: pochi MB, non compare", h(40, 10, true) == 0); _ = h(40, 20, true); ok("disco: pochi MB, nessuna spunta", tuo.esiti.isEmpty)
            typealias F = Trasferimenti.Aperto; func f(_ v: String, _ s: Bool) -> F { F(via: v, byte: 1, posto: 0, scrive: s, scritti: 1) }
            func t(_ n: String, _ a: [F], _ s: Bool = false) -> Bool { Scrittura.trasferisce(n, a, verso: "/Volumes/T 9", sfondo: s) }
            ok("disco: cp, rsync e mv sì", ["cp", "rsync", "mv"].allSatisfy { t($0, [f("/a/x.mov", false), f("/Volumes/T 9/x.mov", true)]) } && t("rsync", [f("/Volumes/T 9/.x.mov.Ab1", true)])); ok("disco: copia dal T9 al Mac no", !t("cp", [f("/Volumes/T 9/x.mov", false), f("/a/x.mov", true)]))
            ok("disco: comando breve di ffmpeg no", !t("ffmpeg", [f("/a/x.mov", false), f("/Volumes/T 9/x.mov", true)])); ok("disco: operazione in background sì, il suo registro no", t("ffmpeg", [f("/Volumes/T 9/x.mov", true)], true) && !t("ffmpeg", [f("/Volumes/T 9/x.log", true)], true) && !t("python3", [f("/Volumes/T 9/.x/a.mov", true)], true))
            ok("disco: Python che copia sì, che crea no", t("python3.13", [f("/a/x.mov", false), f("/Volumes/T 9/b/x.mov", true)]) && !t("python3.13", [f("/a/x.mov", false), f("/Volumes/T 9/export.mov", true)]))
            var fi = Scrittura(); ok("disco: Finder usato da Claude sì, da te no", fi.colFinder("T", copia: true, ora: 100, alPosto: 95) && fi.colFinder("T", copia: true, ora: 120, alPosto: 95) && !fi.colFinder("T", copia: false, ora: 121, alPosto: 95) && !fi.colFinder("T", copia: true, ora: 500, alPosto: 95) && !fi.colFinder("U", copia: true, ora: 10, alPosto: 0)) }
        do { let t = DesktopClaude(); t.ricerche = [Ricerca(rete: false, cosa: "", agisce: true)]; let a = disegnoVero(t.icone(colore: .white)[0]), b = disegnoVero(t.icone(colore: .white, alfaMouse: 0.2)[0]); let l = t.lampeggia
            t.ricerche.append(Ricerca(rete: true, cosa: "")); let c = t.icone(colore: .white)[0], e = t.icone(colore: .white, alfaMouse: 0.2)[0]; t.ricerche = [Ricerca(rete: true, cosa: "")]
            ok("terminale: lampeggia solo il trattino", l && !t.lampeggia && b.width < a.width - 2 && abs(a.minX - b.minX) < 0.2 && abs(a.maxY - b.maxY) < 0.2 && c.size == e.size && c.tiffRepresentation != e.tiffRepresentation) }
        let d2 = DesktopClaude(); d2.corrente = "x"; d2.scrivono = [("T", 1e8)]; let solo = d2.icone(colore: .white).count; d2.ricerche = [Ricerca(rete: true, cosa: "")]; let due = d2.icone(colore: .white), spenta = d2.icone(colore: .white, alfaMouse: 0.2)
        ok("disco: da solo grande, con un'altra su due righe, fermo mentre lampeggia", solo == 1 && due.count == 1 && due[0].size == spenta[0].size)
        let dd = DesktopClaude(); dd.esitiDisco = [("T", .errore, 100)]; ok("barra: niente segno doppio, ma per il resto sì", dd.loDiceIlDisco(104) && !dd.loDiceIlDisco(200) && dd.simboloDisco == "disco-err")
        let a = disegnoVero(DesktopClaude.iconaRicerca("disco", .white)), b = disegnoVero(DesktopClaude.iconaRicerca("disco", .white, alfa: 0.2)); ok("disco: centrato, fermo mentre la freccia lampeggia", abs(a.midY - 11) < 0.6 && abs(a.minY - b.minY) < 0.2 && abs(a.minX - b.minX) < 0.2 && b.height < 6); print("misure disco", a, b) }
    _ = NSApplication.shared; let fp = FinestraPulizia.io
    func foto(_ n: String, _ vista: (() -> NSView)? = nil) { for (a, k) in [(NSAppearance.Name.darkAqua, "scuro"), (.aqua, "chiaro")] {
        NSApp.appearance = NSAppearance(named: a); let v = vista?() ?? fp.contenuto(), w = NSWindow(contentRect: v.frame, styleMask: .borderless, backing: .buffered, defer: false); w.appearance = NSApp.appearance; w.contentView = v; v.layoutSubtreeIfNeeded()
        if let b = v.bitmapImageRepForCachingDisplay(in: v.bounds) { v.cacheDisplay(in: v.bounds, to: b); try? b.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[2] + "/finestra-\(n)-\(k).png")) } } }
    foto("guida") { FinestraGuida.io.contenuto() }
    ok("guida: ogni simbolo ha un disegno e una spiegazione", FinestraGuida.capitoli().allSatisfy { $0.2.allSatisfy { let d = disegnoVero($0.0); return d.width > 5 && d.height > 5 && $0.2.hasSuffix(".") } })
    fp.sessioni = [SessioneTemp(id: "a", nome: "Montaggio del recap", byte: 12.5e9, usata: adesso - 7200, stato: "aperta", percorsi: ["/a"]), SessioneTemp(id: "b", nome: "Una chat con un titolo davvero molto lungo che non ci sta", byte: 2.31e9, usata: adesso - 5 * 86400, stato: "chiusa", percorsi: ["/b"]), SessioneTemp(id: "c", nome: "Icona status bar", byte: 41e6, usata: adesso, stato: "lavora", percorsi: ["/c"]), SessioneTemp(id: "lavoro:X/prove", nome: "CLIENTE · prove", byte: 41e6, usata: adesso - 5 * 86400, stato: "lavoro", percorsi: ["/x/a.png", "/x/b.mov"], cosa: "1 screenshot e grafiche, 1 video")]
    ok("Pulisci tutto: solo le ferme", !fp.ferme.contains { $0.id == "a" } && fp.ferme.contains { $0.id == "b" } && fp.pulibili.contains { $0.id == "a" })
    foto("elenco"); fp.ultima = FinestraPulizia.Ultima(quando: 1.79e9, byte: 2.3e9, quante: 1, nomi: ["x"]); fp.puliti = 2.3e9; foto("rimetti"); fp.ultima = nil; fp.puliti = 0; fp.aperta = "a"; fp.voci = [VoceTemp(percorso: "/a/1", nome: "recap/fotogrammi/ (8200 file)", byte: 9.1e9), VoceTemp(percorso: "/a/2", nome: "bozza con un nome lungo per vedere come si accorcia nel mezzo 4.mov", byte: 2.2e9), VoceTemp(percorso: "/a/3", nome: "copia.db", byte: 104e6)]; fp.scelte = ["/a/1", "/a/3"]; foto("aperta"); do { let tutte = fp.sessioni; fp.sessioni = tutte?.filter { !$0.lavoro }; foto("pubblica"); fp.sessioni = tutte }; ok("peso dei file scelti", abs(fp.pesoScelti - 9.204e9) < 1); fp.aperta = ""; fp.voci = nil; fp.scelte = []; fp.conferma = "a"; foto("conferma"); fp.conferma = "*"; foto("tutte"); fp.conferma = ""; fp.occupato = true; fp.frase = "Sposto nel Cestino… 1 di 2"; fp.quota = 0.4; foto("lavoro"); fp.occupato = false
    fp.puliti = 12.5e9; fp.sessioni?.removeFirst(); fp.note = ["b": "Non toccata: Final Cut usa almeno un file qui dentro"]; foto("fatto"); fp.sessioni = []; fp.puliti = 0; fp.note = [:]; foto("vuoto"); NSApp.appearance = nil
    for l in livelliImpegno where l.id != "max" { let t = "Impegno consigliato: " + l.nome; ok(t, Avvisi.aspetto(t).0 == aspettoImpegno(l.id).0 && NSImage(systemSymbolName: aspettoImpegno(l.id).0, accessibilityDescription: nil) != nil)
        try? Avvisi.disegna(t)?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[2] + "/" + l.id + ".png")) }
    for n in ["flame", "trash.fill", "arrow.up.arrow.down", "hand.raised", "info.circle"] { ok("simbolo " + n, NSImage(systemSymbolName: n, accessibilityDescription: nil) != nil) }
    exit(0)
}
if args.count >= 2, args[1] == "--pausa" {
    func ok(_ n: String, _ b: Bool) { print(b ? "OK " : "ERR", n) }
    func f(_ t: String = "Trascrizione CAM 1", fc: Bool = false, _ n: [String] = ["zsh", "python3.13"], rete: Bool = false, disco: Bool = false) -> Bool { Pausa.siFerma(titolo: t, finalCut: fc, nomi: n, rete: rete, disco: disco) }
    ok("trascrizione: si ferma", f()); ok("conversione che legge da un disco esterno: si ferma", f("Export 79 clip", ["zsh", "ffmpeg"], disco: true)); ok("export di Final Cut: continua", !f(fc: true)); ok("copia con rsync: continua", !f("Scheda", ["zsh", "rsync"]))
    ok("copia fatta con Python su un disco: continua", !f("Copia scheda CAM 1", disco: true)); ok("collegamento a Internet aperto: continua", !f(rete: true)); ok("processi non trovati: non tocca niente", !f("Conta", []))
    ok("ogni altra luce vince", [Stato.lavorando, .finito, .operazione, .crediti, .errore, .giallo, .rosso].allSatisfy { $0 > .pausa } && Stato.pausa > .fermo)
    // prova vera: un contatore finto con un figlio, congelato e ripreso
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pausa-prova-\(getpid())"); try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let u = dir.appendingPathComponent("uscita.txt").path; FileManager.default.createFile(atPath: u, contents: nil)
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/bash"); p.arguments = ["-c", "bash -c 'i=0; while [ $i -lt 300 ]; do i=$((i+1)); echo $i; sleep 0.1; done'; echo fine"]; let h = FileHandle(forWritingAtPath: u)!; p.standardOutput = h; p.standardError = h; try! p.run()
    func righe() -> Int { ((try? String(contentsOfFile: u, encoding: .utf8)) ?? "").split(separator: "\n").count }
    func gira(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    let z = Pausa(dir.appendingPathComponent("pause")); gira(1); z.metti("c", [(id: "x", titolo: "Conta", uscita: u, finalCut: false)]); gira(1)
    let n1 = righe(); gira(1.5); let n2 = righe(); ok("congelata: da \(n1) a \(n2)", n1 == n2 && n1 > 0 && z.congelata("x") && FileManager.default.fileExists(atPath: z.segno("c").path))
    z.togli("c"); gira(1); let n3 = righe(); ok("ripresa dallo stesso punto: \(n3)", n3 > n2 && !FileManager.default.fileExists(atPath: z.segno("c").path))
    z.metti("c", [(id: "x", titolo: "Conta", uscita: u, finalCut: false)]); gira(1); let n4 = righe(); Pausa(dir.appendingPathComponent("pause")).liberaTutto(); gira(1); ok("semaforo riaperto: riparte da sola", righe() > n4)
    p.terminate(); for x in processiDi(["x": u])["x"] ?? [] { kill(x, SIGTERM) }; try? FileManager.default.removeItem(at: dir); exit(0)
}
if args.count >= 2, args[1] == "--davanti" {
    func ok(_ n: String, _ b: Bool) { print(b ? "OK " : "ERR", n) }
    ok("Claude davanti", Semaforo.seDavanti(idClaude, finestre: { true }, prima: false)); ok("Claude rimpicciolito", !Semaforo.seDavanti(idClaude, finestre: { false }, prima: true))
    let corso: [Stato] = [.lavorando, .operazione, .rosso, .giallo, .finito, .crediti], quieti: [Stato] = [.fermo]
    ok("ogni luce accesa: si vede sempre", corso.allSatisfy { Semaforo.siVede([$0], davanti: false) && Semaforo.siVede([$0], davanti: true) })
    ok("fermo: niente semaforo da un'altra app", quieti.allSatisfy { !Semaforo.siVede([$0], davanti: false) && Semaforo.siVede([$0], davanti: true) })
    ok("una chat finita e un'altra al lavoro: si vede", Semaforo.siVede([.finito, .lavorando], davanti: false)); ok("nessuna chat: no", !Semaforo.siVede([], davanti: false))
    func p(ora: Double = 110, davanti: Bool = true, aperta: Bool = true, saputo: Double = 108, mani: Double = 1) -> Bool { Semaforo.preso(fine: 100, ora: ora, davanti: davanti, aperta: aperta, saputo: saputo, mani: mani) }
    ok("chat guardata: visto", p()); ok("altra app davanti: non visto", !p(davanti: false)); ok("altra chat aperta: non visto", !p(aperta: false))
    ok("non sei al Mac: non visto", !p(mani: 60)); ok("chat aperta saputa da prima: aspetta", !p(saputo: 95)); ok("finito da un attimo: aspetta", !p(ora: 102, saputo: 101.5, mani: 0))
    ok("altra app davanti", !Semaforo.seDavanti("com.apple.finder", finestre: { true }, prima: true)); ok("nessuna app: come prima", Semaforo.seDavanti(nil, finestre: { true }, prima: true))
    exit(0)
}
if args.count >= 2, args[1] == "--stop" {
    func ok(_ n: String, _ b: Bool) { print(b ? "OK " : "ERR", n) }
    func corri(_ v: [(Double, Bool, Bool)], sid: String = "a") -> ([Riposo.Fai], Riposo) { var r = Riposo(sid: sid); let f = v.map { r.giro(finita: $0.1, altro: $0.2, ora: $0.0) }.filter { $0 != .niente }; return (f, r) }
    let fino = stride(from: 0.0, through: 100, by: 5)
    ok("spento: non fa niente", corri(fino.map { ($0, true, false) }, sid: "").0.isEmpty)
    ok("lavora: aspetta", corri(fino.map { ($0, false, false) }).0.isEmpty)
    let a = corri(fino.map { ($0, true, false) }); ok("finita: avvisa, poi dorme una volta sola", a.0 == [.avvisa, .dormi]); ok("dopo lo stop si azzera", a.1.sid.isEmpty)
    ok("altri lavori: aspetta anche loro", corri(fino.map { ($0, true, true) }).0.isEmpty)
    ok("altro lavoro finito: dorme", corri(fino.map { ($0, true, $0 < 20) }).0 == [.avvisa, .dormi])
    let b = corri(fino.map { ($0, $0 < 30, false) }); ok("riprende nel conto: annulla e resta acceso", b.0 == [.avvisa, .annulla] && b.1.sid == "a")
    ok("pausa tra due turni: non scatta", corri([(0, true, false), (5, true, false), (6, false, false), (10, true, false), (15, true, false)]).0.isEmpty)
    ok("il Mac dorme da solo nel conto: al risveglio niente stop", corri([(0, true, false), (10, true, false), (5000, true, false), (5005, true, false)]).0 == [.avvisa, .lascia])
    exit(0)
}
if args.count >= 2, args[1] == "--guardia" {
    func ok(_ n: String, _ b: Bool) { print(b ? "OK " : "ERR", n) }
    func corri(_ v: [Double], da: Double = 0) -> Int { var a = Andatura(), x = da, k = 0; for (i, d) in v.enumerated() { x += d; if a.segna(Double(i) * 60, x, tipo: "b") != nil { k += 1 } }; return k }
    let n = Array(repeating: 100.0, count: 20)
    ok("costante: zitta", corri(n + n) == 0); ok("scende al 30%: un avviso solo", corri(n + Array(repeating: 30, count: 15)) == 1)
    ok("scende al 70%: zitta", corri(n + Array(repeating: 70, count: 15)) == 0); ok("calo di 3 minuti: zitta", corri(n + [20, 20, 20] + n) == 0)
    ok("avanza a scatti: zitta", corri((0..<40).map { $0 % 4 == 0 ? 400 : 0 }) == 0); ok("ferma del tutto: non è lentezza", corri(n + Array(repeating: 0, count: 10)) == 0)
    ok("torna normale e ricade: due avvisi", corri(n + Array(repeating: 30, count: 8) + n + n + Array(repeating: 30, count: 8)) == 2)
    func giallo(_ v: [Double]) -> Bool { var a = Andatura(), x = 0.0; for (i, d) in v.enumerated() { x += d; _ = a.segna(Double(i) * 20, x, tipo: "b", tratto: 20, ancheFerma: true) }; return a.detto }
    ok("colore: costante, bianca", !giallo(n + n)); ok("colore: al 30%, gialla", giallo(n + Array(repeating: 30, count: 8))); ok("colore: si blocca, gialla", giallo(n + Array(repeating: 0, count: 8)))
    ok("colore: un minuto di calo, bianca", !giallo(n + [20, 20, 20])); ok("colore: si riprende, di nuovo bianca", !giallo(n + Array(repeating: 30, count: 8) + n)); ok("colore: a scatti, bianca", !giallo((0..<40).map { $0 % 4 == 0 ? 400 : 0 }))
    func fr(_ m: (inout Freno) -> Void) -> String { var f = Freno(); f.sua = 1; m(&f); return f.frase }
    ok("motivo: internet giù", fr { $0.internet = false; $0.usaRete = true }.contains("non c'è")); ok("motivo: internet giù ma non lo usa", !fr { $0.internet = false }.contains("internet"))
    ok("motivo: disco con errori", fr { $0.disco = "T9"; $0.errori = true } == "il disco T9 sta dando errori"); ok("motivo: caldo", fr { $0.calore = 2 }.contains("caldo") && !fr { $0.calore = 1 }.contains("caldo"))
    ok("motivo: memoria", fr { $0.memoria = 2 }.contains("memoria")); ok("motivo: risparmio", fr { $0.risparmio = true }.contains("risparmio")); ok("motivo: altro programma", fr { $0.altri = 10; $0.piuPesante = "Final Cut Pro" }.hasPrefix("Final Cut Pro"))
    ok("motivo: disco lento", fr { $0.sua = 0.1; $0.disco = "T9" }.contains("risponde piano")); ok("motivo: disco condiviso", fr { $0.sua = 0.1; $0.disco = "T9"; $0.altriSulDisco = ["Final Cut Pro"] }.contains("anche da")); ok("motivo: sito", fr { $0.sua = 0.1; $0.usaRete = true }.contains("sito")); ok("motivo: non si sa", fr { _ in }.contains("non chiara"))
    let t0 = Date(), c0 = clock(), fv = Freno.misura(uscita: "", internet: true, risparmio: false); print(String(format: "motivo adesso: %@ · altri %.1f processori · calore %d · memoria %d · %.2f s, lavoro %.0f ms", fv.frase, fv.altri, fv.calore, fv.memoria, -t0.timeIntervalSinceNow, Double(clock() - c0) / 1000))
    let rg = RigaLavoro(), lr = Lavoro(id: "r", o: ["titolo": "Copia"]); lr.progresso.frazione = 0.5; lr.freno = "il disco T9 risponde piano"; rg.mostra(lr)
    ok("menu: barra gialla, scritta normale", rg.barra.lenta && rg.info.attributedStringValue.string.hasPrefix("Rallenta") && rg.info.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == grigioLeggibile); lr.freno = ""; rg.mostra(lr); ok("menu: torna normale", !rg.barra.lenta)
    let bl = BarraLavori(); bl.chatAperta = "c"; let lv = Lavoro(id: "a", o: ["titolo": "Copia", "sessione": "c"]); lv.progresso.frazione = 0.5; bl.lavori = ["a": lv]
    ok("barra: normale", bl.pezzo(passo: 0)?.lenta == false); lv.ritmo.detto = true; ok("barra: gialla", bl.pezzo(passo: 0)?.lenta == true); bl.chatAperta = "x"; ok("di un'altra chat: non gialla", !bl.rallenta)
    var s = Seguito(segno: "", dal: 0, errori: 0, vivoAl: 0)
    ok("non avanza da 4 minuti: zitta", s.ferma(240, muta: false, soglia: 300) == nil); ok("non avanza da 5: avvisa", s.ferma(300, muta: false, soglia: 300)?.lavora == false)
    s.vivoAl = 280; ok("non avanza ma i processi lavorano: zitta", s.ferma(400, muta: false, soglia: 300) == nil)
    s.vivoAl = 1790; ok("lavora ma ferma da mezz'ora: avvisa", s.ferma(1800, muta: false, soglia: 300)?.lavora == true)
    s.vivoAl = 0; ok("muta senza dati: zitta", s.ferma(9999, muta: true, soglia: 300) == nil)
    s.vita = Vita([getpid()], uscita: ""); s.vita!.attende = false; ok("muta e inattiva da 10 minuti: avvisa", s.ferma(600, muta: true, soglia: 300) != nil); ok("muta da 9: zitta", s.ferma(540, muta: true, soglia: 300) == nil)
    s.vita!.attende = true; ok("muta che aspetta apposta: zitta", s.ferma(9999, muta: true, soglia: 300) == nil)
    let t = Date(); for _ in 0..<20 { _ = Vita(processiDi(["a": "/dev/null"])["a"] ?? [], uscita: "") }; print(String(format: "una misura: %.1f ms", -t.timeIntervalSinceNow * 50))
    exit(0)
}
if args.count >= 3, args[1] == "--salute" {
    let s = Salute(URL(fileURLWithPath: args[2] + "salute.json")); s.dischi = [:]; let o = Date().timeIntervalSince1970
    func ok(_ n: String, _ b: Bool) { print(b ? "OK " : "ERR", n) }
    _ = s.conta("A", errori: 0, collegamento: 1, ora: o); _ = s.conta("A", errori: 3, collegamento: 1, ora: o); _ = s.conta("A", errori: 3, collegamento: 1, ora: o); ok("conta solo i nuovi", s.dischi["A"]!.errori == 3)
    _ = s.conta("A", errori: 2, collegamento: 2, ora: o); ok("ricollegato: riparte da zero", s.dischi["A"]!.errori == 5)
    s.dischi["A"]!.libero = 1e12; s.dischi["A"]!.totale = 8e12; ok("verde", Salute.voto(s.dischi["A"]!, o) == .bene)
    s.segna("A", .init(quando: o - 90000, tipo: "bloccato", lavoro: "Copia di prova")); ok("arancione", Salute.voto(s.dischi["A"]!, o) == .occhio)
    s.segna("A", .init(quando: o - 89900, tipo: "lettura")); ok("stesso guaio una volta sola", s.dischi["A"]!.eventi.count == 1)
    s.segna("A", .init(quando: o - 60, tipo: "errori", quanti: 4, lavoro: "Confronto")); ok("rosso", Salute.voto(s.dischi["A"]!, o) == .male)
    ok("dopo due mesi torna verde", Salute.voto(s.dischi["A"]!, o + 61 * 86400) == .bene); ok("riletto dal file", Salute(s.file).dischi["A"]?.eventi.count == 2)
    ok("errore di disco riconosciuto", Fatta(id: "", titolo: "", esito: "errore", problema: "OSError: [Errno 5] Input/output error", inizio: 0, fine: 1).diDisco && !Fatta(id: "", titolo: "", esito: "errore", problema: "KeyError", inizio: 0, fine: 1).diDisco)
    print(Salute.riassunto(s.dischi["A"]!, o, collegato: true)); _ = NSApplication.shared
    for (n, ap) in [("scuro", NSAppearance.Name.darkAqua), ("chiaro", .aqua)] {
        NSApp.appearance = NSAppearance(named: ap); let v = FinestraRitorno.io.contenutoDisco("Disco di prova", s.dischi["A"]!, collegato: true)
        let w = NSWindow(contentRect: v.frame, styleMask: .borderless, backing: .buffered, defer: false); w.contentView = v
        if let b = v.bitmapImageRepForCachingDisplay(in: v.bounds) { v.cacheDisplay(in: v.bounds, to: b); try? b.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[2] + n + ".png")) }
    }
    exit(0)
}
if args.count >= 3, args[1] == "--storico" {
    // Prova della finestra dello storico con operazioni finte: conta i filtri e salva le immagini.
    _ = NSApplication.shared; let F = FinestraStorico.io, c = Calendar.current, oggi = c.startOfDay(for: Date())
    func f(_ i: Int, _ t: String, _ e: String, _ g: Int, _ h: Double, _ m: Double, _ s: Int, _ p: String = "", _ coda: String = "") -> Fatta { let d = c.date(byAdding: .day, value: -g, to: oggi)!.timeIntervalSince1970 + h * 3600; var x = Fatta(id: "\(i)", titolo: t, esito: e, problema: p, inizio: d, fine: d + m * 60); x.sessione = "s\(s)"; x.coda = coda; x.chat = ["Montaggio del reel", "Sito nuovo", "Sottotitoli intervista", "Archivio foto"][s]; return x }
    var v = [f(1, "Export 79 clip proxy", "ok", 0, 0.1, 6.2, 0), f(2, "Trascrizione intervista", "ok", 1, 21.2, 3.1, 2), f(3, "Export bozza 3", "errore", 1, 15.4, 4, 0, "No space left on device", "scrivo il fotogramma 4120\nNo space left on device\nexited with code 1"), f(4, "Copia del girato", "ok", 2, 9.5, 42, 3), f(5, "Ricerca nelle clip", "interrotto", 3, 23.7, 95, 3), f(6, "Analisi dei livelli audio", "ok", 5, 11, 12, 0), f(7, "Prova del sito", "", 8, 4.5, 2, 1), f(8, "Miniature delle foto", "ok", 20, 17, 31, 3), f(9, "Sincronizzazione delle camere", "ok", 45, 14, 8, 0)]
    v[4].ripresa = true; F.dati = { v }; F.siApre = { _ in true }
    let w = F.costruisci(); F.finestra = w; F.aggiorna(); var male = 0
    func prova(_ n: String, _ atteso: [Int], _ p: () -> Void) { F.azzeraFiltri(); p(); F.cambiato(); let r = F.righe.map { Int($0.id)! }.sorted(); let ok = r == atteso; if !ok { male += 1 }; print(ok ? "OK " : "ERR", n, r) }
    prova("tutte", Array(1...9)) {}; prova("riuscite", [1, 2, 4, 6, 8, 9]) { F.stato.selectItem(at: 1) }; prova("errori", [3]) { F.stato.selectItem(at: 2) }; prova("interrotte", []) { F.stato.selectItem(at: 3) }; prova("riprese", [5]) { F.stato.selectItem(at: 4) }; prova("senza esito", [7]) { F.stato.selectItem(at: 5) }
    prova("oggi", [1]) { F.data.selectItem(at: 1) }; prova("ieri", [2, 3]) { F.data.selectItem(at: 2) }; prova("7 giorni", [1, 2, 3, 4, 5, 6]) { F.data.selectItem(at: 3) }; prova("30 giorni", Array(1...8)) { F.data.selectItem(at: 4) }; prova("giorno preciso", [4]) { F.data.selectItem(at: 5); F.giorno.dateValue = c.date(byAdding: .day, value: -2, to: Date())! }
    prova("mattina", [4, 6]) { F.ora.selectItem(at: 1) }; prova("pomeriggio", [3, 8, 9]) { F.ora.selectItem(at: 2) }; prova("sera", [2, 5]) { F.ora.selectItem(at: 3) }; prova("notte", [1, 7]) { F.ora.selectItem(at: 4) }; prova("dalle 22 alle 6", [1, 5, 7]) { F.ora.selectItem(at: 5); F.dalle.selectItem(at: 22); F.alle.selectItem(at: 5) }
    prova("corte", [2, 3, 7]) { F.durata.selectItem(at: 1) }; prova("lunghe", [4, 5, 8]) { F.durata.selectItem(at: 3) }; prova("sessione", [4, 5, 8]) { F.chat.selectItem(at: F.chat.itemArray.firstIndex { $0.representedObject as? String == "s3" }!) }; prova("parole", [3]) { F.campo.stringValue = "export reel space" }; prova("insieme", [2]) { F.data.selectItem(at: 2); F.ora.selectItem(at: 3); F.stato.selectItem(at: 1) }
    F.azzeraFiltri(); F.tavola.sortDescriptors = [NSSortDescriptor(key: "durata", ascending: false)]; F.cambiato(); print(F.righe.first?.id == "5" ? "OK " : "ERR", "ordine per durata"); F.tavola.sortDescriptors = [NSSortDescriptor(key: "giorno", ascending: false)]
    for (n, ap, filtri) in [("scuro", NSAppearance.Name.darkAqua, false), ("chiaro", .aqua, false), ("filtri", .darkAqua, true)] {
        w.appearance = NSAppearance(named: ap); F.azzeraFiltri(); F.scelta = "3"; if filtri { F.data.selectItem(at: 5); F.ora.selectItem(at: 5); F.dalle.selectItem(at: 9); F.alle.selectItem(at: 17) }; F.cambiato(); w.setFrameOrigin(NSPoint(x: -5000, y: -5000)); w.orderFrontRegardless(); RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        let z = w.contentView!.superview!; if let b = z.bitmapImageRepForCachingDisplay(in: z.bounds) { z.cacheDisplay(in: z.bounds, to: b); try? b.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[2] + "/storico-" + n + ".png")) } }
    print("sbagliati", male); exit(0)
}
if args.count >= 3, args[1] == "--finestra" {
    // Prova della finestra "Mentre non c'eri" con lo storico vero, in scuro e in chiaro.
    _ = NSApplication.shared
    for (n, ap) in [("scuro", NSAppearance.Name.darkAqua), ("chiaro", .aqua)] {
        NSApp.appearance = NSAppearance(named: ap)
        let v = FinestraRitorno.io.contenuto(Storico.io.fatte, chat: ["Una chat di prova"], sopra: "Quello che è successo \(tra(Date().timeIntervalSince1970 - 7200, Date().timeIntervalSince1970)).")
        let w = NSWindow(contentRect: v.frame, styleMask: .borderless, backing: .buffered, defer: false); w.contentView = v
        if let b = v.bitmapImageRepForCachingDisplay(in: v.bounds) { v.cacheDisplay(in: v.bounds, to: b); try? b.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[2] + n + ".png")) }
    }
    for e in ["OSError: [Errno 28] No space left on device", "PermissionError: [Errno 13] Permission denied: x", "FileNotFoundError: [Errno 2] No such file", "ERRORE file attesi 10, trovati 8", "curl: (6) Could not resolve host", "x.mov: Invalid data found when processing input", "KeyError: 'a'", "boh"] {
        print(e, "->", spiega(Fatta(id: "", titolo: "", esito: "errore", problema: e, inizio: 0, fine: 1)).cosa)
    }
    exit(0)
}
if args.count >= 3, args[1] == "--pannello" {
    // Prova dei bottoni senza toccare niente: salva le immagini e simula i clic.
    NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
    let c = [RigaChat(id: "a", nome: "Prima chat", attiva: false, aperta: true), RigaChat(id: "b", nome: "Copia di file", attiva: true, aperta: false),
             RigaChat(id: "c", nome: "Una chat con un nome molto lungo che non ci sta", attiva: false, aperta: false)]
    let v = PannelloChat(c, metti: "Metti guardia", togli: "Togli guardia", colore: NSColor(srgbRed: 0.05, green: 0.55, blue: 0.62, alpha: 1), simboloSi: "eye.fill", suMetti: { print("metti", $0) }, suTogli: { print("togli", $0) })
    let w = NSWindow(contentRect: v.frame, styleMask: .borderless, backing: .buffered, defer: false); w.appearance = NSAppearance(named: .darkAqua); w.contentView = v
    func foto(_ n: String) { let b = v.bitmapImageRepForCachingDisplay(in: v.bounds)!; v.cacheDisplay(in: v.bounds, to: b); try? b.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[2] + n + ".png")) }
    foto("1"); let m = NSPoint(x: 60, y: 20), t = NSPoint(x: 250, y: 20)
    v.clic(m); v.clic(t)                                   // solo la chat aperta: metti sì, togli niente
    v.clic(NSPoint(x: 60, y: 50)); foto("2"); v.clic(m); v.clic(t)   // tutte
    v.clic(NSPoint(x: 60, y: 50)); v.clic(m); v.clic(t); foto("3")   // nessuna: niente
    // tante chat: quelle attive in fondo devono salire, le altre si contano
    func tante(_ n: Int, _ attive: Set<Int>) -> PannelloChat {
        PannelloChat((1...n).map { RigaChat(id: "\($0)", nome: "Chat numero \($0)", attiva: attive.contains($0), aperta: $0 == 4) }, metti: "Attiva", togli: "Interrompi", colore: .systemBlue, simboloSi: "iphone", suMetti: { print("metti", $0) }, suTogli: { print("togli", $0) })
    }
    for (n, a) in [(13, Set([12, 13])), (11, []), (10, [9]), (14, Set(1...13))] { let p = tante(n, a); print(n, "chat ->", p.chat.map { $0.id }.joined(separator: " "), "| altre", p.altre) }
    let p = tante(13, [12, 13]); w.setContentSize(p.frame.size); w.contentView = p; p.clic(NSPoint(x: 60, y: 50)); p.clic(t)
    if let b = p.bitmapImageRepForCachingDisplay(in: p.bounds) { p.cacheDisplay(in: p.bounds, to: b); try? b.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[2] + "4.png")) }
    exit(0)
}
if args.count >= 3, args[1] == "--livelli" {
    // Gettone e fumetto a ogni livello, x8: sopra bianco e verde, sotto il contesto.
    let k: CGFloat = 8, liv = [100, 75, 50, 35, 19, 8, 0]
    let g = NSImage(size: NSSize(width: CGFloat(liv.count) * 42 * k, height: 72 * k), flipped: false) { _ in
        for (z, (sf, col)) in [(NSColor(white: 0.12, alpha: 1), NSColor.white), (NSColor(white: 0.93, alpha: 1), NSColor.black)].enumerated() {
            sf.setFill(); NSRect(x: 0, y: z == 0 ? 36 * k : 0, width: 9999, height: 36 * k).fill()
            for (n, v) in liv.enumerated() {
                let d = Date().addingTimeInterval(1800)
                let i5 = rigaConsumi(StatoConsumi(ore5: v, sett: nil, contesto: v, reset5: d, resetSett: d, riassuntoTra: 100), colore: col, inColonna: true, passo: 0)
                let iS = postoConsumo(v, ruolo: verdeSettimana, basso: rossoErrore, esaurito: v == 0, icona: "circle.circle.fill", dopo: "ven")
                let cg = NSGraphicsContext.current!.cgContext; cg.saveGState(); cg.translateBy(x: (CGFloat(n) * 42 + 4) * k, y: (z == 0 ? 37 : 1) * k); cg.scaleBy(x: k, y: k)
                i5.draw(in: NSRect(origin: .zero, size: i5.size)); iS.draw(in: NSRect(x: 0, y: 23, width: iS.size.width, height: iS.size.height)); cg.restoreGState()
            }
        }
        return true
    }
    if let t = g.tiffRepresentation, let r = NSBitmapImageRep(data: t) { try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[2])) }
    exit(0)
}
if args.count >= 3, args[1] == "--misura" {
    // Crediti e contesto in colonna, x32 su nero: per misurare grandezze e allineamenti.
    let c = StatoConsumi(ore5: 88, sett: nil, contesto: 88, reset5: nil, resetSett: nil)
    // con un numero in più: il telefonino del Remote Control con quel numero accanto
    let quanti = args.count >= 4 ? Int(args[3]) : nil
    let d = DesktopClaude(); d.remoto = ["a", "b"]; d.corrente = "x"; d.impegno = ["x": "low"]; d.mouse = "Final Cut Pro"
    // "cursori [low|max|-] [g][c]": impegno, guardia, cursore
    if args.count >= 6 { d.impegno = ["x": args[4]]; d.mouse = args[5].contains("c") ? "Final Cut Pro" : nil }
    let img = args.count >= 4 && args[3] == "cursori" ? iconaCompleta(icona(per: .lavorando, passo: 0), nil, consumi: c, destra: d.icone(colore: .white, guardia: args.count < 6 || args[5].contains("g"), alfaMouse: args.count >= 6 && args[5].contains("s") ? 0.2 : 1), passo: 0, colore: .white)
        : quanti.map { iconaTelefono(.white, numero: $0, fase: nil, accese: 3, onde: args.count >= 5) } ?? rigaConsumi(c, colore: .white, inColonna: true, passo: 0), k: CGFloat = 32
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(img.size.width * k), pixelsHigh: Int(img.size.height * k), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    NSColor.black.setFill(); NSRect(x: 0, y: 0, width: r.pixelsWide, height: r.pixelsHigh).fill()
    NSGraphicsContext.current?.cgContext.scaleBy(x: k, y: k)
    img.draw(in: NSRect(origin: .zero, size: img.size))
    NSGraphicsContext.restoreGraphicsState()
    try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[2]))
    exit(0)
}
if args.count >= 3, args[1] == "--onde" {
    // Fotogrammi dell'animazione delle ondine: 8 secondi fluidi (10 al secondo), poi un'onda al secondo.
    let dir = URL(fileURLWithPath: args[2])
    let d = DesktopClaude(); d.corrente = "x"; d.impegno = ["x": "low"]
    let c = StatoConsumi(ore5: 72, sett: 85, contesto: 64, reset5: nil, resetSett: nil)
    for n in 0..<24 {
        let tel = iconaTelefono(.white, numero: 2, fase: n < 20 ? Double(n) / 20 : nil, accese: n < 20 ? 0 : n - 20, onde: true)
        let img = iconaCompleta(icona(per: .lavorando, passo: 1, alfa: 0.6), nil, consumi: c, destra: d.icone(colore: .white, guardia: false) + [tel], passo: 0, colore: .white)
        let k: CGFloat = 8
        let g = NSImage(size: NSSize(width: (img.size.width + 10) * k, height: 30 * k), flipped: false) { r in
            NSColor(white: 0.1, alpha: 1).setFill(); r.fill()
            NSGraphicsContext.current?.cgContext.scaleBy(x: k, y: k)
            img.draw(in: NSRect(x: 5, y: 4, width: img.size.width, height: 22)); return true
        }
        if let t = g.tiffRepresentation, let r = NSBitmapImageRep(data: t), let png = r.representation(using: .png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent(String(format: "%02d.png", n)))
        }
    }
    exit(0)
}
if args.count >= 3, args[1] == "--anteprima" {
    if args.count >= 4, let w = Double(args[3]) { barrettaPiccola = CGFloat(w) }
    // Salva le icone di tutti gli stati come PNG (per controllarle).
    let dir = URL(fileURLWithPath: args[2])
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let casi: [(String, Stato, Int)] = [("rosso", .rosso, 0), ("rosso-spento", .rosso, 1), ("rosso-fisso", .errore, 1), ("giallo", .giallo, 0),
                                        ("verde", .finito, 0), ("pausa", .pausa, 0), ("pausa-spenta", .pausa, 1), ("blu", .operazione, 0), ("lavoro-1", .lavorando, 1), ("lavoro-2", .lavorando, 2),
                                        ("lavoro-3", .lavorando, 3)]
    for (nome, st, p) in casi {
        let img = icona(per: st, passo: p, altezza: 22 * 8)
        if let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent(nome + ".png"))
        }
    }
    // Semaforo + barre + icone, in grande (x4), su barra scura e chiara
    let normale = StatoConsumi(ore5: 72, sett: 85, contesto: 64, reset5: Date().addingTimeInterval(3 * 3600), resetSett: Date().addingTimeInterval(2 * 86400))
    let finiti = StatoConsumi(ore5: 0, sett: 85, contesto: 2, reset5: Date().addingTimeInterval(59 * 60 + 30), resetSett: Date().addingTimeInterval(2 * 86400), riassuntoTra: 250)
    let tuttiFiniti = StatoConsumi(ore5: 0, sett: 0, contesto: 30, reset5: Date().addingTimeInterval(40), resetSett: Date().addingTimeInterval(2 * 86400))
    let copiaFile = PezzoBarra(frazione: 0.79, pieno: nil, testo: "12/208 · 79%", segno: nil, chiave: "", aiuto: "", alfa: 0.6, testoMinimo: "44% · ~53 min")
    let passoChat = PezzoBarra(frazione: 0.4, pieno: nil, testo: "2/3 · 40%", segno: nil, chiave: "", aiuto: "", alfa: 0.6, testoMinimo: "48% · ~3 min")
    let totaleChat = PezzoBarra(frazione: 0.48, pieno: nil, testo: "48% · ~3 min", segno: nil, chiave: "", aiuto: "", testoMinimo: "48% · ~3 min")
    let totaleCopia = PezzoBarra(frazione: 0.44, pieno: nil, testo: "44% · ~53 min", segno: nil, chiave: "", aiuto: "", testoMinimo: "44% · ~53 min")
    let casiBarra: [(String, PezzoBarra?, StatoConsumi?, Int, Stato, Bool)] = [
        ("1-cinqueore", nil, normale, 0, .lavorando, true), ("2-settimana", nil, normale, 7, .lavorando, true),
        ("3-passo", passoChat, normale, 0, .lavorando, false), ("4-totale", totaleChat, normale, 7, .lavorando, false),
        ("8-copia", copiaFile, normale, 0, .lavorando, true), ("9-copia-totale", totaleCopia, normale, 0, .lavorando, true),
        ("5-finiti5h", nil, finiti, 0, .crediti, true), ("6-finiti-sett", nil, tuttiFiniti, 7, .crediti, false),
        ("7-finiti-con-barra", passoChat, tuttiFiniti, 0, .crediti, true),
        ("13-scarica", passoChat, normale, 0, .lavorando, false), ("14-manda", passoChat, normale, 0, .lavorando, false),
        ("29-atomo", passoChat, normale, 0, .lavorando, false), ("30-terminale", passoChat, normale, 0, .lavorando, false), ("31-disco", passoChat, normale, 0, .lavorando, false), ("32-disco-ok", passoChat, normale, 0, .lavorando, false), ("33-disco-x", passoChat, normale, 0, .lavorando, false), ("34-disco-err", passoChat, normale, 0, .lavorando, false), ("35-disco-due", passoChat, normale, 0, .lavorando, false), ("36-ritroso", passoChat, normale, 0, .lavorando, false), ("37-stelle", passoChat, normale, 0, .lavorando, false), ("38-foto", passoChat, normale, 0, .lavorando, false), ("39-onda", passoChat, normale, 0, .lavorando, false), ("40-foto-onda", passoChat, normale, 0, .lavorando, false), ("41-foto-lente", passoChat, normale, 0, .lavorando, false), ("28-cestino", passoChat, normale, 0, .lavorando, false), ("17-skill", passoChat, normale, 0, .lavorando, false), ("18-skill-rotta", passoChat, normale, 0, .lavorando, false), ("20-cerca-mac", passoChat, normale, 0, .lavorando, false), ("21-cerca-rete", passoChat, normale, 0, .lavorando, false), ("22-due", passoChat, normale, 0, .lavorando, false), ("23-tre", passoChat, normale, 0, .lavorando, false), ("24-quattro", passoChat, normale, 0, .lavorando, false), ("25-connettore", passoChat, normale, 0, .lavorando, false), ("26-cinque", passoChat, normale, 0, .lavorando, false), ("15-insieme", passoChat, normale, 0, .lavorando, true), ("16-fermo-scarica", nil, normale, 0, .fermo, false),
        ("27-pausa", nil, normale, 1, .pausa, false), ("10-fermo", nil, normale, 0, .fermo, false), ("12-fermo-non-noti", nil, StatoConsumi(ore5: nil, sett: nil, contesto: nil, reset5: nil, resetSett: nil, riassuntoTra: nil), 0, .fermo, false),
        ("19-lenta", { var p = passoChat; p.lenta = true; return p }(), normale, 0, .lavorando, false),
        ("11-fermo-appena-finita", PezzoBarra(frazione: 1, pieno: rossoErrore, testo: "", segno: ("✗", rossoErrore), chiave: "x", aiuto: ""), normale, 0, .fermo, false),
    ]
    for (sfondo, testo, suffisso) in [(NSColor(white: 0.16, alpha: 1), NSColor.white, "scuro"), (NSColor(white: 0.93, alpha: 1), NSColor.black, "chiaro")] {
        for (nome, p, c, ps, st, conIcone) in casiBarra {
            var destra: [NSImage] = []
            if conIcone {
                let d = DesktopClaude(); d.remoto = ["a"]
                d.corrente = "x"; d.impegno = ["x": nome == "8-copia" || nome == "5-finiti5h" ? "low" : nome == "2-settimana" || nome == "9-copia-totale" ? "high" : "max"]
                destra += d.icone(colore: testo, guardia: nome == "8-copia" || nome == "2-settimana")
            }
            switch nome {      // file che passano tra Claude e il Mac
            case "13-scarica": destra = [Trasferimenti.icona(giu: true, testo: "45%")]
            case "14-manda": destra = [Trasferimenti.icona(giu: false, testo: "100%")]
            case "18-skill-rotta": destra = [DesktopClaude.iconaSkill(rotta: true)]
            case "22-due", "23-tre", "24-quattro":
                let d = DesktopClaude(); d.mouse = nome == "22-due" ? nil : "A"; d.ricerche = nome == "23-tre" ? [Ricerca(rete: true, cosa: "")] : [Ricerca(rete: false, cosa: ""), Ricerca(rete: true, cosa: "")]
                destra = d.icone(colore: testo, guardia: nome != "22-due")
            case "25-connettore": destra = [DesktopClaude.iconaRicerca("link", Ricerca.fucsia)]
            case "26-cinque":
                let d = DesktopClaude(); d.mouse = "A"; d.ricerche = [Ricerca(rete: false, cosa: ""), Ricerca(rete: true, cosa: ""), Ricerca(rete: false, cosa: "", servizio: "x")]
                destra = d.icone(colore: testo, guardia: true)
            case "20-cerca-mac": destra = [DesktopClaude.iconaRicerca("magnifyingglass", testo)]
            case "21-cerca-rete": destra = [DesktopClaude.iconaRicerca("globe", Ricerca.celeste)]
            case "29-atomo": let d = DesktopClaude(); d.corrente = "x"; d.impegno = ["x": "xhigh"]; d.ultra = ["x"]; destra = d.icone(colore: testo)
            case "30-terminale": let d = DesktopClaude(); d.ricerche = [Ricerca(rete: false, cosa: "", agisce: true)]; destra = d.icone(colore: testo)
            case "32-disco-ok", "33-disco-x", "34-disco-err": let d = DesktopClaude(); d.esitiDisco = [("x", Scrittura.Esito(rawValue: String(nome.dropFirst(3)))!, 0)]; destra = d.icone(colore: testo)
            case "31-disco": let d = DesktopClaude(); d.scrivono = [("x", 1e8)]; destra = d.icone(colore: testo)
            case "36-ritroso": let d = DesktopClaude(); d.ricerche = [Ricerca(rete: false, cosa: "", indietro: true)]; destra = d.icone(colore: testo)
            case "38-foto", "39-onda", "40-foto-onda", "41-foto-lente":
                let d = DesktopClaude(); d.ricerche = (nome == "41-foto-lente" ? [Ricerca(rete: false, cosa: "")] : []) + (nome == "39-onda" ? [] : [Ricerca(rete: false, cosa: "", media: "guarda")]) + (nome == "39-onda" || nome == "40-foto-onda" ? [Ricerca(rete: false, cosa: "", media: "ascolta")] : [])
                destra = d.icone(colore: testo)
            case "37-stelle": let d = DesktopClaude(); d.ricerche = [Ricerca(rete: false, cosa: "", crea: true)]; destra = d.icone(colore: testo)
            case "35-disco-due": let d = DesktopClaude(); d.corrente = "x"; d.impegno = ["x": "xhigh"]; d.remoto = ["a"]; d.scrivono = [("x", 1e8)]; d.ricerche = [Ricerca(rete: false, cosa: "", agisce: true)]; destra = d.icone(colore: testo)
            case "28-cestino": destra = [DesktopClaude.iconaCestino()]
            case "17-skill": destra = [DesktopClaude.iconaSkill()]
            case "15-insieme": destra.append(Trasferimenti.doppia(giu: "45%", su: "63 MB"))
            case "16-fermo-scarica": destra = [Trasferimenti.icona(giu: true, testo: "1,5 GB")]
            default: break
            }
            let piccola = iconaCompleta(st == .fermo ? nil : icona(per: st, passo: 1, alfa: 0.6), p, consumi: c, destra: destra, passo: ps, colore: testo)
            let k: CGFloat = 4
            let grande = NSImage(size: NSSize(width: piccola.size.width * k + 40, height: 22 * k + 16), flipped: false) { r in
                sfondo.setFill(); r.fill()
                NSGraphicsContext.current?.cgContext.scaleBy(x: k, y: k)
                piccola.draw(in: NSRect(x: 5, y: 2, width: piccola.size.width, height: 22))
                return true
            }
            if let tiff = grande.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent("\(nome)-\(suffisso).png"))
            }
        }
    }
    exit(0)
}

if args.count >= 3, args[1] == "--analizza" {
    // Prova: mostra l'avanzamento che il semaforo legge da un file di uscita/log.
    let (testa, coda, _) = leggiPezzi(args[2])
    let p = analizza(testa: testa, coda: coda)
    print("frazione:", p.frazione.map { String(format: "%.3f", $0) } ?? "nessuna", "| dettaglio:", p.dettaglio, "| nota:", p.nota, "| file:", p.file.map { "\($0.breve) \($0.pct)% \($0.velocita)" } ?? "-", "| fonte:", p.fonte)
    exit(0)
}

let app = NSApplication.shared
let delegato = Semaforo()
app.delegate = delegato
app.setActivationPolicy(.accessory)
app.run()


/// Icona piccola accanto alle voci dei menu (si adatta a tema chiaro e scuro).
func puzzleMenu(_ i: NSImage, rotto: Bool = false) -> NSImage { i.accessibilityDescription = rotto ? "puzzle rotto" : "puzzle"; return i }
func iconaMenu(_ nome: String) -> NSImage? {
    if let i = Pronte.icone[nome] { return i }
    let i = NSImage(systemSymbolName: nome, accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular))
    i?.isTemplate = true; Pronte.icone[nome] = i; return i
}

/// Il rettangolo davvero disegnato in un'icona, senza i margini trasparenti (che cambiano da simbolo a simbolo).
/// Misurato una volta per icona: le icone sono poche e sempre le stesse.
func disegnoVero(_ i: NSImage) -> NSRect {
    guard Thread.isMainThread else { return misuraDisegno(i) }
    if let v = Pronte.misure.object(forKey: i) { return v.rectValue }
    let r = misuraDisegno(i); Pronte.misure.setObject(NSValue(rect: r), forKey: i); return r
}
func misuraDisegno(_ i: NSImage) -> NSRect {
    let tutto = NSRect(origin: .zero, size: i.size), k: CGFloat = 8
    let W = Int(ceil(i.size.width * k)), H = Int(ceil(i.size.height * k))
    guard W > 0, H > 0, let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: W * 4, bitsPerPixel: 32) else { return tutto }
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    i.draw(in: NSRect(x: 0, y: 0, width: i.size.width * k, height: i.size.height * k))
    NSGraphicsContext.restoreGraphicsState()
    guard let p = r.bitmapData else { return tutto }
    var x0 = W, x1 = -1, y0 = H, y1 = -1
    for y in 0..<H { for x in 0..<W where p[(y * W + x) * 4 + 3] > 40 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
    guard x1 >= x0 else { return tutto }
    return NSRect(x: CGFloat(x0) / k, y: CGFloat(H - 1 - y1) / k, width: CGFloat(x1 - x0 + 1) / k, height: CGFloat(y1 - y0 + 1) / k)
}

/// Questo macOS non disegna le immagini delle voci di menu: l'icona va messa dentro il testo della voce.
func iconeNelTesto(_ m: NSMenu) {
    for v in m.items {
        guard v.view == nil, let img = v.image else { continue }
        // ogni icona alla stessa misura e centrata in un riquadro uguale: le scritte partono tutte dallo stesso punto
        let box = NSSize(width: 18, height: 15), d = disegnoVero(img)
        // il puzzle ha il dentino a destra: centrato sui bordi sembra spostato a sinistra. Più piccolo, e centrato sul corpo; col triangolino il corpo resta lì
        let puzzle = img.accessibilityDescription == "puzzle", rotto = img.accessibilityDescription == "puzzle rotto"
        // le stelline hanno le punte sottili: a parità di bordi sembrano più piccole
        let k = img.accessibilityDescription == "stelle" ? 14.6 / d.height : puzzle ? 14.5 / d.width : rotto ? 16 / d.width : min(17 / d.width, 13 / d.height)
        let i = NSImage(size: box, flipped: false) { _ in
            let w = d.width * k, h = d.height * k
            img.draw(in: NSRect(x: puzzle || rotto ? 2.2 : (box.width - w) / 2, y: (box.height - h) / 2, width: w, height: h), from: d, operation: .sourceOver, fraction: 1)
            if img.isTemplate { NSColor.labelColor.set(); NSRect(origin: .zero, size: box).fill(using: .sourceAtop) }      // i simboli senza colore prendono quello del testo
            return true
        }
        let a = NSTextAttachment(); a.image = i
        a.bounds = CGRect(x: 0, y: -3, width: box.width, height: box.height)
        let t = NSMutableAttributedString(attachment: a)
        let colore: NSColor = v.isEnabled || v.action == nil && v.submenu != nil ? .labelColor : .disabledControlTextColor
        if i.isTemplate { t.addAttribute(.foregroundColor, value: colore, range: NSRange(location: 0, length: t.length)) }
        t.append(NSAttributedString(string: "  "))
        if let at = v.attributedTitle { t.append(at) }
        else { t.append(NSAttributedString(string: v.title, attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: colore])) }
        v.attributedTitle = t; v.image = nil
    }
}