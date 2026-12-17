# =====================================================================
# Nieuwe versie uitbrengen.
#
# Standaard (GitHub bouwt):
#   1. controleert dat alles vastgelegd en gepusht is
#   2. zet de tag v<AppVersie> en pusht die; GitHub (.github\workflows\
#      release.yml) draait dan de tests, bouwt de 32- en 64-bit .exe,
#      ondertekent ze (als SignPath is ingesteld) en maakt de release
#   3. wacht op die bouw, downloadt de release, controleert de controlewaarden
#      en zet beide .exe's met controlewaarde in de netwerkmap (reserve)
#
# Met -Lokaal (als GitHub Actions niet beschikbaar is): de geteste .exe's uit
# Bouw\ worden hier de release (zonder ondertekening en herkomstbewijs).
#
# Nodig: GitHub CLI (gh), ingelogd met "gh auth login", en git.
#   powershell -ExecutionPolicy Bypass -File Hulpmiddelen\maak_release.ps1 [-Lokaal]
# =====================================================================
param([switch]$Lokaal)
$ErrorActionPreference = "Stop"
$Map = Split-Path $PSScriptRoot -Parent
# De 32-bit versie heet Etiketten_autoprinter.exe, de 64-bit versie
# Etiketten_autoprinter_64.exe (zie Update.BronNaam in src\Update.ahk)
$Namen = @("Etiketten_autoprinter.exe", "Etiketten_autoprinter_64.exe")
# Draagbare git/gh (zie docs\ontwikkeling.md) ook vinden als ze niet in PATH staan
$env:Path = "$env:LOCALAPPDATA\Programs\MinGit\cmd;$env:LOCALAPPDATA\Programs\gh\bin;" + $env:Path
foreach ($c in "git", "gh") { if (!(Get-Command $c -ErrorAction SilentlyContinue)) { throw "$c niet gevonden" } }
Push-Location $Map
try {
    $Versie = ([regex]::Match((Get-Content Etiketten_autoprinter.ahk -Raw), 'global AppVersie := "([^"]+)"')).Groups[1].Value
    if (!$Versie) { throw "AppVersie niet gevonden" }
    $Tag = "v$Versie"
    Write-Host "Versie $Versie"

    # Netwerkmap (= deze projectmap) bijwerken: reserve als GitHub niet
    # bereikbaar is, voor computers die vanaf de netwerkmap starten en voor
    # versies van voor 6.10. Eerst de controlewaarde weg, zodat niemand een
    # half gekopieerde .exe installeert.
    function NaarNetwerkmap($Exe, $Hash) {
        $Doel = Join-Path $Map (Split-Path $Exe -Leaf)
        if (Test-Path "$Doel.sha256") { [IO.File]::Delete("$Doel.sha256") }
        Copy-Item $Exe $Doel -Force
        if ((Get-FileHash $Doel -Algorithm SHA256).Hash.ToLower() -ne $Hash) { throw "Kopie van $(Split-Path $Exe -Leaf) in de netwerkmap klopt niet; controlewaarde niet gezet" }
        [IO.File]::WriteAllText("$Doel.sha256", $Hash, (New-Object Text.UTF8Encoding $false))
        Write-Host "Netwerkmap: $(Split-Path $Exe -Leaf) bijgewerkt naar $Versie."
    }

    if ($Lokaal) {
        $Bestanden = @()
        $Hashes = @{}
        foreach ($n in $Namen) {
            $Exe = Join-Path $Map "Bouw\$n"
            if (!(Test-Path $Exe)) { throw "Geen $Exe. Compileer eerst naar Bouw\ (32-bit: AutoHotkey32.exe, 64-bit: AutoHotkey64.exe)." }
            $Fv = (Get-Item $Exe).VersionInfo.FileVersion
            if ($Fv -ne $Versie -and -not $Fv.StartsWith("$Versie.")) { throw "Bouw\$n bevat niet versie $Versie (maar $Fv)" }
            $Hashes[$Exe] = (Get-FileHash $Exe -Algorithm SHA256).Hash.ToLower()
            [IO.File]::WriteAllText("$Exe.sha256", $Hashes[$Exe], (New-Object Text.UTF8Encoding $false))
            $Bestanden += $Exe, "$Exe.sha256"
        }
        & "$PSScriptRoot\release_tekst.ps1" -Versie $Versie -Uit "$env:TEMP\etiketten_notes.md"
        gh release create $Tag @Bestanden --title "Versie $Versie" --notes-file "$env:TEMP\etiketten_notes.md"
        if ($LASTEXITCODE) { throw "gh release create mislukt" }
        foreach ($Exe in $Hashes.Keys) { NaarNetwerkmap $Exe $Hashes[$Exe] }
        return
    }

    # 1. Alles vastgelegd en gepusht?
    if (git status --porcelain) { throw "Er zijn nog niet vastgelegde wijzigingen (git status). Eerst committen." }
    git fetch -q origin
    if ((git rev-parse HEAD) -ne (git rev-parse origin/main)) { throw "main is niet gelijk aan GitHub. Eerst pushen (git push)." }
    if (git tag -l $Tag) { throw "Tag $Tag bestaat al. Verhoog AppVersie." }

    # 2. Tag zetten: GitHub bouwt
    git tag -a $Tag -m "Versie $Versie"
    git push -q origin $Tag
    Write-Host "Tag $Tag gepusht; GitHub bouwt nu de release..."
    Start-Sleep 10
    $Run = gh run list --workflow release.yml --branch $Tag --limit 1 --json databaseId --jq ".[0].databaseId"
    if ($Run) { gh run watch $Run --exit-status | Out-Null; if ($LASTEXITCODE) { throw "De bouw op GitHub is mislukt: gh run view $Run --log-failed" } }

    # 3. Release downloaden en in de netwerkmap zetten
    $Dl = Join-Path $env:TEMP "etiketten_release_$Versie"
    if (Test-Path $Dl) { Get-ChildItem $Dl | ForEach-Object { [IO.File]::Delete($_.FullName) } }
    gh release download $Tag --dir $Dl --pattern "Etiketten_autoprinter*.exe*" --clobber
    $Repo = gh repo view --json nameWithOwner --jq .nameWithOwner
    foreach ($n in $Namen) {
        $Exe = Join-Path $Dl $n
        if (!(Test-Path $Exe)) { throw "$n ontbreekt in de release" }
        $Hash = (Get-FileHash $Exe -Algorithm SHA256).Hash.ToLower()
        if ($Hash -ne (Get-Content "$Exe.sha256" -Raw).Trim()) { throw "Controlewaarde van $n in de release klopt niet" }
        $Sig = Get-AuthenticodeSignature $Exe
        Write-Host ("$($n): handtekening " + $(if ($Sig.Status -eq "Valid") { $Sig.SignerCertificate.Subject } else { "geen (" + $Sig.Status + ")" }))
        gh attestation verify $Exe --repo $Repo | Out-Null
        Write-Host ("$($n): herkomstbewijs " + $(if ($LASTEXITCODE) { "NIET bevestigd" } else { "bevestigd (gebouwd door GitHub uit deze repository)" }))
        NaarNetwerkmap $Exe $Hash
    }
    Write-Host "Klaar: release $Tag staat op GitHub en in de netwerkmap."
} finally { Pop-Location }
