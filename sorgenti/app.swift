// Semaforo di Claude: icona nella barra dei menu del Mac.
// Legge gli stati scritti dal ricevitore (semaforo-hook) in ~/.claude/semaforo/sessioni
// e accende il semaforo:
//   rosso che lampeggia  = mi serve il controllo del Mac
//   giallo che lampeggia = mi serve un'autorizzazione o una risposta
//   verde fisso          = ho finito, tocca a te
//   luce bianca che sale = sto lavorando
//   tutto spento         = sono fermo
import Cocoa
import ServiceManagement

enum Stato: Int, Comparable {
    case fermo = 0, lavorando, finito, crediti, giallo, rosso
    static func < (a: Stato, b: Stato) -> Bool { a.rawValue < b.rawValue }
    var frase: String {
        switch self {
        case .rosso: return "Mi serve il controllo del Mac"
        case .giallo: return "Mi serve un'autorizzazione"
        case .finito: return "Ho finito, tocca a te"
        case .crediti: return "Mi sono fermato: crediti finiti"
        case .lavorando: return "Sto lavorando"
        case .fermo: return "Sono fermo"
        }
    }
    var colore: NSColor {
        switch self {
        case .rosso: return Colori.rosso
        case .giallo: return Colori.giallo
        case .finito: return Colori.verde
        case .crediti: return Colori.giallo
        case .lavorando: return Colori.bianco
        case .fermo: return NSColor(white: 0.5, alpha: 1)
        }
    }
}

