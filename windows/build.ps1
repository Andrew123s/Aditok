# Builds the Windows app and packs it with its voice in one installer.
# Needs Flutter, uv, Visual Studio's C++ tools and Inno Setup 6. Run it from the repository root.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = Get-Location
$app = "$root\app\build\windows\x64\runner\Release"

# The app
Write-Host '== The app'
Push-Location app
flutter pub get --enforce-lockfile
# Without these two the app offers no sync and no friends.
flutter build windows --release "--dart-define=SYNC_URL=$env:SYNC_URL" "--dart-define=SYNC_KEY=$env:SYNC_KEY"
Pop-Location

# Mara's voice and ears go beside the program, where the app looks for them.
Write-Host '== The voice'
Remove-Item -Recurse -Force "$app\voice" -ErrorAction SilentlyContinue
Push-Location backend
uv sync --locked
uv run aditok-voice "$app\voice"
Pop-Location

# Microsoft's C++ libraries, which a new computer may not have
foreach ($name in 'vcruntime140.dll', 'vcruntime140_1.dll', 'msvcp140.dll') {
  Copy-Item "$env:SystemRoot\System32\$name" $app
}

Write-Host '== The installer'
$inno = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe"
& $inno /Q "/DApp=$app" "/O$root\windows\out" windows\installer.iss
