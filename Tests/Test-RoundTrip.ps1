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
function Remove-PmTestPrinterAndPort {
    # Rimozione idempotente di stampante e porta di prova.
    # Remove-Printer puo' ritornare mentre lo spooler sta ancora rilasciando
    # la stampante: rimuovere subito la porta in quel momento (o quando la
    # porta e' gia' sparita) fa fallire Remove-PrinterPort con HRESULT
    # "server/printer name invalid". Qui si attende la sparizione reale,
    # si re-enumera la porta usando il nome effettivo restituito da Windows
    # e alla fine si verifica lo stato: se qualcosa resta, e' un errore.
    # Con -BestEffort (solo nel finally) l'errore viene dichiarato ma non
    # rilanciato, per non mascherare il fallimento originale del test.
    param([string]$PrinterName, [string]$PortName, [switch]$BestEffort)
    try {
        for ($tentativo = 1; $tentativo -le 20; $tentativo++) {
            $stampante = Get-Printer -Name $PrinterName -ErrorAction SilentlyContinue | Select-Object -First 1
            if (-not $stampante) { break }
            try { Remove-Printer -Name $stampante.Name -ErrorAction Stop } catch {
                if ($tentativo -eq 20) { throw }
                Write-Host "  rimozione stampante non ancora riuscita ($($_.Exception.Message)), riprovo"
            }
            Start-Sleep -Milliseconds 500
        }
        if (Get-Printer -Name $PrinterName -ErrorAction SilentlyContinue) { throw "stampante di prova '$PrinterName' ancora presente dopo la rimozione" }
        for ($tentativo = 1; $tentativo -le 20; $tentativo++) {
            $porta = Get-PrinterPort -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq $PortName } | Select-Object -First 1
            if (-not $porta) { break }
            try { Remove-PrinterPort -Name $porta.Name -ErrorAction Stop } catch {
                # La porta puo' sparire tra enumerazione e rimozione: in quel
                # caso il giro successivo la vede assente e chiude pulito.
                if ($tentativo -eq 20) { throw }
                Write-Host "  rimozione porta non ancora riuscita ($($_.Exception.Message)), riprovo"
            }
            Start-Sleep -Milliseconds 500
        }
        $portaResidua = Get-PrinterPort -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq $PortName } | Select-Object -First 1
        if ($portaResidua) { throw "porta di prova '$PortName' ancora presente dopo la rimozione" }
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
