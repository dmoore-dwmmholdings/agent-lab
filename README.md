# Agent Lab

Portable Docker sandboxes for Codex and Claude Code. Both tools can run in
their unrestricted mode while Docker limits them to the project folder you
explicitly mount.

## Install on a new Mac

1. Install and start Docker Desktop.
2. Clone this repository anywhere on disk.
3. Run:

   ```bash
   ./install.sh
   ```

The installer creates Docker-only named volumes for the Codex login, Claude
login, GitHub credentials, and Google Cloud credentials. It then installs
`codex-lab`, `claude-lab`, `lume-lab`, and `agent-lab` symlinks in
`~/.local/bin`. `codex-lab` and `claude-lab` start sessions; `agent-lab` does
the things that apply to both, such as logins and MCP servers.

Images are built automatically the first time each lab is used. Pass
`./install.sh --build` to build both up front instead.

If `~/.local/bin` is not already on your shell PATH, add this to `~/.zshrc`:

```bash
export PATH="$HOME/.local/bin:$PATH"
```

Authenticate the services you need on that new machine:

```bash
agent-lab login
agent-lab github login
agent-lab github identity "Your Name" you@example.com
agent-lab gcloud login
agent-lab gcloud firestore-login
```

`agent-lab login` runs both agents' sign-in flows in turn. GitHub and Google
Cloud live in volumes that both labs share, so those run once. To sign in to
only one agent, name it: `agent-lab login claude`.

The named volumes intentionally are not in Git. Logins and any tokens stay on
the particular machine where you complete them.

## Use

Start an agent in a container that can only modify the project directory you
select:

```bash
codex-lab /absolute/path/to/project
# or
claude-lab /absolute/path/to/project
```

Run that in one terminal pane per project. Inside the container, the project
appears as `/workspace/<project-name>`. You can safely start from the current
directory with `codex-lab .` or `claude-lab .`; the launcher resolves `.`
before choosing the project name.

For a multi-repository task, invoke the lab on the explicit common parent
directory; that parent and its children become the isolated workspace, while
the rest of your machine remains unavailable to the agent.

## Keeping images current

Nothing rebuilds an image on its own. After pulling changes to this repository,
or to pick up a new agent release or Framewatch version, rebuild explicitly:

```bash
codex-lab build          # headless image
codex-lab build --gui    # GUI image
claude-lab build
```

`build` pulls a fresh base image by default; add `--no-pull` to skip that.

Launching also rebuilds automatically when the `Dockerfile`, the entrypoints, or
the guidance file are newer than the image that was built from them. A stale
image otherwise fails in ways that look unrelated to the real cause. Set
`AGENT_LAB_SKIP_STALE_CHECK=1` to suppress that check.

Each agent and flavour has its own image (`codex-lab-project`,
`codex-lab-gui-project`, `claude-lab-project`, `claude-lab-gui-project`), and
they share the expensive base layers, so the second build of a pair is fast.

## Per-project setup

Commit an `.agent-lab.json` file at the project root. Both `codex-lab` and
`claude-lab` read it before the agent starts. Setup commands run inside the
container on every launch, so dependencies are ready when the agent begins.

```json
{
  "version": 1,
  "environment": { "NODE_ENV": "development" },
  "setup": ["npm ci"]
}
```

For Rust, select a toolchain and prefetch dependencies:

```json
{
  "version": 1,
  "toolchains": { "rust": "1.85.0" },
  "setup": ["cargo fetch"]
}
```

For Python, uv is already present, so the manifest only needs the sync step:

```json
{
  "version": 1,
  "setup": ["uv sync --locked"]
}
```

The Rust toolchain is cached in the agent's Docker-only profile. More examples
are included in `agent-lab.example.json` and `agent-lab.rust.example.json`.

A manifest is executable code, so the first time a lab sees a particular
`.agent-lab.json` it prints the commands and asks for approval. Approving
remembers that exact file by hash; editing it asks again. Declining starts the
agent with the manifest ignored entirely. Set `AGENT_LAB_TRUST_MANIFEST=1` to
approve without prompting, for unattended use.

`environment` cannot override the variables Agent Lab uses to wire up the
container: `HOME`, `PATH`, `TMPDIR`, `NPM_CONFIG_PREFIX`, and the GitHub and
Google Cloud credential paths.

### Shared developer base

Every lab starts with Node.js 22, pnpm, uv, Firebase CLI 15, JDK 21, Git/GitHub
CLI, and Google Cloud CLI. Firebase emulators and Node-based build scripts can
therefore run without declaring these tools in `.agent-lab.json`.

