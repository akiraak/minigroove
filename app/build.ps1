# 画面のアプリ（Tauri 2）をビルドする。Windows 側の PowerShell で動かす。
#   build.ps1              リリース版をビルドして、ユーザーの「ダウンロード」フォルダに MiniGroove.exe を置く
#   build.ps1 -NoInstall   ビルドだけ行う（「ダウンロード」には置かない。試すときに使う）
# 動いている MiniGroove は止めない。
param([switch]$NoInstall)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8

# 実行して試す exe は、ユーザーの「ダウンロード」フォルダに置く。エクスプローラーからすぐ開ける場所にするため。
# 場所を移している場合に備えて、Windows に尋ねる。
function Get-DownloadsFolder {
    try {
        $path = (New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path
        if ($path -and (Test-Path $path)) { return $path }
    } catch { }
    return (Join-Path $env:USERPROFILE 'Downloads')
}

$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$stage = Join-Path $env:LOCALAPPDATA 'minigroove-dev'
New-Item -ItemType Directory -Force -Path $stage | Out-Null
# ビルドの出力は Windows 側に置く。WSL のフォルダに置くと遅く、ファイルのロックで失敗しやすい。
$target = Join-Path $stage 'target'

# cmd は UNC パス（WSL のフォルダ）をカレントにできないので、pushd で一時的にドライブを割り当てる。
$bat = Join-Path $env:TEMP 'minigroove_app_build.bat'
$lines = @(
    '@echo off',
    "pushd `"$root\src-tauri`" || exit /b 1",
    "set CARGO_TARGET_DIR=$target",
    'cargo build --release',
    'set RESULT=%ERRORLEVEL%',
    'popd',
    'exit /b %RESULT%'
)
Set-Content -Path $bat -Value $lines -Encoding ASCII
cmd.exe /d /c $bat
$exit = $LASTEXITCODE
Remove-Item $bat -ErrorAction SilentlyContinue
if ($exit -ne 0) { throw "ビルドに失敗した（exit=$exit）。" }

$built = Join-Path $target 'release\MiniGroove.exe'
if ($NoInstall) {
    Get-Item $built | ForEach-Object { 'built: {0} ({1} bytes)' -f $_.FullName, $_.Length }
    exit 0
}

$exe = Join-Path (Get-DownloadsFolder) 'MiniGroove.exe'
# 前に退けた古い exe のうち、もう使われていない物を消す。
$aside = Join-Path $stage 'replaced'
if (Test-Path $aside) { Get-ChildItem $aside -Filter '*.exe' | ForEach-Object { try { Remove-Item $_.FullName -Force -ErrorAction Stop } catch { } } }

$running = @(Get-Process -Name MiniGroove -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $exe })
if ($running.Count -gt 0) {
    # 動いている MiniGroove は止めない（利用者が曲を流している）。動いている exe は上書きできないが、
    # 同じドライブの中なら名前を変えて退けられるので、退けてから新しい exe を置く。動いている方は、古い版のまま動き続ける。
    if ([IO.Path]::GetPathRoot($exe) -ne [IO.Path]::GetPathRoot($aside)) {
        "MiniGroove が動いているので、「ダウンロード」の exe を置き換えられなかった。新しい exe: $built"
        'タスクトレイの Quit で MiniGroove を終えてから、もう一度 build.ps1 を動かすこと。'
        exit 2
    }
    New-Item -ItemType Directory -Force -Path $aside | Out-Null
    [IO.File]::Move($exe, (Join-Path $aside ('MiniGroove-{0}.exe' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))))
    'MiniGroove が動いている。動いている方は古い版のまま。タスクトレイの Quit で終えて開き直すと、新しい版になる。'
}
Copy-Item $built $exe -Force
Get-Item $exe | ForEach-Object { '{0} ({1} bytes)' -f $_.FullName, $_.Length }
