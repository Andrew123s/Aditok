# Builds the Windows app with its own backend, database and voice, and packs them in one installer.
# Needs Flutter, uv, Visual Studio's C++ tools and Inno Setup 6. Run it from the repository root.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = Get-Location
$app = "$root\app\build\windows\x64\runner\Release"
$work = "$root\windows\work"
New-Item -ItemType Directory -Force $work | Out-Null

# The app
Write-Host '== The app'
Push-Location app
flutter pub get --enforce-lockfile
flutter build windows --release
Pop-Location

# The backend as one program
Write-Host '== The backend as one program'
Push-Location backend
uv sync --locked
uv run --with pyinstaller==6.22.0 pyinstaller --noconfirm --noconsole --name aditok-server `
  --distpath $work --workpath "$work\pyinstaller" --specpath $work `
  --icon "$root\app\windows\runner\resources\app_icon.ico" `
  --add-data "$root\backend\migrations;migrations" --add-data "$root\backend\content;content" `
  --collect-all sherpa_onnx --collect-all psycopg_binary --collect-data tzdata `
  --hidden-import psycopg_binary --hidden-import uvicorn.loops.auto `
  --hidden-import uvicorn.protocols.http.auto --hidden-import uvicorn.lifespan.on `
  "$root\windows\server.py"
Remove-Item -Recurse -Force "$app\server", "$app\voice" -ErrorAction SilentlyContinue
Copy-Item -Recurse "$work\aditok-server" "$app\server"
# Mara's voice and ears go beside the database, where the server looks for them.
uv run aditok-voice "$app\server\voice"
Pop-Location

# The database
Write-Host '== The database'
$jar = "$work\postgres.jar"
Invoke-WebRequest -OutFile $jar ('https://repo1.maven.org/maven2/io/zonky/test/postgres/' +
  'embedded-postgres-binaries-windows-amd64/16.16.0/' +
  'embedded-postgres-binaries-windows-amd64-16.16.0.jar')
$expected = 'f9244f7a47415f8b777b6113b59209033de598965340926d992a70dcf3f557ad'
if ((Get-FileHash $jar).Hash -ne $expected) { throw 'The database download is not the expected file.' }
$postgres = "$app\server\postgres"
New-Item -ItemType Directory -Force $postgres | Out-Null
# Python unpacks it, because the tar of Windows Server hangs on this kind of archive.
uv run --no-project --python 3.13 python windows\unpack.py $jar $postgres

# Microsoft's C++ libraries, which a new computer may not have
foreach ($name in 'vcruntime140.dll', 'vcruntime140_1.dll', 'msvcp140.dll') {
  Copy-Item "$env:SystemRoot\System32\$name" $app
  Copy-Item "$env:SystemRoot\System32\$name" "$postgres\bin"
}

Write-Host '== The installer'
$inno = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe"
& $inno /Q "/DApp=$app" "/O$root\windows\out" windows\installer.iss
