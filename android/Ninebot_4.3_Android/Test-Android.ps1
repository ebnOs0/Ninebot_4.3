param([switch]$Offline)
$ErrorActionPreference='Stop'
if(!$env:JAVA_HOME){$env:JAVA_HOME='C:\AndroidTools\jdk21'}
if(!$env:ANDROID_HOME){$env:ANDROID_HOME='C:\AndroidTools\sdk'}
if(!$env:GRADLE_USER_HOME -and (Test-Path 'C:\AndroidTools\gradle-home')){$env:GRADLE_USER_HOME='C:\AndroidTools\gradle-home'}
$stage=if(Test-Path 'C:\AndroidTools\work'){'C:\AndroidTools\work\N3AndroidExport'}else{Join-Path $env:TEMP 'N3AndroidExport'}
$null=New-Item -ItemType Directory -Force $stage
robocopy $PSScriptRoot $stage /E /XD .git .gradle .kotlin build .idea /XF local.properties *.jks *.keystore /NFL /NDL /NJH /NJS | Out-Null
if($LASTEXITCODE -ge 8){throw 'Source staging failed'}
Push-Location $stage
try {
    $g='C:\AndroidTools\gradle-9.4.1\bin\gradle.bat'
    if(!(Test-Path $g)){ $g='.\gradlew.bat' }
    $argsList=@('--no-configuration-cache','assembleDebug','assembleRelease','testDebugUnitTest')
    if($Offline){$argsList+='--offline'}
    & $g @argsList
    if($LASTEXITCODE){ throw 'Build failed' }
    Write-Output "$stage\app\build\outputs\apk"
} finally {Pop-Location}