Python is handled by uv, which installs its own interpreters, so `uv sync
--locked` works without declaring a Python version. There is no `pip` on PATH
by design; use `uv pip` if you need that interface.

The image is Debian 13, so wheels built for `manylinux_2_39` install on arm64.
The Qt platform-plugin libraries are present too, which means a pip-installed
PySide6 or PyQt opens a real window in the GUI lab instead of silently falling
back to Qt's offscreen platform.

A project's virtualenv is *not* created in the project directory. Host and
container are different platforms and cannot share one `.venv`: uv would find an
interpreter that does not exist on the other side, delete the environment and
rebuild it, destroying whichever one the host was using. Each project gets its
own environment inside the agent's Docker-only home instead, where it also
survives between sessions. Set `UV_PROJECT_ENVIRONMENT` in the manifest to
override.

Use the manifest only for repository-specific, repeatable setup—for example:

```json
{
  "version": 1,
  "setup": ["pnpm install --frozen-lockfile"]
}
```

Never put private registry credentials or tokens in the manifest.

Both agents receive built-in guidance on authoring this file. Start a lab once,
ask the agent to inspect the repository and prepare `.agent-lab.json`, then
exit and relaunch to run the resulting setup.

## Login once

Run this once:

```bash
codex-lab login
```

This uses Codex's device-authorisation flow: open the displayed URL in a browser on the host
and enter the displayed code. The login is stored in Docker's named
`codex-lab-home` volume, not in a mounted host folder. Every project session
reuses it.

## MCP servers

MCP configuration lives in each agent's container-only home volume, so a server
is added once and every later session for every project sees it. `agent-lab`
adds servers to both labs from a single command.

### Import what is already on the Mac

```bash
cd /path/to/project
agent-lab mcp import --dry-run   # print what it would do
agent-lab mcp import             # do it
```

It reads, in this order:

| Source | Provides | Installed into |
| --- | --- | --- |
| `~/.claude.json` | Claude's user-scope servers, plus the local-scope servers for the directory you run it in | Claude lab |
| `~/.codex/config.toml` | Codex's `[mcp_servers.*]` tables | Codex lab |
| `<directory>/.mcp.json` | The project's checked-in Claude servers | Claude lab |
| `<directory>/.codex/config.toml` | A project-local Codex config, if the repository keeps one | Codex lab |

Each server goes to the lab of the agent whose configuration defined it. Nothing
crosses over: your Codex servers do not appear in the Claude lab, and Claude's do
not appear in Codex's. Use `agent-lab mcp add` when you do want one server in
both labs at once.

Precedence therefore runs per agent. A definition in the directory beats a global
one of the same name *for that agent*, and the two agents never override each
other -- a Codex server and a Claude server that happen to share a name are two
different servers. Re-running is safe: an existing server of the same name is
replaced, so an import also picks up definitions that changed on the host.

Servers marked `enabled = false` are skipped. That still counts as a definition
for precedence, so switching a server off in the directory beats an enabled one
of the same name further up. If an earlier import already installed it, it is
removed from both labs, so disabling a server on the host takes effect here too.
Only names the configuration actually disables are removed: a server you added
by hand with `agent-lab mcp add` is never touched by an import.

Codex servers are written straight into the lab's `~/.codex/config.toml` as a
TOML table, because `codex mcp add` cannot express `http_headers`, `required`,
timeouts, or `cwd`. Everything the host's table carries survives, so a server
that authenticates with an `Authorization` header keeps working in the lab, and
re-importing after a token rotates replaces the stale one. One thing does not
cross over: Claude is not given Codex's `bearer_token_env_var`, and `import`
warns when it hits one.

### Add one by hand

```bash
agent-lab mcp add linear --url https://mcp.linear.app/mcp
agent-lab mcp add sentry --url https://mcp.sentry.dev/mcp --header 'Authorization: Bearer TOKEN'
agent-lab mcp add playwright --env PW_HOME=/tmp/pw -- npx -y @playwright/mcp@latest
agent-lab mcp list
agent-lab mcp remove playwright
```

Add `--only codex` or `--only claude` to any of these to target one lab.

### Local stdio servers

The executable of a stdio server has to exist in the image; the container has no
access to the Mac's filesystem beyond the project you mount. Add it to the
`Dockerfile` and run `agent-lab build` (add `--gui` for the desktop images).
Host-app MCP servers such as computer-use cannot be transplanted at all: they
depend on macOS applications and host paths.

