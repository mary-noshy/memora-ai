# Runs the MEMORA AI server on an office Windows PC. Safe to run again: finished steps are skipped.
# It listens only on this PC (127.0.0.1); see README.md for connecting the backend.
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
function Test-Exit($what) { if ($LASTEXITCODE -ne 0) { throw "$what failed." } }
if (-not (Test-Path .venv)) { py -3.12 -m venv .venv; Test-Exit 'Creating the Python environment (needs Python 3.12)' }
$py = Join-Path $PSScriptRoot '.venv\Scripts\python.exe'
& $py -m pip install -q --disable-pip-version-check -r requirements.txt; Test-Exit 'Installing packages'
& $py download_models.py; Test-Exit 'Downloading the models'
if (-not (Test-Path .env)) {
    $key = & $py -c "import secrets; print(secrets.token_urlsafe(32))"
    [IO.File]::WriteAllText((Join-Path $PSScriptRoot '.env'), "AI_SERVER_KEY=$key`n")
    Write-Host 'Created .env with a new key. Copy it to the backend settings; never commit or post it.'
}
foreach ($line in Get-Content .env) {
    if ($line -match '^\s*([A-Z_]+)=(.*)$') { [Environment]::SetEnvironmentVariable($Matches[1], $Matches[2].Trim(), 'Process') }
}
if (-not $env:AUDIO_HOST) {
    $audioHost = (Read-Host 'Supabase project address, for example abcd1234.supabase.co').Trim() -replace '^https?://', '' -replace '/.*$', ''
    if ($audioHost -notmatch '^[a-z0-9.-]+$') { throw 'That is not a valid address.' }
    [IO.File]::AppendAllText((Join-Path $PSScriptRoot '.env'), "AUDIO_HOST=$audioHost`n")
    $env:AUDIO_HOST = $audioHost
}
& $py -m uvicorn main:app --host 127.0.0.1 --port 8000 --no-access-log
