# 画面のアプリ（Tauri 2）をビルドする。Windows 側の PowerShell で動く。ふだんは、WSL から app/build.sh が呼ぶ
# （速い PC に頼むかどうかは、build.sh が決める）。
#   build.ps1               リリース版をビルドして、MiniGroove.exe を置く。置き先は、インストールしてあれば
#                           インストール先（exe を置き換える）、無ければユーザーの「ダウンロード」フォルダ
#   build.ps1 -NoInstall    ビルドだけ行う（どこにも置かない。試すときに使う）
#   build.ps1 -InstallOnly  ビルドはせず、前にできた exe（持ち帰った exe）を置く
#   -Installer              exe を置く代わりに、インストーラ（setup.exe）にまとめて、「ダウンロード」フォルダに
#                           MiniGroove-<版>-setup.exe を置く。インストーラは動かさない（動かすのは利用者）。
#                           -NoInstall と一緒なら、まとめるだけ（頼まれて組むとき）。-InstallOnly と一緒なら、
#                           前にできたインストーラ（持ち帰った物）を「ダウンロード」に置くだけ
#   -LockOnly               Cargo.lock を Cargo.toml に合わせて直すだけ（組まない）。速い PC に頼む前に行う
#   -Locked                 Cargo.lock を書き変えない（頼まれて組むとき）
#   -TargetName <名前>      途中のファイルの置き場所（%LOCALAPPDATA%\minigroove-dev の下）。既定は target
# 動いている MiniGroove は止めない。
#
# インストーラにまとめるには、Tauri の CLI（バージョン 2）が要る。全体には入れず、作業フォルダ
# （%LOCALAPPDATA%\minigroove-dev\tools）に入れる。無ければ、まとめるときに入れる（最初の 1 回だけ。数分）。
# NSIS 本体は、Tauri の CLI が初回に %LOCALAPPDATA%\tauri へ取ってくる。
param([switch]$NoInstall, [switch]$InstallOnly, [switch]$Installer, [switch]$LockOnly, [switch]$Locked, [string]$TargetName = 'target')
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

# インストールしてあれば、インストール先の MiniGroove.exe の場所を返す。無ければ、何も返さない。
function Get-InstalledExe {
    $dir = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\MiniGroove' -ErrorAction SilentlyContinue).InstallLocation
    if (-not $dir) { return $null }
    $path = Join-Path $dir.Trim('"') 'MiniGroove.exe'
    if (Test-Path $path) { return $path }
    return $null
}

