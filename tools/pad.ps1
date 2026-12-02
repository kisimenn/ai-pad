# AIショートカットパッド 設定の道具（Windows）
# AI が README の手順どおりに呼ぶ。自分で通信口を開くスクリプトを書かなくてよいように、よく使う操作をまとめてある。
#
#   pad.ps1 find                    パッドを探して、見つかった通信口とファームの版を表示
#   pad.ps1 send "<合図>" ["<合図>" ...]   合図を順に送り、返事を表示（例: send "GET" / send "SET 1 08 23"）
#   pad.ps1 test [秒]               ボタンの試験。試験中だけ全部のキーを害のないキー（F13〜F15）にして、
#                                  押されたボタンの番号を表示する。終わったら元の設定に戻す（既定 60 秒）
#   pad.ps1 taskbar                 タスクバーのアプリを左から順に表示し、Win+数字で開くための設定を添える
#
# 結果の行の先頭: OK＝成功 / NG＝失敗（そのあとに理由）/ >＝送った合図 / （2 文字下げ）＝パッドの返事
param(
  [Parameter(Position = 0)][string]$Command = 'find',
  [Parameter(Position = 1, ValueFromRemainingArguments = $true)][string[]]$Rest
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

$VidPid = 'VID_1209&PID_C55C'   # 試作の USB の ID（量産で変えたらここも直す）
$MutexName = 'Local\ai-lamp-serial'   # AI通知ランプの道具と同じ名前。同時に通信口を開かないための順番待ち

function Find-PadPort {
  $ports = @(Get-CimInstance Win32_PnPEntity -ErrorAction SilentlyContinue |
    Where-Object { $_.PNPDeviceID -match [regex]::Escape($VidPid) -and $_.Name -match '\((COM\d+)\)' } |
    ForEach-Object { if ($_.Name -match '\((COM\d+)\)') { $Matches[1] } })
  return $ports
}

function Open-Pad([string]$port) {
  $sp = New-Object System.IO.Ports.SerialPort $port, 115200
  $sp.DtrEnable = $true
  $sp.ReadTimeout = 400
  $sp.NewLine = "`n"
  $sp.Open()
  Start-Sleep -Milliseconds 300
  $sp.DiscardInBuffer()
  return $sp
}

# 合図を 1 つ送り、返事の行を返す（0.4 秒なにも来なければ終わり）
function Send-Line($sp, [string]$line) {
  $sp.Write("$line`n")
  $replies = @()
  $end = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $end) {
    try { $replies += $sp.ReadLine().TrimEnd() } catch { break }
  }
  return $replies
}

# 通信口を開いて処理をする（順番待ちと、終わったら必ず閉じる）
function With-Pad([scriptblock]$body) {
  $ports = @(Find-PadPort)
  if ($ports.Count -eq 0) {
    'NG パッドが見つかりません。USB ケーブルでパソコンに直接挿してあるか確かめてください（USB ハブは使わない）。挿し直して 5 秒待ってから、もう一度 find を実行してください。'
    exit 1
  }
  if ($ports.Count -gt 1) { "NG パッドが $($ports.Count) 台つながっています（$($ports -join ', ')）。設定する 1 台だけを挿してください。"; exit 1 }
  $port = $ports[0]
  $m = New-Object System.Threading.Mutex($false, $MutexName)
  $got = $false
  try { $got = $m.WaitOne(5000) } catch [System.Threading.AbandonedMutexException] { $got = $true }
  $sp = $null
  try {
    try { $sp = Open-Pad $port }
    catch { "NG $port を開けませんでした（ほかのソフトが使っているかもしれません）: $($_.Exception.Message)"; exit 1 }
    & $body $sp $port
  } finally {
    if ($sp -and $sp.IsOpen) { $sp.Close() }
    if ($got) { $m.ReleaseMutex() }
  }
}

