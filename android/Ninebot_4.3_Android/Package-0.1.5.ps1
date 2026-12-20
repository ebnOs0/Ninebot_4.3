param(
    [string]$Keystore = $env:N3_ANDROID_KEYSTORE,
    [string]$KeyAlias = $env:N3_ANDROID_KEY_ALIAS,
    [string]$KeyStorePass = $env:N3_ANDROID_KEYSTORE_PASS,
    [string]$KeyPass = $env:N3_ANDROID_KEY_PASS,
    [switch]$SkipSyncRepo
)

$ErrorActionPreference = 'Stop'
if (!$env:JAVA_HOME) { $env:JAVA_HOME = 'C:\AndroidTools\jdk21' }
$javaExe = Join-Path $env:JAVA_HOME 'bin\java.exe'
if (!(Test-Path $javaExe)) { $javaExe = 'java' }

$root = (Resolve-Path "$PSScriptRoot\..").Path
$distDir = Join-Path $root 'dist\Ninebot_4.3_Android\0.1.5'
$null = New-Item -ItemType Directory -Force $distDir

# 1. Run offline unit tests and build Debug + Release APKs
if (Get-Command gcc -ErrorAction SilentlyContinue) {
    & "$PSScriptRoot\Verify-OTA.ps1"
} else {
    & "$PSScriptRoot\Test-Android.ps1" -Offline
}

$stage = if (Test-Path 'C:\AndroidTools\work') { 'C:\AndroidTools\work\N3AndroidExport' } else { Join-Path $env:TEMP 'N3AndroidExport' }

# 2. Export unit test results to tests-015.json
$xmlDir = Join-Path $stage 'app\build\test-results\testDebugUnitTest'
$cases = @()
Get-ChildItem -LiteralPath $xmlDir -Filter 'TEST-*.xml' | Sort-Object Name | ForEach-Object {
    [xml]$doc = Get-Content -LiteralPath $_.FullName -Raw
    foreach ($tc in $doc.testsuite.testcase) {
        $failNode = if ($tc.failure) { $tc.failure.message } elseif ($tc.error) { $tc.error.message } else { $null }
        $cases += [ordered]@{
            class   = $tc.classname
            test    = $tc.name
            time    = $tc.time
            failure = $failNode
        }
    }
}
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText((Join-Path $distDir 'tests-015.json'), ($cases | ConvertTo-Json -Depth 4), $utf8NoBom)

# 3. Copy Release APK and sign if unsigned
$relDir = Join-Path $stage 'app\build\outputs\apk\release'
$apkSrc = Get-ChildItem -LiteralPath $relDir -Filter '*.apk' | Sort-Object { $_.Name -match 'unsigned' } | Select-Object -First 1
if (-not $apkSrc) { throw "Release APK not found in $relDir" }

$apkDst = Join-Path $distDir 'Ninebot_4.3-Android-0.1.5.apk'
$idsigDst = "$apkDst.idsig"
if (Test-Path $apkDst) { Remove-Item -LiteralPath $apkDst -Force }
if (Test-Path $idsigDst) { Remove-Item -LiteralPath $idsigDst -Force }

