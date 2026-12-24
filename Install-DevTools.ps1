#Requires -Version 5.1
<#
.SYNOPSIS
    Install or update Mark's dev tools on a dev PC: in WSL (web tools as Docker containers) or in a Windows folder.

.DESCRIPTION
    Tools: groma, codelens (+ its private plugins), sbom-review-kit, techwright, pr-pull, journey-map, omni-uart, arch-text, bpmn-text.

    What it does:
      1. Asks where to install (WSL or a Windows folder) and which tools (all, or pick some).
      2. Shows the plan, tool by tool, and asks before changing anything.
      3. For each tool, numbered [1/N], [2/N] ...: gets the code (git clone the first time, git pull --ff-only
         after that; a checkout with local changes is not pulled, only rebuilt), then builds and installs it.
      4. Prints a summary: each tool's result, how long it took and how to use it.

    The answers are saved in ~\.devtools-installer.json (your user folder). Run the script again to update the
    same tools in the same place (Enter at the first question), or to add or remove tools. -Update does that
    without any questions.

    WSL (-Target Wsl), in ~/devtools by default:
        groma            Docker container, http://localhost:8765
        sbom-review-kit  Docker container, http://localhost:8766
        bpmn-text        Docker container (web editor), http://localhost:8080; not installed unless you choose it
        techwright       Docker container (techwright web), http://localhost:8888, with its diagram editor at /diagrams
        arch-text        Docker image, plus an `arch-text` command that runs it on the current folder
        codelens, omni-uart   a Python virtual environment each, commands in ~/.local/bin
        pr-pull          a Python virtual environment (standard library only), `pr_pull` in ~/.local/bin
        journey-map      just the files: open journey_builder.html in a browser

    Folder (-Target Folder), C:\DevTools by default:
        Every tool installed natively. Commands go in <folder>\bin, which is added to your user PATH.

    Every Python tool gets its own virtual environment (<tool>\.venv), never the system Python; in WSL the
    web tools' Python runs inside their containers.

    Docker is always Docker Engine installed inside WSL, never Docker Desktop:
      - no WSL distribution yet: WSL is set up with Ubuntu (wsl --install -d Ubuntu); you create a Linux user
      - no Docker in the distro: Docker Engine is installed from Docker's apt repository (sudo asks for your
        Linux password), started, and your user added to the docker group
      - the distro uses Docker Desktop's WSL integration: the script stops and says how to turn it off
    A default port that is already taken (8765, 8766, 8080, 8888) moves to the next free one on first install.

    Needs: git. WSL: python3 with python3-venv. Folder: Python 3.11+ and Node.js 20.19+ or 22.12+.
    journey-map is a private repository: you need read access to it. codelens's private
    plugins (codelens-misra: MISRA C, ISO TS 17961) are installed when you have access, else skipped. In WSL
    the script uses Windows' Git Credential Manager when WSL's git has no credential helper of its own.

.PARAMETER Target
    Both (the default choice): Docker container tools (groma, sbom-review-kit, techwright web, bpmn-text editor) in
    WSL, every command-line tool in a Windows folder. Wsl: everything in WSL. Folder: everything in a Windows folder.
    Asked when not given.

.PARAMETER WslPath
    With Both or Wsl: the Linux folder in WSL (default ~/devtools). A Windows path is refused.

.PARAMETER FolderPath
    With Both or Folder: the Windows folder (default C:\DevTools).

.PARAMETER Path
    With -Target Wsl or Folder: the same as -WslPath or -FolderPath.

.PARAMETER Distro
    The WSL distribution (default: asked when there is more than one).

.PARAMETER Tools
    The tools to install or update, such as groma,codelens. Skips the question.

.PARAMETER All
    All the tools, bpmn-text included. Skips the question.

.PARAMETER Update
    Update the saved tools in the saved place with no questions (for a scheduled task, say).

.PARAMETER Yes
    Do not ask before starting.

.PARAMETER Schedule
    Turn on the weekly update: a Windows scheduled task, for you only (no admin rights), runs this script with
    -Update every Monday at 12:37, or at the next chance when the PC was off then. Its output goes to
    ~\.devtools-installer\update.log (the run before that: update.prev.log). On its own, -Schedule only does that.
    An interactive run offers it at the end.

.PARAMETER Unschedule
    Turn the weekly update off (removes the scheduled task) and stop.

.PARAMETER ResetPassword
    Set the password of a sign-in for groma and techwright web (in WSL). Asks for the name and the new password;
    a name that does not exist yet becomes an admin account. Also on the first menu when the script is run again.

.PARAMETER Info
    Write TOOLS.md again from what is installed now (links with their real ports, whether each container runs,
    commands, folders, how to start and stop the containers) and open it. Every install or update writes it too:
    in the Windows tools folder, or ~\.devtools-installer when everything is in WSL.

.PARAMETER NoSelfUpdate
    With -Update, do not update this script first. Normally -Update first runs git pull when the script is in a
    clone of devtools-installer, or downloads the latest copy when it is the copy the weekly update keeps.

.EXAMPLE
    .\Install-DevTools.ps1
.EXAMPLE
    .\Install-DevTools.ps1 -Target Wsl -All
.EXAMPLE
    .\Install-DevTools.ps1 -Target Folder -Path D:\Tools -Tools pr-pull,codelens
.EXAMPLE
    .\Install-DevTools.ps1 -Update
.EXAMPLE
    .\Install-DevTools.ps1 -Schedule
#>
[CmdletBinding()]
param(
    [string]$Target,   # Both, Wsl or Folder (checked below: a ValidateSet would refuse clearing it on "Start over")
    [string]$Path,
    [string]$WslPath,
    [string]$FolderPath,
    [string]$Distro,
    [string[]]$Tools,
    [switch]$All,
    [switch]$Update,
    [switch]$Yes,
    [switch]$Schedule,
    [switch]$Unschedule,
    [switch]$NoSelfUpdate,
    [switch]$Info,
    [switch]$ResetPassword
)

$ErrorActionPreference = 'Stop'
if ($Target -and $Target -notin 'Both', 'Wsl', 'Folder') { throw "-Target must be Both, Wsl or Folder (not '$Target')." }

# Run as a file: exit with the code. Run as a script block (straight from GitHub): stop without closing the window.
function Stop-Script([int]$Code) {
    $global:LASTEXITCODE = $Code
    if ($PSCommandPath) { exit $Code }
    break
}
# In your home folder, so a rerun finds it wherever the script is (also when run straight from GitHub).
$SettingsFile = Join-Path $HOME '.devtools-installer.json'
$StateDir = Join-Path $HOME '.devtools-installer'          # the weekly update's copy of this script, and its logs
$TaskName = 'devtools-installer weekly update'
$RawUrl = 'https://raw.githubusercontent.com/markbac/devtools-installer/main/Install-DevTools.ps1'

# --- weekly update (Windows scheduled task) ------------------------------------------------------------------------
function Get-WeeklyTask { Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue }

function Register-WeeklyUpdate {
    # The task needs a script file that stays put: this one when it is a file outside the temp folder, else a copy
    # in ~\.devtools-installer that -Update keeps current from GitHub.
    $script = $PSCommandPath
    if (-not $script -or $script.StartsWith([IO.Path]::GetTempPath(), [StringComparison]::OrdinalIgnoreCase)) {
        New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
        $script = Join-Path $StateDir 'Install-DevTools.ps1'
        Write-Sub "Saving a copy of the installer for the weekly update: $script"
        Invoke-WebRequest -UseBasicParsing $RawUrl -OutFile $script
    }
    New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
    $log = Join-Path $StateDir 'update.log'
    $prev = Join-Path $StateDir 'update.prev.log'
    $command = "Move-Item -Force -ErrorAction SilentlyContinue '$log' '$prev'; & '$script' -Update *> '$log'; exit `$LASTEXITCODE"
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' `
        -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command `"$command`""
    $trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Monday -At '12:37'
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -RunOnlyIfNetworkAvailable -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 3)
    # Interactive: runs as you while you are signed in (WSL needs that), with no stored password and no admin rights.
    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal `
        -Description 'Updates the markbac dev tools: Install-DevTools.ps1 -Update (github.com/markbac/devtools-installer)' -Force | Out-Null
    Write-Host "Weekly update is on: Mondays at 12:37 (or at the next chance), scheduled task '$TaskName'." -ForegroundColor Green
    Write-Note "Runs: $script -Update"
    Write-Note "Log:  $log"
    Write-Note 'Turn it off with -Unschedule, or in Task Scheduler.'
}

function Update-Self {
    # -Update first brings this script up to date, then runs the new version when it changed.
    if ($NoSelfUpdate -or -not $PSCommandPath) { return }
    $dir = Split-Path $PSCommandPath
    $before = (Get-FileHash $PSCommandPath).Hash
    if (Test-Path (Join-Path $dir '.git')) {
        if (git -C $dir status --porcelain --untracked-files=no) { Write-Note 'installer: local changes, so it is not pulled'; return }
        Write-Sub "Updating the installer itself: git pull in $dir"
        git -C $dir pull -q --ff-only | Out-Host
        if ($LASTEXITCODE) { Write-Warning 'installer pull failed; using this version'; return }
    }
    elseif ($PSCommandPath -eq (Join-Path $StateDir 'Install-DevTools.ps1')) {
        Write-Sub 'Updating the installer itself: downloading the latest from GitHub'
        $tmp = "$PSCommandPath.new"
        try { Invoke-WebRequest -UseBasicParsing $RawUrl -OutFile $tmp; Move-Item -Force $tmp $PSCommandPath }
        catch { Write-Warning "installer download failed ($_); using this version"; return }
    }
    else { return }
    if ((Get-FileHash $PSCommandPath).Hash -ne $before) {
        Write-Sub 'The installer changed: running the new version'
        & $PSCommandPath -Update -NoSelfUpdate
        Stop-Script $LASTEXITCODE
    }
    Write-Note 'installer already up to date'
}

# --- the tools: what each is, and how it is installed in each place ---------------------------------------------
$Catalog = [ordered]@{
    'groma'           = @{ Desc = 'requirements management (web server + req CLI)'
                           Wsl = 'Docker container on http://localhost:8765'
                           Folder = 'groma''s own update script: Python venv, web UI build; req/groma commands' }
    'codelens'        = @{ Desc = 'C/C++/Python static analysis, with pylint and its private plugins (MISRA) when you have access'
                           Wsl = 'Python venv with codelens[python] + private plugins you can reach; codelens command'
                           Folder = 'Python venv with codelens[python] + private plugins you can reach; codelens command' }
    'sbom-review-kit' = @{ Desc = 'SBOM generation and component reviews'
                           Wsl = 'Docker container on http://localhost:8766'
                           Folder = 'Python venv; sbom-* commands (sbom-ui for the web UI)' }
    'techwright'      = @{ Desc = 'Markdown to Word/PowerPoint/PDF/HTML, with a web editor for documents and diagrams'
                           Wsl = 'techwright web in Docker on http://localhost:8888, diagram editor at /diagrams (first build ~5 GB, 5-30 min)'
                           Folder = 'Python venv; techwright command (its conversions use Docker Engine in WSL)' }
    'pr-pull'         = @{ Desc = 'review ADO/GitHub/GitLab pull requests locally'
                           Wsl = 'Python venv (standard library only); pr_pull command'
                           Folder = 'Python venv (standard library only); pr_pull command' }
    'journey-map'     = @{ Desc = 'journey map / architecture slide builder, one HTML file (private repo)'
                           Wsl = 'files only: open journey_builder.html'
                           Folder = 'files only; journey-map command opens it' }
    'omni-uart'       = @{ Desc = 'serial/UART terminal and logger'
                           Wsl = 'Python venv; omni-uart command (serial ports need usbipd)'
                           Folder = 'Python venv; omni-uart command' }
    'arch-text'       = @{ Desc = 'architecture diagrams as text -> Excalidraw/SVG/PNG'
                           Wsl = 'Docker image; arch-text command runs it'
                           Folder = 'npm build + Chromium; arch-text command' }
    'bpmn-text'       = @{ Desc = 'BPMN as text, with a web editor'
                           Wsl = 'web editor in Docker on http://localhost:8080'
                           Folder = 'bpmn-text''s own update script: npm build, Chromium; bpmn-text command' }
}
$Names = @($Catalog.Keys)
$CodeLensPlugins = @('codelens-misra')   # private plugin repos, installed into codelens's venv when you can reach them
# Tools that run as Docker containers. With -Target Both they go to WSL, and every other tool to a Windows folder.
$ContainerTools = @('groma', 'sbom-review-kit', 'techwright', 'bpmn-text')

# --- output helpers ----------------------------------------------------------------------------------------------
function Write-Banner([string]$Text) {
    $line = '=' * 78
    Write-Host "`n$line`n  $Text`n$line" -ForegroundColor Cyan
}
function Write-ToolHeader([int]$N, [int]$Of, [string]$Name, [string]$How) {
    Write-Host ("`n[{0}/{1}] {2}" -f $N, $Of, $Name) -ForegroundColor Cyan -NoNewline
    Write-Host "  - $How" -ForegroundColor DarkCyan
}
function Write-Sub([string]$Text) { Write-Host "  > $Text" -ForegroundColor White }
function Write-Note([string]$Text) { Write-Host "    $Text" -ForegroundColor DarkGray }
function Format-Time([TimeSpan]$T) { if ($T.TotalMinutes -ge 1) { '{0}m {1:00}s' -f [int][math]::Floor($T.TotalMinutes), $T.Seconds } else { '{0}s' -f [int]$T.TotalSeconds } }

