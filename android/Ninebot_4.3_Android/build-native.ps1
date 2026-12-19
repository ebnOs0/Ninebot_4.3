param([string]$Reader="$PSScriptRoot/../runtime/ninebot-field-logs/n3-ota-20261216/tft-1945/emulator/container_reader.py")
$ErrorActionPreference="Stop"
$ndk=Get-ChildItem "$env:ANDROID_HOME/ndk" -Directory | Sort-Object Name -Descending | Select-Object -First 1
$cc=Join-Path $ndk.FullName 'toolchains/llvm/prebuilt/windows-x86_64/bin/clang.exe'
$dir=New-Item -Type Directory (Join-Path $env:TEMP ([guid]::NewGuid().ToString()))
try {
    $match=[regex]::Match((Get-Content -Raw -LiteralPath $Reader),'bytes\.fromhex\(.([a-fA-F0-9]{32})')
    if(!$match.Success){throw "Missing local container configuration"}
    $values=[regex]::Matches($match.Groups[1].Value,'..') | ForEach-Object {[Convert]::ToInt32($_.Value,16)}
    ("static const unsigned char n3base[16]={"+($values -join ',')+"};") | Set-Content "$dir/N3ContainerBase.h" -Encoding ascii
    $targets=@{'arm64-v8a'='aarch64';'armeabi-v7a'='armv7a';x86_64='x86_64';x86='i686'}
    foreach($abi in $targets.Keys){
        $out=New-Item -Type Directory -Force "$PSScriptRoot/app/src/main/jniLibs/$abi"
        & $cc "--target=$($targets[$abi])-linux-android$(if($abi -eq 'armeabi-v7a'){'eabi'})26" -O2 -shared -fPIC -fvisibility=hidden "-I$dir" "$PSScriptRoot/app/src/main/cpp/inspect.c" -o "$out/libn3.so"
        if($LASTEXITCODE){throw "NDK build failed"}
    }
} finally {
    Remove-Item -LiteralPath "$dir/N3ContainerBase.h" -ErrorAction Ignore
    Remove-Item -LiteralPath $dir.FullName -ErrorAction Ignore
}
