# Test della logica pura del motore: validazione pacchetti e scelta porta.
# Eseguibili anche fuori da Windows. Uscita: 0 = tutti superati, 1 = fallimenti.
$ErrorActionPreference = 'Stop'
$t = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\VMPrinter.Engine.psm1'), [System.Text.Encoding]::UTF8)
Import-Module (New-Module -Name 'VMPrinter.Engine' -ScriptBlock ([scriptblock]::Create($t))) -Force

$script:Ok = 0; $script:Ko = 0
function Assert-Eq($Nome, $Atteso, $Ottenuto) {
    if ("$Atteso" -eq "$Ottenuto") { $script:Ok++; Write-Host "  ok  $Nome" }
    else { $script:Ko++; Write-Host "  KO  $Nome (atteso '$Atteso', ottenuto '$Ottenuto')" }
}
function Assert-Problemi($Nome, $Manifest) {
    $n = @(Test-PmPackage -PackagePath $pkg -Manifest $Manifest).Count
    if ($n -ge 1) { $script:Ok++; Write-Host "  ok  $Nome ($n problemi)" }
    else { $script:Ko++; Write-Host "  KO  $Nome (atteso almeno 1 problema)" }
}

$base = Join-Path ([System.IO.Path]::GetTempPath()) ('pmtest_' + [guid]::NewGuid().ToString('N'))
$pkg = Join-Path $base 'pacchetto'
New-Item -ItemType Directory -Path (Join-Path $pkg 'Drivers\hp') -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $pkg 'Settings') -Force | Out-Null
New-Item -ItemType File -Path (Join-Path $pkg 'Drivers\hp\hp.inf') | Out-Null
New-Item -ItemType File -Path (Join-Path $pkg 'Settings\hp.dat') | Out-Null
try {
    Write-Host 'Test-PmPercorsoNelPacchetto'
    Assert-Eq 'relativo interno' 'True' (Test-PmPercorsoNelPacchetto -PackagePath $pkg -Relativo 'Drivers\hp')
    Assert-Eq 'uscita con ..' 'False' (Test-PmPercorsoNelPacchetto -PackagePath $pkg -Relativo '..\fuori')
    Assert-Eq 'assoluto' 'False' (Test-PmPercorsoNelPacchetto -PackagePath $pkg -Relativo '/etc/passwd')
    Assert-Eq 'vuoto' 'False' (Test-PmPercorsoNelPacchetto -PackagePath $pkg -Relativo '')

    function Nuovo-Manifest($Stampanti) { [pscustomobject]@{ Magic = 'VMPRN'; Stampanti = $Stampanti } }
    function Stampante($Pk, $Sf) { [pscustomobject]@{ Nome = 'HP Ufficio'; Tipo = 'IP'; Driver = 'HP Universal'; Porta = 'IP_10.0.0.5'; IndirizzoIP = '10.0.0.5'; NumeroPorta = 9100; Protocollo = 'RAW'; CodaLpr = ''; Snmp = $false; Condivisa = $false; NomeCondivisione = ''; Posizione = ''; Commento = ''; Predefinita = $true; PacchettoDriver = $Pk; FileImpostazioni = $Sf } }
    function StampanteModificata($Campo, $Valore) { $p = Stampante 'hp' 'hp.dat'; $p.$Campo = $Valore; return $p }

    Write-Host 'Test-PmPackage'
    Assert-Eq 'pacchetto valido' '0' (@(Test-PmPackage -PackagePath $pkg -Manifest (Nuovo-Manifest @(Stampante 'hp' 'hp.dat'))).Count)
    Assert-Eq 'driver che esce dal pacchetto' '1' (@(Test-PmPackage -PackagePath $pkg -Manifest (Nuovo-Manifest @(Stampante '..\evil' ''))).Count)
    Assert-Eq 'driver con separatore' '1' (@(Test-PmPackage -PackagePath $pkg -Manifest (Nuovo-Manifest @(Stampante 'a\b' ''))).Count)
    Assert-Eq 'cartella driver assente' '1' (@(Test-PmPackage -PackagePath $pkg -Manifest (Nuovo-Manifest @(Stampante 'kyocera' ''))).Count)
    New-Item -ItemType Directory -Path (Join-Path $pkg 'Drivers\vuota') -Force | Out-Null
    Assert-Eq 'cartella driver senza .inf' '1' (@(Test-PmPackage -PackagePath $pkg -Manifest (Nuovo-Manifest @(Stampante 'vuota' ''))).Count)
    Assert-Eq 'impostazioni estensione errata' '1' (@(Test-PmPackage -PackagePath $pkg -Manifest (Nuovo-Manifest @(Stampante '' 'hp.exe'))).Count)
    Assert-Eq 'impostazioni assenti' '1' (@(Test-PmPackage -PackagePath $pkg -Manifest (Nuovo-Manifest @(Stampante '' 'manca.dat'))).Count)
    Assert-Eq 'impostazioni con percorso' '1' (@(Test-PmPackage -PackagePath $pkg -Manifest (Nuovo-Manifest @(Stampante '' '..\hp.dat'))).Count)

    Write-Host 'Test-PmPackage campi'
    Assert-Problemi 'nome mancante' (Nuovo-Manifest @(StampanteModificata 'Nome' ''))
    Assert-Problemi 'tipo sconosciuto' (Nuovo-Manifest @(StampanteModificata 'Tipo' 'Magica'))
    Assert-Problemi 'tipo virtuale non importabile' (Nuovo-Manifest @(StampanteModificata 'Tipo' 'Virtuale'))
    Assert-Problemi 'driver mancante' (Nuovo-Manifest @(StampanteModificata 'Driver' ''))
    Assert-Problemi 'porta mancante' (Nuovo-Manifest @(StampanteModificata 'Porta' ''))
    Assert-Problemi 'IP non valido' (Nuovo-Manifest @(StampanteModificata 'IndirizzoIP' '999.1.1.1/evil'))
    Assert-Problemi 'numero porta fuori intervallo' (Nuovo-Manifest @(StampanteModificata 'NumeroPorta' 70000))
    Assert-Problemi 'protocollo sconosciuto' (Nuovo-Manifest @(StampanteModificata 'Protocollo' 'FTP'))
    $lpr = StampanteModificata 'Protocollo' 'LPR'
    Assert-Problemi 'LPR senza coda' (Nuovo-Manifest @($lpr))
    Assert-Problemi 'booleano non valido' (Nuovo-Manifest @(StampanteModificata 'Condivisa' 'forse'))
    $dup = Stampante 'hp' 'hp.dat'
    Assert-Problemi 'nome duplicato' (Nuovo-Manifest @((Stampante 'hp' 'hp.dat'), $dup))
    $condivisa = Stampante '' ''; $condivisa.Tipo = 'Condivisa'; $condivisa.Nome = 'StampanteServer'
    Assert-Problemi 'condivisa senza UNC' (Nuovo-Manifest @($condivisa))
    $condivisa.Nome = '\\server\stampante'
    Assert-Eq 'condivisa UNC valida' '0' (@(Test-PmPackage -PackagePath $pkg -Manifest (Nuovo-Manifest @($condivisa))).Count)
    $def = Nuovo-Manifest @(Stampante 'hp' 'hp.dat'); $def | Add-Member NoteProperty Predefinita 'Altra'
    Assert-Problemi 'predefinita assente elenco' $def
    Assert-Problemi 'manifest senza stampanti' ([pscustomobject]@{ Magic = 'VMPRN' })

    Write-Host 'PrintBrm opzionale'
    $o = Resolve-PmPrintBrmOutcome -Richiesto $false -Disponibile $false -Riuscito $false
    Assert-Eq 'PrintBrm escluso' 'escluso' $o.Stato; Assert-Eq 'PrintBrm escluso non errore' 'False' $o.ContaErrore
    $o = Resolve-PmPrintBrmOutcome -Richiesto $true -Disponibile $false -Riuscito $false
    Assert-Eq 'PrintBrm assente N/D' 'non disponibile' $o.Stato; Assert-Eq 'PrintBrm assente non errore' 'False' $o.ContaErrore
    $o = Resolve-PmPrintBrmOutcome -Richiesto $true -Disponibile $true -Riuscito $false
    Assert-Eq 'PrintBrm fallito N/D' 'non creato' $o.Stato; Assert-Eq 'PrintBrm fallito non errore pacchetto' 'False' $o.ContaErrore
    $o = Resolve-PmPrintBrmOutcome -Richiesto $true -Disponibile $true -Riuscito $true
    Assert-Eq 'PrintBrm creato' 'creato' $o.Stato; Assert-Eq 'PrintBrm creato non errore' 'False' $o.ContaErrore

    Write-Host 'Packaging'
    $root = Split-Path -Parent $PSScriptRoot
    $build = Get-Content -LiteralPath (Join-Path $root 'Build.ps1') -Raw
    $portable = Get-Content -LiteralPath (Join-Path $root 'Make-Portable.ps1') -Raw
    $installer = Get-Content -LiteralPath (Join-Path $root 'installer.iss') -Raw
    $workflow = Get-Content -LiteralPath (Join-Path (Join-Path (Join-Path $root '.github') 'workflows') 'build.yml') -Raw
    Assert-Eq 'zip include LICENSE e Avvia-GUI' 'True' ($build -match "'LICENSE'" -and $build -match "'Avvia-GUI.cmd'")
    Assert-Eq 'build genera SHA256' 'True' ($build -match 'Write-Sha256')
    Assert-Eq 'portatile include LICENSE e genera SHA256' 'True' ($portable -match "Name -eq 'LICENSE'" -and $portable -match '\.sha256')
    Assert-Eq 'installer include LICENSE' 'True' ($installer -match 'LicenseFile=.*LICENSE' -and $installer -match 'Source:.*LICENSE')
    Assert-Eq 'release tag include cmd e SHA256' 'True' ($workflow -match 'VMPrinterManager_Portable\.cmd\.sha256' -and $workflow -match 'VMPrinterManager_Setup_\*\.exe\.sha256')

    Write-Host 'Get-PmPortaDaUsare'
    $s = Get-PmPortaDaUsare -PortaDesiderata 'IP_10.0.0.5' -IpDesiderato '10.0.0.5' -PorteEsistenti @{}
    Assert-Eq 'porta nuova: nome' 'IP_10.0.0.5' $s.Nome; Assert-Eq 'porta nuova: crea' 'True' $s.Crea
    $s = Get-PmPortaDaUsare -PortaDesiderata 'IP_10.0.0.5' -IpDesiderato '10.0.0.5' -PorteEsistenti @{ 'IP_10.0.0.5' = '10.0.0.5' }
    Assert-Eq 'stesso IP: riusa' 'False' $s.Crea; Assert-Eq 'stesso IP: nessun avviso' '' $s.Avviso
    $s = Get-PmPortaDaUsare -PortaDesiderata 'IP_10.0.0.5' -IpDesiderato '10.0.0.5' -PorteEsistenti @{ 'IP_10.0.0.5' = '10.0.0.9' }
    Assert-Eq 'IP diverso: nuova porta' 'IP_10.0.0.5-VM' $s.Nome; Assert-Eq 'IP diverso: crea' 'True' $s.Crea
    if ($s.Avviso) { Assert-Eq 'IP diverso: avviso presente' 'True' 'True' } else { Assert-Eq 'IP diverso: avviso presente' 'True' 'False' }
    $s = Get-PmPortaDaUsare -PortaDesiderata 'IP_10.0.0.5' -IpDesiderato '10.0.0.5' -PorteEsistenti @{ 'IP_10.0.0.5' = '10.0.0.9'; 'IP_10.0.0.5-VM' = '10.0.0.5' }
    Assert-Eq 'porta -VM gia corretta: riusa' 'False' $s.Crea; Assert-Eq 'porta -VM gia corretta: nome' 'IP_10.0.0.5-VM' $s.Nome
}
finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host ("Risultato: {0} superati, {1} falliti" -f $script:Ok, $script:Ko)
if ($script:Ko -gt 0) { exit 1 } else { exit 0 }