# --- questions ---------------------------------------------------------------------------------------------------
function Read-Choice([string]$Prompt, [string[]]$Options, [int]$Default = 1) {
    Write-Host "`n$Prompt" -ForegroundColor Yellow
    for ($i = 0; $i -lt $Options.Count; $i++) { Write-Host ("  {0}) {1}" -f ($i + 1), $Options[$i]) }
    while ($true) {
        $a = Read-Host "Choose 1-$($Options.Count) [$Default]"
        if (-not $a) { return $Default }
        if ($a -match '^\d+$' -and [int]$a -ge 1 -and [int]$a -le $Options.Count) { return [int]$a }
        Write-Host '  Type one of the numbers.' -ForegroundColor Yellow
    }
}

function Select-Tools([string[]]$Current) {
    Write-Host "`nPick the tools:" -ForegroundColor Yellow
    for ($i = 0; $i -lt $Names.Count; $i++) {
        $mark = if ($Current -contains $Names[$i]) { '*' } else { ' ' }
        Write-Host ("  {0}{1,2}) {2,-16} {3}" -f $mark, ($i + 1), $Names[$i], $Catalog[$Names[$i]].Desc)
    }
    if ($Current) { Write-Host '  (* = installed now; leave one out to stop updating it - nothing is uninstalled)' -ForegroundColor DarkGray }
    while ($true) {
        $a = Read-Host 'Numbers or names, separated by commas or spaces (e.g. 1,3,5)'
        $picked = @(); $bad = @()
        foreach ($t in ($a -split '[,\s]+' | Where-Object { $_ })) {
            if ($t -match '^\d+$' -and [int]$t -ge 1 -and [int]$t -le $Names.Count) { $picked += $Names[[int]$t - 1] }
            elseif ($Names -contains $t) { $picked += $t }
            else { $bad += $t }
        }
        if ($bad) { Write-Host "  Not a tool: $($bad -join ', ')" -ForegroundColor Yellow; continue }
        if ($picked) { return @($picked | Select-Object -Unique) }
    }
}


# --- TOOLS.md: where everything is ------------------------------------------------------------------------------
$Commands = @{   # the commands each tool gives you (Windows folder: in <folder>\bin; WSL: in ~/.local/bin)
    'groma' = 'req, groma'; 'codelens' = 'codelens'; 'techwright' = 'techwright'; 'pr-pull' = 'pr_pull'
    'omni-uart' = 'omni-uart'; 'arch-text' = 'arch-text'; 'bpmn-text' = 'bpmn-text'; 'journey-map' = 'journey-map'
    'sbom-review-kit' = 'sbom-ui, sbom-generate, sbom-review-report, sbom-compare, sbom-check-upstream, sbom-check-vulns'
}
$ComposeDir = @{ 'groma' = 'groma'; 'sbom-review-kit' = 'sbom-review-kit'; 'bpmn-text' = 'bpmn-text'; 'techwright' = 'techwright/deploy/web' }

function Invoke-WslProbe([string]$D, [string]$Script, [string[]]$ProbeArgs) {
    # Runs a small bash script in WSL and returns its output lines ($null if WSL did not answer).
    $tmp = Join-Path $env:TEMP "devtools-probe-$PID.sh"
    [IO.File]::WriteAllText($tmp, ($Script -replace "`r`n", "`n"), (New-Object Text.UTF8Encoding $false))
    try {
        $lt = "$(& wsl.exe -d $D -- wslpath -a ($tmp -replace '\\', '/') 2>$null)".Trim()
        if ($lt) { & wsl.exe -d $D -e bash $lt @ProbeArgs 2>$null }
    }
    finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
}

function Get-ToolsDocPath($S) {
    $win = if ($S.FolderPath) { $S.FolderPath } elseif ($S.Target -eq 'Folder') { $S.Path } else { $null }
    if ($win) { Join-Path $win 'TOOLS.md' } else { Join-Path $StateDir 'TOOLS.md' }
}