# ソースのフォルダ（src-tauri。$dir を渡したら、そのフォルダ）で、コマンドを 1 つ動かす。
# cmd は UNC パス（WSL のフォルダ）をカレントにできないので、pushd で一時的にドライブを割り当てる。
function Invoke-InSource($command, $what, $dir = "$root\src-tauri") {
    $bat = Join-Path $env:TEMP 'minigroove_app_build.bat'
    $lines = @(
        '@echo off',
        "pushd `"$dir`" || exit /b 1",
        "set CARGO_TARGET_DIR=$target",
        $command,
        'set RESULT=%ERRORLEVEL%',
        'popd',
        'exit /b %RESULT%'
    )
    Set-Content -Path $bat -Value $lines -Encoding ASCII
    cmd.exe /d /c $bat
    $exit = $LASTEXITCODE
    Remove-Item $bat -ErrorAction SilentlyContinue
    if ($exit -ne 0) { throw "$what に失敗した（exit=$exit）。" }
}

$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$stage = Join-Path $env:LOCALAPPDATA 'minigroove-dev'
New-Item -ItemType Directory -Force -Path $stage | Out-Null
# ビルドの出力は Windows 側に置く。WSL のフォルダに置くと遅く、ファイルのロックで失敗しやすい。
$target = Join-Path $stage $TargetName
$built = Join-Path $target 'release\MiniGroove.exe'

# ssh で入った先などでは cargo が PATH に無いことがあるので、無ければ場所で呼ぶ。
$cargo = (Get-Command cargo.exe -ErrorAction SilentlyContinue | Select-Object -First 1).Source
if (-not $cargo) { $cargo = Join-Path $env:USERPROFILE '.cargo\bin\cargo.exe' }

if ($LockOnly) {
    # Cargo.lock を、Cargo.toml に合わせて直すだけ（組まない）。合っていれば、何も変わらない。
    # 速い PC は --locked で組むので、依存を変えた後は、頼む前にここで直す。
    if (-not (Test-Path $cargo)) { throw 'cargo が見つからない。' }
    Invoke-InSource "`"$cargo`" metadata --format-version 1 >NUL" 'Cargo.lock の更新'
    exit 0
}

if (-not $InstallOnly) {
    if (-not (Test-Path $cargo)) { throw 'cargo が見つからない。' }
    $cargoArgs = 'build --release'
    if ($Locked) { $cargoArgs += ' --locked' }
    Invoke-InSource "`"$cargo`" $cargoArgs" 'ビルド'
}
if (-not (Test-Path $built)) { throw "exe が無い: $built" }

if ($Installer) {
    $version = (Get-Content (Join-Path $root 'src-tauri\tauri.conf.json') -Raw -Encoding UTF8 | ConvertFrom-Json).version
    $bundleDir = Join-Path $target 'release\bundle\nsis'
    if (-not $InstallOnly) {
        # 組んだ exe を、インストーラにまとめる（組んだ PC で行う。組み直さない）。
        $tools = Join-Path $stage 'tools'
        $tauri = Join-Path $tools 'bin\cargo-tauri.exe'
        if (-not (Test-Path $tauri)) {
            "Tauri の CLI（バージョン 2）を入れる（この PC では最初の 1 回だけ。数分かかる）: $tools"
            & $cargo install tauri-cli --version '^2' --locked --root $tools
            if ($LASTEXITCODE -ne 0 -or -not (Test-Path $tauri)) { throw 'Tauri の CLI を入れられなかった。' }
        }
        # 前の版のインストーラが残っていると紛らわしいので、消してから作る。
        if (Test-Path $bundleDir) { Get-ChildItem $bundleDir -Filter '*-setup.exe' | Remove-Item -Force }
        # Tauri の CLI は、WSL のフォルダ（ネットワークのドライブ）の上では、ファイルの見張りに失敗して止まる
        # （2027-01-01。failed to watch …\Cargo.toml (os error 1)）。ソースを Windows の側に写して、そこでまとめる。
        $copy = Join-Path $target 'bundle-src'
        foreach ($name in 'src-tauri', 'ui') {
            robocopy (Join-Path $root $name) (Join-Path $copy $name) /MIR /XD gen target /NFL /NDL /NJH /NJS /NP | Out-Null
            if ($LASTEXITCODE -ge 8) { throw "ソースを写せなかった（robocopy=$LASTEXITCODE）: $name" }
        }
        Invoke-InSource "`"$tauri`" tauri bundle --bundles nsis" 'インストーラの作成' (Join-Path $copy 'src-tauri')
    }
    $setup = Get-ChildItem $bundleDir -Filter "MiniGroove_${version}_*-setup.exe" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1
    if (-not $setup) { throw "インストーラが無い: $bundleDir" }
    if ($NoInstall) {
        'installer built: {0} ({1} bytes)' -f $setup.FullName, $setup.Length
        exit 0
    }
    # ファイル名に版を入れる（MiniGroove-0.0.1-setup.exe）。MiniTone と同じ形。
    $out = Join-Path (Get-DownloadsFolder) "MiniGroove-$version-setup.exe"
    Copy-Item $setup.FullName $out -Force
    Get-Item $out | ForEach-Object { 'installer: {0} ({1} bytes)' -f $_.FullName, $_.Length }
    exit 0
}

if ($NoInstall) {
    Get-Item $built | ForEach-Object { 'built: {0} ({1} bytes)' -f $_.FullName, $_.Length }
    exit 0
}

# 置き先。インストールしてあれば、インストール先の exe を置き換える（スタートメニューから開くと、新しい版になる）。
$exe = Get-InstalledExe
if ($exe) { "インストール先の exe を置き換える: $exe" } else { $exe = Join-Path (Get-DownloadsFolder) 'MiniGroove.exe' }
# 前に退けた古い exe のうち、もう使われていない物を消す。
$aside = Join-Path $stage 'replaced'
if (Test-Path $aside) { Get-ChildItem $aside -Filter '*.exe' | ForEach-Object { try { Remove-Item $_.FullName -Force -ErrorAction Stop } catch { } } }

$running = @(Get-Process -Name MiniGroove -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $exe })
if ($running.Count -gt 0) {
    # 動いている MiniGroove は止めない（利用者が曲を流している）。動いている exe は上書きできないが、
    # 同じドライブの中なら名前を変えて退けられるので、退けてから新しい exe を置く。動いている方は、古い版のまま動き続ける。
    if ([IO.Path]::GetPathRoot($exe) -ne [IO.Path]::GetPathRoot($aside)) {
        "MiniGroove が動いているので、exe を置き換えられなかった。新しい exe: $built"
        'タスクトレイの Quit で MiniGroove を終えてから、もう一度 build.ps1 を動かすこと。'
        exit 2
    }
    New-Item -ItemType Directory -Force -Path $aside | Out-Null
    [IO.File]::Move($exe, (Join-Path $aside ('MiniGroove-{0}.exe' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))))
    'MiniGroove が動いている。動いている方は古い版のまま。MiniGroove.exe を開くと、古い方が終わって、新しい版が起動する。'
}
Copy-Item $built $exe -Force
Get-Item $exe | ForEach-Object { '{0} ({1} bytes)' -f $_.FullName, $_.Length }