Anything copied by `import` — tokens in `env` or `headers` included — ends up in
the lab home volumes, alongside the GitHub and Google Cloud credentials. That is
the same trust boundary, but it is worth knowing before importing a config full
of production keys.

## GitHub

Run this once to authenticate GitHub CLI with a device code and configure Git
to use HTTPS credentials:

```bash
agent-lab github login
```

Open the displayed URL in a browser on the host and complete the sign-in. The
resulting GitHub credentials are stored only in Docker's `agent-lab-github` volume,
shared by both labs. Afterward, agents can pull and push over HTTPS. Check or
revoke this login with `agent-lab github status` or `agent-lab github logout`.
The login command also configures Git to use GitHub CLI as its credential
helper and transparently maps GitHub SSH remote URLs to HTTPS. If you
authenticated before this setup was added, run `agent-lab github setup-git`
once.

`claude-lab github ...` operates on the same shared login.

## Claude Code

Claude uses the same project manifest and shared Docker-only GitHub profile:

```bash
claude-lab /absolute/path/to/project
```

Authenticate Claude itself once with `claude-lab login`, and inspect or clear it
with `claude-lab status` / `claude-lab logout`. This is separate from GitHub
authentication. `agent-lab login` does the same for both agents in one go.

## Google Cloud and Firestore

Google Cloud credentials are shared by both labs in a separate Docker-only
profile. Authenticate the gcloud CLI with:

```bash
agent-lab gcloud login
```

Then establish Application Default Credentials for Firestore client libraries:

```bash
agent-lab gcloud firestore-login
```

Both commands are headless: open the printed Google URL in your normal browser,
then paste the authorization code back into the terminal. Claude Lab uses the
same login, and exposes the identical commands through `claude-lab gcloud ...`.

## GUI paths

### Default: Linux desktop inside Docker

Use the Docker GUI path for web apps, Linux desktop apps, Electron apps that
support Linux, and automated visual checks:

```bash
codex-lab gui /absolute/path/to/project
# or: claude-lab gui .
```

On Windows, in PowerShell:

```powershell
codex-lab gui C:\path\to\project
# or: claude-lab gui .
```

The launcher prints the desktop URL as it starts, for example
http://localhost:6080/vnc.html; open that in a browser on the host. Each session gets
its own host port (the first free one at or above 6080), so you can run several
GUI labs at once. The project is still
the only host folder mounted into the container. This image provides X11,
Framewatch's `linux-x11` backend, and `framewatch` on PATH. An agent can use
`framewatch windows` and `framewatch shot` against apps it starts in that
desktop. This is the recommended default because it is much faster and uses the
same Docker isolation as normal Agent Lab sessions.

The desktop is published on `127.0.0.1` only, because the VNC server runs
without a password. Override with `AGENT_LAB_GUI_BIND` only on a network you
control.

Only one container can own a host port, so a second GUI lab needs its own:

```bash
AGENT_LAB_GUI_PORT=6081 claude-lab gui /another/project
```

### Native macOS: Lume VM (macOS only)

For Xcode, Apple frameworks, or actual macOS-window capture, use the optional
Lume path on Apple Silicon Macs:

```bash
codex-lab lume /absolute/path/to/project
# or: claude-lab lume .
```

Lume runs a real local macOS VM through Apple's Virtualization framework; it is
not a Linux Docker container. On first invocation Agent Lab creates the VM,
shares only the invoked project, bootstraps the chosen agent, Firebase tooling,
and Framewatch's macOS backend, then starts the agent in that shared project.
Every provisioning step is skipped on later launches once it is already
present, so a repeat launch is quick.

The agent opens in the VM's own Terminal window rather than over SSH, because
`lume ssh` provides no controlling terminal and a full-screen TUI needs one.
Terminal is launched with `open`, not AppleScript: driving it via `osascript`
requires macOS Automation consent that cannot be granted from an SSH session,
so that approach simply hangs on a fresh guest. Interact with the agent in the
VM's native display. Complete its one-time login inside the guest; it remains
inside that VM.

A Lume VM has exactly one runner and binds its shared directory at boot, so one
VM serves one project at a time. Launching the same project again reuses the
running VM instead of restarting it; a different project needs its own VM via
`AGENT_LAB_LUME_VM=<name>`.

The harness waits for Remote Login before provisioning. If a first boot takes
longer than three minutes, it prints the exact `lume setup` recovery command.