function New-ToolsDoc {
    # Writes TOOLS.md from the saved choices and what WSL reports now (ports, running containers). Returns its path.
    if (-not (Test-Path $SettingsFile)) { throw "Nothing installed yet ($SettingsFile): run the script first." }
    $S = Get-Content $SettingsFile -Raw | ConvertFrom-Json
    $T = $S.Target
    $wslRoot = if ($S.WslPath) { $S.WslPath } elseif ($T -eq 'Wsl') { $S.Path } else { $null }
    $winRoot = if ($S.FolderPath) { $S.FolderPath } elseif ($T -eq 'Folder') { $S.Path } else { $null }
    $tools = @($Names | Where-Object { @($S.Tools) -contains $_ })
    $wslTools = @($tools | Where-Object { $T -eq 'Wsl' -or ($T -eq 'Both' -and $ContainerTools -contains $_) })
    $winTools = @($tools | Where-Object { $wslTools -notcontains $_ })
    $D = $S.Distro

    # What WSL says now: the real folder, each web tool's port (it may have moved off its default) and whether it runs.
    $state = @{}; $root = $null; $unc = $null
    if ($wslTools -and $D) {
        $q = @'
R="${1#path=}"; R="${R/#\~/$HOME}"; echo "root|$R"
port() { grep -oP "^$2=\K.*" "$1" 2>/dev/null || echo "$3"; }
up() { [ -d "$1" ] || { echo missing; return; }; (cd "$1" && [ -n "$(docker compose ps --status running -q 2>/dev/null)" ]) && echo running || echo stopped; }
echo "groma|$(port "$R/groma/.env" GROMA_PORT 8765)|$(up "$R/groma")"
echo "sbom-review-kit|$(port "$R/sbom-review-kit/.env" SBOM_PORT 8766)|$(up "$R/sbom-review-kit")"
echo "techwright|$(port "$R/techwright/deploy/web/.env" TECHWRIGHT_WEB_PORT 8888)|$(up "$R/techwright/deploy/web")"
echo "bpmn-text|$(port "$R/bpmn-text/.env" BPMN_TEXT_PORT 8080)|$(up "$R/bpmn-text")"
'@
        $out = Invoke-WslProbe $D $q @("path=$wslRoot")
        foreach ($l in @($out)) { $f = "$l" -split '\|'; if ($f.Count -ge 2) { $state[$f[0]] = $f } }
        if ($state['root']) { $root = $state['root'][1]; $unc = "\\wsl.localhost\$D" + ($root -replace '/', '\') }
        else { $root = $wslRoot }
    }

    $L = New-Object System.Collections.Generic.List[string]
    $L.Add("# Dev tools on $env:COMPUTERNAME")
    $L.Add('')
    $L.Add("Written by [devtools-installer](https://github.com/markbac/devtools-installer) on $(Get-Date -Format 'yyyy-MM-dd HH:mm'). It is rewritten at every install or update; to refresh it now: ``Install-DevTools.ps1 -Info``.")
    $L.Add('')

    # Web tools
    $web = @($tools | Where-Object { $ContainerTools -contains $_ })
    if ($web) {
        $L.Add('## Web tools (open in a browser)'); $L.Add('')
        $L.Add('| Tool | Link | Now | Runs in |'); $L.Add('|---|---|---|---|')
        foreach ($t in $web) {
            if ($wslTools -contains $t) {
                $st = $state[$t]
                $port = if ($st) { $st[1] } else { '?' }
                $now = if (-not $st) { 'unknown (WSL did not answer)' } elseif ($st[2] -eq 'running') { 'running' } elseif ($st[2] -eq 'missing') { 'not installed' } else { 'stopped: see [Containers](#containers-in-wsl)' }
                $name = if ($t -eq 'techwright') { 'techwright web' } elseif ($t -eq 'bpmn-text') { 'bpmn-text editor' } else { $t }
                $L.Add("| $name | [http://localhost:$port](http://localhost:$port) | $now | Docker in WSL ($D) |")
                if ($t -eq 'techwright') { $L.Add("| techwright web: diagram editor (BPMN, arch-text, Mermaid, PlantUML and more) | [http://localhost:$port/diagrams](http://localhost:$port/diagrams) | $now | Docker in WSL ($D) |") }
            }
            else {
                $how = switch ($t) {
                    'groma' { '`req serve` in a requirements repository' }
                    'sbom-review-kit' { '`sbom-ui` (prints its address)' }
                    'bpmn-text' { "``$(Join-Path $winRoot 'bpmn-text\scripts\update.ps1') -NoPull -Serve``" }
                    'techwright' { 'command line only here (techwright web is the WSL install)' }
                }
                $L.Add("| $t | start it yourself: $how | - | Windows |")
            }
        }
        if ($wslTools | Where-Object { $ContainerTools -contains $_ }) {
            $L.Add('')
            $L.Add("The containers run while WSL is running. WSL stops a while after its last window closes: open a WSL terminal (or run ``wsl -d $D``) and they start again by themselves. Links work from this PC only.")
        }
        $L.Add('')
    }

    # Command-line tools
    $cli = @($tools | Where-Object { -not ($wslTools -contains $_ -and $ContainerTools -contains $_) })
    if ($cli) {
        $L.Add('## Command-line tools'); $L.Add('')
        $L.Add('| Tool | Commands | Runs in | What for |'); $L.Add('|---|---|---|---|')
        foreach ($t in $cli) {
            $where = if ($wslTools -contains $t) { "WSL ($D): ``~/.local/bin``" } else { "Windows: ``$(Join-Path $winRoot 'bin')``" }
            $cmd = ($Commands[$t] -split ', ' | ForEach-Object { "``$_``" }) -join ', '
            if ($t -eq 'journey-map') {
                $file = if ($wslTools -contains $t) { "$unc\journey-map\journey_builder.html" } else { Join-Path $winRoot 'journey-map\journey_builder.html' }
                $cmd = if ($wslTools -contains $t) { "open ``$file``" } else { "$cmd (opens ``$file``)" }
            }
            $L.Add("| $t | $cmd | $where | $($Catalog[$t].Desc) |")
        }
        $L.Add('')
        $L.Add('Each command has `--help`. `codelens doctor` and `techwright doctor` check what those tools need.')
        $L.Add('')
    }

    # Folders
    $L.Add('## Folders'); $L.Add('')
    if ($wslTools) {
        $L.Add("- **WSL** ($D): ``$root``")
        if ($unc) { $L.Add("  - from Windows: [$unc]($(($unc -replace '\\', '/') -replace '^//', 'file://'))  (paste ``$unc`` into Explorer)") }
        $L.Add('  - commands: `~/.local/bin`')
    }
    if ($winTools) {
        $L.Add("- **Windows:** ``$winRoot``")
        $L.Add("  - commands: ``$(Join-Path $winRoot 'bin')`` (first on your user PATH)")
    }
    $L.Add('- Each tool has its own folder (its git clone) in there; Python tools keep their virtual environment in `<tool>/.venv`.')
    $L.Add('')

    # Containers
    $managed = @($wslTools | Where-Object { $ComposeDir.ContainsKey($_) })
    if ($managed) {
        $L.Add('## Containers in WSL'); $L.Add('')
        $L.Add('From PowerShell (or drop the `wsl ... --` part inside a WSL terminal):'); $L.Add('')
        $L.Add('| Tool | Start | Stop | Logs |'); $L.Add('|---|---|---|---|')
        foreach ($t in $managed) {
            $dir = "$root/$($ComposeDir[$t])"
            $pre = "wsl -d $D --cd $dir --"
            $L.Add("| $t | ``$pre docker compose up -d`` | ``$pre docker compose stop`` | ``$pre docker compose logs -f`` |")
        }
        $L.Add('')
        $L.Add("Docker is Docker Engine inside WSL ($D), not Docker Desktop. All containers: ``wsl -d $D -- docker ps``.")
        $L.Add('')
    }

    # Updates
    $L.Add('## Updating'); $L.Add('')
    $L.Add('Run the installer again and press Enter at the first question, or with no questions:'); $L.Add('')
    $L.Add('```powershell'); $L.Add('Install-DevTools.ps1 -Update'); $L.Add('```'); $L.Add('')
    $task = Get-WeeklyTask
    if ($task) {
        $next = (Get-ScheduledTaskInfo -TaskName $TaskName).NextRunTime
        $L.Add("Weekly update: **on**, next on $($next.ToString('ddd d MMM HH:mm')). Log: ``$(Join-Path $StateDir 'update.log')``. Off: ``-Unschedule``.")
    }
    else { $L.Add('Weekly update: **off**. On: `Install-DevTools.ps1 -Schedule`.') }
    $L.Add('')
    $L.Add("Your choices: ``$SettingsFile``.")
    $L.Add('')

    # Links
    $L.Add('## Each tool'); $L.Add('')
    foreach ($t in $tools) { $L.Add("- [$t](https://github.com/markbac/$t): $($Catalog[$t].Desc)") }
    if ($tools -contains 'codelens') { $L.Add("  - codelens's private plugins: $(($CodeLensPlugins | ForEach-Object { "[$_](https://github.com/markbac/$_)" }) -join ', ') (installed when you have access)") }

    $doc = Get-ToolsDocPath $S
    New-Item -ItemType Directory -Force -Path (Split-Path $doc) | Out-Null
    [IO.File]::WriteAllText($doc, ($L -join "`r`n") + "`r`n", (New-Object Text.UTF8Encoding $false))
    return $doc
}

Write-Banner 'Dev tools installer: installs or updates markbac tools'

if ($Info) {
    $doc = New-ToolsDoc
    Write-Host "Written: $doc" -ForegroundColor Green
    Invoke-Item $doc
    Stop-Script 0
}

if ($Unschedule) {
    if (Get-WeeklyTask) { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false; Write-Host 'Weekly update is off: the scheduled task is removed.' }
    else { Write-Host 'Weekly update was not on.' }
    Stop-Script 0
}
if ($Schedule -and -not ($Target -or $Tools -or $All -or $Update)) {
    if (-not (Test-Path $SettingsFile)) { throw "Nothing installed yet ($SettingsFile): run the script once first, then -Schedule." }
    Register-WeeklyUpdate
    Stop-Script 0
}
if ($Update) { Update-Self }

$saved = $null
$reuse = $false
if (Test-Path $SettingsFile) { $saved = Get-Content $SettingsFile -Raw | ConvertFrom-Json }

function Use-Saved($S) {
    # Older settings files had one Path, for their one place.
    $script:Target = $S.Target
    $script:WslPath = if ($S.WslPath) { $S.WslPath } elseif ($S.Target -eq 'Wsl') { $S.Path } else { $null }
    $script:FolderPath = if ($S.FolderPath) { $S.FolderPath } elseif ($S.Target -eq 'Folder') { $S.Path } else { $null }
    $script:Distro = $S.Distro
    $script:reuse = $true
}
function Format-Where([string]$T, [string]$W, [string]$F, [string]$D) {
    switch ($T) {
        'Wsl'    { "WSL $D, $W" }
        'Folder' { "Windows folder $F" }
        'Both'   { "containers in WSL $D, $W; command-line tools in Windows folder $F" }
    }
}

# --- the admin account for groma and techwright web -------------------------------------------------------------
function Read-Account([switch]$Always) {
    # Asks for the admin account to create, but only for a web tool that has none yet (-Always: for a password
    # reset, every one). Leaves it in DEVTOOLS_USER / DEVTOOLS_PASS, which WSLENV hands to the WSL part (never on
    # a command line).
    if ($env:DEVTOOLS_PASS) { if (-not $env:DEVTOOLS_USER) { $env:DEVTOOLS_USER = 'admin' }; return }
    $web = @($WslTools | Where-Object { $_ -in 'groma', 'techwright' })
    if (-not $web) { return }
    if ($Always) { $need = $web } else {
    if ($Update -or $Yes) { return }
    $q = @'
R="${1#path=}"; R="${R/#\~/$HOME}"; shift
for t in "$@"; do case "$t" in
  techwright) [ -f "$R/techwright/deploy/web/.env" ] || echo techwright ;;
  groma) if [ -f "$R/groma/.env" ] && (cd "$R/groma" && docker compose exec -T groma test -s /repo/.groma/users.yaml) >/dev/null 2>&1; then :; else echo groma; fi ;;
esac; done
'@
    $need = @(Invoke-WslProbe $Distro $q (@("path=$Path") + $web) | Where-Object { $_ })
    }
    if (-not $need) { return }
    $names = ($need | ForEach-Object { if ($_ -eq 'techwright') { 'techwright web' } else { $_ } }) -join ' and '
    if ($Always) {
        Write-Banner 'Set or reset a sign-in password'
        Write-Host "For $names. A name that exists gets the new password; a new name becomes an admin account."
        Write-Note '(press Enter at the password to cancel)'
    }
    else {
        Write-Banner 'Sign-in account'
        Write-Host "$names will get an admin account you can sign in with. Choose its name and password"
        Write-Note '(only for this install; press Enter at the password to skip: techwright then gets a random one, groma none)'
    }
    do { $u = Read-Host '  User name [admin]'; if (-not $u) { $u = 'admin' }
         $okName = $u -match '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$'
         if (-not $okName) { Write-Host '  Letters, digits, dot, dash or underscore only.' -ForegroundColor Yellow } } until ($okName)
    while ($true) {
        $p1 = Read-Host '  Password (8 characters or more)' -AsSecureString
        $t1 = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($p1))
        if (-not $t1) { Write-Note 'Skipped: no account chosen.'; return }
        if ($t1.Length -lt 8) { Write-Host '  At least 8 characters, please.' -ForegroundColor Yellow; continue }
        $p2 = Read-Host '  Password again' -AsSecureString
        $t2 = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($p2))
        if ($t1 -ne $t2) { Write-Host '  The two passwords differ: again.' -ForegroundColor Yellow; continue }
        break
    }
    $env:DEVTOOLS_USER = $u; $env:DEVTOOLS_PASS = $t1
    Write-Note "Account $u will be made for $names."
}

function Invoke-ResetPassword {
    # Sets the password of an account in groma and techwright web (in WSL), making it as an admin if it is new.
    if (-not $saved) { throw "Nothing installed yet ($SettingsFile): run the script first." }
    Use-Saved $saved
    $script:WslTools = @(@($saved.Tools) | Where-Object { $_ -in 'groma', 'techwright' -and ($Target -eq 'Wsl' -or $Target -eq 'Both') })
    if (-not $WslTools) { Write-Host 'Neither groma nor techwright web is installed in WSL here: there is no sign-in to reset.' -ForegroundColor Yellow; return 1 }
    $script:Path = $WslPath
    Read-Account -Always
    if (-not $env:DEVTOOLS_PASS) { return 0 }
    $env:WSLENV = (@(($env:WSLENV -split ':') | Where-Object { $_ -and $_ -notmatch '^DEVTOOLS_(USER|PASS)' }) + 'DEVTOOLS_USER', 'DEVTOOLS_PASS') -join ':'
    $q = @'
R="${1#path=}"; R="${R/#\~/$HOME}"; shift; U="$DEVTOOLS_USER"; P="$DEVTOOLS_PASS"
twice() { printf '%s\n%s\n' "$P" "$P"; }
for t in "$@"; do case "$t" in
  groma)
    cd "$R/groma" 2>/dev/null || { echo "groma|FAIL|not installed in $R/groma"; continue; }
    if docker compose run --rm -T groma req user list --repo /repo 2>/dev/null | awk '{print $1}' | grep -qxF -- "$U"; then
      twice | docker compose run --rm -T groma req user passwd "$U" --repo /repo >/dev/null 2>&1 && r="password of $U changed" || r=""
    else
      docker compose exec -T groma test -d /repo/requirements >/dev/null 2>&1 || docker compose run --rm -T groma req init defaults --repo /repo --id my-reqs --title 'My requirements' >/dev/null 2>&1
      twice | docker compose run --rm -T groma req user add "$U" --role admin --repo /repo >/dev/null 2>&1 && r="admin account $U added" || r=""
    fi
    [ -n "$r" ] && { docker compose restart >/dev/null 2>&1; echo "groma|OK|$r"; } || echo "groma|FAIL|could not set it: cd $R/groma && docker compose run --rm groma req user passwd $U --repo /repo"
    ;;
  techwright)
    cd "$R/techwright/deploy/web" 2>/dev/null || { echo "techwright|FAIL|not installed in $R/techwright"; continue; }
    if docker compose run --rm -T techwright-web techwright web user list 2>/dev/null | awk '{print $1}' | grep -qxF -- "$U"; then
      twice | docker compose run --rm -T techwright-web techwright web user password "$U" >/dev/null 2>&1 && r="password of $U changed" || r=""
    else
      twice | docker compose run --rm -T techwright-web techwright web user add "$U" --admin >/dev/null 2>&1 && r="admin account $U added" || r=""
    fi
    [ -n "$r" ] && { docker compose restart >/dev/null 2>&1; echo "techwright|OK|$r"; } || echo "techwright|FAIL|could not set it: cd $R/techwright/deploy/web && docker compose run --rm techwright-web techwright web user password $U"
    ;;
