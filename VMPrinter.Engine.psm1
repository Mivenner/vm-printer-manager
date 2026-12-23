#Requires -Version 5.1
<#
.SYNOPSIS  VM Printer Manager - Motore v1.0: inventario, esportazione e importazione delle stampanti installate.
.DESCRIPTION
    Esporta in una cartella-pacchetto: elenco stampanti (locali/IP/WSD/USB e condivise dell'utente), porte TCP/IP,
    pacchetti driver (pnputil /export-driver), impostazioni di ogni stampante (printui /Ss: formato carta, vassoi,
    fronte-retro, preferenze), stampante predefinita e, dove disponibile (Windows Pro), anche il file standard
    Microsoft .printerExport creato da PrintBrm. L'importazione ricrea driver, porte, stampanti, impostazioni,
    connessioni condivise e predefinita. Funziona anche su Windows Home (non dipende da PrintBrm).
.NOTES     (c) vm technology - licenza MIT (vedi file LICENSE). Richiede privilegi di amministratore.
#>
Set-StrictMode -Version 2.0
$script:Version = '1.0.4'
$script:LogCallback = $null; $script:ProgCallback = $null; $script:LogFile = $null; $script:ExportErrori = 0
$script:Virtual = '^(Microsoft Print to PDF|Microsoft XPS Document Writer|Fax|OneNote.*|Send To OneNote.*|Invia a OneNote.*|Adobe PDF|Foxit.*PDF.*|PDF24|CutePDF.*|Bullzip.*|AnyDesk Printer|TeamViewer.*)$'

function Initialize-PmCallbacks { param([scriptblock]$OnLog, [scriptblock]$OnProgress) $script:LogCallback = $OnLog; $script:ProgCallback = $OnProgress }
function Write-PmLog {
    param([string]$Message, [ValidateSet('INFO','OK','WARN','ERROR','STEP')][string]$Level = 'INFO')
    if ($script:LogFile) { try { Add-Content -LiteralPath $script:LogFile -Value ("{0} [{1,-5}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message) -Encoding UTF8 } catch {} }
    if ($script:LogCallback) { try { & $script:LogCallback $Level $Message } catch {} }
}
function Write-PmProgress { param([double]$Percent, [string]$Status) if ($script:ProgCallback) { try { & $script:ProgCallback $Percent $Status } catch {} } }
function Test-PmAdmin { ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) }
function Get-PmValue { param($Obj, [string]$Name, $Default = $null) if ($null -ne $Obj -and $Obj.PSObject.Properties[$Name] -and $null -ne $Obj.$Name) { return $Obj.$Name }; return $Default }
function Get-PmFirstValue {
    # Le porte restituite da Get-PrinterPort non hanno tutte le stesse
    # proprieta': quelle locali/USB/WSD possono non esporre affatto indirizzo,
    # numero porta, protocollo o coda. Con StrictMode l'accesso diretto a una
    # proprieta' assente e' un errore, quindi si legge solo cio' che esiste.
    param($Obj, [string[]]$Names, $Default = $null)
    foreach ($name in $Names) {
        $value = Get-PmValue $Obj $name $null
        if ($null -ne $value -and [string]$value -ne '') { return $value }
    }
    return $Default
}
function ConvertTo-PmProtocollo {
    param($Protocollo)
    $p = ([string]$Protocollo).Trim().ToUpperInvariant()
    if ($p -in '1', 'RAW') { return 'RAW' }
    if ($p -in '2', 'LPR') { return 'LPR' }
    return $p
}
function ConvertTo-PmPortaEsistente {
    # Normalizza un oggetto porta senza assumere la presenza delle proprieta'
    # TCP/IP. I nomi alternativi coprono le forme RAW/LPR e Win32_TCPIPPrinterPort.
    param($Porta)
    $numeroRaw = Get-PmFirstValue $Porta @('PortNumber', 'NumeroPorta') 0
    $numero = 0
    if (-not [int]::TryParse([string]$numeroRaw, [ref]$numero)) { $numero = 0 }
    $portaNormalizzata = New-Object psobject
    $portaNormalizzata | Add-Member NoteProperty Nome ([string](Get-PmValue $Porta 'Name' '')).Trim()
    $portaNormalizzata | Add-Member NoteProperty Indirizzo ([string](Get-PmFirstValue $Porta @('PrinterHostAddress', 'LprHostAddress', 'HostAddress', 'IndirizzoIP', 'Indirizzo') '')).Trim()
    $portaNormalizzata | Add-Member NoteProperty NumeroPorta $numero
    $portaNormalizzata | Add-Member NoteProperty Protocollo (ConvertTo-PmProtocollo (Get-PmFirstValue $Porta @('Protocol', 'Protocollo') ''))
    $portaNormalizzata | Add-Member NoteProperty CodaLpr ([string](Get-PmFirstValue $Porta @('LprQueueName', 'Queue', 'CodaLpr') '')).Trim()
    return $portaNormalizzata
}
function Get-PmPorteEsistenti {
    param([object[]]$Porte = @())
    $mappa = @{}
    foreach ($porta in @($Porte)) {
        if ($null -eq $porta) { continue }
        $normalizzata = ConvertTo-PmPortaEsistente $porta
        if ($normalizzata.Nome) { $mappa[$normalizzata.Nome] = $normalizzata }
    }
    return $mappa
}
function Get-PmSafeName { param([string]$Name) return (($Name -replace '[\\/:*?"<>|]', '_').Trim()) }

function Get-PmDefaultPrinter {
    try { $d = Get-CimInstance Win32_Printer -Filter 'Default=True' -ErrorAction Stop | Select-Object -First 1; if ($d) { return [string]$d.Name } } catch {}
    return ''
}

function Get-PmPrinters {
    <# Inventario: una riga per stampante. Tipo = IP | WSD | USB | Condivisa | Locale | Virtuale #>
    [CmdletBinding()] param([switch]$IncludeVirtual)
    $def = Get-PmDefaultPrinter
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($p in @(Get-Printer -ErrorAction Stop)) {
        $name = [string]$p.Name; $portName = [string]$p.PortName
        $isVirtual = ($name -match $script:Virtual) -or ($portName -match '^(PORTPROMPT:|nul:|SHRFAX:|XPSPort:|FILE:)')
        if ($isVirtual -and -not $IncludeVirtual) { continue }
        $ip = ''; $portNum = 0; $proto = ''; $queue = ''; $snmp = $false
        if ([string]$p.Type -ne 'Connection') {
            try {
                $port = Get-PrinterPort -Name $portName -ErrorAction Stop | Select-Object -First 1
                $portaNormalizzata = ConvertTo-PmPortaEsistente $port
                $ip = [string]$portaNormalizzata.Indirizzo
                $portNum = [int]$portaNormalizzata.NumeroPorta
                $proto = [string]$portaNormalizzata.Protocollo
                $queue = [string]$portaNormalizzata.CodaLpr
                $snmp = [bool](Get-PmValue $port 'SNMPEnabled' $false)
            } catch {}
        }
        $tipo = 'Locale'
        if ($isVirtual) { $tipo = 'Virtuale' } elseif ([string]$p.Type -eq 'Connection') { $tipo = 'Condivisa' } elseif ($ip) { $tipo = 'IP' } elseif ($portName -like 'WSD*') { $tipo = 'WSD' } elseif ($portName -like 'USB*') { $tipo = 'USB' }
        $item = New-Object psobject
        $item | Add-Member NoteProperty Nome $name
        $item | Add-Member NoteProperty Tipo $tipo
        $item | Add-Member NoteProperty Driver ([string]$p.DriverName)
        $item | Add-Member NoteProperty Porta $portName
        $item | Add-Member NoteProperty IndirizzoIP $ip
        $item | Add-Member NoteProperty NumeroPorta $portNum
        $item | Add-Member NoteProperty Protocollo $proto
        $item | Add-Member NoteProperty CodaLpr $queue
        $item | Add-Member NoteProperty Snmp $snmp
        $item | Add-Member NoteProperty Condivisa ([bool]$p.Shared)
        $item | Add-Member NoteProperty NomeCondivisione ([string]$p.ShareName)
        $item | Add-Member NoteProperty Posizione ([string]$p.Location)
        $item | Add-Member NoteProperty Commento ([string]$p.Comment)
        $item | Add-Member NoteProperty Stato ([string]$p.PrinterStatus)
        $item | Add-Member NoteProperty Predefinita ($name -eq $def)
        $item | Add-Member NoteProperty PacchettoDriver ''
        $item | Add-Member NoteProperty FileImpostazioni ''
        $list.Add($item)
    }
    return $list.ToArray()
}

function Export-PmDriver {
    <# Esporta nel pacchetto il driver di una stampante. Ritorna il nome della sottocartella o '' (driver di sistema / non esportabile). #>
    param([string]$DriverName, [string]$DriversFolder, [hashtable]$Cache)
    if ($Cache.ContainsKey($DriverName)) { return $Cache[$DriverName] }
    $result = ''
    try {
        $drv = Get-PrinterDriver -Name $DriverName -ErrorAction Stop | Select-Object -First 1
        $inf = [string]$drv.InfPath
        if ($inf -and (Test-Path -LiteralPath $inf)) {
            $folder = Split-Path -Parent $inf
            if ($folder -like '*\DriverStore\FileRepository\*') {
                $leaf = Split-Path -Leaf $folder
                $isInbox = ($leaf -like 'ntprint.inf*') -or ($leaf -like 'prnms*') -or ($leaf -like 'prnge001*')
                if (-not $isInbox) {
                    $dest = Join-Path $DriversFolder $leaf
                    if (-not (Test-Path -LiteralPath $dest)) { Copy-Item -LiteralPath $folder -Destination $dest -Recurse -Force }
                    $result = $leaf
                }
            }
        }
    } catch { $script:ExportErrori++; Write-PmLog -Level WARN -Message ("Driver '{0}' non esportato: {1}" -f $DriverName, $_.Exception.Message) }
    $Cache[$DriverName] = $result
    return $result
}

function Resolve-PmPrintBrmOutcome {
    # PrintBrm e' solo un extra opzionale: il pacchetto VM resta completo anche
    # su Windows Home o se lo strumento Microsoft fallisce. Lo stato va pero'
    # dichiarato senza fingere che il file standard sia stato creato.
    param([bool]$Richiesto, [bool]$Disponibile, [bool]$Riuscito)
    $stato = 'non creato'
    if (-not $Richiesto) { $stato = 'escluso' }
    elseif (-not $Disponibile) { $stato = 'non disponibile' }
    elseif ($Riuscito) { $stato = 'creato' }
    return @{ Stato = $stato; ContaErrore = $false }
}

function Export-PmPackage {
    <# Crea <Destination>\Stampanti_<PC>_<data>\ con printers.json, Drivers\, Settings\, (PrintBrm.printerExport), export.log. Ritorna oggetto riepilogo. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Destination, [string[]]$PrinterNames, [bool]$IncludeDrivers = $true, [bool]$IncludeSettings = $true, [bool]$IncludePrintBrm = $true)
    if (-not (Test-PmAdmin)) { throw 'Servono privilegi di amministratore.' }
    $pkg = Join-Path $Destination ('Stampanti_{0}_{1}' -f $env:COMPUTERNAME, (Get-Date -Format 'yyyyMMdd-HHmm'))
    $drvDir = Join-Path $pkg 'Drivers'; $setDir = Join-Path $pkg 'Settings'
    foreach ($d in $pkg, $drvDir, $setDir) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    $script:LogFile = Join-Path $pkg 'export.log'
    Write-PmLog -Level STEP -Message "=== ESPORTAZIONE stampanti di $env:COMPUTERNAME -> $pkg ==="
    $all = @(Get-PmPrinters)
    $sel = @($all | Where-Object { -not $PrinterNames -or $PrinterNames -contains $_.Nome })
    $cache = @{}; $i = 0; $script:ExportErrori = 0
    foreach ($p in $sel) {
        $i++; Write-PmProgress -Percent (($i - 1) / [math]::Max(1, $sel.Count) * 90) -Status ("Esporto {0}/{1}: {2}" -f $i, $sel.Count, $p.Nome)
        if ($IncludeDrivers -and $p.Tipo -ne 'Condivisa') { $p.PacchettoDriver = Export-PmDriver -DriverName $p.Driver -DriversFolder $drvDir -Cache $cache }
        if ($IncludeSettings) {
            $file = (Get-PmSafeName $p.Nome) + '.dat'
            try {
                $proc = Start-Process rundll32.exe -ArgumentList ('printui.dll,PrintUIEntry /Ss /q /n "{0}" /a "{1}"' -f $p.Nome, (Join-Path $setDir $file)) -Wait -PassThru -WindowStyle Hidden
                if ($proc.ExitCode -eq 0 -and (Test-Path -LiteralPath (Join-Path $setDir $file))) { $p.FileImpostazioni = $file }
                else { $script:ExportErrori++; Write-PmLog -Level WARN -Message ("{0}: impostazioni non salvate (printui codice {1})." -f $p.Nome, $proc.ExitCode) }
            } catch { $script:ExportErrori++; Write-PmLog -Level WARN -Message ("{0}: impostazioni non salvate ({1})." -f $p.Nome, $_.Exception.Message) }
        }
        Write-PmLog -Level OK -Message ("{0} [{1}] driver '{2}' porta {3}{4}{5}{6}" -f $p.Nome, $p.Tipo, $p.Driver, $p.Porta, $(if ($p.IndirizzoIP) { ' (' + $p.IndirizzoIP + ')' } else { '' }), $(if ($p.PacchettoDriver) { ' - driver esportato' } elseif ($p.Tipo -ne 'Condivisa') { ' - driver di Windows' } else { '' }), $(if ($p.FileImpostazioni) { ' - impostazioni salvate' } else { '' }))
    }
    $brm = ''
    $brmOutcome = Resolve-PmPrintBrmOutcome -Richiesto $IncludePrintBrm -Disponibile $false -Riuscito $false
    if ($IncludePrintBrm) {
        $exe = Join-Path $env:SystemRoot 'System32\spool\tools\PrintBrm.exe'
        if (Test-Path -LiteralPath $exe) {
            Write-PmProgress -Percent 92 -Status 'PrintBrm: creazione file .printerExport standard Microsoft...'
            $f = Join-Path $pkg 'PrintBrm.printerExport'
            try {
                $proc = Start-Process $exe -ArgumentList ('-b -f "{0}" -o force' -f $f) -Wait -PassThru -WindowStyle Hidden
                if ((Test-Path -LiteralPath $f) -and $proc.ExitCode -eq 0) {
                    $brm = 'PrintBrm.printerExport'
                    $brmOutcome = Resolve-PmPrintBrmOutcome -Richiesto $true -Disponibile $true -Riuscito $true
                    Write-PmLog -Level OK -Message 'Creato anche PrintBrm.printerExport (importabile con lo strumento Microsoft "Migrazione stampanti").'
                } else {
                    Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
                    $brmOutcome = Resolve-PmPrintBrmOutcome -Richiesto $true -Disponibile $true -Riuscito $false
                    Write-PmLog -Level WARN -Message "PrintBrm N/D: ha restituito codice $($proc.ExitCode), file standard non creato; uso solo il formato del pacchetto, che resta completo."
                }
            } catch {
                Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
                $brmOutcome = Resolve-PmPrintBrmOutcome -Richiesto $true -Disponibile $true -Riuscito $false
                Write-PmLog -Level WARN -Message "PrintBrm N/D: $($_.Exception.Message); uso solo il formato del pacchetto, che resta completo."
            }
        } else { Write-PmLog -Level WARN -Message 'PrintBrm N/D: non presente (Windows Home o ambiente senza strumento Microsoft); uso solo il formato del pacchetto.' }
    }
    $manifest = New-Object psobject
    $manifest | Add-Member NoteProperty Magic 'VMPRN'
    $manifest | Add-Member NoteProperty Versione $script:Version
    $manifest | Add-Member NoteProperty Computer $env:COMPUTERNAME
    $manifest | Add-Member NoteProperty Utente ($env:USERDOMAIN + '\' + $env:USERNAME)
    $manifest | Add-Member NoteProperty Creato (Get-Date).ToString('s')
    $manifest | Add-Member NoteProperty Predefinita (Get-PmDefaultPrinter)
    $manifest | Add-Member NoteProperty PrintBrm $brm
    $manifest | Add-Member NoteProperty PrintBrmStato $brmOutcome.Stato
    $manifest | Add-Member NoteProperty Stampanti $sel
    $manifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $pkg 'printers.json') -Encoding UTF8
    $sel | Select-Object Nome, Tipo, Driver, Porta, IndirizzoIP, Condivisa, Posizione, Predefinita | Export-Csv -LiteralPath (Join-Path $pkg 'stampanti.csv') -NoTypeInformation -Delimiter ';' -Encoding UTF8
    Write-PmProgress -Percent 100 -Status 'Esportazione completata'
    Write-PmLog -Level STEP -Message ("=== COMPLETATO: {0} stampanti, {1} pacchetti driver, {2} errori, PrintBrm {3}. Pacchetto: {4} ===" -f $sel.Count, @(Get-ChildItem -LiteralPath $drvDir -Directory).Count, $script:ExportErrori, $brmOutcome.Stato, $pkg)
    $out = New-Object psobject
    $out | Add-Member NoteProperty Pacchetto $pkg
    $out | Add-Member NoteProperty Stampanti $sel.Count
    $out | Add-Member NoteProperty Errori $script:ExportErrori
    $out | Add-Member NoteProperty PrintBrm $brm
    $out | Add-Member NoteProperty PrintBrmStato $brmOutcome.Stato
    $out | Add-Member NoteProperty Log $script:LogFile
    return $out
}

function Read-PmPackage {
    param([Parameter(Mandatory)][string]$PackagePath)
    $f = Join-Path $PackagePath 'printers.json'
    if (-not (Test-Path -LiteralPath $f)) { throw "printers.json non trovato in ${PackagePath}: non e' un pacchetto VM Printer Manager." }
    $m = Get-Content -LiteralPath $f -Raw -Encoding UTF8 | ConvertFrom-Json
    if ([string]$m.Magic -ne 'VMPRN') { throw 'Formato pacchetto non riconosciuto.' }
    $problemi = @(Test-PmPackage -PackagePath $PackagePath -Manifest $m)
    if ($problemi.Count -gt 0) { throw ("Pacchetto non valido, nessuna installazione eseguita:`n - " + ($problemi -join "`n - ")) }
    return $m
}

function Test-PmPercorsoNelPacchetto {
    # Vero se $Relativo e' un percorso relativo semplice che resta dentro $PackagePath.
    param([Parameter(Mandatory)][string]$PackagePath, [Parameter(Mandatory)][AllowEmptyString()][string]$Relativo)
    if ([string]::IsNullOrWhiteSpace($Relativo)) { return $false }
    if ([System.IO.Path]::IsPathRooted($Relativo)) { return $false }
    $base = [System.IO.Path]::GetFullPath($PackagePath)
    $full = [System.IO.Path]::GetFullPath((Join-Path $base $Relativo))
    return $full.StartsWith($base + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)
}

function Test-PmPackage {
    # Valida manifest e contenuto PRIMA di installare qualsiasi cosa: campi
    # obbligatori e coerenti col tipo, percorsi dentro il pacchetto, driver
    # .inf presente in Drivers\, impostazioni .dat presenti in Settings\.
    param([Parameter(Mandatory)][string]$PackagePath, [Parameter(Mandatory)]$Manifest)
    $problemi = @()
    if (-not $Manifest.PSObject.Properties['Stampanti'] -or $null -eq $Manifest.Stampanti) {
        return @('manifest senza elenco Stampanti.')
    }
    $stampanti = @($Manifest.Stampanti)
    $nomi = @{}
    foreach ($p in $stampanti) {
        $nome = ([string](Get-PmValue $p 'Nome' '')).Trim()
        $etichetta = if ($nome) { $nome } else { '(senza nome)' }
        if (-not $nome) { $problemi += 'stampante senza Nome.' }
        elseif ($nome.Length -gt 220 -or $nome -match '[\x00-\x1F\x7F]') { $problemi += "${etichetta}: Nome non valido." }
        elseif ($nomi.ContainsKey($nome.ToLowerInvariant())) { $problemi += "${nome}: nome duplicato nel pacchetto." }
        else { $nomi[$nome.ToLowerInvariant()] = $true }

        $tipo = [string](Get-PmValue $p 'Tipo' '')
        if ($tipo -notin 'IP', 'WSD', 'USB', 'Condivisa', 'Locale') {
            $problemi += "${etichetta}: Tipo '$tipo' non riconosciuto o non importabile."
        }
        $driver = ([string](Get-PmValue $p 'Driver' '')).Trim()
        $porta = ([string](Get-PmValue $p 'Porta' '')).Trim()
        if ($tipo -ne 'Condivisa') {
            if (-not $driver) { $problemi += "${etichetta}: Driver mancante." }
            if (-not $porta) { $problemi += "${etichetta}: Porta mancante." }
            elseif ($porta -match '[\x00-\x1F\x7F"]') { $problemi += "${etichetta}: Porta non valida." }
        }
        if ($tipo -eq 'Condivisa' -and $nome -notmatch '^\\\\[^\\/:*?"<>|]+\\[^\\/:*?"<>|]+$') {
            $problemi += "${etichetta}: una stampante condivisa deve avere nome UNC \\server\stampante."
        }
        if ($tipo -eq 'IP') {
            $ip = ([string](Get-PmValue $p 'IndirizzoIP' '')).Trim()
            $addr = $null
            $hostOk = $ip -match '^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$' -and $ip -notmatch '\.\.'
            if (-not $ip -or (-not [System.Net.IPAddress]::TryParse($ip, [ref]$addr) -and ($ip -match '^[0-9.]+$' -or -not $hostOk))) {
                $problemi += "${etichetta}: IndirizzoIP '$ip' non valido."
            }
            $numRaw = Get-PmValue $p 'NumeroPorta' 0
            $num = 0
            if (-not [int]::TryParse([string]$numRaw, [ref]$num) -or $num -lt 0 -or $num -gt 65535) {
                $problemi += "${etichetta}: NumeroPorta '$numRaw' fuori intervallo 0-65535."
            }
            $proto = [string](Get-PmValue $p 'Protocollo' '')
            if ($proto -and $proto -notin 'RAW', 'LPR', '1', '2') { $problemi += "${etichetta}: Protocollo '$proto' non riconosciuto." }
            $coda = [string](Get-PmValue $p 'CodaLpr' '')
            if (($proto -in 'LPR', '2') -and -not $coda.Trim()) { $problemi += "${etichetta}: CodaLpr mancante per protocollo LPR." }
            if ($coda -match '[\x00-\x1F\x7F"]') { $problemi += "${etichetta}: CodaLpr non valida." }
        }
        foreach ($campoBool in 'Snmp', 'Condivisa', 'Predefinita') {
            $v = Get-PmValue $p $campoBool $null
            if ($null -ne $v -and $v -isnot [bool] -and [string]$v -notin '0', '1', 'True', 'False') {
                $problemi += "${etichetta}: campo $campoBool non booleano."
            }
        }
        $condivisa = [bool](Get-PmValue $p 'Condivisa' $false)
        $nomeCondivisione = ([string](Get-PmValue $p 'NomeCondivisione' '')).Trim()
        if ($condivisa -and $tipo -ne 'Condivisa' -and (-not $nomeCondivisione -or $nomeCondivisione -match '[\\/:*?"<>|]')) {
            $problemi += "${etichetta}: NomeCondivisione mancante o non valido per una stampante condivisa in rete."
        }
        foreach ($campoTesto in 'Posizione', 'Commento') {
            $v = [string](Get-PmValue $p $campoTesto '')
            if ($v.Length -gt 1024 -or $v -match '[\x00-\x1F\x7F]') { $problemi += "${etichetta}: campo $campoTesto non valido." }
        }
        $pk = [string](Get-PmValue $p 'PacchettoDriver' '')
        if ($pk) {
            if ($pk -match '[\\/:*?"<>|]' -or $pk -in '.', '..') { $problemi += "${etichetta}: PacchettoDriver '$pk' non e' un nome di cartella semplice." }
            elseif (-not (Test-PmPercorsoNelPacchetto -PackagePath $PackagePath -Relativo (Join-Path 'Drivers' $pk))) { $problemi += "${etichetta}: la cartella driver '$pk' esce dal pacchetto." }
            else {
                $dir = Join-Path (Join-Path $PackagePath 'Drivers') $pk
                if (-not (Test-Path -LiteralPath $dir -PathType Container)) { $problemi += "${etichetta}: cartella driver '$pk' assente nel pacchetto." }
                elseif (-not (Get-ChildItem -LiteralPath $dir -Filter *.inf -File -ErrorAction SilentlyContinue)) { $problemi += "${etichetta}: nessun file .inf nella cartella driver '$pk'." }
            }
        }
        $sf = [string](Get-PmValue $p 'FileImpostazioni' '')
        if ($sf) {
            if ($sf -match '[\\/:*?"<>|]' -or $sf -in '.', '..') { $problemi += "${etichetta}: FileImpostazioni '$sf' non e' un nome di file semplice." }
            elseif ([System.IO.Path]::GetExtension($sf) -ine '.dat') { $problemi += "${etichetta}: FileImpostazioni '$sf' non ha estensione .dat." }
            elseif (-not (Test-PmPercorsoNelPacchetto -PackagePath $PackagePath -Relativo (Join-Path 'Settings' $sf))) { $problemi += "${etichetta}: il file impostazioni '$sf' esce dal pacchetto." }
            elseif (-not (Test-Path -LiteralPath (Join-Path (Join-Path $PackagePath 'Settings') $sf) -PathType Leaf)) { $problemi += "${etichetta}: file impostazioni '$sf' assente nel pacchetto." }
        }
    }
    $def = ([string](Get-PmValue $Manifest 'Predefinita' '')).Trim()
    if ($def -and -not $nomi.ContainsKey($def.ToLowerInvariant())) {
        $problemi += "Predefinita '$def' non presente nell'elenco stampanti."
    }
    return $problemi
}

function ConvertTo-PmPortaConfronto {
    # Accetta sia gli oggetti normalizzati sia la vecchia mappa nome -> indirizzo.
    # Nel secondo caso numero/protocollo/coda restano sconosciuti e non vengono
    # dati per buoni quando il pacchetto richiede una configurazione precisa.
    param($Porta)
    if ($Porta -is [string]) {
        $normalizzata = New-Object psobject
        $normalizzata | Add-Member NoteProperty Nome ''
        $normalizzata | Add-Member NoteProperty Indirizzo ([string]$Porta).Trim()
        $normalizzata | Add-Member NoteProperty NumeroPorta 0
        $normalizzata | Add-Member NoteProperty Protocollo ''
        $normalizzata | Add-Member NoteProperty CodaLpr ''
        return $normalizzata
    }
    return ConvertTo-PmPortaEsistente $Porta
}
function Test-PmPortaCompatibile {
    param($PortaEsistente, [Parameter(Mandatory)][string]$IpDesiderato, [int]$NumeroPortaDesiderato = 0, [string]$ProtocolloDesiderato = '', [string]$CodaLprDesiderata = '')
    $porta = ConvertTo-PmPortaConfronto $PortaEsistente
    if (-not $porta.Indirizzo -or $porta.Indirizzo -ine $IpDesiderato.Trim()) { return $false }
    $protocollo = ConvertTo-PmProtocollo $ProtocolloDesiderato
    if ($protocollo -eq 'LPR') {
        if ($porta.Protocollo -ne 'LPR') { return $false }
        if (-not $CodaLprDesiderata.Trim() -or $porta.CodaLpr -cne $CodaLprDesiderata.Trim()) { return $false }
    } else {
        # RAW e' il default del pacchetto. Una porta LPR non e' intercambiabile;
        # protocollo assente e' accettato solo se non c'e' una coda LPR e il
        # numero porta richiesto viene verificato qui sotto.
        if ($porta.Protocollo -eq 'LPR' -or $porta.CodaLpr) { return $false }
        if ($porta.Protocollo -and $porta.Protocollo -ne 'RAW') { return $false }
    }
    if ($NumeroPortaDesiderato -gt 0 -and $porta.NumeroPorta -ne $NumeroPortaDesiderato -and -not ($protocollo -eq 'LPR' -and $porta.NumeroPorta -le 0)) { return $false }
    return $true
}
function Get-PmDescrizionePorta {
    param($PortaEsistente)
    $porta = ConvertTo-PmPortaConfronto $PortaEsistente
    if (-not $porta.Indirizzo) { return 'una configurazione senza indirizzo TCP/IP verificabile' }
    $descrizione = $porta.Indirizzo
    if ($porta.NumeroPorta -gt 0) { $descrizione += ':' + $porta.NumeroPorta }
    if ($porta.Protocollo) { $descrizione += ' ' + $porta.Protocollo }
    if ($porta.CodaLpr) { $descrizione += ' coda ' + $porta.CodaLpr }
    return $descrizione
}
function Get-PmPortaDaUsare {
    # Decide quale porta usare per una stampante IP: riusa una porta esistente
    # solo se indirizzo, numero porta, protocollo ed eventuale coda LPR sono
    # compatibili. In caso contrario propone il primo nome -VM libero.
    param(
        [Parameter(Mandatory)][string]$PortaDesiderata,
        [Parameter(Mandatory)][string]$IpDesiderato,
        [hashtable]$PorteEsistenti = @{},
        [int]$NumeroPortaDesiderato = 0,
        [string]$ProtocolloDesiderato = '',
        [string]$CodaLprDesiderata = ''
    )
    if (-not $PorteEsistenti.ContainsKey($PortaDesiderata)) { return @{ Nome = $PortaDesiderata; Crea = $true; Avviso = '' } }
    $compatibile = @{
        IpDesiderato = $IpDesiderato
        NumeroPortaDesiderato = $NumeroPortaDesiderato
        ProtocolloDesiderato = $ProtocolloDesiderato
        CodaLprDesiderata = $CodaLprDesiderata
    }
    if (Test-PmPortaCompatibile -PortaEsistente $PorteEsistenti[$PortaDesiderata] @compatibile) {
        return @{ Nome = $PortaDesiderata; Crea = $false; Avviso = '' }
    }
    $descrizioneEsistente = Get-PmDescrizionePorta $PorteEsistenti[$PortaDesiderata]
    $candidata = $PortaDesiderata + '-VM'
    $suffisso = 2
    while ($PorteEsistenti.ContainsKey($candidata)) {
        if (Test-PmPortaCompatibile -PortaEsistente $PorteEsistenti[$candidata] @compatibile) {
            return @{ Nome = $candidata; Crea = $false; Avviso = "porta $PortaDesiderata gia' presente ma punta a ${descrizioneEsistente}: riusata $candidata" }
        }
        $candidata = $PortaDesiderata + '-VM' + $suffisso
        $suffisso++
    }
    return @{ Nome = $candidata; Crea = $true; Avviso = "porta $PortaDesiderata gia' presente ma punta a $descrizioneEsistente invece della configurazione richiesta per ${IpDesiderato}: creata $candidata" }
}

function Import-PmPackage {
    <#
    .PARAMETER PrinterNames     Sottoinsieme da importare (default tutte).
    .PARAMETER Overwrite        Se la stampante esiste gia': $true la ricrea, $false la lascia.
    .PARAMETER SharedForAllUsers  Connessioni condivise per tutti gli utenti del PC (printui /ga) invece che solo per l'utente corrente.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$PackagePath, [string[]]$PrinterNames, [bool]$Overwrite = $false, [bool]$RestoreSettings = $true, [bool]$RestoreDefault = $true, [bool]$SharedForAllUsers = $false)
    if (-not (Test-PmAdmin)) { throw 'Servono privilegi di amministratore.' }
    $m = Read-PmPackage -PackagePath $PackagePath
    $script:LogFile = Join-Path $PackagePath ('import_{0}.log' -f $env:COMPUTERNAME)
    Write-PmLog -Level STEP -Message "=== IMPORTAZIONE da $PackagePath (origine: $($m.Computer), $($m.Creato)) su $env:COMPUTERNAME ==="
    $sel = @($m.Stampanti | Where-Object { -not $PrinterNames -or $PrinterNames -contains $_.Nome })
    $ok = 0; $skip = 0; $fail = 0; $i = 0; $installed = @{}
    foreach ($p in $sel) {
        $i++; $name = [string]$p.Nome
        Write-PmProgress -Percent (($i - 1) / [math]::Max(1, $sel.Count) * 95) -Status ("Importo {0}/{1}: {2}" -f $i, $sel.Count, $name)
        try {
            if ([string]$p.Tipo -eq 'Condivisa') {
                $flag = '/in'; if ($SharedForAllUsers) { $flag = '/ga' }
                $proc = Start-Process rundll32.exe -ArgumentList ('printui.dll,PrintUIEntry {0} /q /n "{1}"' -f $flag, $name) -Wait -WindowStyle Hidden -PassThru
                $verificata = [bool](Get-Printer -Name $name -ErrorAction SilentlyContinue)
                if ($SharedForAllUsers -and $proc.ExitCode -eq 0) {
                    # Le connessioni /ga si materializzano al prossimo accesso: l'esito verificabile ora e' il codice di uscita
                    Write-PmLog -Level OK -Message ("{0}: connessione condivisa registrata per tutti gli utenti (printui codice 0; attiva al prossimo accesso)." -f $name); $ok++
                } elseif ($verificata) {
                    Write-PmLog -Level OK -Message ("{0}: connessione condivisa aggiunta e verificata." -f $name); $ok++
                } else {
                    throw ("connessione condivisa non riuscita (printui codice {0}, stampante non presente dopo l'operazione)" -f $proc.ExitCode)
                }
                continue
            }
            $exists = Get-Printer -Name $name -ErrorAction SilentlyContinue
            if ($exists -and -not $Overwrite) { Write-PmLog "${name}: gia' presente, lasciata invariata."; $skip++; continue }
            # 1. driver
            $drv = [string]$p.Driver; $pk = [string](Get-PmValue $p 'PacchettoDriver' '')
            if (-not (Get-PrinterDriver -Name $drv -ErrorAction SilentlyContinue)) {
                if ($pk -and -not $installed.ContainsKey($pk)) {
                    $inf = Get-ChildItem -LiteralPath (Join-Path (Join-Path $PackagePath 'Drivers') $pk) -Filter *.inf -ErrorAction SilentlyContinue | Select-Object -First 1
                    if ($inf) { $o = & pnputil.exe /add-driver "$($inf.FullName)" /install 2>&1; $installed[$pk] = $true; Write-PmLog ("Driver {0}: pnputil codice {1}" -f $pk, $LASTEXITCODE) }
                }
                try { Add-PrinterDriver -Name $drv -ErrorAction Stop } catch { throw ("driver '{0}' non disponibile su questo PC ({1}). Installare il driver del produttore e ripetere l'importazione." -f $drv, $_.Exception.Message) }
            }
            # 2. porta
            $portName = [string]$p.Porta; $tipo = [string]$p.Tipo
            if ($tipo -eq 'IP') {
                $ip = [string]$p.IndirizzoIP
                $protocollo = ConvertTo-PmProtocollo (Get-PmValue $p 'Protocollo' '')
                $codaLpr = [string](Get-PmValue $p 'CodaLpr' '')
                $num = [int](Get-PmValue $p 'NumeroPorta' 0)
                if ($num -le 0) { $num = if ($protocollo -eq 'LPR') { 515 } else { 9100 } }
                # Get-PrinterPort elenca anche porte locali/USB/WSD: non tutte
                # espongono PrinterHostAddress e con StrictMode leggerla
                # direttamente interrompe l'import. La mappa normalizzata
                # tratta le proprieta' assenti come configurazione non
                # verificabile, senza riusare una porta incompatibile.
                $esistenti = Get-PmPorteEsistenti -Porte @(Get-PrinterPort -ErrorAction SilentlyContinue)
                $scelta = Get-PmPortaDaUsare -PortaDesiderata $portName -IpDesiderato $ip -PorteEsistenti $esistenti -NumeroPortaDesiderato $num -ProtocolloDesiderato $protocollo -CodaLprDesiderata $codaLpr
                if ($scelta.Avviso) { Write-PmLog -Level WARN -Message ("{0}: {1}." -f $name, $scelta.Avviso) }
                $portName = [string]$scelta.Nome
                if ($scelta.Crea) {
                    if ($protocollo -eq 'LPR' -and $codaLpr) { Add-PrinterPort -Name $portName -LprHostAddress $ip -LprQueueName $codaLpr -ErrorAction Stop }
                    else { Add-PrinterPort -Name $portName -PrinterHostAddress $ip -PortNumber $num -ErrorAction Stop }
                }
            } elseif ($tipo -eq 'USB' -or $tipo -eq 'WSD') {
                Write-PmLog -Level INFO -Message ("{0}: stampante {1} - driver installato; verra' aggiunta da Windows al collegamento/rilevamento in rete." -f $name, $tipo); $skip++; continue
            } elseif (-not (Get-PrinterPort -Name $portName -ErrorAction SilentlyContinue)) {
                throw "porta '$portName' non presente su questo PC e non ricreabile automaticamente."
            }
            # 3. stampante: con Overwrite si crea prima una temporanea e si sostituisce solo a successo,
            # cosi' se la ricreazione fallisce la stampante originale resta intatta.
            $nomeFinale = $name
            if ($exists) {
                $nomeFinale = $name + ' (VM temp)'
                if (Get-Printer -Name $nomeFinale -ErrorAction SilentlyContinue) { Remove-Printer -Name $nomeFinale -ErrorAction Stop }
            }
            try {
                Add-Printer -Name $nomeFinale -DriverName $drv -PortName $portName -ErrorAction Stop
                if (-not (Get-Printer -Name $nomeFinale -ErrorAction SilentlyContinue)) { throw 'stampante creata ma non trovata alla verifica' }
            } catch {
                if ($exists) { Remove-Printer -Name $nomeFinale -ErrorAction SilentlyContinue }
                throw
            }
            if ($exists) {
                Remove-Printer -Name $name -ErrorAction Stop
                Rename-Printer -Name $nomeFinale -NewName $name -ErrorAction Stop
            }
            $loc = [string](Get-PmValue $p 'Posizione' ''); $com = [string](Get-PmValue $p 'Commento' '')
            if ($loc -or $com) {
                try { Set-Printer -Name $name -Location $loc -Comment $com -ErrorAction Stop }
                catch { $fail++; Write-PmLog -Level WARN -Message ("{0}: posizione/commento non impostati ({1})." -f $name, $_.Exception.Message) }
            }
            if ([bool](Get-PmValue $p 'Condivisa' $false) -and [string](Get-PmValue $p 'NomeCondivisione' '')) {
                try { Set-Printer -Name $name -Shared $true -ShareName ([string]$p.NomeCondivisione) -ErrorAction Stop }
                catch { $fail++; Write-PmLog -Level WARN -Message ("{0}: condivisione non impostata ({1})." -f $name, $_.Exception.Message) }
            }
            # 4. impostazioni: esito verificato dal codice di uscita di printui
            $sf = [string](Get-PmValue $p 'FileImpostazioni' '')
            if ($RestoreSettings -and $sf) {
                $full = Join-Path (Join-Path $PackagePath 'Settings') $sf
                $proc = Start-Process rundll32.exe -ArgumentList ('printui.dll,PrintUIEntry /Sr /q /n "{0}" /a "{1}" d u g 8' -f $name, $full) -Wait -WindowStyle Hidden -PassThru
                if ($proc.ExitCode -eq 0) { Write-PmLog ("{0}: impostazioni ripristinate (printui codice 0)." -f $name) }
                else { $fail++; Write-PmLog -Level WARN -Message ("{0}: impostazioni NON ripristinate (printui codice {1}); la stampante e' stata creata con le impostazioni predefinite." -f $name, $proc.ExitCode) }
            }
            Write-PmLog -Level OK -Message ("{0}: creata (driver '{1}', porta {2})." -f $name, $drv, $portName)
            $ok++
        } catch { $fail++; Write-PmLog -Level ERROR -Message ("{0}: {1}" -f $name, $_.Exception.Message) }
    }
    $def = [string](Get-PmValue $m 'Predefinita' '')
    if ($RestoreDefault -and $def -and (-not $PrinterNames -or $PrinterNames -contains $def)) {
        try {
            $proc = Start-Process rundll32.exe -ArgumentList ('printui.dll,PrintUIEntry /y /q /n "{0}"' -f $def) -Wait -WindowStyle Hidden -PassThru
            if ((Get-PmDefaultPrinter) -eq $def) { Write-PmLog -Level OK -Message "Stampante predefinita impostata e verificata: $def" }
            else { $fail++; Write-PmLog -Level WARN -Message ("Stampante predefinita NON impostata (printui codice {0}; predefinita attuale: {1})." -f $proc.ExitCode, (Get-PmDefaultPrinter)) }
        } catch { $fail++; Write-PmLog -Level WARN -Message ("Stampante predefinita non impostata: {0}" -f $_.Exception.Message) }
    }
    Write-PmProgress -Percent 100 -Status 'Importazione completata'
    Write-PmLog -Level STEP -Message ("=== COMPLETATO: {0} importate, {1} saltate, {2} errori ===" -f $ok, $skip, $fail)
    $out = New-Object psobject
    $out | Add-Member NoteProperty Importate $ok
    $out | Add-Member NoteProperty Saltate $skip
    $out | Add-Member NoteProperty Errori $fail
    $out | Add-Member NoteProperty Log $script:LogFile
    return $out
}

function Repair-PmSpooler {
    <# Ferma lo spooler, svuota la coda (file .SHD/.SPL) e lo riavvia.
       Ritorna oggetto con Rimossi/Errori; lancia se lo spooler non riparte. #>
    if (-not (Test-PmAdmin)) { throw 'Servono privilegi di amministratore.' }
    Stop-Service Spooler -Force -ErrorAction SilentlyContinue
    $n = 0; $errori = 0
    foreach ($f in Get-ChildItem -LiteralPath (Join-Path $env:SystemRoot 'System32\spool\PRINTERS') -File -ErrorAction SilentlyContinue) {
        try { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop; $n++ }
        catch { $errori++; Write-PmLog -Level WARN -Message ("File di coda non rimosso {0}: {1}" -f $f.Name, $_.Exception.Message) }
    }
    Start-Service Spooler -ErrorAction Stop
    if ((Get-Service Spooler).Status -ne 'Running') { throw 'Spooler non ripartito dopo la riparazione.' }
    Write-PmLog -Level OK -Message "Spooler riavviato, $n file di coda rimossi, $errori errori."
    $out = New-Object psobject
    $out | Add-Member NoteProperty Rimossi $n
    $out | Add-Member NoteProperty Errori $errori
    return $out
}

function Remove-PmPrinter {
    param([Parameter(Mandatory)][string]$Name)
    Remove-Printer -Name $Name -ErrorAction Stop
    Write-PmLog -Level OK -Message "Stampante '$Name' rimossa."
}

Export-ModuleMember -Function *-Pm*