Change the default guest password before sensitive work, and set
`AGENT_LAB_LUME_PASSWORD` so the launcher can still reach the guest. That
password is passed to `lume ssh` and is briefly readable inside the guest while
Homebrew is installed, so treat it as a throwaway rather than a reused secret.

This path does not exist on Windows. Lume drives a macOS guest through Apple's
Virtualization framework, which ships only with macOS on Apple Silicon, and
macOS cannot be licensed to run in a VM on non-Apple hardware. On Windows,
`codex-lab lume`, `claude-lab lume`, and `lume-lab` print this explanation and
exit rather than pretending to work; use the Docker GUI desktop above instead.
To capture a native Windows application window, run Framewatch directly on the
Windows host, outside the lab.

Agent Lab pins Framewatch to version `0.8.5`. Override that default with
`AGENT_LAB_FRAMEWATCH_VERSION=<version>` when needed.

| Path | Best for | Tradeoff |
| --- | --- | --- |
| `codex-lab gui` / `claude-lab gui` | Fast visual testing and Linux/X11 Framewatch. macOS and Windows | Not macOS; cannot capture host macOS or Windows windows |
| `codex-lab lume` / `claude-lab lume` | Xcode and native macOS Framewatch. macOS only | First VM download/setup is large and slower |

## Owner presence

`owner-presence` tells an agent if the owner is at this Mac. Use it to pause
headed runs (browser windows, simulators, UI automation) while the owner uses
the Mac, and to resume them when the owner is away. The script runs on the
host Mac, not in a Docker lab. It needs Bash 3.2 and no install step.
`install.sh` also links it into the same bin folder as the lab commands.

```sh
owner-presence status [--json]          # prints present or away
owner-presence wait-away [--timeout S]  # blocks until the owner is away
owner-presence run [--] <cmd...>        # pauses cmd while the owner is present
```

Exit codes:

| Code | Meaning |
| --- | --- |
| `0` | Away. `wait-away` exits with `0` when the owner is away. |
| `10` | Present. `wait-away --timeout` also exits with `10` at the timeout. |
| `2` | Usage or config error. |
| `1` | Other error. |

`run` exits with the exit code of the command. A command that a signal stops
gives `128` plus the signal number.

### How the script decides

The script uses only macOS state that needs no extra permission. It checks
these signals in this order. The first signal that matches gives the result.

1. The override file holds `present` or `away`. Any other text means present.
   `auto`, an empty file or no file means "use the signals".
2. The login window has the console: away. Another user has the console: present.
3. The screen is locked (`CGSSessionScreenIsLocked` in `ioreg -n Root`, or
   Quartz if the Python has it): away.
4. All displays are asleep (`IODisplayWrangler` or `IOMobileFramebufferShim`
   power state): away.
5. The HID idle time (`HIDIdleTime` from `ioreg -c IOHIDSystem`) is equal to
   or more than the idle threshold: away. Less: present.

If a signal fails or gives an unknown value, the script does not use it. If
the idle time is unknown, the result is present. Any doubt gives present, so
that an agent never drives the UI while the owner can use it.

**Warning:** A tool that sends real keyboard or mouse events resets the HID
idle time. The owner then looks present, and `run` pauses that tool. Tools
that drive a browser through a protocol (Playwright, CDP) do not reset it.

### Settings

Environment variables win over the config file. The config file is
`~/.agent-presence/config`, with one `key=value` per line. The script reads
the file and never runs it.

| Variable | Config key | Default | Meaning |
| --- | --- | --- | --- |
| `OWNER_PRESENCE_IDLE_THRESHOLD` | `idle_threshold` | `300` | Seconds without input until away. |
| `OWNER_PRESENCE_POLL_INTERVAL` | `poll_interval` | `5` | Seconds between checks. |
| `OWNER_PRESENCE_RESUME_HYSTERESIS` | `resume_hysteresis` | `30` | Seconds that away must hold before `wait-away` returns or `run` resumes. |
| `OWNER_PRESENCE_USE_DISPLAY_SLEEP` | `use_display_sleep` | `1` | `0` ignores display sleep. |
| `OWNER_PRESENCE_QUIET` | none | `0` | `1` stops the progress messages from `run`. |
| `OWNER_PRESENCE_DIR` | none | `~/.agent-presence` | Folder for the config file and the override file. |
| `OWNER_PRESENCE_CONFIG` | none | `$OWNER_PRESENCE_DIR/config` | Path of the config file. |
| `OWNER_PRESENCE_OVERRIDE` | none | `$OWNER_PRESENCE_DIR/override` | Path of the override file. |