esac; done
'@
    Write-Sub 'Setting it in WSL (each tool restarts for a few seconds)'
    try { $out = Invoke-WslProbe $Distro $q (@("path=$WslPath") + $WslTools) }
    finally { Remove-Item Env:DEVTOOLS_PASS, Env:DEVTOOLS_USER -ErrorAction SilentlyContinue }
    $bad = 0
    foreach ($l in @($out)) {
        $f = "$l" -split '\|', 3; if ($f.Count -ne 3) { continue }
        $name = if ($f[0] -eq 'techwright') { 'techwright web' } else { $f[0] }
        Write-Host ('  {0,-5} {1,-15} {2}' -f $f[1], $name, $f[2]) -ForegroundColor $(if ($f[1] -eq 'OK') { 'Green' } else { 'Red' })
        if ($f[1] -ne 'OK') { $bad++ }
    }
    if (-not $out) { Write-Host "  WSL ($Distro) did not answer." -ForegroundColor Red; $bad++ }
    return [int]($bad -gt 0)
}

if ($ResetPassword) { Stop-Script (Invoke-ResetPassword) }

if ($Update) {
    if (-not $saved) { throw "Nothing saved yet ($SettingsFile): run the script once without -Update." }
    Use-Saved $saved
    $Tools = @($saved.Tools)
    Write-Host 'Updating the saved tools (-Update).'
}
elseif ($saved -and -not $Target -and -not $Tools -and -not $All) {
    Use-Saved $saved; $reuse = $false   # only once they choose 1 or 2
    Write-Host "Last time: $($saved.Tools -join ', ')`n       in: $(Format-Where $Target $WslPath $FolderPath $Distro)"
    $c = Read-Choice 'What now?' @('Update those tools', 'Choose tools again (add or remove)', 'Start over (install somewhere else)',
                                   'Set or reset a sign-in password (groma, techwright web)')
    if ($c -eq 4) { Stop-Script (Invoke-ResetPassword) }
    if ($c -le 2) { $reuse = $true } else { $Target = $null; $WslPath = $null; $FolderPath = $null; $Distro = $null }
    if ($c -eq 1) { $Tools = @($saved.Tools) }
    if ($c -eq 2) { $Tools = Select-Tools @($saved.Tools) }
}

# --- where -------------------------------------------------------------------------------------------------------
if (-not $Target) {
    $c = Read-Choice 'Install where?' @(
        'Split (recommended): Docker containers in WSL, command-line tools in a Windows folder',
        'Everything in WSL: containers, and the command-line tools in Linux',
        'Everything in a Windows folder (no containers: the web tools run natively)')
    $Target = @('Both', 'Wsl', 'Folder')[$c - 1]
}
if ($Path) {   # -Path is the folder of a single place
    if ($Target -eq 'Wsl' -and -not $WslPath) { $WslPath = $Path }
    elseif ($Target -eq 'Folder' -and -not $FolderPath) { $FolderPath = $Path }
    elseif ($Target -eq 'Both') { throw '-Path is for -Target Wsl or Folder. With -Target Both, use -WslPath and -FolderPath.' }
}

# --- which tools -------------------------------------------------------------------------------------------------
if ($All) { $Tools = $Names }
if (-not $Tools) {
    # techwright web (in WSL) edits BPMN too, so bpmn-text's own editor is extra there. A Windows folder has no techwright web.
    $usual = @($Names | Where-Object { $Target -eq 'Folder' -or $_ -ne 'bpmn-text' })
    $options = if ($Target -eq 'Folder') { "All of them ($($Names.Count))", 'Let me pick' }
               else { "All but bpmn-text ($($usual.Count)): techwright web edits BPMN diagrams too", 'Let me pick', "All of them ($($Names.Count)), with bpmn-text's own web editor" }
    $c = Read-Choice 'Which tools?' $options
    $Tools = switch ($c) { 1 { $usual } 2 { Select-Tools @() } 3 { $Names } }
}
$Tools = @($Tools | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
# Old names: codelens-misra was a tool of its own for a while; it now comes with codelens.
$Tools = @($Tools | ForEach-Object { if ($_ -eq 'codelens-misra') { 'codelens' } else { $_ } } | Select-Object -Unique)
$unknown = @($Tools | Where-Object { $Names -notcontains $_ })
if ($unknown) { throw "Unknown tool(s): $($unknown -join ', '). Known: $($Names -join ', ')" }
$Tools = @($Names | Where-Object { $Tools -contains $_ })   # catalogue order

$WslTools = @(); $WinTools = @()
switch ($Target) {
    'Wsl'    { $WslTools = $Tools }
    'Folder' { $WinTools = $Tools }
    'Both'   { $WslTools = @($Tools | Where-Object { $ContainerTools -contains $_ })
               $WinTools = @($Tools | Where-Object { $ContainerTools -notcontains $_ }) }
}

# --- WSL: only when something goes there -------------------------------------------------------------------------
function Get-WslDistros {
    # docker-desktop* are Docker Desktop's own distros: never used. Callers wrap the result in @(): a single name
    # would otherwise come back as a plain string, and [0] would be its first letter.
    if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) { return @() }
    $out = try { wsl.exe -l -q 2>$null } catch { $null }
    if ($LASTEXITCODE -ne 0) { return @() }   # no distribution: it prints a help message instead of names
    $out | ForEach-Object { ($_ -replace "`0", '').Trim() } | Where-Object { $_ -and $_ -notmatch '^docker-desktop' }
}
function Test-WslPath([string]$P) {
    # WSL tools live in Linux's own disk: a Windows folder (C:\..., or /mnt/c/...) is slow, and techwright's and the
    # containers' file ownership does not work there.
    if ($P -match '^[A-Za-z]:' -or $P -match '\\') { return 'that is a Windows folder' }
    if ($P -match '^/mnt/[a-z](/|$)') { return 'that is a Windows drive seen from WSL' }
    if ($P -notmatch '^(~|/)') { return 'use a Linux path that starts with ~/ or /' }
    return $null
}

if ($WslTools) {
    $list = @(Get-WslDistros)
    if (-not $list) {
        Write-Banner 'WSL has no Linux distribution: setting up WSL with Ubuntu'
        Write-Host 'This runs: wsl --install -d Ubuntu'
        Write-Host ' - Windows may ask for admin rights (UAC), and to restart if WSL was not turned on before.'
        Write-Host ' - Ubuntu then asks you for a new Linux user name and password. Remember the password:'
        Write-Host '   sudo asks for it when this script installs Docker Engine.'
        if (-not ($Yes -or $Update)) {
            $a = Read-Host 'Set up WSL with Ubuntu now? [Y/n]'
            if ($a -and $a -notmatch '^(y|yes)$') { Write-Host 'Stopped: nothing was changed.'; Stop-Script 0 }
        }
        wsl.exe --install -d Ubuntu
        $list = @(Get-WslDistros)
        if (-not $list) {
            Write-Host "`nWSL is not ready yet. If Windows asked for a restart, restart, open Ubuntu once from the Start menu" -ForegroundColor Yellow
            Write-Host 'to create your Linux user, then run this script again.' -ForegroundColor Yellow
            Stop-Script 1
        }
        $Distro = 'Ubuntu'
    }
    if ($Distro -and $list -notcontains $Distro) {
        Write-Host "`nWSL distribution '$Distro' is not on this PC (it has: $($list -join ', '))." -ForegroundColor Yellow
        if ($Update) { throw "WSL distribution '$Distro' not found: run the script without -Update to choose another." }
        $Distro = $null
    }
    if (-not $Distro) {
        $Distro = if ($list.Count -gt 1) { $list[(Read-Choice 'Which WSL distribution?' $list) - 1] } else { $list[0] }
    }
    Write-Note "WSL distribution: $Distro"

    if ($WslPath -and ($why = Test-WslPath $WslPath)) {
        Write-Host "`n'$WslPath' cannot hold the WSL install: $why." -ForegroundColor Yellow
        if ($Update) { throw "Saved WSL folder '$WslPath' is not a Linux path: run the script without -Update to choose another." }
        $WslPath = $null
    }
    while (-not $WslPath) {
        $q = if ($Target -eq 'Both') { 'WSL folder for the containers' } else { 'WSL folder' }
        Write-Note "A Linux folder, inside WSL (Windows sees it at \\wsl.localhost\$Distro\...)."
        $WslPath = if ($Update) { '~/devtools' } else { Read-Host "`n$q [~/devtools]" }
        if (-not $WslPath) { $WslPath = '~/devtools' }
        if ($why = Test-WslPath $WslPath) {
            Write-Host "  '$WslPath': $why. Use a Linux folder such as ~/devtools or ~/work/tools." -ForegroundColor Yellow
            $WslPath = $null
        }
    }
}

# --- Windows folder: only when something goes there --------------------------------------------------------------
if ($WinTools -and -not $FolderPath) {
    $q = if ($Target -eq 'Both') { 'Windows folder for the command-line tools' } else { 'Windows folder' }
    $FolderPath = if ($Update) { 'C:\DevTools' } else { Read-Host "`n$q [C:\DevTools]" }
    if (-not $FolderPath) { $FolderPath = 'C:\DevTools' }
}
if ($WinTools -and $FolderPath -notmatch '^[A-Za-z]:\\|^\\\\') {
    throw "'$FolderPath' is not a Windows folder: give a full path such as C:\DevTools."
}

# --- the plan ----------------------------------------------------------------------------------------------------
Write-Banner "Plan: $($Tools.Count) tool(s)"
if ($WslTools) { Write-Host "  WSL ($Distro):    $WslPath" }
if ($WinTools) { Write-Host "  Windows folder:   $FolderPath (commands in $FolderPath\bin)" }
Write-Host "`nFor each tool: get the code (clone, or pull if already there), then:"
for ($i = 0; $i -lt $Tools.Count; $i++) {
    $t = $Tools[$i]
    $inWsl = $WslTools -contains $t
    $place = if ($inWsl) { 'WSL' } else { 'Windows' }
    $how = if ($inWsl) { $Catalog[$t].Wsl } else { $Catalog[$t].Folder }
    Write-Host ("  {0,2}. {1,-16} {2,-8} {3}" -f ($i + 1), $t, $place, $how)
}
if (-not ($Yes -or $Update)) {
    $a = Read-Host "`nGo ahead? [Y/n]"
    if ($a -and $a -notmatch '^(y|yes)$') { Write-Host 'Stopped: nothing was changed.'; Stop-Script 0 }
}

# Saved before installing, so a run that fails part way can be retried with -Update.
$single = switch ($Target) { 'Wsl' { $WslPath } 'Folder' { $FolderPath } default { $null } }
[pscustomobject]@{ Target = $Target; WslPath = $WslPath; FolderPath = $FolderPath; Path = $single; Distro = $Distro; Tools = $Tools } |
    ConvertTo-Json | Set-Content -Path $SettingsFile -Encoding UTF8
Write-Note "Choices saved to $SettingsFile"

