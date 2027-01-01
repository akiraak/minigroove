# アプリを起動して、画面を自動で操作し、動きを確かめる。Windows 側の PowerShell で動かす。開発のときだけ使う。
#
#   drive.ps1 -Exe <MiniGroove.exe> -OutDir <絵と記録を置くフォルダ> -Steps <手順のファイル> [-AppArgs '<アプリに渡す引数>']
#
# 利用者の設定に触れないように、-AppArgs '--profile test' を付けて動かすこと。設定の置き場が、ふだんとは別になる
# （%LOCALAPPDATA% と %APPDATA% の com.github.akiraak.minigroove.test）。動いているふだんの MiniGroove の横で試せる。
# 試し終わったら、その 2 つのフォルダを消す。
#
# すること:
#   - WebView2 のデバッグ用の口（--remote-debugging-port）を開け、音を消して（--mute-audio）、アプリを起動する。
#   - 手順のファイルを 1 行ずつ行う。
#       sleep <ミリ秒>   待つ
#       shot <名前> [題の一部]  アプリの窓だけを絵に撮る（OutDir の shot-<名前>.png）。画面のほかの所は撮らない。
#                        題の一部を付けると、その題の窓（アカウントの窓など）を撮る
#       eval <式>        画面の中で JavaScript の式を動かし、結果を出す
#       target <URL の一部>  eval / mouse の相手を、URL にその字を含むページか枠（YouTube の枠、アカウントの窓）に替える。
#                        出てくるまで 15 秒待つ。target main で、アプリの画面に戻る
#       close <題の一部>  その題の窓を、ふつうに閉じる（× を押したのと同じ）
#       mouse <式>       式の結果（[[x, y], ...]。画面の中の座標）のとおりに、本物のマウスの出来事を送る。
#                        1 点ならクリック、2 点以上なら最初の点で押し、順にたどって、最後の点で離す。
#                        プレイヤー（YouTube の枠）の上の点では、出来事が画面のコードに届かない
#       hover <式>       式の結果（[x, y]）へ、ボタンを押さずにポインタを動かす
#       min / restore    窓を最小化する・戻す
#       move <x> <y>     窓を動かす（画面の座標）
#       winstate         窓が見えているか・最小化されているか・位置を出す
#       second           同じ引数で 2 つめを起動する。1 つめが終わり、2 つめが動くはず。後の手順は、2 つめを相手にする
#       quit             アプリに、ふつうに終わらせる（窓の位置が書かれる）。これより後に eval / mouse は置けない
#       note <文>        区切りの文を出す
#   - プレイヤーの出来事は、OutDir の app.log に書かれる（アプリの --log）。
#   - 終わったら、起動したアプリを止める（この手順で起動した物だけ）。
param([string]$Exe, [string]$OutDir, [string]$Steps, [string]$AppArgs = '', [int]$Port = 9333)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
Add-Type -AssemblyName System.Drawing
Add-Type @"
using System; using System.Runtime.InteropServices;
public class W {
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr dc, uint f);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, System.Text.StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc f, IntPtr l);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  public static IntPtr Find(uint pid) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, l) => { uint p; GetWindowThreadProcessId(h, out p); RECT r;
      if (p == pid && IsWindowVisible(h) && GetWindowRect(h, out r) && r.R - r.L > 300) { found = h; return false; } return true; }, IntPtr.Zero);
    return found;
  }
  public static IntPtr FindTitle(uint pid, string text) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, l) => { uint p; GetWindowThreadProcessId(h, out p);
      if (p == pid && IsWindowVisible(h)) { var sb = new System.Text.StringBuilder(256); GetWindowText(h, sb, 256);
        if (sb.ToString().Contains(text)) { found = h; return false; } } return true; }, IntPtr.Zero);
    return found;
  }
}
"@
[void][W]::SetProcessDPIAware()
function Shot($h, $path) {
  $r = New-Object W+RECT; [void][W]::GetWindowRect($h, [ref]$r)
  $w = $r.R - $r.L; $ht = $r.B - $r.T
  $bmp = New-Object System.Drawing.Bitmap $w, $ht
  $g = [System.Drawing.Graphics]::FromImage($bmp); $dc = $g.GetHdc()
  [void][W]::PrintWindow($h, $dc, 2); $g.ReleaseHdc($dc); $g.Dispose()
  $bmp.Save($path); $bmp.Dispose(); "shot $path ${w}x${ht}"
}
$script:cdpId = 0
function CdpCall($ws, $method, $params) {
  $script:cdpId++
  $msg = @{ id = $script:cdpId; method = $method; params = $params } | ConvertTo-Json -Depth 6 -Compress
  $bytes = [Text.Encoding]::UTF8.GetBytes($msg)
  $ws.SendAsync((New-Object 'ArraySegment[byte]' (,$bytes)), 'Text', $true, [Threading.CancellationToken]::None).Wait()
  $buf = New-Object byte[] 262144
  while ($true) {
    $ms = New-Object IO.MemoryStream
    do { $r = $ws.ReceiveAsync((New-Object 'ArraySegment[byte]' (,$buf)), [Threading.CancellationToken]::None).Result; $ms.Write($buf, 0, $r.Count) } while (-not $r.EndOfMessage)
    $o = [Text.Encoding]::UTF8.GetString($ms.ToArray()) | ConvertFrom-Json
    if ($o.id -eq $script:cdpId) { return $o }
  }
}
function CdpEval($ws, $expr) {
  $o = CdpCall $ws 'Runtime.evaluate' @{ expression = $expr; returnByValue = $true; awaitPromise = $true }
  if ($o.result.exceptionDetails) { return "EXCEPTION " + ($o.result.exceptionDetails | ConvertTo-Json -Depth 6 -Compress) }
  return ($o.result.result.value | ConvertTo-Json -Compress -Depth 6)
}
function Mouse($ws, $type, $x, $y, $buttons) {
  # ボタンを押していない動きでは、button を none にする（left のままだと、押したままの動きとして届く）。
  $button = if ($buttons -eq 0 -and $type -eq 'mouseMoved') { 'none' } else { 'left' }
  [void](CdpCall $ws 'Input.dispatchMouseEvent' @{ type = $type; x = [double]$x; y = [double]$y; button = $button; buttons = $buttons; clickCount = 1 })
}
function MousePath($ws, $expr) {
  $o = CdpCall $ws 'Runtime.evaluate' @{ expression = "JSON.stringify($expr)"; returnByValue = $true }
  if ($o.result.exceptionDetails) { return "EXCEPTION " + ($o.result.exceptionDetails | ConvertTo-Json -Depth 6 -Compress) }
  # PowerShell 5.1 の ConvertFrom-Json は、配列を 1 つの物として返す。かっこで受けて、配列のまま取り出す。
  $points = (ConvertFrom-Json $o.result.result.value)
  if ($points[0] -isnot [array]) { $points = @(, $points) }
  $x = $points[0][0]; $y = $points[0][1]
  Mouse $ws 'mouseMoved' $x $y 0
  Mouse $ws 'mousePressed' $x $y 1
  for ($i = 1; $i -lt $points.Count; $i++) {
    $nx = $points[$i][0]; $ny = $points[$i][1]
    for ($k = 1; $k -le 8; $k++) { Mouse $ws 'mouseMoved' ($x + ($nx - $x) * $k / 8) ($y + ($ny - $y) * $k / 8) 1; Start-Sleep -Milliseconds 25 }
    $x = $nx; $y = $ny
  }
  Start-Sleep -Milliseconds 60
  Mouse $ws 'mouseReleased' $x $y 0
  return "mouse " + (($points | ForEach-Object { '({0:0},{1:0})' -f $_[0], $_[1] }) -join ' -> ')
}
# URL に $like を含むページか枠につなぐ。出てくるまで待つ。
function CdpConnect($like, $tries) {
  $target = $null
  for ($i = 0; $i -lt $tries -and -not $target; $i++) {
    try { $target = (Invoke-RestMethod "http://127.0.0.1:$Port/json") | Where-Object { ($_.type -eq 'page' -or $_.type -eq 'iframe') -and $_.url -like $like } | Select-Object -First 1 } catch { }
    if (-not $target) { Start-Sleep -Milliseconds 250 }
  }
  if (-not $target) { return $null }
  $ws = New-Object Net.WebSockets.ClientWebSocket
  $ws.ConnectAsync([Uri]$target.webSocketDebuggerUrl, [Threading.CancellationToken]::None).Wait()
  return $ws
}
$mainUrl = 'https://tauri.localhost/*'
$log = Join-Path $OutDir 'app.log'
Remove-Item $log -ErrorAction SilentlyContinue
$env:WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS = "--remote-debugging-port=$Port --mute-audio"
$argList = @('--log', "`"$log`"")
if ($AppArgs) { $argList += $AppArgs }
$p = Start-Process -FilePath $Exe -ArgumentList $argList -PassThru
$sw = [Diagnostics.Stopwatch]::StartNew(); $h = [IntPtr]::Zero
while ($sw.ElapsedMilliseconds -lt 15000) { $h = [W]::Find([uint32]$p.Id); if ($h -ne [IntPtr]::Zero) { break }; Start-Sleep -Milliseconds 10 }
if ($h -eq [IntPtr]::Zero) { $p.Refresh(); if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force }; throw '窓が出なかった（同じ設定の置き場の MiniGroove が、もう動いていないか）' }
"window visible after $($sw.ElapsedMilliseconds) ms"
$ws = $null
try {
  $ws = CdpConnect $mainUrl 40
  if (-not $ws) { throw 'CDP target not found' }
  foreach ($line in (Get-Content -Path $Steps -Encoding UTF8)) {
    if (-not $line.Trim()) { continue }
    $cmd, $rest = $line -split ' ', 2
    switch ($cmd) {
      'sleep'   { Start-Sleep -Milliseconds ([int]$rest) }
      'shot'    {
        $name, $title = $rest -split ' ', 2
        $wh = if ($title) { [W]::FindTitle([uint32]$p.Id, $title) } else { $h }
        if ($wh -eq [IntPtr]::Zero) { "shot: window not found ($title)" } else { Shot $wh (Join-Path $OutDir "shot-$name.png") }
      }
      'target'  {
        $like = if ($rest -eq 'main') { $mainUrl } else { "*$rest*" }
        $next = CdpConnect $like 60
        if ($next) { $ws.Dispose(); $ws = $next; "target $rest" } else { "target not found: $rest" }
      }
      'close'   {
        $wh = [W]::FindTitle([uint32]$p.Id, $rest)
        if ($wh -eq [IntPtr]::Zero) { "close: window not found ($rest)" } else { [void][W]::PostMessage($wh, 0x10, [IntPtr]::Zero, [IntPtr]::Zero); "closed $rest" }
      }
      'eval'    { "eval> " + (CdpEval $ws $rest) }
      'mouse'   { MousePath $ws $rest }
      'hover'   { $pt = ConvertFrom-Json ((CdpCall $ws 'Runtime.evaluate' @{ expression = "JSON.stringify($rest)"; returnByValue = $true }).result.result.value); Mouse $ws 'mouseMoved' $pt[0] $pt[1] 0; 'hover ({0:0},{1:0})' -f $pt[0], $pt[1] }
      'min'     { [void][W]::ShowWindow($h, 6); "minimized" }
      'restore' { [void][W]::ShowWindow($h, 9); "restored" }
      'move'    { $x, $y = $rest -split ' '; [void][W]::SetWindowPos($h, [IntPtr]::Zero, [int]$x, [int]$y, 0, 0, 0x15); "moved to $x,$y" }
      'winstate' { $r = New-Object W+RECT; [void][W]::GetWindowRect($h, [ref]$r); "winstate visible=$([W]::IsWindowVisible($h)) iconic=$([W]::IsIconic($h)) pos=$($r.L),$($r.T)" }
      'second'  {
        $second = Start-Process -FilePath $Exe -ArgumentList $argList -PassThru
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $gone = $p.WaitForExit(15000)
        "second instance: first exited=$gone after $($sw.ElapsedMilliseconds) ms"
        if (-not $gone) {
          $second.Refresh(); if (-not $second.HasExited) { Stop-Process -Id $second.Id -Force }
          "second instance: stopped the second"
        } else {
          $p = $second; $ws.Dispose(); $ws = $null; $h = [IntPtr]::Zero
          while ($sw.ElapsedMilliseconds -lt 30000) { $h = [W]::Find([uint32]$p.Id); if ($h -ne [IntPtr]::Zero) { break }; Start-Sleep -Milliseconds 10 }
          "second instance: window visible=$($h -ne [IntPtr]::Zero) after $($sw.ElapsedMilliseconds) ms"
          $ws = CdpConnect $mainUrl 60
          if (-not $ws) { throw 'second instance: CDP target not found' }
        }
      }
      'quit'    {
        try { [void](CdpCall $ws 'Runtime.evaluate' @{ expression = "window.__TAURI__.core.invoke('quit_app'); 'sent'"; returnByValue = $true }) } catch { }
        "quit: exited=$($p.WaitForExit(8000))"
      }
      'note'    { "== $rest" }
    }
  }
} finally {
  if ($ws) { $ws.Dispose() }
  $p.Refresh(); "exited=$($p.HasExited)"
  if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force; "stopped pid $($p.Id)" }
}
