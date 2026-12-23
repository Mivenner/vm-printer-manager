#Requires -Version 5.1
<# Compila VMPrinterManager.exe (PS2EXE) e, se presente Inno Setup 6, l'installer. Eseguire in Windows PowerShell 5.1 come amministratore. #>
[CmdletBinding()] param([switch]$SkipInstaller, [string]$Version = '')
$ErrorActionPreference = 'Stop'
$src = $PSScriptRoot; $dist = Join-Path $src 'dist'
if (-not $Version) {
    # La versione vive in un solo punto: il motore.
    $m = Select-String -LiteralPath (Join-Path $src 'VMPrinter.Engine.psm1') -Pattern "Version\s*=\s*'([0-9.]+)'" | Select-Object -First 1
    if (-not $m) { throw 'Versione non trovata in VMPrinter.Engine.psm1' }
    $Version = $m.Matches[0].Groups[1].Value
}
if (Test-Path -LiteralPath $dist) { Remove-Item -LiteralPath $dist -Recurse -Force }
New-Item -ItemType Directory -Path $dist -Force | Out-Null
function Write-Sha256([string]$File) { $h = (Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash.ToLowerInvariant(); [IO.File]::WriteAllText($File + '.sha256', ($h + '  ' + (Split-Path -Leaf $File) + "`n"), [Text.Encoding]::ASCII); Write-Host "[+] SHA256 $h  $(Split-Path -Leaf $File)" }
& (Join-Path $src 'Tests\Test-Syntax.ps1')
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
if (-not (Get-Module -ListAvailable -Name ps2exe)) { Install-Module -Name ps2exe -Scope CurrentUser -Force -AllowClobber }
Import-Module ps2exe -Force
$exe = Join-Path $dist 'VMPrinterManager.exe'
Invoke-PS2EXE -InputFile (Join-Path $src 'VMPrinter.GUI.ps1') -OutputFile $exe -IconFile (Join-Path $src 'app.ico') -NoConsole -RequireAdmin -STA -x64 `
    -Title 'VM Printer Manager' -Description 'Esportazione e importazione stampanti Windows' -Company 'vm technology' -Product 'VM Printer Manager' -Copyright "(c) $(Get-Date -Format yyyy) vm technology" -Version "$Version.0"
foreach ($f in 'VMPrinter.Engine.psm1', 'VMPrinter.CLI.ps1', 'VMPrinter.GUI.ps1', 'GUI.xaml', 'logo.png', 'app.ico', 'README.md', 'LICENSE', 'RELEASE-NOTES.md', 'Avvia-CLI.cmd', 'Avvia-GUI.cmd') { $p = Join-Path $src $f; if (Test-Path $p) { Copy-Item $p $dist -Recurse -Force } }
$zip = Join-Path $dist "VMPrinterManager_Portable_$Version.zip"
Compress-Archive -Path (Join-Path $dist '*') -DestinationPath $zip -Force
Write-Sha256 $zip
Write-Host "[+] Compilazione completata: $dist"
if ($SkipInstaller) { return }
$iscc = @("${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe", "$env:ProgramFiles\Inno Setup 6\ISCC.exe", "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $iscc) { Write-Warning 'Inno Setup 6 non trovato: salto l''installer.'; return }
& $iscc "/DMyAppVersion=$Version" "/DSourceDir=$dist" "/O$dist" (Join-Path $src 'installer.iss')
if ($LASTEXITCODE -ne 0) { throw "ISCC ha restituito $LASTEXITCODE" }
$setup = Get-ChildItem -LiteralPath $dist -Filter 'VMPrinterManager_Setup_*.exe' | Select-Object -First 1
if (-not $setup) { throw 'Installer non trovato dopo ISCC.' }
Write-Sha256 $setup.FullName
Write-Host "[+] Installer creato in $dist"