# --- WSL ---------------------------------------------------------------------------------------------------------
function Find-Gcm {
    # Git Credential Manager comes with Git for Windows, which can be installed for all users or just one.
    $roots = @()
    $git = Get-Command git.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($git) { $roots += Split-Path (Split-Path $git.Source) }   # ...\Git\cmd\git.exe or ...\Git\bin\git.exe -> ...\Git
    $roots += "$env:ProgramFiles\Git", "$env:LOCALAPPDATA\Programs\Git", "${env:ProgramFiles(x86)}\Git"
    $found = foreach ($r in ($roots | Where-Object { $_ } | Select-Object -Unique)) {
        foreach ($rel in 'mingw64\bin\git-credential-manager.exe', 'mingw64\libexec\git-core\git-credential-manager.exe',
                         'mingw64\bin\git-credential-manager-core.exe') {
            $f = Join-Path $r $rel
            if (Test-Path $f) { $f }
        }
    }
    if (-not $found) {   # a stand-alone GCM install, or one on the PATH
        $c = Get-Command git-credential-manager.exe -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($c) { $found = $c.Source }
    }
    @($found)[0]
}

function Install-InWsl {
    $bash = @'
set -uo pipefail
ORIG_ARGS=("$@")
ROOT="${1#path=}"; ROOT="${ROOT/#\~/$HOME}"; shift   # "path=" stops PowerShell expanding a leading ~
GCM_WIN="${1#gcm=}"; shift   # Windows' Git Credential Manager as WSL sees it, found by the PowerShell side ('' if none)
TOTAL=$#
C='\033[36m'; D='\033[2m'; G='\033[32m'; R='\033[31m'; Y='\033[33m'; N='\033[0m'
sub()  { echo -e "  > $*"; }
note() { echo -e "    ${D}$*${N}"; }
warn() { echo -e "    ${Y}! $*${N}"; }
err()  { echo -e "    ${R}!! $*${N}"; }
fmt()  { local s=$1; if [ "$s" -ge 60 ]; then printf '%dm %02ds' $((s/60)) $((s%60)); else printf '%ds' "$s"; fi; }

echo; echo -e "${C}== Checking what WSL has${N}"
mkdir -p "$ROOT" "$HOME/.local/bin"
command -v git >/dev/null || { err "git is missing: sudo apt install -y git"; exit 1; }
sub "git: $(git --version)"
export GIT_TERMINAL_PROMPT=0
# No git credential helper in WSL: use Windows' Git Credential Manager for these clones and pulls (private repos).
# Sign-in for private repos, first that works: WSL git's own credential helper; Windows' Git Credential Manager
# (wherever Git for Windows is installed); the GitHub CLI signed in inside WSL. Only for this script's git calls.
GITC=(); SIGNIN=""
helper="$(git config --get credential.helper 2>/dev/null)"
if [ -n "$helper" ]; then
  SIGNIN="WSL git's own credential helper ($helper)"
else
  for g in "$GCM_WIN" "/mnt/c/Program Files/Git/mingw64/bin/git-credential-manager.exe" "/mnt/c/Program Files/Git/mingw64/libexec/git-core/git-credential-manager.exe"; do
    if [ -n "$g" ] && [ -f "$g" ]; then GITC=(-c "credential.helper=${g// /\\ }"); SIGNIN="Windows Git Credential Manager ($g)"; break; fi
  done
  if [ -z "$SIGNIN" ] && command -v gh >/dev/null && gh auth status -h github.com >/dev/null 2>&1; then
    GITC=(-c 'credential.https://github.com.helper=' -c 'credential.https://github.com.helper=!gh auth git-credential')
    SIGNIN="GitHub CLI (gh) signed in inside WSL"
  fi
fi
if [ -n "$SIGNIN" ]; then sub "git sign-in: $SIGNIN"; else sub "git sign-in: NONE found - public repos work, private ones will fail (the fix is shown then)"; fi

signin_help() {  # after a failed clone of markbac/$1
  if [ -z "$SIGNIN" ]; then
    err "WSL has no way to sign in to GitHub, so the private repo markbac/$1 cannot be cloned. Either:"
    err "  - sign in the GitHub CLI inside WSL:  sudo apt install -y gh && gh auth login && gh auth setup-git"
    err "  - or install Git for Windows (it brings Git Credential Manager), sign in once on Windows with: git clone https://github.com/markbac/$1"
    err "then run this script again."
  else
    err "Signed in with $SIGNIN, but GitHub did not let it read markbac/$1."
    err "Check that this GitHub account has access to markbac/$1 (ask for it), or that the sign-in window was not cancelled."
  fi
}

# --- Docker Engine in WSL (never Docker Desktop) ---
DOCKER=no
WANT_DOCKER=no
for t in "$@"; do case "$t" in groma|sbom-review-kit|techwright|arch-text|bpmn-text) WANT_DOCKER=yes;; esac; done

docker_kind() {  # none | windows (Docker Desktop's copy on the Windows PATH) | desktop (its WSL integration) | engine
  hash -r
  local d; d=$(readlink -f "$(command -v docker 2>/dev/null)" 2>/dev/null)
  case "$d" in
    "") echo none;;
    */docker-desktop/*|/mnt/wsl/*) echo desktop;;
    /mnt/*) echo windows;;
    *) if docker info --format '{{.OperatingSystem}}' 2>/dev/null | grep -qi 'docker desktop'; then echo desktop; else echo engine; fi;;
  esac
}

install_engine() {
  . /etc/os-release
  case "${ID:-}" in ubuntu|debian) ;; *) err "Installing Docker Engine is only automated on Ubuntu/Debian (this is ${ID:-unknown}). Install it by hand: https://docs.docker.com/engine/install/"; return 1;; esac
  sub "Installing Docker Engine from Docker's apt repository (sudo will ask for your Linux password)"
  sudo apt-get update -q && sudo apt-get install -y -q ca-certificates curl || return 1
  sudo install -m 0755 -d /etc/apt/keyrings
  sudo curl -fsSL "https://download.docker.com/linux/$ID/gpg" -o /etc/apt/keyrings/docker.asc && sudo chmod a+r /etc/apt/keyrings/docker.asc || return 1
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/$ID ${UBUNTU_CODENAME:-$VERSION_CODENAME} stable" \
    | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
  sudo apt-get update -q && sudo apt-get install -y -q docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin || return 1
}

ensure_docker() {
  case "$(docker_kind)" in
    desktop)
      err "docker here is Docker Desktop's WSL integration. These tools use Docker Engine installed in WSL instead."
      err "In Docker Desktop: Settings > Resources > WSL integration > turn this distro off (or uninstall Docker Desktop), then run wsl --shutdown and this script again."
      return 1;;
    none|windows)
      [ "$(docker_kind)" = windows ] && note "the only docker found is Docker Desktop's Windows copy ($(command -v docker)): not used"
      install_engine || { err "Docker Engine install failed"; return 1; };;
  esac
  [ "$(docker_kind)" = engine ] || { err "docker is still not Docker Engine in WSL ($(command -v docker))"; return 1; }
  docker compose version >/dev/null 2>&1 || { sub "Installing the docker compose plugin"; sudo apt-get install -y -q docker-compose-plugin || return 1; }
  if ! pgrep -x dockerd >/dev/null; then
    sub "Starting the Docker service"
    if [ "$(ps -p 1 -o comm=)" = systemd ]; then sudo systemctl enable --now docker; else sudo service docker start; fi || { err "could not start Docker"; return 1; }
    for _ in 1 2 3 4 5 6 7 8 9 10; do [ -S /var/run/docker.sock ] && break; sleep 1; done
  fi
  if ! docker info >/dev/null 2>&1; then
    if ! id -nG | grep -qw docker && ! getent group docker | grep -qw "$(id -un)"; then
      sub "Adding $(id -un) to the docker group (so docker runs without sudo)"
      sudo usermod -aG docker "$(id -un)" || return 1
    fi
    if [ -z "${DEVTOOLS_REEXEC:-}" ]; then
      sub "Re-running with the docker group active"
      export DEVTOOLS_REEXEC=1
      exec sg docker -c "bash $(printf '%q ' "$0" "${ORIG_ARGS[@]}")"
    fi
    err "docker still does not answer: run wsl --shutdown in Windows, then this script again"; return 1
  fi
  DOCKER=yes
  # The containers come back by themselves (restart: unless-stopped) only if Docker starts with WSL: that needs
  # systemd in the distro, with the docker service enabled.
  if [ "$(ps -p 1 -o comm=)" = systemd ]; then
    systemctl is-enabled -q docker 2>/dev/null || { sub "Making Docker start with WSL (systemctl enable docker)"; sudo systemctl enable docker >/dev/null 2>&1 || warn "could not enable the docker service"; }
  elif ! grep -qE '^\s*systemd\s*=\s*true' /etc/wsl.conf 2>/dev/null; then
    sub "Turning on systemd in /etc/wsl.conf, so Docker and the containers start whenever WSL starts"
    if grep -qE '^\s*systemd\s*=' /etc/wsl.conf 2>/dev/null; then sudo sed -i -E 's/^\s*systemd\s*=.*/systemd=true/' /etc/wsl.conf
    elif grep -q '^\[boot\]' /etc/wsl.conf 2>/dev/null; then sudo sed -i '/^\[boot\]/a systemd=true' /etc/wsl.conf
    else printf '\n[boot]\nsystemd=true\n' | sudo tee -a /etc/wsl.conf >/dev/null; fi \
      && warn "Restart WSL once for it to apply: in Windows run  wsl --terminate $WSL_DISTRO_NAME  (your containers start again after that)" \
      || warn "could not change /etc/wsl.conf: until systemd is on, start Docker after each WSL start with: sudo service docker start"
  fi
}

if [ "$WANT_DOCKER" = yes ]; then
  ensure_docker && sub "docker: $(docker --version) (Docker Engine in WSL)" || sub "docker: NOT available (the Docker tools will fail, see above)"
else
  sub "docker: not needed for these tools"
fi
if command -v python3 >/dev/null; then sub "python: $(python3 --version)"; else sub "python: missing (sudo apt install -y python3 python3-venv)"; fi
sub "install folder: $ROOT"

need_docker() {
  [ "$DOCKER" = yes ] && return 0
  err "Docker Engine is not available in this distro (see 'Checking what WSL has' above)"
  return 1
}

free_port() {  # the first port from $1 up that nothing listens on
  local p=$1
  while ss -ltnH 2>/dev/null | awk '{print $4}' | grep -qE "[:.]$p\$"; do p=$((p+1)); done
  [ "$p" = "$1" ] || note "port $1 is in use, so this one gets $p" >&2   # stderr: stdout is the port
  echo "$p"
}

get() {  # clone or pull markbac/$1 into $ROOT/$1, then cd there
  local d="$ROOT/$1"
  if [ ! -d "$d/.git" ]; then
    sub "Getting the code: cloning github.com/markbac/$1"
    git "${GITC[@]}" clone -q "https://github.com/markbac/$1.git" "$d" || { signin_help "$1"; return 1; }
  elif [ -n "$(git -C "$d" status --porcelain --untracked-files=no)" ]; then
    sub "Getting the code: $1 has local changes, so it is NOT pulled; rebuilding what is there"
  else
    local before; before=$(git -C "$d" rev-parse --short HEAD)
    sub "Getting the code: git pull in $d"
    if ! git "${GITC[@]}" -C "$d" pull -q --ff-only; then
      # the repo's history was replaced (as codelens's was when it went public): no commit in common
      # with the branch it tracks. Keep the old code on a branch, then move to the new history.
      if git -C "$d" rev-parse -q --verify '@{u}' >/dev/null && ! git -C "$d" merge-base HEAD '@{u}' >/dev/null 2>&1; then
        local keep; keep="before-new-history-$(date +%Y%m%d)"
        git -C "$d" branch -f "$keep" HEAD
        note "the repository's history was replaced upstream; the old code is kept on branch $keep"
        git -C "$d" reset -q --hard '@{u}'
      else
        warn "pull failed, using what is there"
      fi
    fi
    local after; after=$(git -C "$d" rev-parse --short HEAD)
    if [ "$before" = "$after" ]; then note "already up to date ($after)"; else note "updated $before -> $after:"; git -C "$d" log --oneline "$before..$after" | head -10 | sed 's/^/      /'; fi
  fi
  cd "$d"
}

