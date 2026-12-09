$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
if (-not (Test-Path '.\config.json')) {
    Copy-Item '.\config.example.json' '.\config.json'
    Write-Host 'Created config.json. Set "server" to the server name you use in SSMS.'
}
if (-not (Test-Path '.\.venv\Scripts\python.exe')) {
    & py -3 -m venv .venv
    if ($LASTEXITCODE -ne 0) { throw 'Python 3.10+ is required. Install Python from python.org.' }
}
& .\.venv\Scripts\python.exe -m pip install -r requirements.txt
if ($LASTEXITCODE -ne 0) { throw 'Dependency installation failed.' }
& .\.venv\Scripts\python.exe server.py
if ($LASTEXITCODE -ne 0) { throw 'Server failed. Read the error above.' }
