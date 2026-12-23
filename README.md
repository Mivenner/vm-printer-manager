<!-- header -->
<p align="center"><img src="logo.png" width="96" alt="vm technology"></p>
<h1 align="center">VM Printer Manager</h1>
<p align="center">Controlla, esporta e importa le stampanti installate su Windows: driver, porte IP, impostazioni e predefinita.</p>
<p align="center">
  <a href="https://github.com/Mivenner/vm-printer-manager/actions/workflows/build.yml"><img src="https://github.com/Mivenner/vm-printer-manager/actions/workflows/build.yml/badge.svg" alt="Build"></a>
  <img src="https://img.shields.io/badge/Windows-10%20%7C%2011-0078D4" alt="Windows 10 | 11">
  <img src="https://img.shields.io/badge/PowerShell-5.1%20%7C%207-5391FE" alt="PowerShell 5.1 | 7">
</p>

**Download dell'ultima build:** [File singolo .cmd](https://github.com/Mivenner/vm-printer-manager/releases/latest/download/VMPrinterManager_Portable.cmd) ([SHA256](https://github.com/Mivenner/vm-printer-manager/releases/latest/download/VMPrinterManager_Portable.cmd.sha256)) · [Zip portable](https://github.com/Mivenner/vm-printer-manager/releases/latest/download/VMPrinterManager_Portable.zip) ([SHA256](https://github.com/Mivenner/vm-printer-manager/releases/latest/download/VMPrinterManager_Portable.zip.sha256)) · [Installer](https://github.com/Mivenner/vm-printer-manager/releases/latest/download/VMPrinterManager_Setup.exe) ([SHA256](https://github.com/Mivenner/vm-printer-manager/releases/latest/download/VMPrinterManager_Setup.exe.sha256))

Altri strumenti vm technology: [Migration Suite](https://github.com/Mivenner/vm-migration-suite) · [Health Check](https://github.com/Mivenner/vm-health-check) · [Setup Suite](https://github.com/Mivenner/vm-setup-suite) · [Printer Manager](https://github.com/Mivenner/vm-printer-manager)

---

Controlla le stampanti installate su un PC Windows 10/11 e le **esporta/importa** su un altro PC: driver, porte TCP/IP, impostazioni di stampa, connessioni condivise e stampante predefinita. Funziona anche su Windows Home, dove lo strumento Microsoft "Migrazione stampanti" (PrintBrm) non c'e'.

## Requisiti e installazione
- Windows 10 o 11, PowerShell 5.1 o 7.
- **Privilegi di amministratore obbligatori** per esportazione, importazione e riparazione spooler (motore, GUI e installer li richiedono).
- Tre download: **file singolo .cmd** (doppio clic, nessuna installazione), **zip portable** (estrai ed esegui `VMPrinterManager.exe` o `Avvia-GUI.cmd`), **installer** (installa in Programmi; disinstallazione da Impostazioni > App).

> **Avviso SmartScreen:** l'eseguibile non è ancora firmato con un certificato Authenticode, quindi Windows può mostrare "editore sconosciuto". Scarica solo dai link di questa pagina e confronta lo SHA256 del file con quello pubblicato nella release (`Get-FileHash <file>` in PowerShell).

> **Importa solo pacchetti di cui ti fidi.** Un pacchetto contiene driver che vengono installati con privilegi di amministratore: importa solo pacchetti creati da te o da tecnici di fiducia. Dalla 1.0.4 il pacchetto viene validato prima di installare qualsiasi cosa (percorsi contenuti nel pacchetto, driver `.inf` presenti, impostazioni `.dat` valide).

- GUI: `VMPrinterManager.exe`, `Avvia-GUI.cmd` oppure il portatile a file singolo `VMPrinterManager_Portable.cmd`.
- CLI: `Avvia-CLI.cmd -Action List | Export -Path <cartella> | Import -Path <pacchetto> [-Overwrite] [-AllUsers] | Repair`. Codici di uscita: `0` tutto riuscito, `2` completata con errori parziali, `1` errore fatale o operazione annullata.

## Pacchetto `Stampanti_<PC>_<data>\`
`printers.json` (elenco completo) - `stampanti.csv` (apribile in Excel) - `Drivers\` (pacchetti driver dal driver store) - `Settings\*.dat` (impostazioni di ogni stampante, `printui /Ss`) - `PrintBrm.printerExport` (formato standard Microsoft, extra opzionale solo dove PrintBrm e' presente e riesce; se assente o fallisce viene dichiarato N/D in log e `PrintBrmStato`, senza invalidare il pacchetto) - `export.log` / `import_<PC>.log`.

## Cosa viene ricreato
| Tipo | Importazione |
|------|--------------|
| IP (TCP/IP RAW o LPR) | driver, porta, stampante, posizione/commento, condivisione, impostazioni |
| Condivisa da server (`\\server\stampante`) | connessione per l'utente corrente oppure per tutti gli utenti (`/ga`) |
| USB / WSD | solo driver: Windows aggiunge la stampante al collegamento o al rilevamento in rete |
| Virtuali (PDF, XPS, Fax, OneNote) | ignorate |

Le stampanti gia' presenti vengono lasciate invariate, salvo l'opzione "Sostituisci": in quel caso la nuova stampante viene creata e verificata prima di rimuovere la vecchia, cosi' un fallimento lascia l'originale intatta. "Ripara spooler" riavvia il servizio e svuota la coda (da CLI chiede conferma, oppure usa `-Force`).

## Limiti noti
- Stampanti locali su porte non IP (LPT, COM, porte proprietarie): esportate, ma ricreabili solo se la porta esiste gia' sul PC di destinazione.
- SNMP: esportato nel pacchetto ma non ripristinato in importazione.
- Driver del produttore installati fuori dal Driver Store di Windows: il pacchetto può risultare incompleto; in quel caso installa prima il driver del produttore sul PC di destinazione.
- Pacchetti driver con più file `.inf`: viene installato il primo trovato nella cartella del pacchetto.

## Versione e licenza
Versione corrente: **1.0.4** (la versione vive nel motore, `VMPrinter.Engine.psm1`, e da lì la leggono build e installer). Licenza [MIT](LICENSE), © 2026 vm technology.

## Novità della 1.0.4
- Validazione dei pacchetti importati prima di qualsiasi installazione (percorsi, driver `.inf`, impostazioni `.dat`).
- Riuso porta IP con verifica dell'indirizzo: se la porta esistente punta altrove, viene creata una porta `-VM` con avviso.
- Esiti verificati per connessioni condivise, ripristino impostazioni e stampante predefinita.
- Sostituzione sicura: la stampante originale viene rimossa solo dopo che la nuova è stata creata e verificata.
- "Ripara spooler" da CLI chiede conferma (oppure `-Force`).
- Validazione completa dei campi del pacchetto ed esiti parziali conteggiati come errori, con codice di uscita CLI `2`.
- Packaging coerente: `.cmd` portatile anche nella Release versionata, licenza MIT in zip/installer/portatile e file `.sha256` per ogni asset.