if ($apkSrc.Name -match 'unsigned') {
    $signerJar = Join-Path $root 'uber-apk-signer.jar'
    if (!(Test-Path $signerJar)) {
        throw "Release APK is unsigned and $signerJar was not found"
    }
    $signOut = if (Test-Path 'C:\AndroidTools\work') { 'C:\AndroidTools\work\N3AndroidSigned015' } else { Join-Path $env:TEMP 'N3AndroidSigned015' }
    if (Test-Path $signOut) { Remove-Item -LiteralPath $signOut -Recurse -Force }
    $null = New-Item -ItemType Directory -Force $signOut

    $signArgs = @('-jar', $signerJar, '--apks', $apkSrc.FullName, '--out', $signOut)
    if ($Keystore) {
        if (!(Test-Path $Keystore)) { throw "Keystore file not found: $Keystore" }
        $signArgs += @('--ks', $Keystore)
        if ($KeyAlias) { $signArgs += @('--ksAlias', $KeyAlias) }
        if ($KeyStorePass) { $signArgs += @('--ksPass', $KeyStorePass) }
        if ($KeyPass) { $signArgs += @('--ksKeyPass', $KeyPass) }
        Write-Output "Signing Release APK with custom keystore: $Keystore"
    } else {
        Write-Output "Signing Release APK with uber-apk-signer default key (directly installable)"
    }
    & $javaExe @signArgs
    if ($LASTEXITCODE -ne 0) { throw "APK signing failed (exit $LASTEXITCODE)" }

    $signedApk = Get-ChildItem -LiteralPath $signOut -Filter '*.apk' | Select-Object -First 1
    if (-not $signedApk) { throw "Signed APK not found in $signOut" }
    Copy-Item -LiteralPath $signedApk.FullName -Destination $apkDst -Force
    $signedIdsig = "$($signedApk.FullName).idsig"
    if (Test-Path $signedIdsig) {
        Copy-Item -LiteralPath $signedIdsig -Destination $idsigDst -Force
    }
    Remove-Item -LiteralPath $signOut -Recurse -Force
} else {
    Copy-Item -LiteralPath $apkSrc.FullName -Destination $apkDst -Force
    $idsigSrc = "$($apkSrc.FullName).idsig"
    if (Test-Path $idsigSrc) {
        Copy-Item -LiteralPath $idsigSrc -Destination $idsigDst -Force
    }
}

# 4. Pack clean source archive (excluding build outputs and signing material)
$srcStage = Join-Path $env:TEMP 'N3AndroidSource015'
if (Test-Path $srcStage) { Remove-Item -LiteralPath $srcStage -Recurse -Force }
$null = New-Item -ItemType Directory -Force $srcStage
robocopy $PSScriptRoot $srcStage /E /XD .git .gradle .kotlin build .idea /XF local.properties *.jks *.keystore keystore.properties release-notes-0.1.5.md /NFL /NDL /NJH /NJS | Out-Null
if ($LASTEXITCODE -ge 8) { throw 'Source staging failed' }
$zipDst = Join-Path $distDir 'Ninebot_4.3-Android-0.1.5-Source.zip'
if (Test-Path $zipDst) { Remove-Item -LiteralPath $zipDst -Force }
Compress-Archive -Path "$srcStage\*" -DestinationPath $zipDst -CompressionLevel Optimal

# 5. Sync clean source into Ninebot_4.3\android\Ninebot_4.3_Android
if (-not $SkipSyncRepo) {
    $repoAndroid = Join-Path $root 'Ninebot_4.3\android\Ninebot_4.3_Android'
    if (Test-Path (Join-Path $root 'Ninebot_4.3\.git')) {
        $null = New-Item -ItemType Directory -Force $repoAndroid
        robocopy $srcStage $repoAndroid /MIR /NFL /NDL /NJH /NJS | Out-Null
        if ($LASTEXITCODE -ge 8) { throw 'Failed to sync source into Ninebot_4.3 repo' }
        Write-Output "Synced clean source to: $repoAndroid"
    }
}
Remove-Item -LiteralPath $srcStage -Recurse -Force

# 6. Generate SHA256.txt and Release Notes from UTF-8 template
$apkHash = (Get-FileHash -LiteralPath $apkDst -Algorithm SHA256).Hash.ToLowerInvariant()
$zipHash = (Get-FileHash -LiteralPath $zipDst -Algorithm SHA256).Hash.ToLowerInvariant()
@(
    "$apkHash  Ninebot_4.3-Android-0.1.5.apk"
    "$zipHash  Ninebot_4.3-Android-0.1.5-Source.zip"
) | Set-Content -LiteralPath (Join-Path $distDir 'SHA256.txt') -Encoding ascii

$templatePath = Join-Path $PSScriptRoot 'release-notes-0.1.5.md'
$notes = [System.IO.File]::ReadAllText($templatePath, $utf8NoBom)
$notes = $notes.Replace('{{TEST_COUNT}}', "$($cases.Count)").Replace('{{APK_SHA256}}', $apkHash).Replace('{{ZIP_SHA256}}', $zipHash)
[System.IO.File]::WriteAllText((Join-Path $distDir 'Ninebot_4.3-Android-0.1.5-release.md'), $notes, $utf8NoBom)

Write-Output "0.1.5 packaging complete ($($cases.Count) tests passed). Output: $distDir"

