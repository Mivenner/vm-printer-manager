# VM Printer Manager 1.0.4

Esporta e importa stampanti Windows con driver, porte IP, impostazioni, connessioni condivise e stampante predefinita. Funziona anche su Windows Home, dove PrintBrm non è presente.

## Correzioni e sicurezza

- Validazione completa del pacchetto prima di qualsiasi installazione: campi obbligatori e coerenti col tipo di stampante, nome e duplicati, indirizzo IP/host, numero porta, protocollo RAW/LPR e coda, nome UNC per le condivise, percorsi contenuti nel pacchetto, driver `.inf` e impostazioni `.dat` presenti.
- Riuso di una porta IP solo se indirizzo, numero porta, protocollo ed eventuale coda LPR corrispondono; in caso contrario viene creata una porta `-VM` libera con avviso. Le porte locali/USB/WSD senza proprietà TCP/IP non interrompono più l'importazione.
- Sostituzione sicura: la stampante originale viene rimossa solo dopo che la nuova è stata creata e verificata.
- Esiti parziali conteggiati come errori: impostazioni non salvate o non ripristinate, posizione/commento, condivisione, predefinita e file di coda non rimossi non risultano più un falso successo. Da CLI uscita `2` per completamento con errori parziali, `1` per errore fatale o annullamento, `0` solo se tutto è riuscito.
- "Ripara spooler" da CLI chiede conferma, oppure usa `-Force`; verifica che lo spooler sia ripartito.
- PrintBrm è un extra opzionale: se assente (Windows Home) o non riesce, l'esportazione usa il formato del pacchetto e dichiara `PrintBrmStato` N/D in log/manifest, senza conteggiarlo come errore del pacchetto né lasciare un file standard parziale.

## Download e verifica

- `VMPrinterManager_Portable.cmd`: file singolo portatile, doppio clic.
- `VMPrinterManager_Portable_1.0.4.zip`: zip portatile con eseguibile, script, `Avvia-GUI.cmd`, `Avvia-CLI.cmd`, README e licenza MIT.
- `VMPrinterManager_Setup_1.0.4.exe`: installer con licenza MIT mostrata e inclusa.
- Ogni asset ha il corrispondente file `.sha256`: verificare con `Get-FileHash <file>` in PowerShell e confrontare con il contenuto del file `.sha256`.

L'eseguibile non è ancora firmato Authenticode: Windows SmartScreen può mostrare "editore sconosciuto". Scaricare solo da questa release e verificare lo SHA256.

Importare solo pacchetti creati da sé o da tecnici di fiducia: contengono driver installati con privilegi di amministratore.

Licenza MIT, © 2026 vm technology.
