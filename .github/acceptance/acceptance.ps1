param([string]$Tag = 'v0.1.1-beta.1', [int]$Port = 3081)
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$out = Join-Path $env:RUNNER_TEMP 'evidence'
New-Item -ItemType Directory -Force $out | Out-Null
$logFile = Join-Path $out 'log.txt'

function Log($msg) {
  $line = ('[{0:HH:mm:ss}] {1}' -f (Get-Date), $msg)
  Write-Host $line
  Add-Content -Path $logFile -Value $line
}

$version = $Tag.TrimStart('v')
$asset = "dsh-desktop-$version-amd64-installer.exe"
$url = "https://github.com/happ0r/dsh-desktop-releases/releases/download/$Tag/$asset"
$installer = Join-Path (Join-Path $env:RUNNER_TEMP 'download') $asset
New-Item -ItemType Directory -Force (Split-Path $installer) | Out-Null
$installDir = Join-Path $env:LOCALAPPDATA 'Programs\DSH Desktop'
$appLog = Join-Path $out 'app.log'
$startMenu = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\DSH Desktop.lnk'
$desktop = Join-Path ([Environment]::GetFolderPath('Desktop')) 'DSH Desktop.lnk'

Log "tag=$Tag port=$Port asset=$asset"
Log "admin=$((New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))"

# WebView2 runtime presence (the shell needs it).
$wv = Get-ItemProperty 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\*' -ErrorAction SilentlyContinue | Where-Object { $_.name -match 'WebView2' } | Select-Object -First 1
Log "webview2=$($wv.pv) at $($wv.location)"
if (-not $wv) {
  Log 'webview2 missing, installing bootstrapper'
  $boot = Join-Path $out 'webview2.exe'
  try {
    Invoke-WebRequest -Uri 'https://go.microsoft.com/fwlink/?linkid=2124701' -OutFile $boot -UseBasicParsing
    $b = Start-Process -FilePath $boot -ArgumentList '/silent /install' -Wait -PassThru
    Log "webview2 bootstrapper exit=$($b.ExitCode)"
  } catch { Log "webview2 install failed: $($_.Exception.Message)" }
}

# Defender makes the 95k-file extraction crawl; disable realtime for this job.
try { Set-MpPreference -DisableRealtimeMonitoring $true -ErrorAction Stop; Log 'defender realtime disabled' } catch { Log "defender: $($_.Exception.Message)" }
try { Add-MpPreference -ExclusionPath $env:LOCALAPPDATA -ErrorAction Stop; Log 'defender exclusion added' } catch { Log "defender exclusion: $($_.Exception.Message)" }

# 1. Download + manifest check.
Invoke-WebRequest -Uri $url -OutFile $installer -UseBasicParsing
$sha = (Get-FileHash -Algorithm SHA256 -Path $installer).Hash.ToLower()
Log "sha256=$sha size=$((Get-Item $installer).Length)"
try {
  $channel = if ($version -match '-') { 'beta' } else { 'stable' }
  $manifest = Invoke-RestMethod -Uri "https://raw.githubusercontent.com/happ0r/dsh-desktop-releases/main/updates/$channel.json"
  Log "manifest: version=$($manifest.version) sha256=$($manifest.sha256)"
  if ($manifest.sha256 -and $manifest.sha256 -ne $sha) { Log 'SHA MISMATCH'; exit 1 }
} catch { Log "manifest fetch failed: $($_.Exception.Message)" }
Set-Content -Path $installer -Stream Zone.Identifier -Value "[ZoneTransfer]`r`nZoneId=3"
Log 'MOTW set'

# 2. Install with a watchdog so a hung installer shows its state.
$sw = [System.Diagnostics.Stopwatch]::StartNew()
# CreateProcess, not ShellExecute: a MOTW-marked installer opened through the
# shell can sit in the Attachment Manager security prompt forever on a headless box.
$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = $installer
$psi.Arguments = '/S'
$psi.UseShellExecute = $false
$p = [System.Diagnostics.Process]::Start($psi)
$next = 0
while ($sw.Elapsed.TotalSeconds -lt 840) {
  Start-Sleep -Seconds 10
  if ($p.HasExited) { break }
  if ($sw.Elapsed.TotalSeconds -ge $next) {
    $next = $sw.Elapsed.TotalSeconds + 30
    $top = (Get-ChildItem $installDir -ErrorAction SilentlyContinue | Select-Object -Expand Name) -join ','
    $windows = (Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle } | ForEach-Object { "$($_.ProcessName): $($_.MainWindowTitle)" }) -join ' | '
    $names = (Get-CimInstance Win32_Process | Where-Object { $_.Name -match 'installer|7z|Webview2|node|dsh' } | ForEach-Object { $_.Name }) -join ','
    Log "install t=$([int]$sw.Elapsed.TotalSeconds)s top=[$top] procs=[$names] windows=[$windows]"
  }
}
$exitCode = if ($p.HasExited) { $p.ExitCode } else { 'running' }
Log "install exit=$exitCode after $([int]$sw.Elapsed.TotalSeconds)s"
if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue; Start-Sleep 3 }

