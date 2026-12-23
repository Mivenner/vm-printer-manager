# Test reale su Windows: crea una stampante IP di prova, esporta, rimuove, importa, verifica. Richiede amministratore.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$t = [System.IO.File]::ReadAllText((Join-Path $root 'VMPrinter.Engine.psm1'), [System.Text.Encoding]::UTF8)
Import-Module (New-Module -Name 'VMPrinter.Engine' -ScriptBlock ([scriptblock]::Create($t))) -Force
Initialize-PmCallbacks -OnLog { param($l, $m) Write-Host "  [$l] $m" }
"PowerShell " + $PSVersionTable.PSVersion.ToString()
Start-Service Spooler -ErrorAction SilentlyContinue
$name = 'VMTEST Stampante IP'; $drv = 'Generic / Text Only'; $port = 'IP_10.99.99.99'
try {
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
Remove-Printer -Name $name; Remove-PrinterPort -Name $port
if (Get-Printer -Name $name -ErrorAction SilentlyContinue) { throw 'stampante non rimossa' }
$i = Import-PmPackage -PackagePath $e.Pacchetto
if ($i.Importate -ne 1 -or $i.Errori -ne 0) { throw "importazione: $($i.Importate) ok, $($i.Errori) errori" }
$p = Get-Printer -Name $name
if ($p.PortName -ne $port -or $p.DriverName -ne $drv -or $p.Location -ne 'Ufficio test') { throw 'stampante ricreata con dati diversi' }
$portaRicreata = ConvertTo-PmPortaEsistente (Get-PrinterPort -Name $port | Select-Object -First 1)
if ($portaRicreata.Indirizzo -ne '10.99.99.99' -or $portaRicreata.NumeroPorta -ne 9100) { throw "porta ricreata con configurazione diversa: $($portaRicreata.Indirizzo):$($portaRicreata.NumeroPorta)" }
$i2 = Import-PmPackage -PackagePath $e.Pacchetto
if ($i2.Saltate -ne 1 -or $i2.Errori -ne 0) { throw "seconda importazione: $($i2.Saltate) saltate, $($i2.Errori) errori" }
Remove-Printer -Name $name; Remove-PrinterPort -Name $port
'ROUND TRIP OK'
}
finally {
    # Pulizia garantita anche se un controllo fallisce a meta'
    Remove-Printer -Name $name -ErrorAction SilentlyContinue
    Remove-PrinterPort -Name $port -ErrorAction SilentlyContinue
    if ($out -and (Test-Path -LiteralPath $out)) { Remove-Item -LiteralPath $out -Recurse -Force -ErrorAction SilentlyContinue }
}