enum Colori {
    static let rosso = NSColor(srgbRed: 1.00, green: 0.23, blue: 0.19, alpha: 1)
    static let giallo = NSColor(srgbRed: 1.00, green: 0.80, blue: 0.00, alpha: 1)
    static let verde = NSColor(srgbRed: 0.20, green: 0.84, blue: 0.35, alpha: 1)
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
func iconaSemaforo(_ luci: [Int: CGFloat], bianca: Int? = nil, altezza: CGFloat = 22) -> NSImage {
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
            if bianca == i { c = Colori.bianco.withAlphaComponent(0.9) }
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
    case .crediti: return iconaSemaforo([1: alfa], altezza: altezza)
    case .rosso: return iconaSemaforo([0: acceso ? 1 : 0.3], altezza: altezza)
    case .giallo: return iconaSemaforo([1: acceso ? 1 : 0.3], altezza: altezza)
    case .finito: return iconaSemaforo([2: 1], altezza: altezza)
    case .lavorando: return iconaSemaforo([:], bianca: 2 - (passo % 3), altezza: altezza)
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

// MARK: - App

final class Semaforo: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    var passo = 0
    var elenco: [Sessione] = []
    var generale: Stato = .fermo
    var chiaveIcona = ""
    var precedenti: [String: Stato] = [:]
    var barraLavori: BarraLavori?
    let consumi = Consumi()
    let pref = UserDefaults.standard

    var visti: [String: Double] {
        get { pref.dictionary(forKey: "visti") as? [String: Double] ?? [:] }
        set { pref.set(newValue, forKey: "visti") }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        pref.register(defaults: ["suono": true, "consumi": true])
        menu.delegate = self
        item.menu = menu
        item.button?.imagePosition = .imageOnly
        // si riapre da solo a ogni accensione del Mac (a meno che non lo si tolga dal menu)
        pref.register(defaults: ["loginVoluto": true])
        if pref.bool(forKey: "loginVoluto") && SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
        barraLavori = BarraLavori()
        pulisciVecchi()
        aggiorna()
        // .common: continuano a girare anche mentre un menu è aperto
        let t1 = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.barraLavori?.aggiorna()
            self.aggiorna()
        }
        let t3 = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            if self?.animaVeloce == true { self?.disegna() }
        }
        RunLoop.main.add(t3, forMode: .common)
        let t2 = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            self?.pulisciVecchi(); self?.barraLavori?.pulisciVecchi()
        }
        RunLoop.main.add(t1, forMode: .common)
        RunLoop.main.add(t2, forMode: .common)
    }

    func claudeAperto() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: idClaude).isEmpty
    }

    func leggi() -> [Sessione] {
        let ora = Date().timeIntervalSince1970
        let aperto = claudeAperto()
        let v = visti
        guard let file = try? FileManager.default.contentsOfDirectory(at: cartellaSessioni, includingPropertiesForKeys: nil) else { return [] }
        var out: [Sessione] = []
        for f in file where f.pathExtension == "json" {
            guard let d = try? Data(contentsOf: f),
                  let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { continue }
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
            } else {
                stato = .fermo; dettaglio = motivo.isEmpty ? "fermo" : motivo
            }
            out.append(Sessione(id: id, stato: stato, titolo: titolo, dettaglio: dettaglio, ts: ts, transcript: o["transcript"] as? String ?? "", promptTs: o["prompt_ts"] as? Double ?? 0,
                                passi: (o["passi"] as? [[String: Any]] ?? []).map {
                                    Passo(testo: $0["testo"] as? String ?? "", stato: $0["stato"] as? String ?? "",
                                          dal: $0["dal"] as? Double, fatto: $0["fatto"] as? Double) },
                                inizioTurno: o["inizio_turno"] as? Double ?? 0))
        }
        return out.sorted { $0.stato != $1.stato ? $0.stato > $1.stato : $0.ts > $1.ts }
    }

    let desktop = DesktopClaude()
    var animaVeloce = false

    /// Spegne il Remote Control di una chat: l'app "Semaforo Interruttore" (che ha il permesso Accessibilità)
    /// apre quella chat in Claude, spegne l'interruttore e torna alla chat di prima.
    @objc func interrompiRemoteControl(_ s: NSMenuItem) {
        guard let chat = s.representedObject as? [String], !chat.isEmpty else { return }
        let prima = desktop.titoli[desktop.corrente] ?? ""
        let esito = NSTemporaryDirectory() + "interruttore-esito.txt"
        try? FileManager.default.removeItem(atPath: esito)
        var passi: [String] = []
        for t in chat { passi += ["premi:AXLink:" + t, "attendi:2.5", "spegni:AXCheckBox:Remote Control"] }
        if !prima.isEmpty && chat != [prima] { passi += ["attendi:0.5", "premi:AXLink:" + prima] }
        let file = desktop.fileDi
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-n", "-W", NSHomeDirectory() + "/Applications/Semaforo Interruttore.app", "--args", "--passi", esito] + passi
        p.terminationHandler = { _ in
            let r = (try? String(contentsOfFile: esito, encoding: .utf8)) ?? "nessuna risposta"
            let righe = r.split(separator: "\n").map(String.init).filter { $0.contains("spento") || $0.contains("premuto, stato") }
            DispatchQueue.main.async {
                var falliti: [String] = []
                for (k, t) in chat.enumerated() {
                    let riga = k < righe.count ? righe[k] : ""
                    if riga.hasPrefix("spento") || riga.hasPrefix("già spento") || riga.hasPrefix("premuto, stato") {
                        if let f = file[t] { self.desktop.spenti[f.0] = f.1 }   // nascondila finché Claude non riscrive il file
                    } else { falliti.append(t) }
                }
                self.desktop.ultimo = 0
                if falliti.isEmpty { return }
                let a = NSAlert()
                if r.contains("permesso") { a.messageText = "Serve il permesso Accessibilità"; a.informativeText = "Accendilo per \"Semaforo Interruttore\" in Impostazioni di Sistema → Privacy e sicurezza → Accessibilità." }
                else { a.messageText = "Non sono riuscito a spegnere il Remote Control"; a.informativeText = falliti.joined(separator: "\n") + "\n\n" + r }
                NSApp.activate(ignoringOtherApps: true); a.runModal()
            }
        }
        try? p.run()
    }

    func aggiorna() {
        passo += 1
        desktop.aggiorna()
        elenco = leggi()
        suonaSeServe()
        generale = elenco.first?.stato ?? .fermo
        barraLavori?.aggiornaChat(elenco, titoli: desktop.titoli)
        consumi.aggiornaCrediti(attivo: elenco.contains { $0.stato != .fermo })
        // sessione corrente = la chat che hai guardato per ultima nell'app Claude (se no: dove hai scritto per ultimo)
        if let c = elenco.first(where: { $0.id == desktop.corrente }) ?? elenco.max(by: { ($0.promptTs, $0.ts) < ($1.promptTs, $1.ts) }) {
            consumi.aggiornaContesto(sid: c.id, transcript: c.transcript, titolo: desktop.titoli[c.id] ?? c.titolo)
        }
        disegna()
        barraLavori?.scriviRiepilogo(extra: "uso: " + consumi.riassunto + "\nclaude: " + desktop.riassunto + " · semaforo " + generale.frase)
    }

    /// Ricompone l'icona: ogni 0,5 s e, durante le dissolvenze, ogni 0,1 s.
    func disegna() {
        guard let b = item.button else { return }
        var colore = NSColor.labelColor
        b.effectiveAppearance.performAsCurrentDrawingAppearance {
            colore = NSColor(cgColor: NSColor.labelColor.cgColor) ?? .labelColor
        }
        let t = Date().timeIntervalSince1970
        let pezzo = barraLavori?.pezzo(passo: passo, tempo: t)
        let stato = pref.bool(forKey: "consumi") ? consumi.stato : nil
        let dissolvenza = generale == .crediti
        animaVeloce = dissolvenza || (pezzo?.alfa ?? 1) < 1
        let alfaSem = dissolvenza ? CGFloat(0.2 + 0.8 * (0.5 + 0.5 * cos(t * 2 * .pi / 2.2))) : 1
        let animato = generale == .rosso || generale == .giallo || generale == .lavorando
        let destra = desktop.icone(colore: colore)
        let chiave = "\(generale.rawValue)-\(animato ? passo % 6 : 0)-\(Int(alfaSem * 20))|\(pezzo?.chiave ?? "")|\(stato == nil ? "" : consumi.chiave(passo: passo))|\(desktop.chiave)|\(b.effectiveAppearance.name.rawValue)"
        if chiave != chiaveIcona {
            chiaveIcona = chiave
            let sem = icona(per: generale, passo: passo, alfa: alfaSem)
            b.image = iconaCompleta(sem, pezzo, consumi: stato, destra: destra, passo: passo, colore: colore)
            let attivi = elenco.filter { $0.stato != .fermo }.count
            b.toolTip = "Claude: " + generale.frase.lowercased() + (attivi > 1 ? " (\(attivi) sessioni attive)" : "")
                + (pezzo.map { "\n" + $0.aiuto } ?? "")
                + "\nCrediti: 5 ore " + (consumi.cinqueOre.map { "\($0.rimasti)%" } ?? "?") + ", settimana " + (consumi.settimana.map { "\($0.rimasti)%" } ?? "?")
                + " · contesto: " + (consumi.contesto.map { "\($0)%" } ?? "?")
        }
    }

    func suonaSeServe() {
        var adesso: [String: Stato] = [:]
        var daSuonare: Stato? = nil
        for s in elenco {
            adesso[s.id] = s.stato
            if s.stato >= .finito, let prima = precedenti[s.id], prima != s.stato {
                daSuonare = max(daSuonare ?? s.stato, s.stato)
            }
        }
        precedenti = adesso
        // Suona sempre, qualunque app tu stia usando (anche quando sei dentro Claude).
        if pref.bool(forKey: "suono"), let s = daSuonare {
            let nome: String
            switch s {
            case .rosso: nome = "Submarine"   // mi serve il Mac
            case .giallo: nome = "Ping"       // mi serve una risposta
            case .crediti: nome = "Basso"     // crediti finiti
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
        barraLavori?.aggiungiVoci(m, bersaglio: self)
        consumi.aggiungiVoci(m, bersaglio: self)
        desktop.aggiungiVoci(m, bersaglio: self)
        let testa = NSMenuItem(title: "Claude: " + generale.frase.lowercased(), action: nil, keyEquivalent: "")
        testa.image = pallino(generale.colore); testa.isEnabled = false
        m.addItem(testa)
        m.addItem(.separator())

        let visibili = Array(elenco.prefix(10))
        if visibili.isEmpty {
            let v = NSMenuItem(title: "Nessuna sessione nelle ultime 24 ore", action: nil, keyEquivalent: "")
            v.isEnabled = false; m.addItem(v)
        }
        for s in visibili {
            let mi = NSMenuItem(title: s.titolo, action: #selector(apriSessione(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = s.id
            mi.image = pallino(s.stato.colore)
            let t = NSMutableAttributedString(string: s.titolo, attributes: [.font: NSFont.menuFont(ofSize: 13)])
            t.append(NSAttributedString(string: "\n" + s.dettaglio + " · " + quando(s.ts),
                                        attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
            mi.attributedTitle = t
            m.addItem(mi)
        }
        m.addItem(.separator())

        let visto = NSMenuItem(title: "Ho visto tutto (spegni il verde)", action: #selector(segnaTutto), keyEquivalent: "")
        visto.target = self
        visto.isEnabled = elenco.contains { $0.stato == .finito }
        m.addItem(visto)

        let apri = NSMenuItem(title: "Apri Claude", action: #selector(apriClaude), keyEquivalent: "")
        apri.target = self; m.addItem(apri)

        let leg = NSMenuItem(title: "Cosa vogliono dire i colori", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let voci: [(NSImage, String)] = [
            (icona(per: .rosso, passo: 0, altezza: 16), "Rosso che lampeggia: mi serve il controllo del Mac"),
            (icona(per: .giallo, passo: 0, altezza: 16), "Giallo che lampeggia: mi serve un'autorizzazione o una risposta"),
            (icona(per: .finito, passo: 0, altezza: 16), "Verde fisso: ho finito, tocca a te"),
            (icona(per: .crediti, passo: 0, altezza: 16, alfa: 0.6), "Giallo che sfuma: mi sono fermato perché i crediti sono finiti"),
            (icona(per: .lavorando, passo: 1, altezza: 16), "Luce bianca che sale: sto lavorando"),
            (icona(per: .fermo, passo: 0, altezza: 16), "Tutto spento: sono fermo"),
        ]
        for (img, txt) in voci {
            let v = NSMenuItem(title: txt, action: nil, keyEquivalent: ""); v.image = img; sub.addItem(v)
        }
        sub.addItem(.separator())
        let barrette: [(NSColor, String)] = [
            (.labelColor, "Barretta bianca: crediti delle 5 ore che restano"),
            (verdeSettimana, "Barretta verde: crediti della settimana (si alterna con la bianca)"),
            (rossoErrore, "Barretta rossa: crediti quasi finiti (meno del 20%)"),
            (bluContesto, "Barretta blu: contesto che resta nella chat"),
            (Colori.giallo, "Barretta gialla: contesto quasi pieno (resta meno del 20%)"),
        ]
        for (c, txt) in barrette {
            let v = NSMenuItem(title: txt, action: nil, keyEquivalent: "")
            v.image = miniBarra(0.6, colore: c, larghezza: 22, altezza: 6); sub.addItem(v)
        }
        let altre: [(NSImage, String)] = [
            (simbolo("circle.circle.fill", .labelColor, 11), "Gettone bianco: crediti delle 5 ore finiti (accanto: quando tornano)"),
            (simbolo("circle.circle.fill", verdeSettimana, 11), "Gettone verde: crediti della settimana finiti"),
            (simbolo("memorychip.fill", bluContesto, 11), "Memoria blu: contesto finito, accanto quanto manca al riassunto della chat"),
            (simbolo("bolt.fill", Colori.giallo, 11), "Fulmine: la chat che guardi usa l'impegno Extra (o Max)"),
            (simbolo("leaf.fill", Colori.verde, 11), "Foglia: la chat che guardi usa l'impegno basso"),
            (simbolo("iphone.radiowaves.left.and.right", .labelColor, 11), "Telefono con onde: chat con Remote Control acceso (e quante)"),
        ]
        for (img, txt) in altre {
            let v = NSMenuItem(title: txt, action: nil, keyEquivalent: ""); v.image = img; sub.addItem(v)
        }
        sub.addItem(.separator())
        let nota = NSMenuItem(title: "Clicca una sessione per aprire Claude e spegnere il suo verde", action: nil, keyEquivalent: "")
        nota.isEnabled = false; sub.addItem(nota)
        let suoni = NSMenuItem(title: "Suoni: vetro = ho finito, ping = risposta, sottomarino = Mac", action: nil, keyEquivalent: "")
        suoni.isEnabled = false; sub.addItem(suoni)
        leg.submenu = sub
        m.addItem(leg)

        m.addItem(.separator())
        let suono = NSMenuItem(title: "Suono quando ho finito o ti cerco", action: #selector(cambiaSuono), keyEquivalent: "")
        suono.target = self; suono.state = pref.bool(forKey: "suono") ? .on : .off
        m.addItem(suono)
        let mc = NSMenuItem(title: "Mostra crediti e contesto nella barra", action: #selector(cambiaConsumi), keyEquivalent: "")
        mc.target = self; mc.state = pref.bool(forKey: "consumi") ? .on : .off
        m.addItem(mc)
        let login = NSMenuItem(title: "Apri all'accensione del Mac", action: #selector(cambiaLogin), keyEquivalent: "")
        login.target = self; login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        m.addItem(login)
        let esci = NSMenuItem(title: "Chiudi il semaforo", action: #selector(esci), keyEquivalent: "")
        esci.target = self; m.addItem(esci)
    }

    @objc func apriSessione(_ s: NSMenuItem) {
        if let id = s.representedObject as? String, let ses = elenco.first(where: { $0.id == id }), ses.stato == .finito {
            var v = visti; v[id] = ses.ts; visti = v
        }
        apriClaude()
        aggiorna()
    }

    @objc func segnaTutto() {
        var v = visti
        for s in elenco where s.stato == .finito { v[s.id] = s.ts }
        visti = v
        aggiorna()
    }

    @objc func apriClaude() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: idClaude) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    @objc func cambiaSuono() { pref.set(!pref.bool(forKey: "suono"), forKey: "suono") }

    @objc func cambiaLogin() {
        if SMAppService.mainApp.status == .enabled { try? SMAppService.mainApp.unregister(); pref.set(false, forKey: "loginVoluto") }
        else { try? SMAppService.mainApp.register(); pref.set(true, forKey: "loginVoluto") }
    }

    @objc func esci() { NSApp.terminate(nil) }

    @objc func cambiaConsumi() { pref.set(!pref.bool(forKey: "consumi"), forKey: "consumi"); chiaveIcona = ""; aggiorna() }
    @objc func aggiornaCreditiOra() { consumi.aggiornaCrediti(attivo: true, forza: true) }
    @objc func togliFinite() { barraLavori?.togliFinite(); chiaveIcona = ""; aggiorna() }
    func menuWillOpen(_ m: NSMenu) { barraLavori?.menuAperto = true }
    func menuDidClose(_ m: NSMenu) { barraLavori?.menuAperto = false }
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

struct Progresso {
    var frazione: Double? = nil
    var dettaglio = ""
    var nota = ""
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
    var righeProblemi = Set<String>()
    var progresso = Progresso()
    var fileDettagli: String
    var primoCampione: (t: Double, f: Double)? = nil
    var ultimaFrazione: Double? = nil
    var finePrevista: Double? = nil
    var ultimoControllo: Double = 0
    var inControllo = false
    var perSessione = false      // true = una chat di Claude che sta lavorando (non un comando)
    var breve = ""               // per la barra: "passo 2/3"
    var sessione = ""            // la chat che ha lanciato il comando
    var pctPasso: Int?           // chat: percentuale del passo in corso
    var passoMisurato = false    // true = misurata da un'operazione, false = stimata dal tempo

    init(id: String, o: [String: Any]) {
        self.id = id
        titolo = o["titolo"] as? String ?? "Operazione"
        inizio = o["inizio"] as? Double ?? 0
        uscita = o["uscita"] as? String ?? ""
        transcript = o["transcript"] as? String ?? ""
        fine = o["fine"] as? Double
        esito = o["esito"] as? String
        codice = o["codice"] as? Int
        errori = o["errori"] as? Int ?? 0
        avvisi = o["avvisi"] as? Int ?? 0
        ultimoProblema = o["ultimo_problema"] as? String ?? ""
        fileDettagli = uscita
        sessione = o["sessione"] as? String ?? ""
    }
    var attivo: Bool { fine == nil }
    var mancano: Double? {
        guard let p = finePrevista else { return nil }
        return max(0, p - Date().timeIntervalSince1970)
    }
    /// ✗ rossa = errore, ! arancione = avvertimento o interrotta, ✓ verde = finita bene (nil = in corso senza problemi)
    var segno: (String, NSColor)? {
        if errori > 0 || esito == "errore" { return ("✗", rossoErrore) }
        if avvisi > 0 || esito == "interrotto" { return ("!", aranciaAvviso) }
        return attivo ? nil : ("✓", verdeOk)
    }
    var gravita: Int { segno?.0 == "✗" ? 2 : (segno?.0 == "!" ? 1 : 0) }
}

func cerca(_ schema: String, _ s: String, ultimo: Bool = false) -> [String]? {
    guard let re = try? NSRegularExpression(pattern: schema) else { return nil }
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
func minuti(_ s: Double) -> String {
    if s < 60 { return "<1 min" }
    let m = Int((s / 60).rounded())
    return m < 60 ? "\(m) min" : "\(m / 60) h \(m % 60) min"
}

func leggiPezzi(_ path: String, coda quanta: UInt64 = 16384) -> (testa: String, coda: String, modificato: Double) {
    guard let h = FileHandle(forReadingAtPath: path) else { return ("", "", 0) }
    defer { try? h.close() }
    let testa = String(decoding: (try? h.read(upToCount: 32768)) ?? Data(), as: UTF8.self)
    let fine = (try? h.seekToEnd()) ?? 0
    try? h.seek(toOffset: fine > quanta ? fine - quanta : 0)
    let coda = String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)
    let mod = ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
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
    let righe = coda.components(separatedBy: CharacterSet(charactersIn: "\r\n"))
        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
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
            p.dettaglio = "\(bello(a)) di \(bello(b))" + (unita.isEmpty ? "" : " \(unita)")
            if !resto.isEmpty && !dopo { p.nota = String(resto.prefix(80)) }
            return p
        }
        if let g = cerca(#"^AVANZAMENTO\s+([0-9]+(?:[.,][0-9]+)?)\s*%\s*(.*)$"#, r), let a = numero(g[1]) {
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

func esegui(_ comando: String, _ argomenti: [String]) -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: comando)
    p.arguments = argomenti
    let tubo = Pipe()
    p.standardOutput = tubo
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return "" }
    let d = tubo.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: d, as: UTF8.self)
}

/// Il comando è ancora vivo? E in quali file (log) scrivono lui e i suoi sottoprocessi?
func controllaComando(uscita: String) -> (vivo: Bool, file: [String]) {
    guard !uscita.isEmpty, FileManager.default.fileExists(atPath: uscita) else { return (false, []) }
    let pids = esegui("/usr/sbin/lsof", ["-t", "--", uscita]).split(separator: "\n")
        .compactMap { Int32($0.trimmingCharacters(in: .whitespaces)) }
    if pids.isEmpty { return (false, []) }
    var figli: [Int32: [Int32]] = [:]
    for riga in esegui("/bin/ps", ["-A", "-o", "pid=,ppid="]).split(separator: "\n") {
        let c = riga.split(separator: " ", omittingEmptySubsequences: true)
        if c.count == 2, let a = Int32(c[0]), let b = Int32(c[1]) { figli[b, default: []].append(a) }
    }
    var tutti = Set(pids); var daVedere = pids
    while let x = daVedere.popLast() {
        for f in figli[x] ?? [] where !tutti.contains(f) { tutti.insert(f); daVedere.append(f) }
    }
    let elenco = esegui("/usr/sbin/lsof", ["-a", "-p", tutti.map { String($0) }.joined(separator: ","), "-d", "1,2", "-Fn"])
    var file: [String] = []
    for r in elenco.split(separator: "\n") where r.hasPrefix("n/") {
        let f = String(r.dropFirst())
        var cartella: ObjCBool = false
        if f != uscita, !f.hasPrefix("/dev/"), !file.contains(f),
           FileManager.default.fileExists(atPath: f, isDirectory: &cartella), !cartella.boolValue { file.append(f) }
    }
    return (true, file)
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

func iconaBarra(_ f: Double?, passo: Int, colore: NSColor, pieno: NSColor? = nil, larghezza: CGFloat = 30) -> NSImage {
    NSImage(size: NSSize(width: larghezza, height: 12), flipped: false) { _ in
        let corpo = NSRect(x: 0.75, y: 2.25, width: larghezza - 1.5, height: 7.5)
        let bordo = NSBezierPath(roundedRect: corpo, xRadius: 3.75, yRadius: 3.75)
        colore.setStroke(); bordo.lineWidth = 1.2; bordo.stroke()
        let dentro = corpo.insetBy(dx: 2, dy: 2)
        (pieno ?? colore).setFill()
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

/// Quello che va disegnato a sinistra del semaforo.
struct PezzoBarra {
    var frazione: Double?
    var pieno: NSColor?          // barra piena colorata a lavoro finito
    var testo: String
    var segno: (String, NSColor)?
    var chiave: String
    var aiuto: String
    var alfa: CGFloat = 1        // < 1 = sta sfumando (percentuale totale della chat)
    var testoMinimo = ""         // quando il testo alterna: lo spazio per il più lungo, così l'icona non cambia larghezza
}

/// Riga delle operazioni: [barra] 62% · ~3 min !   (piccola = quando sotto c'è la mini barra)
func rigaBarra(_ p: PezzoBarra, passo: Int, colore: NSColor, piccola: Bool) -> NSImage {
    let font = NSFont.monospacedDigitSystemFont(ofSize: piccola ? 9 : 12, weight: piccola ? .medium : .regular)
    let testo = NSMutableAttributedString(string: p.testo, attributes: [.font: font, .foregroundColor: colore])
    if let (s, c) = p.segno {
        testo.append(NSAttributedString(string: (p.testo.isEmpty ? "" : " ") + s,
                                        attributes: [.font: NSFont.systemFont(ofSize: piccola ? 10.5 : 14, weight: .heavy), .foregroundColor: c]))
    }
    let dim = testo.size()
    let minimo = NSAttributedString(string: p.testoMinimo, attributes: [.font: font]).size().width
    let tw = ceil(max(dim.width, minimo))
    let bw: CGFloat = piccola ? 34 : 44, bh: CGFloat = piccola ? 8.8 : 12
    let alt = max(bh, ceil(dim.height))
    let larghezza = bw + (tw > 0 ? (piccola ? 4 : 5) + tw : 0)
    return NSImage(size: NSSize(width: larghezza, height: alt), flipped: false) { _ in
        NSGraphicsContext.current?.cgContext.setAlpha(p.alfa)
        iconaBarra(p.frazione, passo: passo, colore: colore, pieno: p.pieno, larghezza: bw * 12 / bh)
            .draw(in: NSRect(x: 0, y: (alt - bh) / 2, width: bw, height: bh))
        if tw > 0 { testo.draw(at: NSPoint(x: bw + (piccola ? 4 : 5), y: (alt - dim.height) / 2)) }
        return true
    }
}

/// La mini barra, senza scritte. Primo posto: crediti, alterna ogni 3,5 s le 5 ore (bianca) e la settimana (verde).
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
func simbolo(_ nome: String, _ colore: NSColor, _ punti: CGFloat, peso: NSFont.Weight = .semibold) -> NSImage {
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
    if s < 3600 { return "\(max(1, Int(s / 60))) min" }
    let f = DateFormatter(); f.locale = Locale(identifier: "it_IT")
    f.dateFormat = s < 20 * 3600 ? "HH:mm" : "EEE"
    return f.string(from: d)
}

/// Un posto della mini barra: [barretta] 28%   oppure, a zero, [icona] 18:00
func postoConsumo(_ v: Int?, ruolo: NSColor, basso: NSColor, esaurito: Bool, icona: String, dopo: String) -> NSImage {
    let font = NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .semibold)
    let alt = ceil(font.ascender - font.descender)
    if esaurito {
        let ic = simbolo(icona, ruolo, 8.5)
        let t = NSAttributedString(string: dopo, attributes: [.font: font, .foregroundColor: ruolo])
        let w = ic.size.width + 3 + ceil(t.size().width)
        return NSImage(size: NSSize(width: w, height: alt), flipped: false) { _ in
            ic.draw(in: NSRect(x: 0, y: (alt - ic.size.height) / 2, width: ic.size.width, height: ic.size.height))
            t.draw(at: NSPoint(x: ic.size.width + 3, y: 0))
            return true
        }
    }
    let c = (v ?? 100) < sogliaConsumi ? basso : ruolo
    let bw: CGFloat = 16, bh: CGFloat = 4
    let b = miniBarra(v.map { Double($0) / 100 }, colore: c, larghezza: bw, altezza: bh)
    let t = NSAttributedString(string: v.map { "\($0)%" } ?? "–", attributes: [.font: font, .foregroundColor: c])
    let w = bw + 3 + ceil(t.size().width)
    return NSImage(size: NSSize(width: w, height: alt), flipped: false) { _ in
        b.draw(in: NSRect(x: 0, y: -font.descender + font.capHeight / 2 - bh / 2, width: bw, height: bh))
        t.draw(at: NSPoint(x: bw + 3, y: 0))
        return true
    }
}

func rigaConsumi(_ s: StatoConsumi, colore: NSColor, inColonna: Bool, passo: Int) -> NSImage {
    let p5 = postoConsumo(s.ore5, ruolo: colore, basso: rossoErrore, esaurito: s.ore5 == 0,
                          icona: "circle.circle.fill", dopo: tempoReset(s.reset5))
    let pS = postoConsumo(s.sett, ruolo: verdeSettimana, basso: rossoErrore, esaurito: s.sett == 0,
                          icona: "circle.circle.fill", dopo: tempoReset(s.resetSett))
    let pC = postoConsumo(s.contesto, ruolo: bluContesto, basso: Colori.giallo, esaurito: (s.contesto ?? 100) <= sogliaContestoPieno,
                          icona: "memorychip.fill", dopo: tempoRiassunto(s.riassuntoTra))
    // crediti: 5 ore e settimana a turno (se la settimana non si sa ancora, solo le 5 ore)
    let crediti = (s.sett == nil || (passo / 7) % 2 == 0) ? p5 : pS
    let wCrediti = max(p5.size.width, s.sett == nil ? 0 : pS.size.width)   // larghezza fissa: niente salti
    let alt = p5.size.height
    if inColonna {
        let w = max(wCrediti, pC.size.width)
        return NSImage(size: NSSize(width: w, height: alt * 2 + 1), flipped: false) { _ in
            crediti.draw(at: NSPoint(x: 0, y: alt + 1), from: .zero, operation: .sourceOver, fraction: 1)
            pC.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
    }
    return NSImage(size: NSSize(width: wCrediti + 7 + pC.size.width, height: alt), flipped: false) { _ in
        crediti.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
        pC.draw(at: NSPoint(x: wCrediti + 7, y: 0), from: .zero, operation: .sourceOver, fraction: 1)
        return true
    }
}

// MARK: - Dall'app Claude: titoli, impegno, chat guardata per ultima, Remote Control

final class DesktopClaude {
    var titoli: [String: String] = [:]        // id sessione Claude Code → titolo nella barra laterale
    var impegno: [String: String] = [:]       // id → low / medium / high / xhigh / max
    var corrente = ""                         // la chat che hai guardato per ultima
    var remoto: [String] = []                 // titoli delle chat con Remote Control acceso (ultime 24 ore)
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
        guard !inCorso, ora - ultimo >= 5 else { return }
        inCorso = true; ultimo = ora
        coda.async {
            var tit: [String: String] = [:], imp: [String: String] = [:], rem: [String] = [], fd: [String: (String, Double)] = [:]
            let spentiOra = DispatchQueue.main.sync { self.spenti }
            var focus = (0.0, "")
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
                    for k in ["cliSessionId", "title", "effort", "isArchived", "remoteControlUserEnabled", "lastFocusedAt", "lastActivityAt"] { o[k] = x[k] }
                    self.cache[f.path] = (mod, o)
                }
                guard o["isArchived"] as? Bool != true, let id = o["cliSessionId"] as? String else { continue }
                let titolo = o["title"] as? String ?? ""
                tit[id] = titolo
                if let ef = o["effort"] as? String { imp[id] = ef }
                let visto = (o["lastFocusedAt"] as? Double ?? 0) / 1000
                let attivo = (o["lastActivityAt"] as? Double ?? 0) / 1000
                if visto > focus.0 { focus = (visto, id) }
                // una chat vista spenta resta nascosta finché il file non dice "spento" (poi, se lo riaccendi, ricompare)
                if o["remoteControlUserEnabled"] as? Bool != true, spentiOra[f.path] != nil { DispatchQueue.main.async { self.spenti[f.path] = nil } }
                if o["remoteControlUserEnabled"] as? Bool == true, ora - max(visto, attivo) < 86400, spentiOra[f.path] == nil {
                    rem.append(titolo); fd[titolo] = (f.path, mod)
                }
            }
            DispatchQueue.main.async {
                self.titoli = tit; self.impegno = imp; self.corrente = focus.1; self.remoto = rem.sorted(); self.fileDi = fd; self.inCorso = false
            }
        }
    }

    var impegnoCorrente: String { impegno[corrente] ?? "" }

    /// Le icone a destra del semaforo: fulmine (impegno Extra o Max), foglia (impegno basso), Remote Control con il numero.
    func icone(colore: NSColor) -> [NSImage] {
        var v: [NSImage] = []
        switch impegnoCorrente {
        case "xhigh", "max": v.append(simbolo("bolt.fill", Colori.giallo, 11))
        case "low": v.append(simbolo("leaf.fill", Colori.verde, 11))
        default: break
        }
        if !remoto.isEmpty {
            let ic = simbolo("iphone.radiowaves.left.and.right", colore, 10.5)
            let n = NSAttributedString(string: "\(remoto.count)", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold), .foregroundColor: colore])
            let w = ic.size.width + 2 + ceil(n.size().width)
            v.append(NSImage(size: NSSize(width: w, height: 22), flipped: false) { _ in
                ic.draw(in: NSRect(x: 0, y: (22 - ic.size.height) / 2, width: ic.size.width, height: ic.size.height))
                n.draw(at: NSPoint(x: ic.size.width + 2, y: (22 - n.size().height) / 2))
                return true
            })
        }
        return v
    }

    var chiave: String { impegnoCorrente + "|\(remoto.count)" }
    var riassunto: String { "impegno \(impegnoCorrente.isEmpty ? "?" : impegnoCorrente) · remote control \(remoto.count): \(remoto.joined(separator: ", "))" }

    func aggiungiVoci(_ m: NSMenu, bersaglio: AnyObject? = nil) {
        let nomi = ["low": "basso", "medium": "medio", "high": "alto", "xhigh": "Extra", "max": "Max"]
        if !impegnoCorrente.isEmpty {
            let mi = NSMenuItem(title: "Impegno della chat \"\(titoli[corrente] ?? "")\": " + (nomi[impegnoCorrente] ?? impegnoCorrente), action: nil, keyEquivalent: "")
            mi.isEnabled = false
            switch impegnoCorrente {
            case "xhigh", "max": mi.image = simbolo("bolt.fill", Colori.giallo, 11)
            case "low": mi.image = simbolo("leaf.fill", Colori.verde, 11)
            default: break
            }
            m.addItem(mi)
        }
        if !remoto.isEmpty {
            let t = NSMenuItem(title: "Remote Control acceso (\(remoto.count))", action: nil, keyEquivalent: "")
            t.image = simbolo("iphone.radiowaves.left.and.right", .labelColor, 11); t.isEnabled = false
            m.addItem(t)
            let tutti = NSMenuItem(title: "Interrompi tutti", action: #selector(Semaforo.interrompiRemoteControl(_:)), keyEquivalent: "")
            tutti.attributedTitle = NSAttributedString(string: "    Interrompi tutti i Remote Control", attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: rossoErrore])
            tutti.representedObject = remoto
            tutti.target = bersaglio
            m.addItem(tutti)
            for r in remoto {
                let mi = NSMenuItem(title: r, action: #selector(Semaforo.interrompiRemoteControl(_:)), keyEquivalent: "")
                let t = NSMutableAttributedString(string: "    " + r + "    ", attributes: [.font: NSFont.menuFont(ofSize: 0)])
                t.append(NSAttributedString(string: "Interrompi", attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: rossoErrore]))
                mi.attributedTitle = t
                mi.representedObject = [r]
                mi.target = bersaglio
                mi.toolTip = "Spegne il Remote Control di questa chat"
                m.addItem(mi)
            }
        }
        if !impegnoCorrente.isEmpty || !remoto.isEmpty { m.addItem(.separator()) }
    }
}

/// Tutto insieme: in alto le operazioni, sotto crediti e contesto, poi il semaforo e le icone (impegno, Remote Control).
func iconaCompleta(_ semaforo: NSImage, _ p: PezzoBarra?, consumi: StatoConsumi?, destra: [NSImage], passo: Int, colore: NSColor) -> NSImage {
    let impilato = p != nil && consumi != nil
    let alto = p.map { rigaBarra($0, passo: passo, colore: colore, piccola: impilato) }
    let basso = consumi.map { rigaConsumi($0, colore: colore, inColonna: !impilato, passo: passo) }
    let w = max(alto?.size.width ?? 0, basso?.size.width ?? 0)
    let wDestra = destra.reduce(0) { $0 + 4 + $1.size.width }
    let sx = w > 0 ? ceil(w) + 6 : 0
    let larghezza = sx + semaforo.size.width + wDestra
    return NSImage(size: NSSize(width: larghezza, height: 22), flipped: false) { _ in
        if impilato, let alto, let basso {
            alto.draw(in: NSRect(x: 0, y: 22 - alto.size.height, width: alto.size.width, height: alto.size.height))
            basso.draw(in: NSRect(x: 0, y: 0, width: basso.size.width, height: basso.size.height))
        } else if let sola = alto ?? basso {
            sola.draw(in: NSRect(x: 0, y: (22 - sola.size.height) / 2, width: sola.size.width, height: sola.size.height))
        }
        semaforo.draw(in: NSRect(x: sx, y: 0, width: semaforo.size.width, height: semaforo.size.height))
        var x = sx + semaforo.size.width
        for i in destra {
            x += 4
            i.draw(in: NSRect(x: x, y: (22 - i.size.height) / 2, width: i.size.width, height: i.size.height))
            x += i.size.width
        }
        return true
    }
}

final class RigaLavoro: NSView {
    let titolo = NSTextField(labelWithString: "")
    let barra = NSProgressIndicator()
    let info = NSTextField(labelWithString: "")
    let nota = NSTextField(labelWithString: "")
    var file = ""

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 340, height: 74))
        titolo.font = .boldSystemFont(ofSize: 13)
        info.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular); info.textColor = .secondaryLabelColor
        nota.font = .systemFont(ofSize: 11); nota.textColor = .tertiaryLabelColor
        for t in [titolo, info, nota] { t.lineBreakMode = .byTruncatingTail; addSubview(t) }
        barra.style = .bar; barra.minValue = 0; barra.maxValue = 1; barra.controlSize = .small
        addSubview(barra)
        titolo.frame = NSRect(x: 18, y: 50, width: 308, height: 18)
        barra.frame = NSRect(x: 18, y: 36, width: 308, height: 12)
        info.frame = NSRect(x: 18, y: 19, width: 308, height: 15)
        nota.frame = NSRect(x: 18, y: 3, width: 308, height: 15)
    }
    required init?(coder: NSCoder) { fatalError() }

    func conSegno(_ l: Lavoro, _ testo: String) -> NSAttributedString {
        let t = NSMutableAttributedString()
        if let (s, c) = l.segno {
            t.append(NSAttributedString(string: s + " ", attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .heavy), .foregroundColor: c]))
        }
        t.append(NSAttributedString(string: testo, attributes: [.font: info.font!, .foregroundColor: NSColor.secondaryLabelColor]))
        return t
    }

    var apreClaude = false

    func mostra(_ l: Lavoro) {
        file = l.fileDettagli
        apreClaude = l.perSessione
        titolo.stringValue = l.titolo
        let ora = Date().timeIntervalSince1970
        if l.perSessione {
            if let f = l.progresso.frazione {
                barra.isIndeterminate = false; barra.stopAnimation(nil); barra.doubleValue = f
            } else {
                barra.isIndeterminate = true; barra.startAnimation(nil)
            }
            var s = "chat al lavoro da \(minuti(ora - l.inizio))"
            if let f = l.progresso.frazione, !l.progresso.dettaglio.isEmpty {
                s = l.progresso.dettaglio + " · \(Int((f * 100).rounded()))% in tutto"
                s += l.mancano.map { $0 > 0 ? " · mancano " + stima($0) : " · quasi finito" } ?? " · da \(minuti(ora - l.inizio))"
            }
            info.attributedStringValue = conSegno(l, s)
            nota.stringValue = l.progresso.nota + (l.pctPasso.map { " · questo passo al \($0)%" + (l.passoMisurato ? "" : " (stima)") } ?? "")
            nota.textColor = .tertiaryLabelColor
            return
        }
        if let fine = l.fine {
            barra.isIndeterminate = false; barra.stopAnimation(nil); barra.doubleValue = 1
            var come: String
            switch l.esito {
            case "errore": come = "finita con un errore" + (l.codice.map { " (codice \($0))" } ?? "")
            case "interrotta", "interrotto": come = "interrotta prima della fine"
            default:
                if l.errori > 0 { come = "finita, ma con \(l.errori) \(l.errori == 1 ? "errore" : "errori")" }
                else if l.avvisi > 0 { come = "finita con \(l.avvisi) \(l.avvisi == 1 ? "avvertimento" : "avvertimenti")" }
                else { come = "finita" }
            }
            info.attributedStringValue = conSegno(l, "\(come) · è durata \(minuti(fine - l.inizio)) · \(quando(fine))")
        } else if let f = l.progresso.frazione {
            barra.isIndeterminate = false; barra.stopAnimation(nil); barra.doubleValue = f
            var s = "\(Int((f * 100).rounded()))%"
            if !l.progresso.dettaglio.isEmpty { s += " · " + l.progresso.dettaglio }
            if let m = l.mancano { s += m > 0 ? " · mancano " + stima(m) : " · quasi finito" }
            else { s += " · calcolo il tempo…" }
            info.attributedStringValue = conSegno(l, s)
        } else {
            barra.isIndeterminate = true; barra.startAnimation(nil)
            info.attributedStringValue = conSegno(l, "in corso da \(minuti(ora - l.inizio)) · avanzamento non disponibile")
        }
        if !l.ultimoProblema.isEmpty {
            nota.stringValue = l.ultimoProblema
            nota.textColor = l.errori > 0 ? rossoErrore : aranciaAvviso
        } else {
            nota.stringValue = l.progresso.nota
            nota.textColor = .tertiaryLabelColor
        }
    }

    override func mouseUp(with event: NSEvent) {
        enclosingMenuItem?.menu?.cancelTracking()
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
final class BarraLavori {
    var lavori: [String: Lavoro] = [:]
    var righe: [String: RigaLavoro] = [:]
    var menuAperto = false
    var testoBarra = ""
    let coda = DispatchQueue(label: "semaforo.lavori", qos: .utility)

    func leggiFile() {
        let fm = FileManager.default
        try? fm.createDirectory(at: cartellaLavori, withIntermediateDirectories: true)
        let file = (try? fm.contentsOfDirectory(at: cartellaLavori, includingPropertiesForKeys: nil)) ?? []
        var visti = Set<String>()
        for f in file where f.pathExtension == "json" {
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
                let (testa, codaTesto, mod) = leggiPezzi(f)
                let p = analizza(testa: testa, coda: codaTesto)
                errori += p.errori; avvisi += p.avvisi
                if !p.nota.isEmpty && mod > modNota { notaRecente = p.nota; modNota = mod }
                if p.fonte > migliore.fonte || (p.fonte == migliore.fonte && p.fonte > 0 && mod > modMigliore) {
                    migliore = p; fileMigliore = f; modMigliore = mod
                }
            }
            if migliore.nota.isEmpty || migliore.fonte < 2 { migliore.nota = notaRecente }
            if migliore.fonte == 0 && !log.isEmpty { fileMigliore = log[0] }
            let esito = vivo ? nil : cercaEsito(id: id, transcript: transcript)
            DispatchQueue.main.async {
                l.inControllo = false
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

    func calcolaTempo(_ l: Lavoro) {
        let ora = Date().timeIntervalSince1970
        guard let f = l.progresso.frazione else { l.primoCampione = nil; l.finePrevista = nil; l.ultimaFrazione = nil; return }
        if let prima = l.ultimaFrazione, f < prima - 0.02 { l.primoCampione = nil; l.finePrevista = nil }  // ripartito da capo
        if l.primoCampione == nil { l.primoCampione = (ora, f) }
        if f != l.ultimaFrazione, let p0 = l.primoCampione, f > p0.f, ora - p0.t >= 5 {
            let velocita = (f - p0.f) / (ora - p0.t)
            l.finePrevista = ora + (1 - f) / velocita
        }
        l.ultimaFrazione = f
    }

    var attivi: [Lavoro] { lavori.values.filter { $0.attivo }.sorted { $0.inizio < $1.inizio } }

    // MARK: chat di Claude che stanno lavorando (avanzamento = la lista dei passi sotto il messaggio)
    var chat: [String: Lavoro] = [:]
    var titoliChat: [String: String] = [:]
    var ultimoTitolo: [String: Double] = [:]
    var chatOrdinate: [Lavoro] { chat.values.sorted { $0.inizio < $1.inizio } }

    func aggiornaChat(_ sessioni: [Sessione], titoli: [String: String] = [:]) {
        let ora = Date().timeIntervalSince1970
        var viste = Set<String>()
        for s in sessioni where s.stato == .lavorando {
            let id = "chat-" + s.id
            let inizio = s.inizioTurno > 0 ? s.inizioTurno : s.ts
            let n = s.passi.count
            if n == 0 && ora - inizio < 30 { continue }      // risposte veloci: niente barra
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
                if let ci = corrente {
                    let trascorso = max(0, ora - (s.passi[ci].dal ?? ora))
                    // se il passo sta facendo girare un'operazione che dà l'avanzamento, uso quella
                    let suoi = lavori.values.filter { $0.attivo && $0.sessione == s.id && $0.progresso.frazione != nil }
                    if let op = suoi.max(by: { ($0.progresso.frazione ?? 0) < ($1.progresso.frazione ?? 0) }), let f = op.progresso.frazione {
                        fPasso = f; restoPasso = op.mancano; l.passoMisurato = true
                    } else if let m = media {
                        fPasso = min(0.9, trascorso / m); restoPasso = max(m * 0.1, m - trascorso)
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
        for l in lavori.values where !l.inControllo && ora - l.ultimoControllo >= 3 {
            if l.attivo { controlla(l) }
            else if l.esito == nil, let f = l.fine, ora - f < 120 { cercaEsitoTardi(l) }
        }
        if menuAperto { for (id, r) in righe { if let l = lavori[id] ?? chat[id] { r.mostra(l) } } }
    }

    /// Il pezzo da disegnare a sinistra del semaforo (nil = niente da mostrare).
    func pezzo(passo: Int, tempo: Double = Date().timeIntervalSince1970) -> PezzoBarra? {
        let ora = Date().timeIntervalSince1970
        let attivi = self.attivi + chatOrdinate
        if attivi.isEmpty {
            let finiti = lavori.values.filter { ($0.fine ?? 0) > ora - 60 }
            guard let peggiore = finiti.max(by: { $0.gravita < $1.gravita }), let segno = peggiore.segno else { testoBarra = ""; return nil }
            testoBarra = segno.0
            let aiuto = segno.0 == "✗" ? "Un'operazione in background è finita con un errore"
                      : segno.0 == "!" ? "Operazioni in background finite con un avvertimento" : "Operazioni in background finite"
            return PezzoBarra(frazione: 1, pieno: segno.1, testo: "", segno: segno, chiave: "fine" + segno.0, aiuto: aiuto)
        }
        let frazioni = attivi.compactMap { $0.progresso.frazione }
        let media = frazioni.isEmpty ? nil : frazioni.reduce(0, +) / Double(frazioni.count)
        // il tempo che manca si mostra solo se si conosce per tutte le cose in corso che hanno una percentuale
        let tuttiNoti = attivi.allSatisfy { $0.mancano != nil || $0.progresso.frazione == nil }
        let mancano = tuttiNoti ? attivi.compactMap { $0.mancano }.max() : nil
        var s = attivi.count > 1 ? "\(attivi.count) · " : ""
        var minimoTesto = ""
        var frazioneMostrata = media
        var alfa: CGFloat = 1
        if attivi.count == 1, let c = attivi.first, c.perSessione {
            // ogni 3 secondi: "2/3" e poi "48% · ~3 min" (percentuale di tutto il lavoro)
            if c.breve.isEmpty { s = "da \(minuti(ora - c.inizio))" }
            else {
                var pct = "\(Int(((c.progresso.frazione ?? 0) * 100).rounded()))%"
                if let r = c.mancano { pct += r > 0 ? " · " + stima(r) : " · quasi" }
                let delPasso = c.breve + (c.pctPasso.map { " · \($0)%" } ?? "")
                if (passo / 6) % 2 == 0 || c.progresso.frazione == nil {
                    // il passo in corso: barra e percentuale del passo
                    s = delPasso
                    frazioneMostrata = c.pctPasso.map { Double($0) / 100 } ?? c.progresso.frazione
                } else {
                    // tutto il lavoro: barra e percentuale totali, che sfumano
                    s = pct
                    alfa = CGFloat(0.3 + 0.7 * (0.5 + 0.5 * cos(tempo * 2 * .pi / 1.4)))
                }
                minimoTesto = pct.count > delPasso.count ? pct : delPasso
            }
        } else if let m = media {
            s += "\(Int((m * 100).rounded()))%"
            if let r = mancano { s += r > 0 ? " · " + stima(r) : " · quasi" }
        } else {
            s += "da \(minuti(ora - (attivi.first?.inizio ?? ora)))"
        }
        let segno = attivi.max(by: { $0.gravita < $1.gravita }).flatMap { $0.segno }
        testoBarra = s + (segno.map { " " + $0.0 } ?? "")
        let aiuto = attivi.count == 1 ? (attivi[0].perSessione ? "Chat al lavoro: " : "In background: ") + attivi[0].titolo
                                      : "In corso: " + attivi.map { $0.titolo }.joined(separator: ", ")
        let chiave = testoBarra + (media == nil ? "-\(passo % 16)" : "-\(Int((media ?? 0) * 200))") + "-\(Int(alfa * 20))-\(Int((frazioneMostrata ?? 0) * 200))"
        return PezzoBarra(frazione: frazioneMostrata, pieno: nil, testo: s, segno: segno, chiave: chiave, aiuto: aiuto, alfa: alfa, testoMinimo: minimoTesto)
    }

    /// Aggiunge in cima al menu del semaforo le operazioni in background. Torna false se non ce ne sono.
    @discardableResult
    func aggiungiVoci(_ m: NSMenu, bersaglio: AnyObject) -> Bool {
        righe = [:]
        let ora = Date().timeIntervalSince1970
        let elenco = chatOrdinate + lavori.values.filter { $0.attivo || ($0.fine ?? 0) > ora - 600 }
            .sorted { ($0.attivo ? 0 : 1, -$0.inizio) < ($1.attivo ? 0 : 1, -$1.inizio) }
        guard !elenco.isEmpty else { return false }
        let testa = NSMenuItem(title: "In corso", action: nil, keyEquivalent: ""); testa.isEnabled = false
        m.addItem(testa)
        for l in elenco.prefix(8) {
            let r = RigaLavoro(); r.mostra(l); righe[l.id] = r
            let mi = NSMenuItem(); mi.view = r; m.addItem(mi)
        }
        let aiuto = NSMenuItem(title: "Clicca una chat per aprire Claude, un'operazione per vedere cosa scrive", action: nil, keyEquivalent: "")
        aiuto.isEnabled = false; m.addItem(aiuto)
        if lavori.values.contains(where: { !$0.attivo }) {
            let togli = NSMenuItem(title: "Togli quelle finite", action: #selector(Semaforo.togliFinite), keyEquivalent: "")
            togli.target = bersaglio; m.addItem(togli)
        }
        m.addItem(.separator())
        return true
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
    func scriviRiepilogo(extra: String = "") {
        let ora = Date().timeIntervalSince1970
        var righeTesto = ["barra: " + (testoBarra.isEmpty ? "(nascosta)" : testoBarra)]
        if !extra.isEmpty { righeTesto.append(extra) }
        for l in lavori.values.sorted(by: { $0.inizio < $1.inizio }) where l.attivo || (l.fine ?? 0) > ora - 600 {
            let f = l.progresso.frazione.map { "\(Int(($0 * 100).rounded()))%" } ?? "?"
            let m = l.mancano.map { "mancano " + stima($0) } ?? "-"
            let stato = l.attivo ? "in corso" : "finita (\(l.esito ?? "esito ?")\(l.codice.map { ", codice \($0)" } ?? ""))"
            righeTesto.append("\(l.id) | \(l.titolo) | \(stato) | \(l.segno?.0 ?? "") | \(f) | \(l.progresso.dettaglio) | \(m) | errori \(l.errori) avvisi \(l.avvisi) | \(l.ultimoProblema.isEmpty ? l.progresso.nota : l.ultimoProblema)")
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
    let (_, coda, _) = leggiPezzi(path, coda: 3_000_000)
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
        let attesa: Double = forza ? 0 : (ricaricati ? 60 : (attivo ? 120 : 600))
        guard !inCorso, ora - ultimaRichiesta >= attesa else { return }
        inCorso = true; ultimaRichiesta = ora
        coda.async {
            let (testo, err) = chiediUso()
            DispatchQueue.main.async { self.inCorso = false; self.leggiUso(testo, err) }
        }
    }

    func leggiUso(_ testo: String, _ err: String) {
        guard err.isEmpty else { errore = err; return }
        var trovato = false
        for riga in testo.components(separatedBy: "\n") {
            let r = riga.trimmingCharacters(in: .whitespaces)
            guard let g = cerca(#"^Current (session|week \(all models\)):\s*(\d+)% used(?:\s*·\s*resets\s+(.+?))?\s*(?:\(([^)]+)\))?\s*$"#, r),
                  let usato = Int(g[2]) else { continue }
            let l = Limite(usato: usato, reset: g[3].isEmpty ? nil : dataReset(g[3], fuso: g[4].isEmpty ? nil : g[4]))
            if g[1] == "session" { cinqueOre = l } else { settimana = l }
            trovato = true
        }
        errore = trovato ? "" : "Claude non ha dato i limiti d'uso"
        if trovato { aggiornato = Date() }
    }

    func aggiornaContesto(sid nuovoSid: String, transcript: String, titolo: String) {
        guard !transcript.isEmpty, !contestoInCorso else { return }
        let ora = Date().timeIntervalSince1970
        let mod = ((try? FileManager.default.attributesOfItem(atPath: transcript))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        if nuovoSid == sid && (mod == modTranscript || ora - ultimoContesto < 4) { titoloSessione = titolo; return }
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
                    self.token = r.token; if !r.modello.isEmpty || self.finestra == 0 { self.finestra = w }
                    let ora = Date().timeIntervalSince1970
                    if let u = self.campioni.last, r.token < u.n - 1000 { self.campioni = [] }   // riassunta: si riparte
                    if self.campioni.last?.n != r.token { self.campioni.append((ora, r.token)) }
                    self.campioni.removeAll { ora - $0.t > 1800 }
                }
            }
        }
    }

    var stato: StatoConsumi {
        StatoConsumi(ore5: cinqueOre?.rimasti, sett: settimana?.rimasti, contesto: contesto, reset5: cinqueOre?.reset, resetSett: settimana?.reset,
                     riassuntoTra: riassuntoTra)
    }
    var esauriti: Bool { cinqueOre?.rimasti == 0 || settimana?.rimasti == 0 }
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
    func aggiungiVoci(_ m: NSMenu, bersaglio: AnyObject) {
        let testa = NSMenuItem(title: "Crediti e contesto", action: nil, keyEquivalent: ""); testa.isEnabled = false
        m.addItem(testa)
        func voce(_ titolo: String, _ dettaglio: String, _ rimasti: Int?, _ colore: NSColor) {
            let mi = NSMenuItem(title: titolo, action: nil, keyEquivalent: "")
            let t = NSMutableAttributedString(string: titolo, attributes: [.font: NSFont.menuFont(ofSize: 13)])
            if !dettaglio.isEmpty {
                t.append(NSAttributedString(string: "\n" + dettaglio, attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
            }
            mi.attributedTitle = t
            mi.image = miniBarra(rimasti.map { Double($0) / 100 }, colore: colore, larghezza: 22, altezza: 6)
            m.addItem(mi)
        }
        if let l = cinqueOre { voce("Crediti delle 5 ore: restano \(l.rimasti)%", quandoReset(l.reset), l.rimasti, coloreCrediti(l.rimasti, .labelColor)) }
        if let l = settimana { voce("Crediti della settimana: restano \(l.rimasti)%", quandoReset(l.reset), l.rimasti, coloreCrediti(l.rimasti, verdeSettimana)) }
        if cinqueOre == nil && settimana == nil { voce("Crediti: " + (errore.isEmpty ? "li sto chiedendo a Claude…" : errore), "", nil, .labelColor) }
        if let c = contesto, let t = token {
            voce("Contesto: resta \(c)% prima del riassunto" + (titoloSessione.isEmpty ? "" : " · " + titoloSessione),
                 "usati \(migliaia(t)) token su \(migliaia(finestra)) · al 92% Claude riassume da solo la chat"
                 + (riassuntoTra.map { " · succederà " + ($0 <= 0 ? "ora" : "tra " + tempoRiassunto($0).replacingOccurrences(of: "~", with: "circa ")) } ?? ""), c, coloreContesto(c))
        } else {
            voce("Contesto: nessuna sessione aperta", "", nil, bluContesto)
        }
        let agg = NSMenuItem(title: aggiornato.map { "Crediti aggiornati alle " + orario($0) + " · aggiorna adesso" } ?? "Aggiorna i crediti adesso",
                             action: #selector(Semaforo.aggiornaCreditiOra), keyEquivalent: "")
        agg.target = bersaglio
        m.addItem(agg)
        m.addItem(.separator())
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
if args.count >= 3, args[1] == "--anteprima" {
    // Salva le icone di tutti gli stati come PNG (per controllarle).
    let dir = URL(fileURLWithPath: args[2])
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let casi: [(String, Stato, Int)] = [("rosso", .rosso, 0), ("rosso-spento", .rosso, 1), ("giallo", .giallo, 0),
                                        ("verde", .finito, 0), ("lavoro-1", .lavorando, 1), ("lavoro-2", .lavorando, 2),
                                        ("lavoro-3", .lavorando, 3), ("fermo", .fermo, 0)]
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
    let passoChat = PezzoBarra(frazione: 0.4, pieno: nil, testo: "2/3 · 40%", segno: nil, chiave: "", aiuto: "", testoMinimo: "48% · ~3 min")
    let totaleChat = PezzoBarra(frazione: 0.48, pieno: nil, testo: "48% · ~3 min", segno: nil, chiave: "", aiuto: "", alfa: 0.45, testoMinimo: "48% · ~3 min")
    let casiBarra: [(String, PezzoBarra?, StatoConsumi?, Int, Stato, Bool)] = [
        ("1-cinqueore", nil, normale, 0, .lavorando, true), ("2-settimana", nil, normale, 7, .lavorando, true),
        ("3-passo", passoChat, normale, 0, .lavorando, false), ("4-totale", totaleChat, normale, 7, .lavorando, false),
        ("5-finiti5h", nil, finiti, 0, .crediti, true), ("6-finiti-sett", nil, tuttiFiniti, 7, .crediti, false),
        ("7-finiti-con-barra", passoChat, tuttiFiniti, 0, .crediti, true),
    ]
    for (sfondo, testo, suffisso) in [(NSColor(white: 0.16, alpha: 1), NSColor.white, "scuro"), (NSColor(white: 0.93, alpha: 1), NSColor.black, "chiaro")] {
        for (nome, p, c, ps, st, conIcone) in casiBarra {
            var destra: [NSImage] = []
            if conIcone {
                destra.append(simbolo("bolt.fill", Colori.giallo, 11))
                let d = DesktopClaude(); d.remoto = ["a", "b", "c"]
                destra += d.icone(colore: testo)
            }
            let piccola = iconaCompleta(icona(per: st, passo: 1, alfa: 0.6), p, consumi: c, destra: destra, passo: ps, colore: testo)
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
    print("frazione:", p.frazione.map { String(format: "%.3f", $0) } ?? "nessuna", "| dettaglio:", p.dettaglio, "| nota:", p.nota, "| fonte:", p.fonte)
    exit(0)
}

let app = NSApplication.shared
let delegato = Semaforo()
app.delegate = delegato
app.setActivationPolicy(.accessory)
app.run()
