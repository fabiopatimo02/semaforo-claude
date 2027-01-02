<div align="center">

<img src="immagini/copertina.png" alt="Semaforo di Claude" width="100%">

# 🚦 Semaforo di Claude

**Lo stato di Claude Code nella barra dei menu del Mac: un colpo d'occhio e sai se Claude lavora, ti aspetta o ha finito.**

![Versione](https://img.shields.io/badge/versione-4.6-0D8C9E)
![macOS](https://img.shields.io/badge/macOS-13%2B-000000?logo=apple&logoColor=white)
![Swift](https://img.shields.io/badge/Swift-AppKit-F05138?logo=swift&logoColor=white)
![Claude Code](https://img.shields.io/badge/Claude%20Code-hooks-D97757)
![Dipendenze](https://img.shields.io/badge/dipendenze-nessuna-2ea44f)
![Lingua](https://img.shields.io/badge/lingua-italiano-009246)

[Cosa fa](#-cosa-fa) · [Installazione](#-installazione) · [Come si legge](#-come-si-legge) · [Come funziona](#%EF%B8%8F-come-funziona) · [I prompt usati](#-i-prompt-che-lhanno-creato)

</div>

---

## ✨ Cosa fa

| | |
|---|---|
| 🚦 **Semaforo** | Rosso, giallo, verde, bianco e blu: Claude ha bisogno del Mac, di un permesso, ha finito, sta lavorando, o ha finito ma un comando va avanti da solo. Con suoni diversi per ogni stato. |
| ⏸️ **Pausa / Riprendi** | Dal menu metti in pausa una chat: Claude finisce l'azione in corso, poi aspetta. Vale per i comandi, lo schermo e il mouse. Le operazioni in background si congelano e ripartono dallo stesso punto. Funziona anche scrivendo **pausa** in chat. |
| 📊 **Barra delle operazioni** | Percentuale, tempo che manca, ora di fine e passo in corso dei comandi lunghi e delle chat al lavoro. Nelle copie anche la velocità. Diventa **gialla** se l'operazione rallenta, e il menu dice il motivo più probabile: disco, internet, calore, memoria, un altro programma. |
| 🔋 **Crediti e contesto** | Gettone e fumetto che si svuotano: crediti delle 5 ore e della settimana, contesto della chat. A zero mostrano quando tornano; nel menu la previsione di quando finiscono. |
| 🔖 **Salvataggio del punto** | Quando resta circa il 12% del contesto, un avviso ti informa e Claude salva da solo il punto della chat in `~/.claude/punti`; dopo la compattazione lo rilegge. Con **Compatta ora** basta un clic: il semaforo preme "Comprimi sessione" nell'app Claude, aspettando che finisca se sta lavorando (anche se nel frattempo il semaforo si riavvia). Ogni tentativo resta scritto in `~/.claude/semaforo/compatta.log`. |
| 🧩 **Skill** | Un pezzo di puzzle compare mentre Claude usa una skill, con un triangolino se non si è aperta. Nel menu l'elenco delle tue skill: un clic apre una nuova chat col comando già scritto. C'è anche **Crea una skill…** |
| 📂 **File in arrivo e in partenza** | Un'icona arancione mentre Claude salva un file sul Mac o scarica qualcosa da Internet, una verde mentre Claude ti manda un file che gli hai chiesto in chat, con percentuale o peso. Ci sono solo mentre succede; alla fine uno squillo. |
| 🔎 **Cosa sta usando** | Una lente quando Claude cerca nel Mac o nei dischi esterni, un globo quando cerca su Internet, una catena quando usa un servizio come Google Drive. Nel menu leggi cosa cerca e dove. |
| 🔔 **Notifica a lavoro finito** | "Ho finito" con il nome della chat, i passi e il tempo impiegato: un clic apre la chat. Si spegne dal menu. |
| ⚡ **Impegno** | Fulmine se la chat usa l'impegno Extra, foglia se usa quello basso. Si cambia dal menu, che ti **consiglia** il livello adatto alla richiesta. Se vuoi, passa **da solo** tra Medio e Alto. |
| 💽 **Dischi esterni** | Una freccia che lampeggia mentre Claude scrive su un disco esterno, poi il segno di com'è andata. |
| 🗑️ **Pulizia** | Un cestino arancione quando i file temporanei delle chat ferme da 2 giorni pesano almeno 1 GB, e una finestra per toglierli: per chat, file per file o tutti insieme. Finisce tutto nel Cestino e si può rimettere a posto. |
| 📱 **Remote Control** | Quante chat hanno il Remote Control acceso, con i tasti per accenderlo o spegnerlo nelle chat che spunti. |
| 👁️ **Guardia** | Si accende da sola sulle operazioni oltre 10 minuti e ti avvisa se si fermano, rallentano molto o danno errore. Dall'avviso puoi premere **Ferma e fai riprendere**: il comando si chiude e Claude riparte da dove era arrivato. |
| 🔌 **Protezioni** | Tiene sveglio il Mac mentre c'è del lavoro (col caricatore), avvisa se la batteria non basta, se cade Internet o se un disco si sta riempiendo, elenca i dischi da non staccare. |
| 🕘 **Storico** | Le ultime 10 operazioni oltre il minuto (o finite male) con esito e durata, e al tuo ritorno una riga "Mentre non c'eri: 2 finite, 1 errore". "Apri lo storico…" mostra le ultime 500, con filtri e dettagli. Con un clic si apre una finestra con orario, spiegazione e soluzione di ogni errore, e i tasti per aprire la chat giusta o copiare un messaggio per riprovare. |
| 💽 **Dischi** | Avvisa se un disco esterno usato da Claude dà errori, si scollega o si blocca. Nel menu spazio libero e problemi di ogni disco nel tempo. Guarda i contatori del Mac, senza leggere i dischi. |
| 🔇 **Silenzio automatico** | Se lo attivi, niente suoni mentre un'app usa il microfono (macOS 14.2+). |
| 🪶 **Leggero** | Circa 2-3 mW su un MacBook Pro M4 Pro: a schermo spento, a batteria e a riposo rallenta da solo. |
| 🔁 **Sempre acceso** | Si riapre da solo all'accensione del Mac; c'è anche un'app per riavviarlo a mano. |

> [!NOTE]
> Funziona con **Claude Code** (app desktop o terminale) su **macOS**. Non consuma crediti: i dati arrivano dai segnali (hook) di Claude Code e dai file che Claude già scrive sul Mac.

---

## 🚦 Come si legge

### Il semaforo

<img src="immagini/stati.png" alt="Gli stati del semaforo" width="100%">

| Luce | Significato | Suono |
|---|---|---|
| 🔴 Rosso lampeggiante | Serve il **controllo del Mac** | Submarine |
| 🟡 Giallo lampeggiante | Aspetta un **permesso** o una **risposta** | Ping |
| 🔴 Rosso **fisso** | Si è fermato per un **errore**, per esempio la connessione caduta: il lavoro è rimasto a metà. Si spegne quando apri la chat o quando Claude riparte | Basso |
| 🟡 Giallo **fisso** | Si è fermato perché i **crediti sono finiti** | Basso |
| 🟢 Verde fisso | **Ha finito**, tocca a te | Glass |
| ⚪ Bianco che scorre | **Sta lavorando** | — |
| 🔵 Blu fisso | **Ha finito**, ma un comando in background va avanti | — |
| ⚪⚪⚪ Tre bianche che lampeggiano insieme | **In pausa da te**: si riparte con **Riprendi** o scrivendo in chat | — |
| Nessun semaforo | **È fermo** e hai già visto tutto: restano solo crediti e contesto | — |

Ogni luce accesa si vede anche mentre usi un'altra app. Il verde resta finché sei su Claude e sparisce quando ne esci, dopo che hai guardato la chat; se non l'hai guardata, ti aspetta.

<img src="immagini/lavoro.gif" alt="Il bianco che scorre" height="90">

**Notifiche**: un suono (Glass) quando qualcosa è finito bene, uno (Bottle) quando il punto della chat è salvato e un altro (Sosumi) per errori e avvisi. Il consiglio sull'impegno non suona.

### Lo stop a fine sessione

- **Metti in stop il Mac a fine sessione**, nel menu, vale per la sessione in corso e per una volta sola: poi si spegne da solo.
- Se ci sono altre chat al lavoro, operazioni in background, export o copie, aspetta che finiscano. Se Claude ti sta aspettando, il Mac resta acceso.
- Un minuto prima compare un avviso con il tasto **Annulla lo stop**.
- Con i [Riquadri](https://github.com/fabiopatimo02/riquadri) una luna ricorda che è acceso.

### La pausa

<img src="immagini/pausa.gif" alt="Le tre luci bianche che lampeggiano insieme" height="90">

- **Metti in pausa** e **Riprendi** sono nel menu del semaforo. L'azione già iniziata finisce; per fermare subito il mouse c'è Stop in Claude.
- Se scrivi **pausa** in chat, Claude risponde in una riga e resta in pausa fino al tuo messaggio successivo.
- **Copie, trasferimenti ed export di Final Cut** continuano, perché a metà si rovinerebbero: nel menu li vedi con "Questa continua".
- La pausa finisce anche con Stop, scrivendo in chat o chiudendo Claude o il semaforo: niente resta bloccato.
- Se la chat che guardi lavora, il semaforo resta bianco anche con un'altra chat in pausa: quella la trovi nel menu.

### L'impegno consigliato

<img src="immagini/impegno.png" alt="Le icone delle notifiche: Basso, Medio, Alto, Extra, Ultracode" height="64">

- Se per la tua richiesta conviene un altro livello, arriva una notifica silenziosa e il menu dice, per esempio, "Impegno: Medio · consigliato Alto", con il motivo.
- **È una stima**, fatta sul Mac con regole semplici sul testo (in italiano) e senza consumare crediti. Con messaggi corti o poco chiari non consiglia niente.
- **Automatico tra Medio e Alto**: è spento finché non lo accendi dal menu Impegno. Alza ad Alto le richieste impegnative e torna a Medio solo se l'aveva alzato lui. Lo fa chiedendo a Claude di usare il suo comando per l'impegno, quindi secondo i tuoi permessi Claude può chiederti conferma. Funziona nell'app Claude.
- Se in una chat cambi livello tu, lì l'automatico si ferma. Basso, Extra e Max li scegli sempre tu.
- La notifica si spegne dalle Impostazioni.
- **Ultracode** permette a Claude di dividere i lavori grossi tra tanti aiutanti e consuma molti più crediti. Il semaforo non lo consiglia e non lo accende mai: ti avvisa con una notifica quando si accende in una chat.

### La pulizia

<img src="immagini/pulizia.png" alt="La finestra della pulizia, su sfondo scuro e chiaro" width="100%">

**Pulisci i dati temporanei** nel menu apre una finestra con le chat che occupano spazio, dalla più pesante.

- **Riquadro arancione**: si può pulire. **Grigio**: la chat sta lavorando e non si tocca.
- **Tocca una chat** per vedere i file più pesanti: spunti quelli che non servono e premi **Elimina selezionati**.
- **Pulisci tutto** toglie solo quello che è fermo da almeno 2 giorni. Le chat recenti si puliscono una per una.
- **Rimetti a posto** riporta l'ultima pulizia dov'era, finché è nel Cestino (fino a 10 pulizie indietro). Non sovrascrive mai niente.
- Ogni tasto che elimina chiede conferma. I file vanno nel **Cestino**, mai cancellati, e solo se nessun programma e nessuna libreria di Final Cut li sta usando. Conta le librerie sul Mac e sui dischi collegati: per questo macOS può chiederti il permesso di leggere i dischi esterni.
- Tocca solo le cartelle temporanee delle chat di Claude (`/private/tmp/claude-…`).

Nel menu il cestino è bianco se non c'è niente di fermo da togliere, arancione con i GB se c'è. Nella barra compare da 1 GB in su. Il controllo è ogni 6 ore, a bassa priorità.

### Le barre accanto al semaforo

Lo spazio nella barra dei menu è poco: il semaforo mostra solo quello che serve e si dispone da solo.

<img src="immagini/adatta.png" alt="Come si dispone la barra: da Claude fermo a cinque icone insieme" width="100%">

**Riga in alto: operazioni in corso**
- Comandi lunghi in background: `45% · ~3 min`. Una **✗** rossa compare solo se un'operazione è fallita e Claude è fermo: resta finché non guardi la chat. Avvertimenti e lavori finiti bene si leggono nel menu.
- **Barra gialla**: l'operazione va a meno di metà del suo ritmo da circa 2 minuti, o si è bloccata. Servono circa 5 minuti per imparare il ritmo.
- Chat al lavoro: si alternano ogni 3 s `2/3 · 40%` (il passo in corso, in **grigio**) e `48% · ~3 min` (tutto il lavoro, in **bianco**). Vale anche per le copie: grigio il file, bianco il totale.

**Crediti e contesto**

| Icona | Cosa indica |
|---|---|
| ⚪ Gettone bianco | Crediti delle **5 ore**: l'anello perde colore man mano che li usi |
| 🟢 Gettone verde | Crediti della **settimana** (si alterna con il bianco) |
| 🔵 Fumetto blu | **Contesto** della chat che stai guardando, fino al riassunto automatico: il colore scende |
| 🔴 Rosso / 🟡 Giallo | Crediti / contesto in esaurimento |

A zero compare il tempo che manca: `ven`, `18:00`, `59 min`, `39 sec`.

### Le icone a destra

<img src="immagini/icone.png" alt="Tutte le icone, una per una, con il loro significato" width="100%">

<details>
<summary><b>I dettagli, icona per icona</b></summary>

| Icona | Significato |
|---|---|
| ⚡ | La chat che guardi usa l'impegno **Extra** (o Max) |
| 🔥 | La chat che guardi usa l'impegno **Alto** |
| 🍃 | La chat che guardi usa l'impegno **basso** |
| ⚛️ Atomo viola | La chat che guardi ha **Ultracode** acceso |
| 📱 `3` | Chat con il **Remote Control** acceso; nel menu i tasti **Attiva** e **Interrompi**. Quando attivi, la conferma la dai tu in Claude |
| 👁️ | La chat che guardi ha una **guardia** attiva |
| 🟧 Foglio con freccia giù | Claude sta **salvando un file sul Mac**: l'app, Cowork o un comando che scarica (curl, wget, yt-dlp, aria2c, rclone, gdown). Vale anche per le operazioni in background che si chiamano "Scarico…" o "Download…", con qualunque programma |
| 🧩 Puzzle lilla | Claude sta usando una **skill**; col triangolino arancione la skill non si è aperta |
| 🗑️ Cestino arancione | Ci sono **file temporanei** da pulire |
| 🔍 Lente | Claude **cerca nel Mac** o in un disco esterno |
| 🌐 Globo celeste | Claude **cerca su Internet** |
| `>_` verde acqua, col trattino che lampeggia | Claude **agisce sul Mac** senza usare il mouse: apre, chiude o installa app, cambia impostazioni, sposta o elimina file. I suoi file temporanei non contano, e quello che succede dentro uno script può sfuggirgli |
| 🔗 Catena fucsia | Claude usa un **servizio esterno** (Google Drive, Claude Docs…), non gli strumenti interni dell'app |
| 🟩 Foglio con freccia su | Claude ti sta **mandando un file che hai chiesto in chat**, per esempio l'anteprima di un video |
| 🖼️ Foto | Claude sta **guardando** una foto, un video, una grafica, un PDF o lo schermo |
| 💓 Battito | Claude sta **monitorando qualcosa**: batteria, prestazioni, memoria o dischi. Nel menu c'è scritto che cosa |
| 〰️ Onda | Claude sta **lavorando sull'audio**: trascrive, sincronizza, cerca i battiti. Non lo ascolta: lo trasforma in testo o in numeri |
| ↺ Freccia circolare blu | Claude sta cercando nelle **sessioni precedenti** |
| ✨ Due stelline rosa | Claude sta **creando qualcosa da vedere**: un video, un upscale, una grafica |
| 💽 Disco con freccia arancione che lampeggia | Claude sta **trasferendo file** su un disco esterno, o ci scrive una sua operazione in background: non staccarlo |
| 💽 Disco con ✓ verde, ✗ grigia o ! rosso | Com'è andata: **finita** (si vede per qualche secondo), **annullata** o **errore** (restano finché non espelli il disco) |

</details>

**Lente, globo, catena, foto, onda e terminale** restano 4 secondi dopo l'ultimo uso, perché spesso durano meno di un secondo. Un comando lungo accende la lente solo se comincia con la ricerca. Insieme alla guardia, al mouse e al disco si mettono a coppie su due righe.

**File in arrivo e in partenza.** Accanto c'è la percentuale quando si sa quanto pesa il file intero, altrimenti quanto è già arrivato (`1,5 GB`). In invio di solito vedi il peso e poi `100%`, perché Claude non comunica i valori intermedi. Se ci sono tutti e due si mettono su due righe. Alla fine suona *Hero*. Le immagini che Claude guarda mentre lavora e i file che manda di sua iniziativa non contano.

**Disco esterno.** Compare per i trasferimenti (cp, rsync, mv, download, copie fatte da uno script o dal Finder usato da Claude) e per le operazioni in background di Claude che creano file, da 50 MB in su e sopra 3 MB/s. Non compare per le copie che fai tu, per gli export di Final Cut e per i programmi che scrivono in sottofondo. "Finita" vuol dire che Claude non scrive da almeno 6 secondi: prima di staccare il disco, espellilo sempre. Il semaforo legge solo i contatori di macOS e i file aperti dai programmi, senza toccare il disco, quindi "annullata" è una deduzione: lo spazio libero torna su perché il file incompleto è stato tolto. Il punto esclamativo compare per un errore di scrittura o se il disco si scollega mentre ci si scrive.

> [!TIP]
> Se non ricordi cosa vuol dire un simbolo, apri **Guida ai simboli…** dal menu del semaforo.

### Sessioni e ricerca

Dal menu, "Sessioni e ricerca…" apre l'elenco delle sessioni recenti: inizio e ultima attività, messaggi, tempo in cui Claude ha lavorato, token e peso. Scrivendo nel campo diventa la ricerca: trova le parole (non il senso), ignora accenti e maiuscole, e "Leggi qui" mostra i messaggi vicini. "Chiedi a Claude" apre una chat nuova con la domanda già scritta.

**Sessioni cloud:** il semaforo non può leggerle, quindi elenco e campo di ricerca riguardano solo il Mac. "Chiedi a Claude" chiede di cercare anche lì: per vedere l'elenco cloud, in quella chat va acceso il Remote Control. "Claude sul web" apre le sessioni cloud nel browser.

![Finestra delle sessioni](immagini/sessioni.png)

**Lista o calendario:** la finestra si apre con la lista; il pulsante accanto al campo passa al calendario. Ogni giorno mostra quante sessioni ci sono, e con un clic le vedi sotto. Una sessione compare in tutti i giorni in cui ci avete scritto, non solo nell'ultimo.

![Calendario delle sessioni](immagini/calendario.png)

- **Cartelle:** servono a ordinare le sessioni e valgono solo nel semaforo, in Claude non si vedono.
- **Totale:** in alto, la somma di messaggi, tempo, token e peso di tutte le sessioni, o della cartella scelta.
- **Token:** quelli nuovi. Quelli riletti dalla memoria si vedono passando il mouse sul numero.
- **Tutto resta sul Mac:** il testo delle chat sta in un indice leggibile solo dal tuo utente (`~/.claude/semaforo/ricerca`), aggiornato solo quando apri la finestra. Conserva anche il testo delle chat che Claude ha già cancellato: per toglierlo, "Svuota l'indice…" nel menu delle cartelle. La prima volta può volerci qualche secondo.

### Storico delle operazioni

Dal menu, Storico → "Apri lo storico…" (o dal riquadro Storico dei [Riquadri](https://github.com/fabiopatimo02/riquadri)).

![Finestra dello storico](immagini/storico.png)

- **Filtri:** stato, data, ora, durata e sessione, anche insieme. Si può scegliere un giorno preciso o un orario, per esempio dalle 22 alle 6, e cercare per parole.
- **Elenco:** stato, operazione, sessione, giorno, inizio, fine e durata. Un clic sul titolo di una colonna riordina.
- **Dettagli:** sotto l'elenco, con spiegazione e soluzione se qualcosa è andato male. "Apri la chat" porta alla sessione, "Copia i dettagli" li mette negli appunti.
- **Cosa conserva:** le ultime 500 operazioni durate più di un minuto, o finite male. I dati nell'immagine sono d'esempio.

### La notifica a lavoro finito

<img src="immagini/notifica.png" alt="La notifica di fine lavoro, su sfondo scuro e chiaro" width="100%">

Cliccando il semaforo si apre un menu (resta aperto finché non lo clicchi di nuovo) con le operazioni in corso, i dischi da non staccare e i sottomenu Crediti, Impegno, Remote Control, Guardia, Dischi, Skill, Storico e Impostazioni.

---

## 📦 Installazione

**Serve:** macOS 13 o più recente, [Claude Code](https://claude.com/claude-code) e gli strumenti per sviluppatori di Apple.

```bash
xcode-select --install          # solo la prima volta, se non li hai
git clone https://github.com/fabiopatimo02/semaforo-claude.git
cd semaforo-claude
./installa.sh
```

L'installazione:
1. copia i sorgenti in `~/.claude/semaforo` e li compila;
2. crea in `~/Applications` le app **Semaforo Claude**, **Semaforo Interruttore** e **Avvia barre di Claude**;
3. aggiunge i segnali (hook) in `~/.claude/settings.json`, dopo averne fatto una copia di sicurezza;
4. accende il semaforo.

> [!TIP]
> Al primo avvio consenti le **notifiche**, così gli avvisi arrivano con le loro icone.
> Per cambiare l'impegno, usare i tasti del Remote Control e **Compatta ora**: *Impostazioni di Sistema → Privacy e sicurezza → Accessibilità →* accendi **Semaforo Interruttore**.

**Riavviarlo:** doppio clic su **Avvia barre di Claude**.
**Toglierlo:** `./disinstalla.sh` (rimette le impostazioni com'erano e sposta tutto nel Cestino).

---

## ⚙️ Come funziona

```mermaid
flowchart LR
    A[Claude Code] -- hook a ogni evento --> B[semaforo-hook]
    B -- scrive --> C[(~/.claude/semaforo/sessioni<br>e lavori)]
    C --> D[Semaforo Claude<br>barra dei menu]
    E[claude -p /usage] -- crediti --> D
    F[file della chat] -- contesto e passi --> D
    G[file dell'app Claude] -- impegno e Remote Control --> D
    D -- Interrompi --> H[Semaforo Interruttore] -- Accessibilità --> I[App Claude]
```

| File | Cosa fa |
|---|---|
| [`sorgenti/hook.swift`](sorgenti/hook.swift) | Riceve i segnali di Claude Code (permessi, fine lavoro, errori, piano dei passi, comandi in background) e salva lo stato di ogni chat. |
| [`sorgenti/app.swift`](sorgenti/app.swift) | L'app nella barra dei menu: disegna semaforo, barre e icone, suona, costruisce il menu. |
| [`sorgenti/interruttore/main.swift`](sorgenti/interruttore/main.swift) | Piccola app che preme i comandi dentro Claude (Remote Control e impegno). È separata perché il permesso Accessibilità resti valido anche quando il semaforo viene aggiornato. |
| [`sorgenti/build.sh`](sorgenti/build.sh) | Compila il ricevitore e l'app, crea l'icona e la firma. |
| [`sorgenti/avvia.applescript`](sorgenti/avvia.applescript) | L'app *Avvia barre di Claude*. |

**Avanzamento dei tuoi comandi.** Il semaforo capisce da solo ffmpeg, le percentuali e i conteggi tipo `[3/12]`. Per essere precisi, fai stampare righe così:

```bash
echo "AVANZAMENTO $i/$n clip · $nome"      # oppure: AVANZAMENTO 45%
```

---

## 🆕 Novità

| Versione | Data | Cosa è arrivato |
|---|---|---|
| **4.6** | 02/01/2027 | **Totale e calendario nelle sessioni**: in alto la somma di messaggi, tempo, token e peso di tutte le sessioni o della cartella scelta, e un calendario per trovare la sessione dal giorno. La finestra si apre sempre con la lista |
| **4.5** | 02/01/2027 | **Icona del download anche per le operazioni in background**: compare con la percentuale se l'operazione, o quello che sta scrivendo, comincia con "Scarico" o "Download", con qualunque programma e in qualunque cartella. Nel menu sta accanto al nome |
| **4.4** | 01/01/2027 | **Stop a fine sessione**: dal menu, il Mac va in stop da solo quando Claude ha finito. Vale una volta sola e aspetta gli altri lavori. I Riquadri ricevono i dati di tutte le sessioni attive. Nel menu le stelline sono grandi come le altre icone. **Icona di monitoraggio**, un battito: compare quando Claude tiene d'occhio batteria, prestazioni, memoria o dischi, e il menu dice che cosa |
| **4.3.1** | 29/12/2026 | "Punto salvato" ha un suono tutto suo (Bottle): prima era lo stesso di "ho finito" |
| **4.3** | 29/12/2026 | **Finestra dello storico** con filtri per stato, data, ora, durata e sessione, e tutti i dettagli di ogni operazione: ne conserva 500 invece di 50. Prepara i dati per i [Riquadri](https://github.com/fabiopatimo02/riquadri), i widget dal vivo sulla scrivania: lo fa solo mentre li guardi. "Agisce sul Mac" dice quale app o file apre |
| **4.2.3** | 29/12/2026 | Nella finestra delle **sessioni** spuntare, riordinare ed eliminare è immediato: prima ogni clic bloccava la finestra per circa mezzo secondo. L'app pesa un terzo in meno. Nel menu l'icona "agisce sul Mac" è grande come le altre |
| **4.2.2** | 29/12/2026 | **Rosso fisso** quando Claude si ferma per un errore: prima il semaforo si spegneva. **Giallo fisso** quando finiscono i crediti, al posto di quello che sfumava: consuma molto meno. La regola ora è semplice: se lampeggia, il rosso o il giallo aspetta te; se è fisso, Claude si è fermato |
| **4.2.1** | 28/12/2026 | **Guida ai simboli**: al posto del sottomenu lunghissimo dei colori c'è una finestra che spiega ogni luce, icona e suono con frasi semplici |
| **4.2** | 28/12/2026 | **Icona della foto** (Claude guarda foto, video, grafiche o lo schermo) e **onda** (lavora sull'audio). Il disco compare solo per trasferimenti di file e operazioni in background importanti, e la spunta verde dura poco. Pagina con le icone spiegate una per una |
| **4.1.1** | 28/12/2026 | L'icona del disco compare solo quando a scrivere è Claude, non per le copie che fai tu. Nel segno del terminale lampeggia di nuovo il trattino, come un cursore |
| **4.1** | 27/12/2026 | **Claude cloud**: "Chiedi a Claude" cerca anche nelle sessioni cloud e il tasto "Claude sul web" le apre nel browser. Icona dei contenuti visivi con due stelline |
| **4.0** | 27/12/2026 | **Finestra "Sessioni e ricerca"**: le sessioni recenti con data, messaggi, tempo d'azione, token e peso, la ricerca di una cosa fatta in un'altra chat, e le cartelle per ordinarle. **Freccia circolare** quando Claude cerca nelle sessioni precedenti, **stelline** quando crea video, upscale o grafiche. Corretto il numero accanto al telefono. **Lampeggiano solo** il permesso, il mouse e il disco da non staccare: le altre icone stanno ferme. Controllo dei messaggi dal telefono circa 15 volte più veloce. **Finestra della pulizia** con le chat, i singoli file da spuntare, "Pulisci tutto" e "Rimetti a posto". **Disco esterno**: freccia che lampeggia mentre ci si scrive, poi spunta, ✗ o punto esclamativo. **Segno del terminale** quando Claude agisce sul Mac. "Pulisci tutto" e il cestino contano solo le chat ferme da 2 giorni. Più spazio attorno alle icone secondarie, il menu si chiude quando una voce apre una finestra, consumi più bassi. **Impegno consigliato** in base alla richiesta, con notifica e motivo, e **cambio automatico tra Medio e Alto** (da accendere). **Cestino** quando ci sono file temporanei da pulire, con la voce nel menu. Il cambio di impegno dal menu riprova da solo se il pannello di Claude si apre in ritardo. **Fiamma** per l'impegno Alto e **atomo** per Ultracode. Suoni diversi per lavori finiti e avvisi. Nella barra di avanzamento il totale è bianco e il passo in corso grigio. Menu aperto più leggero e fumetto del contesto che resta giallo fino a zero. Con un file in partenza e uno in arrivo insieme, quello in partenza sta sopra |
| **3.1** | 26/12/2026 | **Pausa / Riprendi**: dal menu, o scrivendo "pausa" in chat, Claude aspetta senza annullare niente e le operazioni in background si congelano. Le tre luci bianche lampeggiano insieme. Le operazioni interrotte spariscono dal menu quando la loro chat torna a lavorare. Nello storico restano con una freccia grigia e la scritta "Interrotta e poi ripresa". Gli errori veri restano con la ✗ |
| **3.0** | 25/12/2026 | Icone per i file che Claude salva sul Mac e per quelli che gli chiedi in chat, con percentuale o peso e uno squillo alla fine. Notifica "Ho finito" a lavoro concluso. Tolto il "quasi" dalla barra di avanzamento. Icona ed elenco delle skill. Lente, globo e catena quando Claude cerca nel Mac, su Internet o usa un servizio esterno. Barra gialla con il motivo quando un'operazione rallenta. **Compatta ora** con un clic. Nella barra resta solo la ✗ delle operazioni fallite. Il semaforo spento non esiste più: quando Claude è fermo restano solo crediti e contesto (sempre, anche se li hai tolti dalla barra). Il verde sparisce da solo uscendo da Claude dopo aver guardato la chat, quindi la voce "Spegni il verde" non c'è più |
| **2.4.2** | 24/12/2026 | Mentre Final Cut esporta con [Export Final Cut](https://github.com/fabiopatimo02/export-final-cut) aperta, l'avanzamento di quell'export non compare più due volte: resta solo la luce blu |
| **2.4.1** | 24/12/2026 | Corretto un errore che poteva chiudere il semaforo quando si collega un disco |
| **2.4** | 24/12/2026 | Contesto quasi finito: avviso, salvataggio automatico del punto e tasto **Compatta ora** |
| **2.3.1** | 23/12/2026 | Quando lo spazio accanto alla tacca sta per finire toglie da solo il tempo che manca, d'accordo con [Export Final Cut](https://github.com/fabiopatimo02/export-final-cut); all'avvio riapre anche [Risorse Mac](https://github.com/fabiopatimo02/risorse-mac) |
| **2.3** | 23/12/2026 | Tutti i testi della barra in carattere condensato: occupa meno spazio |
| **2.2.3** | 22/12/2026 | Gli export di Final Cut non compaiono più nella barra del semaforo quando è aperta [Export Final Cut](https://github.com/fabiopatimo02/export-final-cut), che li mostra già; gli altri export restano |
| **2.2.2** | 22/12/2026 | La freccia arancione del mouse lampeggia quando Claude usa un'app in sottofondo, con un disegno più leggero per il Mac |
| **2.2.1** | 22/12/2026 | Il menu resta aperto mentre lo usi e si chiude solo ricliccando il semaforo; il tasto Attiva del Remote Control aspetta la tua conferma in Claude; scritte dei sottomenu più leggibili |
| **2.2** | 22/12/2026 | Finestra dello storico più leggibile, pulsanti a icona, icona Dischi sempre grigia, freccia del mouse visibile per 90 secondi |
| **2.1.1** | 20/12/2026 | Guardia automatica, avviso se un'operazione rallenta, "Ferma e fai riprendere", avvisi con la loro icona, onde del telefono |
| **2.1** | 20/12/2026 | Finestra con spiegazione e soluzione degli errori, salute dei dischi, "Riprova" |
| **2.0** | 19/12/2026 | Crediti a livelli, guardia, impegno, avvisi, storico, Mac sveglio, consumi ridotti |
| **1.0** | 16/12/2026 | Il semaforo con le barre delle operazioni |

---

## 💬 I prompt che l'hanno creato

Il progetto è nato chiedendo le cose a Claude, una alla volta. Questi sono i messaggi usati per la prima versione, in ordine:

<details>
<summary><b>Mostra i 15 prompt</b></summary>

1. claude è possibile creare una icona nella status bar di mac os per te per capire quando hai finito, quando hai bisogno dell'autorizzazione di quando hai bisogno del controllo del mac e di quando sei "fermo"? tipo come se fosse un semaforo
2. attiva il suono e fallo funzionare quando sono nella scheda di claude corrente in funzione
3. e riesci a farmi una cosa simile ma a status bar? tipo quando c'è una o più operazioni in corso in background e non riesco a vedere la percentuale o l'avanzamento il tempo stimato?
4. quando c'è scritto "meno di x min" per salvare spazio usa il ">"
5. al posto di "fatto" usa una spunta verde
6. mi correggo, forza l'icona appena creata a stare accanto al semaforo
7. se c'è un errore o un avvertimento usa la x e il punto esclamativo, un avvertimento durante il processo
8. sotto la status bar crea una minuscola status bar che indica quanti crediti rimangono e quanto contesto rimane per la sessione corrente
9. per le scritte "crediti" e "contesto" puoi anche toglierle perchè occupano spazio, mi bastano i colori (bianco per i crediti, che diventa rosso per i crediti in esaurimento e il blu per il contesto, che diventa giallo quando si sta per esaurire)
10. mostra nella status bar anche le chat di Claude che stanno lavorando, non solo le operazioni in background
11. quando dice passo 2/3 puoi alternare con la percentuale di tutto il processo oppure per ogni passo visualizzare la percentuale di avanzamento del singolo passo?
12. evita di scrivere passo, usa solo x/x, così puoi estendere di più l'icona dell'avanzamento
13. creane un'altra che indichi quella settimanale e colorala in verde e alternala a turni di 3/4 secondi solo con la status bar dei crediti, non quella del contesto […] quando uno o più parametri dei 3 si esaurisce allo 0%, rimuovi la barra di avanzamento e inserisci la propria icona […] accanto al semaforo usa l'icona di un fulmine per indicare se sto usando l'impegno Extra e l'icona di una foglia se sto usando l'impegno basso. Poi aggiungi una icona accanto solo se il remote control è attivo […] Usa la luce gialla, ma lampeggiante del semaforo per indicare che ci sono azioni in corso ma interrotte per via dei crediti esauriti […] salvare tutte queste status bar, semaforo compreso, anche per i prossimi avvii del mac
14. al posto di "pieno" metti quanto manca prima del reset e elimina il "tra" a "tra 39 sec"
15. mettimi anche un tasto per interrompere il remote control […] e un tasto universale per interrompere tutti i remote control attivi dentro claude

</details>

> [!IMPORTANT]
> Il semaforo legge file interni di Claude Code e dell'app Claude, che possono cambiare con gli aggiornamenti: se qualcosa smette di funzionare, chiedi a Claude di sistemarlo.

---

<div align="center">
<sub>Fatto su un Mac, in italiano, con Claude Code. Licenza MIT.</sub>
</div>
