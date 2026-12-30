[CmdletBinding()]
param(
    [switch]$Play,
    [string]$GodotPath
)

$ErrorActionPreference = 'Stop'
$repository = 'jaysleftfoot-hue/BonSportsProHockey'
$install = Join-Path $env:LOCALAPPDATA 'BonHockey'
$game = Join-Path $install 'game'
$previous = Join-Path $install 'previous'
$engine = Join-Path $install 'BonHockey-Godot.exe'
$versionFile = '.bonhockey-version'
$launcher = 'Install or Update Bon Hockey.cmd'
$lock = $null
$stage = $null

function Find-Godot {
    if ($GodotPath) {
        return (Get-Item -LiteralPath $GodotPath).FullName
    }

    foreach ($folder in @($PSScriptRoot, (Split-Path -Parent $PSScriptRoot))) {
        $bundled = Join-Path $folder 'Godot_v4.8-stable_win64.exe'
        if (Test-Path -LiteralPath $bundled -PathType Leaf) {
            return $bundled
        }
    }

    $temp = Join-Path $install ('godot-' + [guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory -Path $temp)
    try {
        $zip = Join-Path $temp 'godot.zip'
        Write-Host 'Downloading official Godot 4.8 runtime...'
        Invoke-WebRequest -Uri 'https://github.com/godotengine/godot/releases/download/4.8-stable/Godot_v4.8-stable_win64.exe.zip' -UseBasicParsing -TimeoutSec 600 -OutFile $zip
        if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne 'a7e86c1dcbf8a1846f5f26c3d35a2bdd222459b5fc74c52f13f4422941e38001') {
            throw 'Godot download checksum mismatch.'
        }
        Expand-Archive -LiteralPath $zip -DestinationPath $temp
        $exe = Get-ChildItem -LiteralPath $temp -Recurse -Filter 'Godot_v4.8-stable_win64.exe' | Select-Object -First 1
        if (-not $exe) { throw 'Godot executable missing from archive.' }
        $downloaded = Join-Path $install 'downloaded-godot.exe'
        Copy-Item -LiteralPath $exe.FullName -Destination $downloaded -Force
        return $downloaded
    } finally {
        Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}
function Add-Shortcuts {
    $desktop = [Environment]::GetFolderPath('DesktopDirectory')
    if (-not $desktop -or -not (Test-Path -LiteralPath $desktop -PathType Container)) {
        Write-Host "Run the launcher at $install to update, or pass -Play to start the game."
        return
    }

    $shell = New-Object -ComObject WScript.Shell
    $playShortcut = $shell.CreateShortcut((Join-Path $desktop 'Play Bon Hockey.lnk'))
    $playShortcut.TargetPath = Join-Path $install $launcher
    $playShortcut.Arguments = '-Play'
    $playShortcut.WorkingDirectory = $install
    $playShortcut.Save()
    $updateShortcut = $shell.CreateShortcut((Join-Path $desktop 'Update Bon Hockey.lnk'))
    $updateShortcut.TargetPath = Join-Path $install $launcher
    $updateShortcut.WorkingDirectory = $install
    $updateShortcut.Save()
}

try {
    [void](New-Item -ItemType Directory -Path $install -Force)
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    try {
        $lock = [IO.File]::Open((Join-Path $install 'install.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    } catch [IO.IOException] {
        throw 'Bon Hockey is running or updating. Close it and try again.'
    }

    Start-Transcript -Path (Join-Path $install 'installer.log') -Append | Out-Null
    $logging = $true
    if ($Play) {
        if (-not (Test-Path -LiteralPath (Join-Path $game $versionFile) -PathType Leaf)) {
            throw 'Run Install or Update Bon Hockey first.'
        }
        Start-Process -FilePath $engine -ArgumentList @('--path', ('"{0}"' -f $game)) -Wait
        return
    }

    $installedVersion = $null
    if (Test-Path -LiteralPath $game) {
        $marker = Join-Path $game $versionFile
        if (-not (Test-Path -LiteralPath $marker -PathType Leaf)) {
            throw "The folder $game already exists and was not created by this installer."
        }
        $installedVersion = (Get-Content -LiteralPath $marker -Raw).Trim()
    }

    if (-not (Test-Path -LiteralPath $engine -PathType Leaf)) {
        $sourceEngine = Find-Godot
        $engineCandidate = Join-Path $install ('engine-' + [guid]::NewGuid() + '.exe')
        try {
            Copy-Item -LiteralPath $sourceEngine -Destination $engineCandidate
            Move-Item -LiteralPath $engineCandidate -Destination $engine
            if ($sourceEngine -eq (Join-Path $install 'downloaded-godot.exe')) { Remove-Item -LiteralPath $sourceEngine -Force }
        } finally {
            if (Test-Path -LiteralPath $engineCandidate) {
                Remove-Item -LiteralPath $engineCandidate -Force
            }
        }
    }

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $remote = Invoke-RestMethod -Uri "https://api.github.com/repos/$repository/commits/main" -TimeoutSec 30
    $revision = [string]$remote.sha
    if ($revision -notmatch '^[a-f0-9]{40}$') {
        throw 'GitHub did not return a valid Bon Hockey revision.'
    }

    if ($revision -ne $installedVersion) {
        $stage = Join-Path $install ('stage-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        [void](New-Item -ItemType Directory -Path $stage)
        $archive = Join-Path $stage 'game.zip'
        $expanded = Join-Path $stage 'src'
        Write-Host "Downloading Bon Hockey $($revision.Substring(0, 7))..."
        Invoke-WebRequest -Uri "https://codeload.github.com/$repository/zip/$revision" -UseBasicParsing -TimeoutSec 300 -OutFile $archive
        Expand-Archive -LiteralPath $archive -DestinationPath $expanded
        $next = Join-Path $expanded "BonSportsProHockey-$revision"
        foreach ($file in @('project.godot', 'main.tscn', 'leagues/default/league.json')) {
            if (-not (Test-Path -LiteralPath (Join-Path $next $file) -PathType Leaf)) {
                throw "The downloaded game is missing $file."
            }
        }

        Write-Host 'Preparing game assets. This can take a few minutes.'
        $importLog = Join-Path $install 'godot-import.log'
        $import = Start-Process -FilePath $engine -ArgumentList @('--headless', '--editor', '--path', ('"{0}"' -f $next), '--import', '--log-file', ('"{0}"' -f $importLog)) -Wait -PassThru -NoNewWindow
        if ($import.ExitCode -ne 0 -or -not (Test-Path -LiteralPath (Join-Path $next '.godot/global_script_class_cache.cfg') -PathType Leaf)) {
            throw 'Godot could not prepare the downloaded game. See godot-import.log in your BonHockey installation folder.'
        }
        Set-Content -LiteralPath (Join-Path $next $versionFile) -Value $revision -Encoding Ascii

        $backup = Join-Path $stage 'old-game'
        if ($installedVersion) {
            Move-Item -LiteralPath $game -Destination $backup
        }
        try {
            Move-Item -LiteralPath $next -Destination $game
        } catch {
            if (Test-Path -LiteralPath $backup) {
                Move-Item -LiteralPath $backup -Destination $game
            }
            throw
        }
        if (Test-Path -LiteralPath $backup) {
            if (Test-Path -LiteralPath $previous) {
                Remove-Item -LiteralPath $previous -Recurse -Force
            }
            Move-Item -LiteralPath $backup -Destination $previous
        }
        Write-Host "Installed Bon Hockey $($revision.Substring(0, 7))."
    } else {
        Write-Host 'Bon Hockey is already up to date.'
    }

    if ($PSScriptRoot -ne $install) {
        foreach ($file in @($launcher, 'BonHockey.ps1')) {
            Copy-Item -LiteralPath (Join-Path $PSScriptRoot $file) -Destination $install -Force
        }
    }
    Add-Shortcuts
    Write-Host 'Use Play Bon Hockey or Update Bon Hockey on your desktop.'
} catch {
    Write-Host ($_ | Out-String) -ForegroundColor Red
    Write-Host "Logs: $install"
    exit 1
} finally {
    # Keep the backup if an interrupted swap left it in the staging directory.
    if ($stage -and -not (Test-Path -LiteralPath (Join-Path $stage 'old-game'))) {
        Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
    }
    if ($logging) { Stop-Transcript | Out-Null }
    if ($lock) {
        $lock.Dispose()
    }
}
