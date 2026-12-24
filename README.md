# devtools-installer

One PowerShell script that installs, and later updates, these tools on a Windows dev PC:

| Tool | What it is |
|---|---|
| [groma](https://github.com/markbac/groma) | requirements management (web server + `req` CLI) |
| [codelens](https://github.com/markbac/codelens) | C/C++/Python static analysis; installed with `codelens[python]` (pylint) and its private plugins (codelens-misra: MISRA C, ISO/IEC TS 17961) when you have access |
| [sbom-review-kit](https://github.com/markbac/sbom-review-kit) | SBOM generation and component reviews |
| [techwright](https://github.com/markbac/techwright) | Markdown to Word/PowerPoint/PDF/HTML, with a web editor for documents and for diagrams (BPMN, arch-text, Mermaid, PlantUML and more) |
| [pr-pull](https://github.com/markbac/pr-pull) | review Azure DevOps/GitHub/GitLab pull requests locally |
| [journey-map](https://github.com/markbac/journey-map) | journey map / architecture slide builder *(private repo)* |
| [omni-uart](https://github.com/markbac/omni-uart) | serial/UART terminal and logger |
| [arch-text](https://github.com/markbac/arch-text) | architecture diagrams as text -> Excalidraw/SVG/PNG |
| [bpmn-text](https://github.com/markbac/bpmn-text) | BPMN as text, with a web editor |

The private repos need read access: ask for it, or leave those tools out. codelens's private plugins are
installed when you have access and skipped (with a note) when you don't; codelens itself is public.

## Run it

```powershell
git clone https://github.com/markbac/devtools-installer
cd devtools-installer
powershell -ExecutionPolicy Bypass -File .\Install-DevTools.ps1
```

Or straight from GitHub, without cloning:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/markbac/devtools-installer/main/Install-DevTools.ps1)))
```

It asks:

1. **Where:**
   1. **Split (recommended):** the Docker container tools (groma, sbom-review-kit, techwright web, bpmn-text
      editor) in WSL, and every command-line tool (codelens, pr-pull, journey-map, omni-uart, arch-text) in a
      Windows folder.
   2. **Everything in WSL.**
   3. **Everything in a Windows folder**, with no containers.
2. **Which tools:** all but bpmn-text (the default; all of them in a Windows folder install), all of them, or
   pick some by number or name.
3. **The folders it needs:** a Linux folder in WSL (`~/devtools`; a Windows path such as `C:\...` is refused,
   because WSL tools must live on Linux's own disk) and/or a Windows folder (`C:\DevTools`).

It then shows the plan and asks before changing anything. Each tool gets a numbered step (`[3/9] groma`) with
what it is doing, and the run ends with a summary: each tool's result, time taken and how to use it.

## Sign-in for groma and techwright web

The first time groma or techwright web is installed, the script asks for a user name and password and makes that
account an admin on both. (groma also gets an empty requirements repository, so you can start straight away.)
Press Enter at the password to skip: techwright then gets a random password, written in its `.env`.

**Forgotten it, or want another account?** Run the script and choose *Set or reset a sign-in password*, or run
`Install-DevTools.ps1 -ResetPassword`. A name that exists gets the new password; a new name becomes an admin.

## The check at the end

Every run ends by checking that everything works: each web tool answers in a browser (it waits up to two minutes
for one that is still starting), and each command runs (`--help`). Anything that fails is shown with what to do,
and the run counts as failed.

## Where is everything?

Every install or update writes **`TOOLS.md`**: in your Windows tools folder (`C:\DevTools\TOOLS.md`), or in
`~\.devtools-installer\TOOLS.md` when everything is in WSL. Its path is shown at the end of the run. It has:

- the web tools' links, with the real port (a taken port moves to the next free one) and whether each is running;
- every command and what it is for;
- the folders, including the WSL one as Windows sees it (`\\wsl.localhost\Ubuntu\home\<you>\devtools`);
- how to start, stop and see the logs of each container, and how updates are set up.

To rewrite it from what is there now and open it: `Install-DevTools.ps1 -Info`.

**Do the containers start by themselves?** Yes, whenever WSL starts: they are set to `restart: unless-stopped`,
and the installer makes sure Docker starts with WSL (it turns on systemd in the distro if needed; then restart WSL
once with `wsl --terminate <distro>`). WSL itself stops a while after its last window closes, and the containers
with it; open a WSL terminal, or run `wsl -d Ubuntu`, and they are back in a few seconds.

## Update

Run it again. Your choices are saved in `~\.devtools-installer.json`, so pressing Enter at the first question
updates the same tools in the same place. You can also add or remove tools there. With no questions at all:

```powershell
.\Install-DevTools.ps1 -Update
```

### Every week, by itself

At the end of an interactive run the script offers to update the tools every week. Or turn it on any time:

```powershell
.\Install-DevTools.ps1 -Schedule      # on
.\Install-DevTools.ps1 -Unschedule    # off
```

It is a Windows scheduled task, for you only (no admin rights, no stored password): every Monday at 12:37, or
at the next chance if the PC was off. It runs `-Update` and writes `~\.devtools-installer\update.log` (the run
before: `update.prev.log`). It runs while you are signed in, which WSL needs.

`-Update` first brings the installer itself up to date: `git pull` when the script is in a clone of this repo,
or the latest copy from GitHub when you started it straight from GitHub (the task then keeps its own copy in
`~\.devtools-installer`).

Each tool is cloned the first time and `git pull --ff-only`'d after that. A checkout with local changes is not
pulled, only rebuilt. If a tool's repository got a new history (codelens did when it went public), a checkout that
shares no commit with it is moved to the new one, and the old code is kept on a branch named
`before-new-history-<date>`.

## What goes where

With **Split**, the tools marked *container* below go to WSL and the rest to the Windows folder. WSL is only
set up when something goes there.

**WSL** (`~/devtools` by default)

| Tool | Installed as | Use |
|---|---|---|
| groma | Docker container | http://localhost:8765 |
| sbom-review-kit | Docker container | http://localhost:8766 |
| bpmn-text (when chosen) | Docker container (web editor) | http://localhost:8080 |
| techwright | Docker container (techwright web; first build ~5 GB, 5-30 min) | http://localhost:8888, diagram editor at http://localhost:8888/diagrams |
| arch-text | Docker image + `arch-text` command (edit and view its `.archt` files in the techwright web diagram editor, http://localhost:8888/diagrams) | `arch-text --help` |
| codelens, omni-uart | Python virtual environment each (codelens with `[python]`) | `codelens`, `omni-uart` |
| codelens's private plugins | installed into codelens's virtual environment; skipped without access | `codelens standards list` |
| pr-pull | Python virtual environment (standard library only) | `pr_pull` |
| journey-map | files only | open `journey_builder.html` |

**bpmn-text's own editor is not installed in WSL by default**, because the techwright web diagram editor edits BPMN
too. Choose it for a BPMN editor without techwright's large first build, or use `-All`. If you have it already,
updating the same tools keeps updating it, and nothing is uninstalled. An install only in a Windows folder has no
techwright web, so bpmn-text is still in its default, with the `bpmn-text` command.

If a port is already taken on the first install, the next free one is used, and shown in the summary.
Commands go in `~/.local/bin`.

Docker is always **Docker Engine inside WSL, never Docker Desktop**:

- no WSL distribution: WSL is set up with Ubuntu (`wsl --install -d Ubuntu`); you create a Linux user
- no Docker in the distro: Docker Engine is installed from Docker's apt repository (sudo asks for your Linux
  password), started, and you are added to the `docker` group
- the distro uses Docker Desktop's WSL integration: the script stops and tells you how to turn it off

Good to know about Docker in WSL:

- **The containers run while the distro runs.** WSL stops a distro a little while after its last terminal
  closes, and the web tools go with it. Open a WSL terminal (or run `wsl -d Ubuntu`) and they start again
  by themselves.
- **Use one distro for Docker.** All WSL distros share one network, so two Docker Engines in two distros
  fight over ports and firewall rules and break each other's containers.
- A copy of `docker` that WSL finds through the Windows PATH (Docker Desktop's, under `/mnt/c/...`) is
  ignored. Docker Engine is installed in the distro instead.

**Windows folder** (`C:\DevTools` by default)

Every tool is installed natively, with commands in `C:\DevTools\bin`, which goes first in your user PATH (so
these win over older installs; the summary warns about any that still come first). Nothing is installed globally.
Needs Python 3.11+ and Node.js 20.19+ or 22.12+ (`winget install Python.Python.3.13 OpenJS.NodeJS.LTS`).

techwright's conversions run in its tool image in **Docker Engine inside WSL**, even in a folder install
(never Docker Desktop): `techwright doctor` checks it. Running the WSL install once sets WSL and Docker up.

Every Python tool gets its own virtual environment (`<tool>/.venv`), never the system Python.

## Sign-in for the private repos

- Windows: Git Credential Manager (comes with Git for Windows) asks the first time.
- WSL: if WSL's git has no credential helper, the script uses Windows' Git Credential Manager. Otherwise
  set one up, for example `gh auth login && gh auth setup-git`.

## Options

| Option | |
|---|---|
| `-Target Both\|Wsl\|Folder` | where, without asking (Both = Split) |
| `-WslPath <linux folder>` / `-FolderPath <windows folder>` | the folders, without asking |
| `-Path <folder>` | with Wsl or Folder: the one folder |
| `-Distro <name>` | WSL distribution |
| `-Tools a,b` / `-All` | which tools, without asking |
| `-Update` | update the saved tools, no questions |
| `-Yes` | do not ask before starting |
| `-Schedule` / `-Unschedule` | weekly update on / off |
| `-ResetPassword` | set or reset a sign-in for groma and techwright web |
| `-Info` | write `TOOLS.md` again and open it |
| `-NoSelfUpdate` | with `-Update`: do not update the installer itself first |

`Get-Help .\Install-DevTools.ps1 -Full` has the details.
