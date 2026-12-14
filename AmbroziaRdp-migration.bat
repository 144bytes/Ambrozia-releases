<# : batch part (PowerShell sees this as a comment)
@echo off
rem RdpCenter -> AmbroziaRdp: one run on a laptop, as administrator. Deletes itself when done.
setlocal
set "SELF=%~f0"
net session >nul 2>&1
if errorlevel 1 (
  echo Requesting administrator rights...
  powershell -NoProfile -Command "Start-Process -FilePath $env:SELF -Verb RunAs"
  exit /b
)
powershell -NoProfile -ExecutionPolicy Bypass -Command "iex ([IO.File]::ReadAllText($env:SELF))"
echo.
pause
(goto) 2>nul & del "%SELF%"
#>

# ---- PowerShell part -------------------------------------------------------------------------------------------
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$OldName = 'RdpCenter'
$NewName = 'AmbroziaRdp'
$Url = 'https://github.com/144bytes/Ambrozia-releases/releases/latest/download/AmbroziaRdp.exe'

function Say($text) { Write-Host $text }
function Ok($text) { Write-Host "  $text" -ForegroundColor Green }
function Warn($text) { Write-Host "  $text" -ForegroundColor Yellow }

$problems = 0
try {
    # 1. The new version: downloaded first, so nothing is touched if there is no internet.
    Say 'Downloading AmbroziaRdp...'
    $download = Join-Path $env:TEMP ("AmbroziaRdp-" + [guid]::NewGuid().ToString('N') + '.exe')
    Invoke-WebRequest -Uri $Url -OutFile $download -UseBasicParsing
    $head = [IO.File]::ReadAllBytes($download)[0..1]
    if ((Get-Item $download).Length -lt 1MB -or $head[0] -ne 0x4D -or $head[1] -ne 0x5A) {
        throw 'the downloaded file is not a program'
    }
    Ok ("downloaded, {0:N1} MB" -f ((Get-Item $download).Length / 1MB))

    # 2. Every profile on this computer that has the old folder.
    $userDirs = Get-CimInstance Win32_UserProfile | Where-Object { -not $_.Special -and $_.LocalPath } |
        ForEach-Object { $_.LocalPath }
    $found = @($userDirs | Where-Object {
        (Test-Path (Join-Path $_ "AppData\Roaming\$OldName")) -or (Test-Path (Join-Path $_ "AppData\Roaming\$NewName"))
    })
    if ($found.Count -eq 0) { throw "no user on this computer has the folder %APPDATA%\$OldName" }

    # 3. The old program closes (in every session), and the browser processes it started with it.
    Say 'Closing RdpCenter...'
    Get-Process -Name $OldName, $NewName -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Get-CimInstance Win32_Process -Filter "Name = 'msedgewebview2.exe'" |
        Where-Object { $_.CommandLine -match "\\AppData\\Roaming\\($OldName|$NewName)\\" } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Seconds 2
    Ok 'closed'

    $shell = New-Object -ComObject WScript.Shell
    foreach ($userDir in $found) {
        $user = Split-Path $userDir -Leaf
        $old = Join-Path $userDir "AppData\Roaming\$OldName"
        $new = Join-Path $userDir "AppData\Roaming\$NewName"
        Say "User $user..."

        # 4. The folder gets the new name: settings, servers and the window's place come along.
        if (Test-Path $old) {
            if (Test-Path $new) { Remove-Item $new -Recurse -Force }
            $moved = $false
            for ($i = 0; $i -lt 30 -and -not $moved; $i++) {
                try { Rename-Item $old $NewName; $moved = $true } catch { Start-Sleep -Seconds 1 }
            }
            if (-not $moved) { throw "could not rename ${old}: a file in it is still open" }
            Ok "folder: $OldName -> $NewName"
        } else {
            Ok "folder $NewName is already there"
        }

        # 5. The old exe and its update leftovers go, the new one takes their place.
        foreach ($f in @("$OldName.exe", "update\$OldName.exe.old", "update\$OldName.exe.new")) {
            $p = Join-Path $new $f
            if (Test-Path $p) { Remove-Item $p -Force }
        }
        $exe = Join-Path $new "$NewName.exe"
        Copy-Item $download $exe -Force
        Ok "program: $exe"

        # 5b. The family's folder scheme: only folders at the top, the files go to data\
        #     (servers, settings, the window's place, the Default.rdp backup). The exe stays where it is.
        $data = Join-Path $new 'data'
        New-Item -ItemType Directory -Force $data | Out-Null
        $loose = @(Get-ChildItem $new -File | Where-Object { $_.Extension -ine '.exe' })
        foreach ($f in $loose) { Move-Item $f.FullName (Join-Path $data $f.Name) -Force }
        if ($loose.Count -gt 0) { Ok ("data: {0} file(s) moved to data\" -f $loose.Count) } else { Ok 'data: already in data\' }

        # 6. Shortcuts to the old exe (desktop, Start menu, taskbar) open the new one.
        $oldExe = Join-Path $old "$OldName.exe"
        # A desktop moved to OneDrive has a localized name there: every top folder of OneDrive is looked at.
        $oneDrive = @(Get-ChildItem (Join-Path $userDir 'OneDrive*') -Directory -ErrorAction SilentlyContinue |
            ForEach-Object { Get-ChildItem $_.FullName -Directory -ErrorAction SilentlyContinue } | ForEach-Object { $_.FullName })
        $dirs = @((Join-Path $userDir 'Desktop')) + $oneDrive + @(
                  (Join-Path $userDir 'AppData\Roaming\Microsoft\Windows\Start Menu\Programs'),
                  (Join-Path $userDir 'AppData\Roaming\Microsoft\Internet Explorer\Quick Launch'),
                  (Join-Path $env:PUBLIC 'Desktop'))
        foreach ($d in $dirs) {
            if (-not (Test-Path $d)) { continue }
            # OneDrive folders are looked at without their subfolders (documents, photos).
            Get-ChildItem $d -Filter *.lnk -Recurse:($oneDrive -notcontains $d) -ErrorAction SilentlyContinue | ForEach-Object {
                try {
                    $l = $shell.CreateShortcut($_.FullName)
                    if ($l.TargetPath -ieq $oldExe -or $l.TargetPath -ieq (Join-Path $new "$OldName.exe")) {
                        $l.TargetPath = $exe
                        $l.WorkingDirectory = $new
                        $l.IconLocation = "$exe,0"
                        $l.Save()
                        # Taskbar pins keep their file name (renaming one unpins it); the others get the new name.
                        if ($_.FullName -notmatch '\\User Pinned\\' -and $_.BaseName -ieq $OldName) {
                            Rename-Item $_.FullName "$NewName.lnk" -ErrorAction SilentlyContinue
                        }
                        Ok "shortcut: $($_.FullName)"
                    }
                } catch {}
            }
        }
    }

    # 7. Microsoft Defender: the exclusions made for the old folder now name the new one.
    Say 'Microsoft Defender exclusions...'
    try {
        $existing = @((Get-MpPreference).ExclusionPath | Where-Object { $_ })
        $oldOnes = @($existing | Where-Object { $_ -match "\\$OldName(\\|$)" })
        foreach ($e in $oldOnes) {
            $replacement = $e -replace "\\$OldName(\\|$)", "\$NewName`$1"
            Add-MpPreference -ExclusionPath $replacement
            Remove-MpPreference -ExclusionPath $e
            Ok "$e -> $replacement"
        }
        # No exclusion to carry over: each migrated folder gets its own.
        if ($oldOnes.Count -eq 0) {
            foreach ($userDir in $found) {
                $p = Join-Path $userDir "AppData\Roaming\$NewName"
                Add-MpPreference -ExclusionPath $p
                Ok "added: $p"
            }
        }
    } catch {
        $problems++
        Warn "exclusions not changed: $($_.Exception.Message)"
    }

    Remove-Item $download -Force -ErrorAction SilentlyContinue

    # 8. Explorer restarts, so the shortcuts show the new icon right away.
    Say 'Refreshing icons...'
    try {
        Stop-Process -Name explorer -Force
        Start-Process explorer.exe
        Ok 'explorer restarted'
    } catch {
        $problems++
        Warn "icons not refreshed: $($_.Exception.Message)"
    }

    Write-Host ''
    if ($problems -eq 0) {
        Write-Host 'Done. Start AmbroziaRdp from the desktop or from the folder above.' -ForegroundColor Green
    } else {
        Write-Host 'Done, with warnings (see above).' -ForegroundColor Yellow
    }
} catch {
    if ($download) { Remove-Item $download -Force -ErrorAction SilentlyContinue }
    Write-Host ''
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host 'Nothing was broken: send a screenshot of this window to the administrator.' -ForegroundColor Red
}