make_venv() {  # every Python tool gets its own .venv in its folder; nothing goes into the system Python
  command -v python3 >/dev/null || { err "python3 is missing: sudo apt install -y python3 python3-venv"; return 1; }
  if [ -x "$1/.venv/bin/python" ]; then sub "Python virtual environment: $1/.venv (already there)"; return 0; fi
  sub "Making a Python virtual environment: $1/.venv"
  python3 -m venv "$1/.venv" || { err "no venv: sudo apt install -y python3-venv"; return 1; }
}

venv_install() {  # $1 = folder[extras], e.g. codelens[python]; rest = commands to link into ~/.local/bin
  local name="${1%%[*}" extras=""; [ "$1" != "$name" ] && extras="[${1#*[}"
  local d="$ROOT/$name"; shift
  make_venv "$d" || return 1
  sub "Installing the Python package and its dependencies (pip install -e .$extras)"
  "$d/.venv/bin/pip" install -q --upgrade pip && "$d/.venv/bin/pip" install -q -e "$d$extras" || { err "pip install failed"; return 1; }
  sub "Adding command(s) to ~/.local/bin: $*"
  for c in "$@"; do ln -sf "$d/.venv/bin/$c" "$HOME/.local/bin/$c"; done
}

setenv() {  # setenv FILE KEY VALUE
  touch "$1"
  if grep -q "^$2=" "$1"; then sed -i "s|^$2=.*|$2=$3|" "$1"; else echo "$2=$3" >> "$1"; fi
}
envval() { grep -oP "^$2=\K.*" "$1" 2>/dev/null || echo "$3"; }

compose_up() {
  sub "Building the image and (re)starting the container (can take a few minutes; Docker's output follows)"
  docker compose up -d --build || { err "docker compose failed"; return 1; }
}

USE=""
t_groma() {
  get groma && need_docker || return 1
  if [ ! -f .env ]; then p=$(free_port 8765); sub "Writing settings: .env (port $p)"; printf 'GROMA_PORT=%s\nGROMA_UID=%s\nGROMA_GID=%s\n' "$p" "$(id -u)" "$(id -g)" > .env; fi
  compose_up || return 1
  USE="http://localhost:$(envval .env GROMA_PORT 8765)"
  if docker compose exec -T groma test -s /repo/.groma/users.yaml >/dev/null 2>&1; then return 0; fi
  if [ -n "${DEVTOOLS_PASS:-}" ]; then
    if ! docker compose exec -T groma test -d /repo/requirements >/dev/null 2>&1; then
      sub "Making an empty requirements repository (req init defaults, id my-reqs)"
      docker compose run --rm -T groma req init defaults --repo /repo --id my-reqs --title 'My requirements' >/dev/null 2>&1 || { err "req init failed: docker compose run --rm groma req init defaults --repo /repo"; return 1; }
    fi
    sub "Adding the admin account '$DEVTOOLS_USER'"
    printf '%s\n%s\n' "$DEVTOOLS_PASS" "$DEVTOOLS_PASS" | docker compose run --rm -T groma req user add "$DEVTOOLS_USER" --role admin --repo /repo >/dev/null 2>&1 \
      || { err "could not add the account: docker compose run --rm groma req user add NAME --role admin --repo /repo"; return 1; }
    docker compose restart >/dev/null 2>&1
    note "Sign in as $DEVTOOLS_USER with the password you chose."
  else
    note "groma has no account yet, so nobody can sign in. Run this script again (it asks for one), or by hand:"
    note "  cd $ROOT/groma && docker compose run --rm groma req user add admin --role admin --repo /repo && docker compose restart"
  fi
}
CODELENS_PLUGINS="codelens-misra"   # private plugin repos, installed into codelens's venv when you can reach them
t_codelens() {
  get codelens && venv_install 'codelens[python]' codelens || return 1
  local got=()
  for p in $CODELENS_PLUGINS; do
    if [ ! -d "$ROOT/$p/.git" ] && ! git "${GITC[@]}" ls-remote -q "https://github.com/markbac/$p.git" HEAD >/dev/null 2>&1; then
      note "plugin $p: skipped (private repo markbac/$p: no access)"; continue
    fi
    get "$p" || { warn "plugin $p: could not get it, skipped"; continue; }
    sub "Installing plugin $p into codelens's virtual environment"
    "$ROOT/codelens/.venv/bin/pip" install -q -e "$ROOT/$p" && got+=("$p") || warn "plugin $p: pip install failed, skipped"
  done
  USE="codelens doctor"; [ ${#got[@]} -gt 0 ] && USE="$USE (plugins: ${got[*]})"
  return 0
}
t_omni-uart() {
  get omni-uart && venv_install omni-uart omni-uart || return 1
  USE="omni-uart --help"
  note "Serial ports in WSL need usbipd-win (usbipd attach --wsl), or use the Windows folder install."
}
t_sbom-review-kit() {
  get sbom-review-kit && need_docker || return 1
  if [ ! -f .env ]; then p=$(free_port 8766); sub "Writing settings: .env (port $p)"; printf 'SBOM_PORT=%s\nSBOM_ALLOWED_HOSTS=\nSBOM_UID=%s\nSBOM_GID=%s\n' "$p" "$(id -u)" "$(id -g)" > .env; fi
  if [ ! -d data ]; then sub "Making data/ from the example product"; mkdir -p data && cp -r examples/. data/; fi
  compose_up || return 1
  USE="http://localhost:$(envval .env SBOM_PORT 8766)"
}
t_techwright() {
  get techwright && need_docker || return 1
  cd deploy/web
  if [ ! -f .env ]; then
    sub "First install: writing settings (deploy/web/.env), data in ~/techwright-data"
    bash deploy.sh --no-pull >/dev/null   # writes .env and stops
    setenv .env TECHWRIGHT_DATA "$HOME/techwright-data"
    setenv .env TECHWRIGHT_WEB_PORT "$(free_port 8888)"
    setenv .env COMPOSE_PROJECT_NAME techwright   # not "web" (the folder's name), which other stacks use too
    if [ -n "${DEVTOOLS_PASS:-}" ]; then TW_NEW_USER=yes
    else
      setenv .env TECHWRIGHT_WEB_PASSWORD "$(head -c 18 /dev/urandom | base64 | tr -d '/+=')"
      note "Sign in as admin with TECHWRIGHT_WEB_PASSWORD from $ROOT/techwright/deploy/web/.env, then change it."
    fi
    chmod 600 .env
    note "The first build of the tool image takes 5 to 30 minutes and about 5 GB."
  fi
  # techwright's deploy.sh deletes any container named py-doc-web (techwright's old name). Only let it when that
  # container is this same install; a py-doc-web from elsewhere is someone's own stack.
  if docker container inspect py-doc-web >/dev/null 2>&1; then
    wd=$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project.working_dir"}}' py-doc-web 2>/dev/null)
    if [ "$wd" != "$PWD" ]; then
      err "Not running techwright's deploy.sh: it deletes any container named py-doc-web (techwright's old name),"
      err "and you have one from ${wd:-another place}. Rename that container or stop using that name, then run this again."
      return 1
    fi
  fi
  sub "Running techwright's deploy.sh (builds what changed, restarts)"
  bash deploy.sh --no-pull || { err "deploy.sh failed"; return 1; }
  USE="http://localhost:$(envval .env TECHWRIGHT_WEB_PORT 8888)"
  if [ "${TW_NEW_USER:-}" = yes ]; then
    sub "Adding the admin account '$DEVTOOLS_USER'"
    printf '%s\n%s\n' "$DEVTOOLS_PASS" "$DEVTOOLS_PASS" | docker compose run --rm -T techwright-web techwright web user add "$DEVTOOLS_USER" --admin >/dev/null 2>&1 \
      || { err "could not add the account: cd $ROOT/techwright/deploy/web && docker compose run --rm techwright-web techwright web user add NAME --admin"; return 1; }
    docker compose restart >/dev/null 2>&1
    note "Sign in as $DEVTOOLS_USER with the password you chose."
  fi
}
t_pr-pull() {
  get pr-pull || return 1
  make_venv "$ROOT/pr-pull" || return 1   # standard library only: nothing to pip install
  sub "Adding the pr_pull command to ~/.local/bin (runs with its .venv)"
  printf '#!/usr/bin/env bash\nexec "%s/.venv/bin/python" "%s/pr_pull.py" "$@"\n' "$ROOT/pr-pull" "$ROOT/pr-pull" > "$HOME/.local/bin/pr_pull"
  chmod +x "$HOME/.local/bin/pr_pull"
  USE="pr_pull --help"
}
t_journey-map() {
  get journey-map || return 1
  USE="open $(wslpath -w "$ROOT/journey-map/journey_builder.html" 2>/dev/null || echo "$ROOT/journey-map/journey_builder.html")"
}
t_arch-text() {
  get arch-text && need_docker || return 1
  sub "Building the arch-text image (can take a few minutes; Docker's output follows)"
  docker build -t arch-text:latest . || { err "docker build failed"; return 1; }
  sub "Adding the arch-text command to ~/.local/bin (runs the image on the current folder)"
  printf '#!/usr/bin/env bash\nexec docker run --rm -i --user "$(id -u):$(id -g)" -v "$PWD:/work" arch-text:latest "$@"\n' > "$HOME/.local/bin/arch-text"
  chmod +x "$HOME/.local/bin/arch-text"
  USE="arch-text --help"
}
t_bpmn-text() {
  get bpmn-text && need_docker || return 1
  if [ ! -f .env ]; then p=$(free_port 8080); sub "Writing settings: .env (port $p)"; echo "BPMN_TEXT_PORT=$p" > .env; fi
  compose_up || return 1
  USE="http://localhost:$(envval .env BPMN_TEXT_PORT 8080)"
}

results=(); failed=0; i=0
for t in "$@"; do
  i=$((i+1)); USE=""; start=$SECONDS
  echo; echo -e "${C}[$i/$TOTAL] $t${N}"
  if "t_$t"; then
    took=$(fmt $((SECONDS-start))); echo -e "  ${G}OK $t ($took)${N}"; results+=("OK|$t|$took|$USE")
  else
    took=$(fmt $((SECONDS-start))); echo -e "  ${R}FAILED $t ($took) - see the messages above${N}"; results+=("FAILED|$t|$took|see the messages under [$i/$TOTAL] above"); failed=$((failed+1))
  fi
  cd "$ROOT"
done

echo; echo -e "${C}== Summary${N}"
for r in "${results[@]}"; do
  IFS='|' read -r st name took use <<< "$r"
  col=$G; [ "$st" = OK ] || col=$R
  printf "  ${col}%-7s${N} %-16s %8s   %s\n" "$st" "$name" "$took" "$use"
done
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) echo; warn "~/.local/bin is not on PATH. Run: echo 'export PATH=\$HOME/.local/bin:\$PATH' >> ~/.bashrc";; esac
[ $failed -eq 0 ] || exit 1
'@
    $wslArgs = @(); if ($Distro) { $wslArgs = @('-d', $Distro) }
    # The script goes to a temp file with LF line endings and runs from there, so prompts (sudo, git) reach this console.
    $tmp = Join-Path $env:TEMP "install-devtools-$PID.sh"
    [IO.File]::WriteAllText($tmp, ($bash -replace "`r`n", "`n"), (New-Object Text.UTF8Encoding $false))
    $linuxTmp = "$(& wsl.exe @wslArgs -- wslpath -a ($tmp -replace '\\', '/') 2>&1)".Trim()
    if ($LASTEXITCODE -or -not $linuxTmp.StartsWith('/')) {
        Write-Host "`n!! WSL did not start '$Distro': $linuxTmp" -ForegroundColor Red
        Write-Host '   Check it with: wsl -l -v' -ForegroundColor Red
        $script:ExitCode = 1; $script:NoSummary = $true
        Remove-Item $tmp -ErrorAction SilentlyContinue
        return
    }
    # Windows' Git Credential Manager, wherever Git for Windows is, for WSL's git to sign in with.
    $gcm = Find-Gcm
    $gcmLinux = ''
    if ($gcm) { $gcmLinux = "$(& wsl.exe @wslArgs -- wslpath -a ($gcm -replace '\\', '/') 2>$null)".Trim() }
    & wsl.exe @wslArgs --cd '~' -- bash $linuxTmp "path=$Path" "gcm=$gcmLinux" @Tools
    $script:ExitCode = $LASTEXITCODE
    Remove-Item $tmp -ErrorAction SilentlyContinue
}