To pause all agents until you change it, run
`mkdir -p ~/.agent-presence && echo present > ~/.agent-presence/override`.
To go back to the signals, write `auto` to the file.

### How `run` works

`run` does not start the command while the owner is present. It starts the
command in a new process group. When the owner is present, `run` sends
`SIGSTOP` to the group. When the owner is away for the hysteresis time, `run`
sends `SIGCONT` to the group.

`run` sends `SIGINT`, `SIGTERM` and `SIGHUP` to the group. It resumes the
group first, so that the command can handle the signal. When `run` exits, it
always resumes the group. If `run` exits before the command ends, it also
sends `SIGTERM` to the group. If `SIGKILL` stops `run`, a paused command
stays paused. To resume it, run `kill -CONT -- -<pid>`.

The command is not in the foreground process group of the terminal. If it
reads from the terminal, it stops. Give it input from a file or from
`/dev/null`.

### How agents use this

Copy one of these patterns into the project. The patterns use the full path,
so that they work on a Mac without `install.sh`.

```sh
presence=/Volumes/Code/automation/agent-lab/owner-presence

# Gate: wait until the owner is away, then start the headed run.
# Stop with an error if the owner does not leave within 1 hour.
"$presence" wait-away --timeout 3600 || { echo "owner present, run skipped" >&2; exit 75; }
npx playwright test --headed

# Wrap: start when the owner is away, pause while the owner is present.
"$presence" run -- npx playwright test --headed

# Check once, for example before each step of a long job.
if "$presence" status >/dev/null; then echo "away"; else echo "present or error"; fi
```

Treat every exit code other than `0` as "do not drive the UI". To get the
reason, use `status --json`:

```json
{"state":"present","reason":"recent_input","idle_seconds":4,"idle_threshold":300,"screen_locked":false,"display":"awake","console":"self","override":"auto"}
```

The tests stub `ioreg` and `stat` and need no Mac. Run them with
`tests/owner-presence-test.sh`.

## Security boundary

Agents run with unrestricted in-container permissions, but the container is
unprivileged, drops all capabilities, sets `no-new-privileges`, caps its
process count, and has no access to the host home directory, SSH agent, Docker
socket, or any project directory other than the chosen one.

What the container *does* have is your shared GitHub token and Google Cloud
credentials, mounted at `/github` and `/gcloud`. Anything that runs inside a
session can read them, which includes the project's own `.agent-lab.json` setup
commands and anything the agent is talked into running. The manifest approval
prompt exists for exactly this reason.

For a repository you do not trust, leave the credentials out entirely:

```bash
AGENT_LAB_NO_CREDENTIALS=1 codex-lab /path/to/untrusted-repo
```

This uses a host-mounted workspace for convenient editing. For code that may be
actively hostile, also prefer a Docker-managed workspace volume and exchange
changes through Git; that prevents the container from seeing host files at all.

### Environment reference

| Variable | Effect |
| --- | --- |
| `AGENT_LAB_NO_CREDENTIALS=1` | Do not mount the shared GitHub/Google Cloud volumes |
| `AGENT_LAB_AGENT=<codex\|claude>` | Which image `agent-lab` uses for shared-volume work |
| `AGENT_LAB_TRUST_MANIFEST=1` | Approve `.agent-lab.json` without prompting |
| `AGENT_LAB_PIDS_LIMIT=<n>` | Container process cap (default 4096) |
| `AGENT_LAB_SKIP_STALE_CHECK=1` | Do not auto-rebuild an image older than its build inputs |
| `AGENT_LAB_GUI_BIND=<ip>` | Host interface for the noVNC port (default `127.0.0.1`) |
| `AGENT_LAB_GUI_PORT=<port>` | Pin the noVNC host port instead of auto-assigning one |
| `AGENT_LAB_GUI_PORT_BASE=<port>` | Lowest port the auto-assignment considers (default `6080`) |
| `AGENT_LAB_GUI_PORT_COUNT=<n>` | How many ports it may scan, i.e. concurrent GUI labs (default 64) |
| `AGENT_LAB_SCREEN=<WxHxD>` | Virtual screen geometry (default `1920x1080x24`) |
| `AGENT_LAB_LUME_VM=<name>` | Lume VM name |
| `AGENT_LAB_LUME_PASSWORD=<pw>` | Guest password for `lume ssh` |
| `AGENT_LAB_FRAMEWATCH_VERSION=<v>` | Framewatch version to install |
