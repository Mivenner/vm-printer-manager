# Test reale su Windows: crea una stampante IP di prova, esporta, rimuove, importa, verifica. Richiede amministratore.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$t = [System.IO.File]::ReadAllText((Join-Path $root 'VMPrinter.Engine.psm1'), [System.Text.Encoding]::UTF8)
Import-Module (New-Module -Name 'VMPrinter.Engine' -ScriptBlock ([scriptblock]::Create($t))) -Force
Initialize-PmCallbacks -OnLog { param($l, $m) Write-Host "  [$l] $m" }
"PowerShell " + $PSVersionTable.PSVersion.ToString()
Start-Service Spooler -ErrorAction SilentlyContinue
$name = 'VMTEST Stampante IP'; $drv = 'Generic / Text Only'; $port = 'IP_10.99.99.99'
$out = $null
function Format-PmTestNameEncoded {
    # Log diagnostico senza ambiguita': nome visibile, lunghezza, codepoint
    # Unicode e Base64 UTF-8. Se Windows restituisse spazi/controlli finali o
    # caratteri inattesi, in CI si vedrebbero invece di indovinarli dal testo.
    param([AllowNull()][string]$Value)
    if ($null -eq $Value) { return '<null>' }
    $codepoint = @($Value.ToCharArray() | ForEach-Object { 'U+{0:X4}' -f [int]$_ }) -join ' '
    $base64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Value))
    return ("'{0}' len={1} codepoint=[{2}] utf8-base64={3}" -f $Value, $Value.Length, $codepoint, $base64)
}
function Get-PmTestProperty {
    param($Obj, [string]$Name)
    if ($null -ne $Obj -and $Obj.PSObject.Properties[$Name]) { return [string]$Obj.$Name }
    return ''
}
function Remove-PmTestPrinterAndPort {
    # Rimozione idempotente di stampante e porta di prova.
    #
    # Diagnosi CI: il nome creato/importato e' IP_10.99.99.99, senza virgola
    # o backslash; il messaggio "server/printer name invalid" e' quindi
    # l'errore generico del provider/spooler, non la prova di un nome sporco.
    # Remove-PrinterPort -Name ricostruisce una query CDXML (Name e' anche
    # wildcard) e senza ComputerName puo' perdere la chiave completa
    # dell'istanza MSFT_PrinterPort. Qui si rimuove l'oggetto CIM appena
    # enumerato con -InputObject, che porta con se' Name+ComputerName.
    # Se anche l'oggetto fallisce e nessuna stampante risulta legata alla
    # porta, lo spooler sta trattenendo un riferimento fantasma della
    # stampante appena rimossa: un riavvio dello spooler (solo nel test CI)
    # lo rilascia, poi si re-enumera e si riprova. Alla fine lo stato viene
    # verificato: residui = errore, mai successo dichiarato a vuoto.
    # Con -BestEffort (solo nel finally) l'errore viene dichiarato ma non
    # rilanciato, per non mascherare il fallimento originale del test.
    param([string]$PrinterName, [string]$PortName, [switch]$BestEffort)
    try {
        $spoolerRiavviato = $false
        for ($tentativo = 1; $tentativo -le 20; $tentativo++) {
            $stampante = Get-Printer -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq $PrinterName } | Select-Object -First 1
            if ($stampante) {
                Write-Host ("  cleanup stampante tentativo {0}: Name={1} PortName={2} ComputerName={3}" -f $tentativo, (Format-PmTestNameEncoded ([string]$stampante.Name)), (Format-PmTestNameEncoded (Get-PmTestProperty $stampante 'PortName')), (Format-PmTestNameEncoded (Get-PmTestProperty $stampante 'ComputerName')))
                try { Remove-Printer -InputObject $stampante -Confirm:$false -ErrorAction Stop } catch {
                    Write-Host "  rimozione stampante via oggetto CIM non riuscita ($($_.Exception.Message)), riprovo"
                }
                Start-Sleep -Milliseconds 500
                continue
            }

            $porta = Get-PrinterPort -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq $PortName } | Select-Object -First 1
            if (-not $porta) { break }

            $legate = @(Get-Printer -ErrorAction SilentlyContinue | Where-Object { (Get-PmTestProperty $_ 'PortName') -eq $PortName })
            Write-Host ("  cleanup porta tentativo {0}: Name={1} ComputerName={2} PortMonitor={3} stampanti-legate={4}" -f $tentativo, (Format-PmTestNameEncoded ([string]$porta.Name)), (Format-PmTestNameEncoded (Get-PmTestProperty $porta 'ComputerName')), (Format-PmTestNameEncoded (Get-PmTestProperty $porta 'PortMonitor')), $legate.Count)
            foreach ($legata in $legate) {
                Write-Host ("    porta ancora legata a stampante Name={0}" -f (Format-PmTestNameEncoded ([string]$legata.Name)))
            }
            if ($legate.Count -gt 0) {
                # Una stampante diversa da quella di prova non va cancellata
                # dal test: se resta legata, la verifica finale fallira' con
                # il nome esatto gia' loggato qui sopra.
                Start-Sleep -Milliseconds 500
                continue
            }

            try {
                Remove-PrinterPort -InputObject $porta -Confirm:$false -ErrorAction Stop
            } catch {
                $erroreOggetto = $_.Exception.Message
                Write-Host "  rimozione porta via oggetto CIM non riuscita ($erroreOggetto)"
                # Secondo percorso diagnostico: query esplicita con la chiave
                # completa Name+ComputerName. Se l'oggetto CIM ha ComputerName
                # vuoto (istanza locale), il nome macchina e' quello corrente.
                $computerName = Get-PmTestProperty $porta 'ComputerName'
                if (-not $computerName) { $computerName = $env:COMPUTERNAME }
                try {
                    Remove-PrinterPort -Name ([string]$porta.Name) -ComputerName $computerName -Confirm:$false -ErrorAction Stop
                } catch {
                    Write-Host "  rimozione porta via Name+ComputerName non riuscita ($($_.Exception.Message))"
                    if (-not $spoolerRiavviato -and $tentativo -ge 3) {
                        Write-Host '  nessuna stampante legata ma porta trattenuta: riavvio spooler e re-enumero'
                        Restart-Service Spooler -Force -ErrorAction Stop
                        $spoolerRiavviato = $true
                        for ($attesa = 1; $attesa -le 20 -and (Get-Service Spooler).Status -ne 'Running'; $attesa++) { Start-Sleep -Milliseconds 500 }
                        if ((Get-Service Spooler).Status -ne 'Running') { throw 'spooler non ripartito durante la pulizia della porta di prova' }
                    }
                }
            }
            Start-Sleep -Milliseconds 500
        }
        $stampanteResidua = Get-Printer -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq $PrinterName } | Select-Object -First 1
        if ($stampanteResidua) { throw "stampante di prova ancora presente dopo la rimozione: $(Format-PmTestNameEncoded ([string]$stampanteResidua.Name))" }
        $portaResidua = Get-PrinterPort -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq $PortName } | Select-Object -First 1
        if ($portaResidua) { throw "porta di prova ancora presente dopo la rimozione: Name=$(Format-PmTestNameEncoded ([string]$portaResidua.Name)) ComputerName=$(Format-PmTestNameEncoded (Get-PmTestProperty $portaResidua 'ComputerName'))" }
        $legateResidue = @(Get-Printer -ErrorAction SilentlyContinue | Where-Object { (Get-PmTestProperty $_ 'PortName') -eq $PortName })
        if ($legateResidue.Count -gt 0) { throw "stampanti ancora legate alla porta di prova dopo la rimozione: $($legateResidue.Count)" }
    } catch {
        if ($BestEffort) { Write-Host "  ATTENZIONE pulizia finale incompleta: $($_.Exception.Message)"; return }
        throw
    }
}
try {
Remove-PmTestPrinterAndPort -PrinterName $name -PortName $port
Add-PrinterDriver -Name $drv
Add-PrinterPort -Name $port -PrinterHostAddress '10.99.99.99' -PortNumber 9100
Add-Printer -Name $name -DriverName $drv -PortName $port
Set-Printer -Name $name -Location 'Ufficio test' -Comment 'creata dal test'
$out = Join-Path $env:TEMP ('prn_' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $out | Out-Null
$e = Export-PmPackage -Destination $out -PrinterNames @($name)
if ($e.Stampanti -ne 1 -or $e.Errori -ne 0) { throw "esportazione: $($e.Stampanti) stampanti, $($e.Errori) errori" }
Get-ChildItem $e.Pacchetto -Recurse | ForEach-Object { "  file: " + $_.FullName.Substring($e.Pacchetto.Length) }
$m = Read-PmPackage -PackagePath $e.Pacchetto
$brmFile = Join-Path $e.Pacchetto 'PrintBrm.printerExport'
if ($e.PrintBrmStato -eq 'creato') {
    if ($e.PrintBrm -ne 'PrintBrm.printerExport' -or [string]$m.PrintBrm -ne 'PrintBrm.printerExport' -or [string]$m.PrintBrmStato -ne 'creato' -or -not (Test-Path -LiteralPath $brmFile)) { throw 'PrintBrm dichiarato creato ma file/manifest incoerenti' }
    'PrintBrm: creato e verificato'
} elseif ($e.PrintBrmStato -in 'non disponibile', 'non creato') {
    # Ambiente senza PrintBrm funzionante (Home/CI): fallback dichiarato N/D,
    # pacchetto VM valido e nessun falso file standard.
    if ($e.PrintBrm -or [string]$m.PrintBrm -or [string]$m.PrintBrmStato -ne $e.PrintBrmStato -or (Test-Path -LiteralPath $brmFile)) { throw 'PrintBrm N/D ma file/manifest incoerenti' }
    "PrintBrm: N/D ($($e.PrintBrmStato)), fallback pacchetto VM"
} else { throw "PrintBrmStato inatteso: $($e.PrintBrmStato)" }
if ([string]$m.Stampanti[0].IndirizzoIP -ne '10.99.99.99') { throw 'IP non esportato correttamente' }
# Rimozione rigorosa e verificata: l'import deve ricreare stampante e porta
# da zero, non trovare residui della creazione iniziale.
Remove-PmTestPrinterAndPort -PrinterName $name -PortName $port
$i = Import-PmPackage -PackagePath $e.Pacchetto
if ($i.Importate -ne 1 -or $i.Errori -ne 0) { throw "importazione: $($i.Importate) ok, $($i.Errori) errori" }
$p = Get-Printer -Name $name
if ($p.PortName -ne $port -or $p.DriverName -ne $drv -or $p.Location -ne 'Ufficio test') { throw 'stampante ricreata con dati diversi' }
$portaRicreata = ConvertTo-PmPortaEsistente (Get-PrinterPort -Name $port | Select-Object -First 1)
if ($portaRicreata.Indirizzo -ne '10.99.99.99' -or $portaRicreata.NumeroPorta -ne 9100) { throw "porta ricreata con configurazione diversa: $($portaRicreata.Indirizzo):$($portaRicreata.NumeroPorta)" }
$i2 = Import-PmPackage -PackagePath $e.Pacchetto
if ($i2.Saltate -ne 1 -or $i2.Errori -ne 0) { throw "seconda importazione: $($i2.Saltate) saltate, $($i2.Errori) errori" }
Remove-PmTestPrinterAndPort -PrinterName $name -PortName $port
'ROUND TRIP OK'
}
finally {
    # Pulizia anche se un controllo fallisce a meta': best-effort dichiarato,
    # senza rilanciare e mascherare il fallimento originale (es. import).
    Remove-PmTestPrinterAndPort -PrinterName $name -PortName $port -BestEffort
    if ($out -and (Test-Path -LiteralPath $out)) { Remove-Item -LiteralPath $out -Recurse -Force -ErrorAction SilentlyContinue }
}
