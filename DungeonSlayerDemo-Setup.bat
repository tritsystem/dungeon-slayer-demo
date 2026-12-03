@echo off
rem Dungeon Slayer demo: one file. Double-click it, type your code; the game is put in a DungeonSlayerDemo folder next to this file.
rem Run it again later to fetch updates.
set "DS_HERE=%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$s = Get-Content -Raw -LiteralPath '%~f0'; Invoke-Expression ($s.Substring($s.LastIndexOf('#PS-BEGIN')))"
if errorlevel 1 pause
exit /b
#PS-BEGIN
# Dungeon Slayer demo: download, unlock with your code, and put the game in a folder next to this script.
# Needs Windows 10 or 11, about 26 GB free, and the code you were given.
#   Right-click > Run with PowerShell, or run Get-DungeonSlayerDemo.bat
$Code = "$env:DS_CODE"; $Dest = ""; $NoPause = ($env:DS_NOPAUSE -eq "1")
$Base = "https://github.com/tritsystem/dungeon-slayer-demo/releases/download/demo-1"; if ($env:DS_BASE) { $Base = $env:DS_BASE }; if ($env:DS_DEST) { $Dest = $env:DS_DEST }
$ErrorActionPreference = "Stop"
if ($Dest -eq "") { $Dest = Join-Path $env:DS_HERE "DungeonSlayerDemo" }
New-Item -ItemType Directory -Force $Dest | Out-Null
$Tmp = Join-Path $Dest "_download"
New-Item -ItemType Directory -Force $Tmp | Out-Null

function Get-Part([string]$Name) {
    $out = Join-Path $Tmp $Name
    & curl.exe -L --fail --retry 8 --retry-delay 5 -C - -o $out "$Base/$Name"
    if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne 33) { throw "Download failed: $Name (curl $LASTEXITCODE)" }
    return $out
}

function Hex([byte[]]$b) { return -join ($b | ForEach-Object { $_.ToString("x2") }) }
function FromHex([string]$s) { $b = New-Object byte[] ($s.Length / 2); for ($i = 0; $i -lt $b.Length; $i++) { $b[$i] = [Convert]::ToByte($s.Substring($i * 2, 2), 16) }; return $b }

Write-Host "Dungeon Slayer demo" -ForegroundColor Yellow
$manifest = Get-Content (Get-Part "manifest.json") -Raw | ConvertFrom-Json
if ($Code -eq "") { $Code = Read-Host "Enter your code" }
$Code = $Code.Trim().ToUpper()
$kdf = New-Object Security.Cryptography.Rfc2898DeriveBytes($Code, (FromHex $manifest.salt), [int]$manifest.iterations, [Security.Cryptography.HashAlgorithmName]::SHA256)
$key = $kdf.GetBytes(32)
$sha = [Security.Cryptography.SHA256]::Create()
if ((Hex $sha.ComputeHash($key)) -ne $manifest.key_check) { Write-Host "That code is not right." -ForegroundColor Red; if (-not $NoPause) { Read-Host "Press Enter to close" }; exit 1 }

# Decrypts one part (16-byte IV, then AES-256-CBC) onto the end of $OutStream; returns the SHA-256 of what it wrote.
function Unlock-Part([string]$Path, [IO.Stream]$OutStream) {
    $in = [IO.File]::OpenRead($Path)
    try {
        $iv = New-Object byte[] 16
        [void]$in.Read($iv, 0, 16)
        $aes = [Security.Cryptography.Aes]::Create()
        $aes.Mode = [Security.Cryptography.CipherMode]::CBC
        $aes.Padding = [Security.Cryptography.PaddingMode]::PKCS7
        $aes.Key = $key
        $aes.IV = $iv
        $cs = New-Object Security.Cryptography.CryptoStream($in, $aes.CreateDecryptor(), [Security.Cryptography.CryptoStreamMode]::Read)
        $h = [Security.Cryptography.SHA256]::Create()
        $buf = New-Object byte[] (8MB)
        while (($n = $cs.Read($buf, 0, $buf.Length)) -gt 0) {
            $OutStream.Write($buf, 0, $n)
            [void]$h.TransformBlock($buf, 0, $n, $null, 0)
        }
        [void]$h.TransformFinalBlock($buf, 0, 0)
        return (Hex $h.Hash)
    } finally { $in.Close() }
}

$pck = Join-Path $Dest $manifest.pck
$state = Join-Path $Dest "installed.txt"          # kept: running this again later fetches only what is new (updates)
$old = Join-Path $Tmp "done.txt"
if ((Test-Path $old) -and -not (Test-Path $state)) { Copy-Item $old $state }
$done = @()
if (Test-Path $state) { $done = @(Get-Content $state) }
$parts = @($manifest.parts)
# An install made before this script kept its list: the game is whole (its pack is the right size), so only updates are owed.
if ($done.Count -eq 0 -and (Test-Path $pck) -and ((Get-Item $pck).Length -eq [int64]$manifest.pck_size) -and (Test-Path (Join-Path $Dest "DungeonSlayerDemo.exe"))) {
    $done = @($parts | Where-Object { $_.kind -ne "patch" } | ForEach-Object { $_.name })
    Set-Content $state $done
}
$i = 0
foreach ($p in $parts) {
    $i++
    if ($done -contains $p.name) { continue }
    Write-Host ("[{0}/{1}] {2}  ({3:N0} MB)" -f $i, $parts.Count, $p.name, ($p.size / 1MB))
    $file = Get-Part $p.name
    if ($p.kind -eq "zip") {
        $zip = Join-Path $Tmp "files.zip"
        $o = [IO.File]::Create($zip)
        try { $got = Unlock-Part $file $o } finally { $o.Close() }
        if ($got -ne $p.sha256) { throw "Part $($p.name) did not verify. Delete the _download folder and run again." }
        Expand-Archive -Path $zip -DestinationPath $Dest -Force
        Remove-Item $zip
    } elseif ($p.kind -eq "patch") {
        $pdir = Join-Path $Dest "patches"                 # an update: a small pack the game loads over its own at start
        New-Item -ItemType Directory -Force $pdir | Out-Null
        $target = Join-Path $pdir $p.file
        $o = [IO.File]::Create($target)
        try { $got = Unlock-Part $file $o } finally { $o.Close() }
        if ($got -ne $p.sha256) { Remove-Item $target; throw "Update $($p.name) did not verify. Run again." }
    } else {
        $o = [IO.File]::Open($pck, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::Write)
        try {
            $before = [int64]0
            foreach ($q in $parts) { if ($q.name -eq $p.name) { break }; if ($q.kind -eq "pck") { $before += [int64]$q.size } }
            $o.SetLength($before)                      # (a part cut off half-way last time is written again from its start)
            [void]$o.Seek(0, [IO.SeekOrigin]::End)
            $got = Unlock-Part $file $o
        } finally { $o.Close() }
        if ($got -ne $p.sha256) { throw "Part $($p.name) did not verify. Run again: it will fetch that part afresh."; }
    }
    Remove-Item $file
    Add-Content $state $p.name
}
if ((Get-Item $pck).Length -ne [int64]$manifest.pck_size) { throw "The game pack is the wrong size. Delete the DungeonSlayerDemo folder and run again." }
Remove-Item $Tmp -Recurse -Force
Write-Host ""
Write-Host "Up to date. Start the game with:  $Dest\DungeonSlayerDemo.exe" -ForegroundColor Green
if (-not $NoPause) { Read-Host "Press Enter to close" }