# --- Windows folder ----------------------------------------------------------------------------------------------
function Get-Repo([string]$Name) {
    $d = Join-Path $Path $Name
    if (-not (Test-Path (Join-Path $d '.git'))) {
        Write-Sub "Getting the code: cloning github.com/markbac/$Name"
        git clone -q "https://github.com/markbac/$Name.git" $d | Out-Host
        if ($LASTEXITCODE) { throw 'clone failed (a private repo needs read access: sign in with Git Credential Manager, or gh auth login)' }
    }
    elseif (git -C $d status --porcelain --untracked-files=no) {
        Write-Sub "Getting the code: $Name has local changes, so it is NOT pulled; rebuilding what is there"
    }
    else {
        $before = git -C $d rev-parse --short HEAD
        Write-Sub "Getting the code: git pull in $d"
        git -C $d pull -q --ff-only | Out-Host
        if ($LASTEXITCODE) {
            # the repo's history was replaced (as codelens's was when it went public): no commit in common
            # with the branch it tracks. Keep the old code on a branch, then move to the new history.
            git -C $d rev-parse -q --verify '@{u}' 2>$null | Out-Null
            $hasUpstream = -not $LASTEXITCODE
            git -C $d merge-base HEAD '@{u}' 2>$null | Out-Null
            if ($hasUpstream -and $LASTEXITCODE) {
                $keep = "before-new-history-$(Get-Date -Format yyyyMMdd)"
                git -C $d branch -f $keep HEAD | Out-Host
                Write-Note "the repository's history was replaced upstream; the old code is kept on branch $keep"
                git -C $d reset -q --hard '@{u}' | Out-Host
            }
            else { Write-Warning 'pull failed, using what is there' }
        }
        $after = git -C $d rev-parse --short HEAD
        if ($before -eq $after) { Write-Note "already up to date ($after)" }
        else { Write-Note "updated $before -> ${after}:"; git -C $d log --oneline "$before..$after" | Select-Object -First 10 | ForEach-Object { Write-Note "  $_" } }
    }
    return $d
}

function Find-Python {
    foreach ($c in @(@('py', '-3'), @('python'))) {
        try {
            $v = & $c[0] $c[1..9] -c 'import sys; print(sys.version_info >= (3, 11))' 2>$null
            if ($v -eq 'True') { return , $c }
        } catch {}
    }
    throw 'Python 3.11 or later is needed: winget install Python.Python.3.13'
}

# Every Python tool gets its own .venv in its folder; nothing goes into the system Python.
function New-Venv([string]$Dir) {
    $venvPy = Join-Path $Dir '.venv\Scripts\python.exe'
    if (Test-Path $venvPy) { Write-Sub "Python virtual environment: $Dir\.venv (already there)" }
    else {
        Write-Sub "Making a Python virtual environment: $Dir\.venv"
        $py = Find-Python
        & $py[0] $py[1..9] -m venv (Join-Path $Dir '.venv'); if ($LASTEXITCODE) { throw 'venv failed' }
    }
    return $venvPy
}

function Install-Venv([string]$Dir, [string[]]$Commands, [string]$Extras = '') {
    $venvPy = New-Venv $Dir
    Write-Sub "Installing the Python package and its dependencies (pip install -e .$Extras)"
    & $venvPy -m pip install -q --upgrade pip
    & $venvPy -m pip install -q -e "$Dir$Extras"; if ($LASTEXITCODE) { throw 'pip install failed' }
    Write-Sub "Adding command(s) to ${Bin}: $($Commands -join ', ')"
    foreach ($c in $Commands) { New-Shim $c "`"$(Join-Path $Dir ".venv\Scripts\$c.exe")`" %*" }
}

function New-Shim([string]$Name, [string]$Line) {
    Set-Content -Path (Join-Path $Bin "$Name.cmd") -Value "@echo off`r`n$Line" -Encoding Ascii
}

function Assert-Node {
    if (-not (Get-Command npm -ErrorAction SilentlyContinue)) { throw 'Node.js is needed: winget install OpenJS.NodeJS.LTS' }
}

# Each returns how to use the tool, shown in the summary.
$FolderInstall = @{
    'groma' = {
        $d = Get-Repo 'groma'
        Write-Sub "Running groma's own update script (venv, packages, web UI build, tool checks)"
        & (Join-Path $d 'scripts\update.ps1') -NoPull -NoPath | Out-Host
        if ($LASTEXITCODE) { throw 'groma update.ps1 failed (its message is above)' }
        Write-Sub "Adding req and groma to $Bin"
        foreach ($c in 'req', 'groma') { New-Shim $c "`"$(Join-Path $d ".venv\Scripts\$c.exe")`" %*" }
        'req --help; web UI: req serve (in a requirements repo)'
    }
    'codelens' = {
        $d = Get-Repo 'codelens'
        Install-Venv $d @('codelens') '[python]'
        $venvPy = Join-Path $d '.venv\Scripts\python.exe'
        $got = @()
        foreach ($p in $CodeLensPlugins) {
            if (-not (Test-Path (Join-Path $Path "$p\.git"))) {
                git ls-remote -q "https://github.com/markbac/$p.git" HEAD *> $null
                if ($LASTEXITCODE) { Write-Note "plugin ${p}: skipped (private repo markbac/${p}: no access)"; continue }
            }
            try { $pd = Get-Repo $p } catch { Write-Warning "plugin ${p}: could not get it ($_), skipped"; continue }
            Write-Sub "Installing plugin $p into codelens's virtual environment"
            & $venvPy -m pip install -q -e $pd
            if ($LASTEXITCODE) { Write-Warning "plugin ${p}: pip install failed, skipped" } else { $got += $p }
        }
        if ($got) { "codelens doctor (plugins: $($got -join ', '))" } else { 'codelens doctor' }
    }
    'sbom-review-kit' = {
        Install-Venv (Get-Repo 'sbom-review-kit') @('sbom-generate', 'sbom-review-report', 'sbom-ui', 'sbom-compare', 'sbom-check-upstream', 'sbom-check-vulns')
        'sbom-ui (web UI), sbom-generate --help'
    }
    'techwright' = {
        Install-Venv (Get-Repo 'techwright') @('techwright')
        'techwright doctor (conversions run in Docker Engine inside WSL: install WSL + Docker with -Target Wsl once)'
    }
    'omni-uart' = { Install-Venv (Get-Repo 'omni-uart') @('omni-uart'); 'omni-uart --help' }
    'pr-pull' = {
        $d = Get-Repo 'pr-pull'
        $venvPy = New-Venv $d   # standard library only: nothing to pip install
        Write-Sub "Adding the pr_pull command to $Bin (runs with its .venv)"
        New-Shim 'pr_pull' "`"$venvPy`" `"$(Join-Path $d 'pr_pull.py')`" %*"
        'pr_pull --help'
    }
    'journey-map' = {
        $d = Get-Repo 'journey-map'
        Write-Sub "Adding the journey-map command to $Bin (opens journey_builder.html)"
        New-Shim 'journey-map' "start `"`" `"$(Join-Path $d 'journey_builder.html')`""
        "journey-map, or open $(Join-Path $d 'journey_builder.html')"
    }
    'arch-text' = {
        Assert-Node
        $d = Get-Repo 'arch-text'
        Push-Location $d
        try {
            Write-Sub 'Installing npm packages (npm ci)'
            npm ci --no-audit --no-fund | Out-Host; if ($LASTEXITCODE) { throw 'npm ci failed' }
            Write-Sub 'Building (npm run build)'
            npm run build | Out-Host; if ($LASTEXITCODE) { throw 'build failed' }
            Write-Sub 'Getting Chromium for SVG/PNG export (first time only downloads it)'
            node node_modules/playwright-core/cli.js install chromium | Out-Host
        } finally { Pop-Location }
        Write-Sub "Adding the arch-text command to $Bin"
        New-Shim 'arch-text' "node `"$(Join-Path $d 'dist\cli.js')`" %*"
        'arch-text --help'
    }
    'bpmn-text' = {
        Assert-Node
        $d = Get-Repo 'bpmn-text'
        Write-Sub "Running bpmn-text's own update script (npm ci, Chromium, build, self-check)"
        # -NoLink: no global npm link (it would repoint any other bpmn-text); the command goes in bin like the rest
        & (Join-Path $d 'scripts\update.ps1') -NoPull -NoLink | Out-Host
        if ($LASTEXITCODE) { throw 'bpmn-text update.ps1 failed (its message is above)' }
        Write-Sub "Adding the bpmn-text command to $Bin"
        New-Shim 'bpmn-text' "node `"$(Join-Path $d 'packages\cli\dist\cli.js')`" %*"
        "bpmn-text --help; editor: $(Join-Path $d 'scripts\update.ps1') -NoPull -Serve"
    }
}