# 3. Verify the installed tree.
Log "installed exe: $(Test-Path (Join-Path $installDir 'dsh-desktop.exe'))"
Log "runtime node: $(Test-Path (Join-Path $installDir 'runtime\node\node.exe'))"
Log "start menu: $(Test-Path $startMenu)"
Log "desktop: $(Test-Path $desktop)"
$uninst = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*' | Where-Object { $_.DisplayName -eq 'DSH Desktop' }
Log "registry: $($uninst.DisplayName) $($uninst.DisplayVersion) $($uninst.Publisher)"

# 4. Launch the installed app.
$env:DSH_DESKTOP_DIALOG = 'log'
$env:DSH_DESKTOP_PROTOCOL = '0'
$env:DSH_DESKTOP_PORT = "$Port"
$env:DSH_DESKTOP_NO_SINGLE = '1'
$app = Start-Process -FilePath (Join-Path $installDir 'dsh-desktop.exe') -PassThru -RedirectStandardError $appLog -RedirectStandardOutput (Join-Path $out 'app.out')
$ready = ''
for ($i = 0; $i -lt 60; $i++) {
  Start-Sleep -Seconds 2
  if (Test-Path $appLog) {
    $m = Select-String -Path $appLog -Pattern 'dsh web: (http\S+)' | Select-Object -First 1
    if ($m) { $ready = $m.Matches[0].Groups[1].Value; break }
  }
  if ($app.HasExited) { Log "app exited early code=$($app.ExitCode)"; break }
}
Log "readiness=$ready after $($i * 2)s"
if ($ready) {
  try { $resp = Invoke-WebRequest -Uri "http://127.0.0.1:$Port/" -UseBasicParsing -SkipHttpErrorCheck; Log "gui status=$($resp.StatusCode)" } catch { Log "gui probe failed: $($_.Exception.Message)" }
  Log "host pid: $((Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1).OwningProcess)"
  Copy-Item $appLog (Join-Path $out 'app.log') -Force -ErrorAction SilentlyContinue
}

# 5. Window snapshot.
Add-Type -AssemblyName System.Drawing
Add-Type @'
using System;
using System.Runtime.InteropServices;
public class W32 {
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr hdcBlt, uint nFlags);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
}
'@
$win = Get-Process dsh-desktop -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
if ($win) {
  Log "window: '$($win.MainWindowTitle)' handle=$($win.MainWindowHandle)"
  $rect = New-Object W32+RECT
  [W32]::GetWindowRect($win.MainWindowHandle, [ref]$rect) | Out-Null
  $w = $rect.Right - $rect.Left; $h = $rect.Bottom - $rect.Top
  if ($w -gt 0 -and $h -gt 0) {
    $bmp = New-Object System.Drawing.Bitmap $w, $h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $hdc = $g.GetHdc()
    [W32]::PrintWindow($win.MainWindowHandle, $hdc, 2) | Out-Null
    $g.ReleaseHdc($hdc)
    $bmp.Save((Join-Path $out 'window.png'), [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $bmp.Dispose()
    Log 'screenshot saved'
  }
} else { Log 'no window handle' }

# 6. Stop, uninstall, verify cleanup.
if (-not $app.HasExited) { Stop-Process -Id $app.Id -Force -ErrorAction SilentlyContinue }
Start-Sleep -Seconds 3
$uninstExe = Join-Path $installDir 'uninstall.exe'
if (Test-Path $uninstExe) {
  $u = Start-Process -FilePath $uninstExe -ArgumentList '/S' -PassThru
  for ($i = 0; $i -lt 90; $i++) { Start-Sleep -Seconds 2; if ($u.HasExited) { break } }
  Log "uninstall exit=$(if ($u.HasExited) { $u.ExitCode } else { 'running' })"
  for ($i = 0; $i -lt 60; $i++) { if (-not (Test-Path $installDir)) { break }; Start-Sleep -Seconds 2 }
  Log "install dir removed: $(-not (Test-Path $installDir))"
} else { Log 'uninstall.exe missing' }
Log "start menu removed: $(-not (Test-Path $startMenu))"
Log "registry removed: $((Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*' | Where-Object { $_.DisplayName -eq 'DSH Desktop' } | Measure-Object).Count -eq 0)"
Log 'done'
