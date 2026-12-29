# Installs Aditok, has it open every course and speak, then takes a picture of its window.
$ErrorActionPreference = 'Stop'
$out = "$(Get-Location)\windows\out"
Start-Process -Wait "$out\Aditok-Setup.exe" '/VERYSILENT /SUPPRESSMSGBOXES'
$folder = "$env:LOCALAPPDATA\Programs\Aditok"
$tried = "$out\check"
New-Item -ItemType Directory -Force $tried | Out-Null
$try = Start-Process "$folder\aditok.exe" -ArgumentList '--check', $tried -PassThru
if (-not $try.WaitForExit(240000)) { Stop-Process $try.Id; throw 'The check did not finish.' }
Remove-Item -Recurse -Force "$tried\record", "$tried\caller*" -ErrorAction SilentlyContinue
Get-Content "$tried\report.json"
$report = Get-Content "$tried\report.json" -Raw | ConvertFrom-Json
if ($report.error) { throw $report.error }
if ($report.opened.Count -ne 30) { throw "Expected 30 courses and found $($report.opened.Count)." }
if (-not ($report.abilities.speaks -and $report.abilities.hears)) { throw 'The voice or the ears are missing.' }
foreach ($language in 'de', 'zh', 'sw') {
  if ($report.sounds.$language -lt 20000) { throw "No sound in $language." }
}
if ($env:ADITOK_TRY_CALL -eq '1' -and $report.call -ne 'together') { throw "The call: $($report.call)." }
$app = Start-Process "$folder\aditok.exe" -PassThru
Start-Sleep 20
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$size = [System.Windows.Forms.SystemInformation]::VirtualScreen
$picture = New-Object System.Drawing.Bitmap $size.Width, $size.Height
[System.Drawing.Graphics]::FromImage($picture).CopyFromScreen(0, 0, 0, 0, $picture.Size)
$picture.Save("$out\screen.png")
if ($app.HasExited) { throw 'The app closed by itself.' }
# A friend's link goes to the window that is open, and opens no second one.
Start-Process 'aditok://friend/ABCD2345'
Start-Sleep 10
$open = @(Get-Process aditok -ErrorAction SilentlyContinue)
if ($open.Count -ne 1 -or $open[0].Id -ne $app.Id) { throw "After a link, $($open.Count) windows are open." }
Stop-Process $app.Id
