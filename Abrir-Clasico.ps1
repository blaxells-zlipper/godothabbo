param(
    [Parameter(Mandatory)][string]$Godot,
    [Parameter(Mandatory)][string]$Config,
    [string]$Content
)

$ErrorActionPreference = 'Stop'
$Godot = (Resolve-Path -LiteralPath $Godot).Path
$Config = (Resolve-Path -LiteralPath $Config).Path
$settings = Get-Content -LiteralPath $Config -Raw | ConvertFrom-Json
$port = if ($settings.port) { [int]$settings.port } else { 2110 }
if (-not $Content -and -not $env:HITTY_CLASSIC_ASSETS) {
    $defaultContent = Join-Path $PSScriptRoot 'Pack Habbo'
    if (Test-Path -LiteralPath $defaultContent -PathType Container) { $Content = $defaultContent }
}
if ($Content) {
    $env:HITTY_CLASSIC_CONTENT = (Resolve-Path -LiteralPath $Content).Path
    $env:HITTY_CLASSIC_ASSETS = Join-Path $env:HITTY_CLASSIC_CONTENT 'cdm.habbo.be/assets'
}
if (-not $env:HITTY_CLASSIC_ASSETS) { $env:HITTY_CLASSIC_ASSETS = Join-Path $PSScriptRoot 'classic-assets' }
if (-not (Test-Path -LiteralPath (Join-Path $env:HITTY_CLASSIC_ASSETS 'figure'))) {
    throw 'Extrae Pack Habbo junto al lanzador o indica su ruta con -Content.'
}
$serverPath = Join-Path $PSScriptRoot 'godot-server'
$clientPath = Join-Path $PSScriptRoot 'godot-client'
$logs = Join-Path $PSScriptRoot 'build'
New-Item -Path $logs -ItemType Directory -Force | Out-Null

foreach ($project in @($serverPath, $clientPath)) {
    if (Test-Path -LiteralPath (Join-Path $project '.godot/global_script_class_cache.cfg')) { continue }
    $log = Join-Path $logs ((Split-Path $project -Leaf) + '-import.log')
    $import = Start-Process -FilePath $Godot -ArgumentList @('--headless', '--editor', '--import', '--quit', '--path', ('"' + $project + '"'), '--log-file', ('"' + $log + '"')) -PassThru -WindowStyle Hidden
    $null = $import.Handle
    $import.WaitForExit()
    if ($import.ExitCode -ne 0 -or (Select-String -LiteralPath $log -Pattern 'SCRIPT ERROR:|^ERROR:' -Quiet)) { throw "Falló la importación. Revisa $log" }
}

$listener = Get-NetTCPConnection -LocalAddress 127.0.0.1 -LocalPort $port -State Listen -ErrorAction SilentlyContinue
if ($listener) {
    $owner = Get-CimInstance Win32_Process -Filter ('ProcessId=' + $listener.OwningProcess)
    if (-not $owner -or $owner.ExecutablePath -ne $Godot -or -not $owner.CommandLine.Contains($serverPath) -or -not $owner.CommandLine.Contains($Config)) {
        throw "El puerto $port pertenece a otra instancia. Selecciona un puerto libre en la configuración clásica."
    }
} else {
    $log = Join-Path $logs 'server.log'
    $server = Start-Process -FilePath $Godot -ArgumentList @('--headless', '--path', ('"' + $serverPath + '"'), '--log-file', ('"' + $log + '"'), '--', ('"--config=' + $Config + '"')) -PassThru -WindowStyle Hidden
    $deadline = [DateTime]::UtcNow.AddSeconds(25)
    do {
        if ($server.HasExited -or [DateTime]::UtcNow -ge $deadline) { throw "El servidor no está listo. Revisa $log" }
        Start-Sleep -Milliseconds 250
        $listener = Get-NetTCPConnection -LocalAddress 127.0.0.1 -LocalPort $port -State Listen -ErrorAction SilentlyContinue
    } until ($listener -and $listener.OwningProcess -eq $server.Id)
}

$log = Join-Path $logs 'client.log'
Start-Process -FilePath $Godot -ArgumentList @('--path', ('"' + $clientPath + '"'), '--log-file', ('"' + $log + '"'), '--', "--native-login-url=ws://127.0.0.1:$port") -PassThru -WindowStyle Normal