switch ($Command.ToLower()) {
  'find' {
    With-Pad {
      param($sp, $port)
      $r = @(Send-Line $sp 'ID?')
      if ($r.Count -gt 0 -and $r[0] -match '^AIPAD') { "OK パッドが見つかりました: $port（$($r[0])）" }
      else { "NG $port は開けましたが、パッドの返事がありません（返事: $($r -join ' / ')）。挿し直して 5 秒待ってから、もう一度 find を実行してください。"; exit 1 }
    }
  }
  'send' {
    if (-not $Rest -or $Rest.Count -eq 0) { 'NG 送る合図がありません。例: pad.ps1 send "GET"'; exit 1 }
    With-Pad {
      param($sp, $port)
      $bad = $false
      foreach ($line in $Rest) {
        "> $line"
        $r = @(Send-Line $sp $line)
        foreach ($x in $r) { "  $x" }
        if ($r -contains 'ERR') { $bad = $true }
      }
      if ($bad) { 'NG 受け付けられなかった合図があります（ERR）。書き方を README の「合図の書き方」で確かめてください。'; exit 1 }
      'OK'
    }
  }
  'test' {
    $sec = 60
    if ($Rest -and $Rest.Count -gt 0) { [int]::TryParse($Rest[0], [ref]$sec) | Out-Null }
    if ($sec -lt 5) { $sec = 5 }
    if ($sec -gt 300) { $sec = 300 }
    With-Pad {
      param($sp, $port)
      # 今の設定を控える（終わったらこのとおりに戻す）
      $saved = @(Send-Line $sp 'GET' | Where-Object { $_ -match '^KEY[1-3] ' })
      if ($saved.Count -ne 3) { "NG 今の設定を読めませんでした（返事: $($saved -join ' / ')）。試験はしていません。"; exit 1 }
      try {
        foreach ($c in 'SET 1 00 68', 'SET 2 00 69', 'SET 3 00 6A') {
          $r = @(Send-Line $sp $c)
          if ($r -notcontains 'OK') { "NG 試験用のキーにできませんでした（$c → $($r -join ' / ')）。"; exit 1 }
        }
        "OK 試験を始めました（$sec 秒）。ボタンを押すと、下に番号が出ます。試験中は押しても画面には何も起きません。"
        $sp.ReadTimeout = 300
        $pressed = @{}
        $end = (Get-Date).AddSeconds($sec)
        while ((Get-Date) -lt $end) {
          try {
            $l = $sp.ReadLine().TrimEnd()
            if ($l -match '^PRESS ([1-3])') { $pressed[$Matches[1]] = $true; "  $(Get-Date -Format 'HH:mm:ss') ボタン$($Matches[1]) が押されました" }
          } catch {}
          if ($pressed.Count -eq 3) { break }
        }
        $sp.ReadTimeout = 400
        $summary = (@('1', '2', '3') | ForEach-Object { if ($pressed[$_]) { "ボタン$_=OK" } else { "ボタン$_=届かず" } }) -join '、'
        "結果: $summary"
      } finally {
        # 元の設定に戻す（GET の "KEY1 08 23" を "SET 1 08 23" に）
        $restoreOk = $true
        foreach ($k in $saved) {
          $c = $k -replace '^KEY([1-3]) ', 'SET $1 '
          $r = @(Send-Line $sp $c)
          if ($r -notcontains 'OK') { $restoreOk = $false; "NG 元に戻せませんでした: $c → $($r -join ' / ')" }
        }
        if ($restoreOk) { 'OK 元の設定に戻しました。' }
      }
    }
  }
  'taskbar' {
    Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
    $A = [System.Windows.Automation.AutomationElement]
    $tray = $A::RootElement.FindFirst([System.Windows.Automation.TreeScope]::Children,
      (New-Object System.Windows.Automation.PropertyCondition($A::ClassNameProperty, 'Shell_TrayWnd')))
    if (-not $tray) { 'NG タスクバーを読めませんでした。お客さんに、タスクバーのアプリを左から順に教えてもらってください。'; exit 1 }
    $apps = @($tray.FindAll([System.Windows.Automation.TreeScope]::Descendants,
        (New-Object System.Windows.Automation.PropertyCondition($A::ClassNameProperty, 'Taskbar.TaskListButtonAutomationPeer'))) |
      Sort-Object { $_.Current.BoundingRectangle.X })
    if ($apps.Count -eq 0) { 'NG タスクバーにアプリが見つかりませんでした。'; exit 1 }
    'OK タスクバーのアプリ（左から。Win+数字で開けるのは 10 番目まで）'
    $i = 0
    foreach ($a in $apps) {
      $i++
      $name = ($a.Current.Name -replace ' - \d+ 個の実行中ウィンドウ', '' -replace ' 固定済み$', '' -replace '\s+', ' ').Trim()
      $pinned = if ($a.Current.Name -match '固定済み|pinned') { '固定' } else { '固定なし（閉じると消えて順番がずれる）' }
      if ($i -le 10) {
        $code = '{0:X2}' -f (0x1D + $i)   # Win+1=1E … Win+9=26、Win+0（10 番目）=27
        "  $i. $name ［$pinned］ → 08 $code（Win+$($i % 10)）"
      } else {
        "  $i. $name ［$pinned］ → Win+数字では開けません"
      }
    }
  }
  default {
    "NG 知らない使い方です: $Command（find / send / test / taskbar）"
    exit 1
  }
}