function Install-InFolder {
    Write-Host "`n== Checking what this PC has" -ForegroundColor Cyan
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { throw 'git is needed: winget install Git.Git' }
    Write-Sub "git: $(git --version)"
    $pyText = try { $p = Find-Python; (& $p[0] $p[1..9] --version) } catch { 'not found (Python tools will fail: winget install Python.Python.3.13)' }
    Write-Sub "python: $pyText"
    $nodeText = if (Get-Command node -ErrorAction SilentlyContinue) { "node $(node --version)" } else { 'not found (arch-text and bpmn-text will fail: winget install OpenJS.NodeJS.LTS)' }
    Write-Sub "node: $nodeText"
    New-Item -ItemType Directory -Force -Path $Path | Out-Null
    $script:Bin = Join-Path $Path 'bin'
    New-Item -ItemType Directory -Force -Path $Bin | Out-Null
    Write-Sub "install folder: $Path"

    $results = @()
    for ($i = 0; $i -lt $Tools.Count; $i++) {
        $t = $Tools[$i]
        Write-ToolHeader ($i + 1) $Tools.Count $t $Catalog[$t].Folder
        $sw = [Diagnostics.Stopwatch]::StartNew()
        try {
            $use = @(& $FolderInstall[$t])[-1]
            Write-Host "  OK $t ($(Format-Time $sw.Elapsed))" -ForegroundColor Green
            $results += [pscustomobject]@{ Result = 'OK'; Tool = $t; Time = (Format-Time $sw.Elapsed); Use = $use }
        }
        catch {
            Write-Host "  FAILED $t ($(Format-Time $sw.Elapsed)): $_" -ForegroundColor Red
            $results += [pscustomobject]@{ Result = 'FAILED'; Tool = $t; Time = (Format-Time $sw.Elapsed); Use = "$_" }
        }
    }

    Write-Host "`n== Summary" -ForegroundColor Cyan
    foreach ($r in $results) {
        $col = if ($r.Result -eq 'OK') { 'Green' } else { 'Red' }
        Write-Host ('  {0,-7}' -f $r.Result) -ForegroundColor $col -NoNewline
        Write-Host (' {0,-16} {1,8}   {2}' -f $r.Tool, $r.Time, $r.Use)
    }
    # bin goes FIRST in the user PATH, so these commands win over older installs of the same tools.
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $parts = @($userPath -split ';' | Where-Object { $_ })
    if ($parts.Count -eq 0 -or $parts[0] -ne $Bin) {
        $new = (@($Bin) + @($parts | Where-Object { $_ -ne $Bin })) -join ';'
        [Environment]::SetEnvironmentVariable('Path', $new, 'User')
        Write-Host "`nPut $Bin first in your user PATH: open a new terminal to use the commands." -ForegroundColor Yellow
    }
    # Same order a new terminal will have: machine PATH, then user PATH.
    $env:Path = ([Environment]::GetEnvironmentVariable('Path', 'Machine'), [Environment]::GetEnvironmentVariable('Path', 'User')) -join ';'
    $shadowed = foreach ($shim in Get-ChildItem $Bin -Filter *.cmd) {
        $first = Get-Command $shim.BaseName -CommandType Application, ExternalScript -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($first -and $first.Source -ne $shim.FullName) { "  $($shim.BaseName): $($first.Source) comes first" }
    }
    if ($shadowed) {
        Write-Host "`nOlder copies come before $Bin on the PATH (in the machine PATH): uninstall them or move them" -ForegroundColor Yellow
        $shadowed | ForEach-Object { Write-Host $_ -ForegroundColor Yellow }
    }
    if ($results | Where-Object Result -ne 'OK') { $script:ExitCode = 1 }
}

# --- check that everything runs -----------------------------------------------------------------------------------
$CheckCmd = @{ 'groma' = 'req'; 'codelens' = 'codelens'; 'sbom-review-kit' = 'sbom-generate'; 'techwright' = 'techwright'
               'pr-pull' = 'pr_pull'; 'omni-uart' = 'omni-uart'; 'arch-text' = 'arch-text'; 'bpmn-text' = 'bpmn-text' }

function Test-Everything([string[]]$InWsl, [string[]]$InWin) {
    Write-Banner 'Checking that everything runs'
    $rows = @()
    if ($InWsl) {
        $q = @'
R="${1#path=}"; R="${R/#\~/$HOME}"; W="${2#wait=}"; shift 2
export PATH="$HOME/.local/bin:$PATH"
port() { grep -oP "^$2=\K.*" "$1" 2>/dev/null || echo "$3"; }
http() {  # waits up to W seconds for an answer: a sign-in page or redirect counts
  local end=$((SECONDS+W)) c
  while :; do
    c=$(curl -s -o /dev/null -m 5 -w '%{http_code}' "$1"); case "$c" in 2??|3??|401|403) echo "$c"; return 0;; esac
    [ $SECONDS -ge $end ] && { echo "${c:-000}"; return 1; }; sleep 3
  done
}
web() {  # tool, compose folder, port variable, default port, and a page of it to check too
  local d="$R/$2" p s c
  [ -d "$d" ] || { echo "$1|FAIL|not installed in $d"; return; }
  p=$(port "$d/.env" "$3" "$4")
  s=$(cd "$d" && docker compose ps --format '{{.State}}' 2>/dev/null | sort -u | tr '\n' ' ')
  case "$s" in *running*) ;; *) echo "$1|FAIL|container not running (${s:-no container}): wsl --cd $d -- docker compose up -d; logs: docker compose logs"; return;; esac
  c=$(http "http://localhost:$p/") || { echo "$1|FAIL|http://localhost:$p does not answer ($c); logs: wsl --cd $d -- docker compose logs"; return; }
  [ -z "${5:-}" ] && { echo "$1|OK|http://localhost:$p answers ($c)"; return; }
  c=$(curl -s -o /dev/null -m 15 -w '%{http_code}' "http://localhost:$p$5")   # 401 or 404: a version without the page
  case "$c" in 2??|3??) echo "$1|OK|http://localhost:$p and $5 answer ($c)" ;; *) echo "$1|FAIL|http://localhost:$p answers, but not its page $5 ($c): $1 may be an old version, so update it" ;; esac
}
cli() {  # tool, command
  command -v "$2" >/dev/null || { echo "$1|FAIL|command $2 not found in ~/.local/bin"; return; }
  if out=$(timeout 120 "$2" --help 2>&1); then echo "$1|OK|$2 --help works"; else echo "$1|FAIL|$2 --help failed: $(printf '%s' "$out" | tail -1 | cut -c1-120)"; fi
}
for t in "$@"; do case "$t" in
  groma) web groma groma GROMA_PORT 8765 ;;
  sbom-review-kit) web sbom-review-kit sbom-review-kit SBOM_PORT 8766 ;;
  techwright) web techwright techwright/deploy/web TECHWRIGHT_WEB_PORT 8888 /diagrams ;;
  bpmn-text) web bpmn-text bpmn-text BPMN_TEXT_PORT 8080 ;;
  journey-map) [ -f "$R/journey-map/journey_builder.html" ] && echo "journey-map|OK|journey_builder.html is there" || echo "journey-map|FAIL|$R/journey-map/journey_builder.html missing" ;;
  codelens) cli codelens codelens ;; omni-uart) cli omni-uart omni-uart ;; pr-pull) cli pr-pull pr_pull ;; arch-text) cli arch-text arch-text ;;
esac; done
'@
        Write-Sub 'Asking WSL: each web tool answers in a browser, each command runs (waits up to 2 minutes for a web tool that is still starting)'
        $out = Invoke-WslProbe $Distro $q (@("path=$WslPath", 'wait=120') + $InWsl)
        if (-not $out) { $rows += [pscustomobject]@{ Tool = '(WSL)'; Where = 'WSL'; Result = 'FAIL'; Detail = "WSL ($Distro) did not answer" } }
        foreach ($l in @($out)) { $f = "$l" -split '\|', 3; if ($f.Count -eq 3) { $rows += [pscustomobject]@{ Tool = $f[0]; Where = 'WSL'; Result = $f[1]; Detail = $f[2] } } }
    }
    if ($InWin) {
        $bin = Join-Path $FolderPath 'bin'
        foreach ($t in $InWin) {
            if ($t -eq 'journey-map') {
                $f = Join-Path $FolderPath 'journey-map\journey_builder.html'
                $r = if (Test-Path $f) { 'OK', 'journey_builder.html is there' } else { 'FAIL', "$f missing" }
            }
            else {
                $c = $CheckCmd[$t]; $shim = Join-Path $bin "$c.cmd"
                if (-not (Test-Path $shim)) { $r = 'FAIL', "$shim missing" }
                else {
                    $o = & cmd.exe /d /c "`"$shim`" --help 2>&1"
                    $r = if ($LASTEXITCODE -eq 0) { 'OK', "$c --help works" } else { 'FAIL', "$c --help failed: $(@($o)[-1])" }
                }
            }
            $rows += [pscustomobject]@{ Tool = $t; Where = 'Windows'; Result = $r[0]; Detail = $r[1] }
        }
    }
    foreach ($r in $rows) {
        $col = if ($r.Result -eq 'OK') { 'Green' } else { 'Red' }
        Write-Host ('  {0,-5} {1,-16} {2,-8} {3}' -f $r.Result, $r.Tool, $r.Where, $r.Detail) -ForegroundColor $col
    }
    $bad = @($rows | Where-Object Result -ne 'OK')
    if ($bad) { Write-Host "  $($bad.Count) check(s) failed: see above." -ForegroundColor Red } else { Write-Host '  Everything runs.' -ForegroundColor Green }
    return $bad.Count
}

# --- run ---------------------------------------------------------------------------------------------------------
$script:ExitCode = 0
$total = [Diagnostics.Stopwatch]::StartNew()
$codes = @()
if ($WslTools) {
    $Tools = $WslTools; $Path = $WslPath
    Read-Account
    if ($env:DEVTOOLS_PASS) { $env:WSLENV = (@(($env:WSLENV -split ':') | Where-Object { $_ -and $_ -notmatch '^DEVTOOLS_(USER|PASS)' }) + 'DEVTOOLS_USER', 'DEVTOOLS_PASS') -join ':' }
    if ($WinTools) { Write-Banner "Part 1 of 2: $($WslTools.Count) container tool(s) in WSL" }
    try { Install-InWsl } finally { Remove-Item Env:DEVTOOLS_PASS, Env:DEVTOOLS_USER -ErrorAction SilentlyContinue }
    $codes += $script:ExitCode
}
if ($WinTools) {
    if ($WslTools) { Write-Banner "Part 2 of 2: $($WinTools.Count) command-line tool(s) in Windows" }
    $Tools = $WinTools; $Path = $FolderPath; $script:ExitCode = 0
    Install-InFolder; $codes += $script:ExitCode
}
$script:ExitCode = if ($codes | Where-Object { $_ -ne 0 }) { 1 } else { 0 }
$failedChecks = 0
if (-not $script:NoSummary) {
    $failedChecks = Test-Everything $WslTools $WinTools
    if ($failedChecks) { $script:ExitCode = 1 }
}

$verdict = if ($script:ExitCode -eq 0) { 'Finished' }
           elseif ($script:NoSummary -and -not $WinTools) { 'Stopped: see the message above' }
           else { 'Finished with failures (see the summary and the messages above)' }
Write-Banner "$verdict in $(Format-Time $total.Elapsed)"
Write-Host 'Run this script again any time to update the tools (Enter at the first question, or -Update).'

if ($Schedule) { Register-WeeklyUpdate }
elseif (Get-WeeklyTask) { Write-Note "Weekly update: on (scheduled task '$TaskName'; -Unschedule turns it off)" }
elseif (-not ($Update -or $Yes) -and $script:ExitCode -eq 0) {
    $a = Read-Host "`nUpdate these tools automatically every week (Mondays 12:37, a Windows scheduled task)? [Y/n]"
    if (-not $a -or $a -match '^(y|yes)$') { Register-WeeklyUpdate }
    else { Write-Note 'No weekly update. Turn it on later with -Schedule.' }
}
try {
    $doc = New-ToolsDoc
    Write-Host "`nWhere everything is (links, commands, folders): $doc" -ForegroundColor Cyan
    Write-Note 'Rewritten at every install and update; -Info rewrites and opens it.'
}
catch { Write-Warning "Could not write TOOLS.md: $_" }
Stop-Script $script:ExitCode
