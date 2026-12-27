# Installs Aditok, opens it, asks its backend for real answers, takes a picture and closes it.
$ErrorActionPreference = 'Stop'
$out = "$(Get-Location)\windows\out"
Start-Process -Wait "$out\Aditok-Setup.exe" '/VERYSILENT /SUPPRESSMSGBOXES'
$folder = "$env:LOCALAPPDATA\Programs\Aditok"
$app = Start-Process "$folder\aditok.exe" -PassThru
$base = 'http://127.0.0.1:8317/v1'
$ready = $false
foreach ($n in 1..120) {
  Start-Sleep 1
  try { Invoke-RestMethod "$base/health" -TimeoutSec 3 | Out-Null; $ready = $true; break } catch { }
}
if (-not $ready) {
  Get-Content "$env:LOCALAPPDATA\Aditok\server-problem.txt", "$env:LOCALAPPDATA\Aditok\database.log" -ErrorAction SilentlyContinue
  throw 'The backend did not start.'
}
"Ready after $n seconds"
$body = @{ display_name = 'Check'; age_confirmed = $true } | ConvertTo-Json
$token = (Invoke-RestMethod "$base/guest" -Method Post -Body $body -ContentType 'application/json').token
$head = @{ Authorization = "Bearer $token" }
$course = @(Invoke-RestMethod "$base/courses")[0].id
$join = @{ course_id = $course } | ConvertTo-Json
Invoke-RestMethod "$base/enrolments" -Method Post -Body $join -ContentType 'application/json' -Headers $head | Out-Null
$units = (Invoke-RestMethod "$base/courses/$course" -Headers $head).units
if ($units.Count -ne 12) { throw "Expected 12 units and found $($units.Count)." }
$can = Invoke-RestMethod "$base/abilities" -Headers $head
"Abilities: $($can | ConvertTo-Json -Compress)"
if (-not ($can.speaks -and $can.hears)) { throw 'The voice or the ears are missing.' }
Invoke-WebRequest "$base/speech?text=Guten%20Morgen" -Headers $head -OutFile "$out\guten-morgen.wav"
if ((Get-Item "$out\guten-morgen.wav").Length -lt 40000) { throw 'The voice made no sound.' }
Start-Sleep 5
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$size = [System.Windows.Forms.SystemInformation]::VirtualScreen
$picture = New-Object System.Drawing.Bitmap $size.Width, $size.Height
[System.Drawing.Graphics]::FromImage($picture).CopyFromScreen(0, 0, 0, 0, $picture.Size)
$picture.Save("$out\screen.png")
if ($app.HasExited) { throw 'The app closed by itself.' }
Stop-Process $app.Id
foreach ($n in 1..30) {
  Start-Sleep 1
  $left = Get-Process aditok-server, postgres -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -like "$folder*" }
  if (-not $left) { break }
}
if ($left) { throw 'The backend kept running after the app closed.' }
"Stopped $n seconds after the app"
