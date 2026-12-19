$ErrorActionPreference="Stop"
$root=(Resolve-Path "$PSScriptRoot/..").Path
$k="$root/runtime/ninebot-field-logs/n3-ota-20261216/tft-1945"
$env:N3_AUDIT_STOCK=(Resolve-Path "$root/Ninebot_4.3/assets/Stock-1945-OS-Only-Restore.bin").Path
$env:N3_AUDIT_CUSTOM=(Resolve-Path "$root/Ninebot_4.3/assets/Asuka-OS2-V28-SAFE-SLOT.bin").Path
$env:N3_THEME_SAMPLE=(Resolve-Path "$k/firmware_kit/build/asuka-os2-v38-theme-net/test/cyber_horizon.nbtheme").Path
$env:N3_AUDIT_CURRENT=(Resolve-Path "$k/firmware_kit/build/asuka-os2-v38-theme-net/Asuka-OS2-V38-SAFE-SLOT.bin").Path
$env:JAVA_HOME='C:\AndroidTools\jdk21'
$env:N3_AUDIT_NATIVE='C:\AndroidTools\work\N3AuditJNI'
$dir=New-Item -ItemType Directory -Force $env:N3_AUDIT_NATIVE
$header=Join-Path $dir 'N3ContainerBase.h'
try {
    $match=[regex]::Match((Get-Content -Raw -LiteralPath "$k/emulator/container_reader.py"),'bytes\.fromhex\(.([a-fA-F0-9]{32})')
    if(!$match.Success){throw 'Missing local container configuration'}
    $values=[regex]::Matches($match.Groups[1].Value,'..') | ForEach-Object {[Convert]::ToInt32($_.Value,16)}
    ("static const unsigned char n3base[16]={"+($values -join ',')+"};") | Set-Content $header -Encoding ascii
    & gcc -std=c99 -O2 -shared "-I$dir" "-I$env:JAVA_HOME/include" "-I$env:JAVA_HOME/include/win32" "$PSScriptRoot/app/src/main/cpp/inspect.c" -o "$dir/n3.dll"
    if($LASTEXITCODE){throw 'JNI failed'}
} finally {Remove-Item -LiteralPath $header -ErrorAction Ignore}
& "$PSScriptRoot/Test-Android.ps1" -Offline
