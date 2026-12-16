# ford Design

Status: implemented through v0.4, including SOCKS forwarding, application updates, and static Linux release binaries.
A macOS menu bar front end is described in section 14.
Updated: 2026-11-16. The architecture uses spawn with a Rust supervisor. Historical platform checks are recorded in
[validation.md](validation.md); they do not establish validation of later changes.

## 1. Goals and Prerequisites

Forward a remote web service to the local machine with one short command. Prioritize low persistent overhead, fast
startup, compatibility with existing SSH workflows, and predictable shutdown behavior.

The local machine must have an OpenSSH client. The remote machine must be accessible over SSH and allow the requested
TCP forwarding. Only its SSH port needs to be exposed; the web service port can remain private, and ford need not be
installed remotely.

```text
Local browser → 127.0.0.1:8080 → encrypted SSH connection → remote 127.0.0.1:300
```

The first release supports Linux and macOS. Native Windows process and signal handling require a separate design and are
outside the initial compatibility commitment. The remote OS need not be Unix, provided its SSH server supports the
requested forwarding.

## 2. Technology and Architecture

- **Component: Language and build**
  - Choice: Rust 1.93.1, Cargo, committed Cargo.lock
  - Reason: Control resource use and keep build and dependency management consistent
- **Component: CLI**
  - Choice: `clap`
  - Reason: Argument validation, help, and errors; enable features as needed
- **Component: Forwarding**
  - Choice: Local `ssh -N -T -L`
  - Reason: Reuse established transport, authentication, and SSH configuration support
- **Component: Process management**
  - Choice: `std::process::Command::spawn`, Rust supervisor
  - Reason: Own the SSH lifecycle, state, and shutdown requests
- **Component: Local control**
  - Choice: Standard-library Unix domain sockets
  - Reason: Handle list/close without a TCP listener or killing processes by bare PID
- **Component: State and protocol**
  - Choice: `serde` / `serde_json`
  - Reason: Small structured messages and state snapshots without a database
- **Component: Unix facilities**
  - Choice: `nix`, `signal-hook`, and `rustix`, with features enabled as needed
  - Reason: Sessions, process groups, socket flags, signals, and portable non-reaping waits without application unsafe
    code. File locks use the standard library.
- **Component: Session IDs**
  - Choice: `getrandom`
  - Reason: Obtain unique random IDs from the OS without a larger random-number framework
- **Component: Output**
  - Choice: Concise text and per-session logs
  - Reason: Preserve SSH diagnostics in background mode

```text
ford CLI ──create──→ ford session supervisor ──spawn──→ ssh → remote service
   │                         ↑
   └── list / close ─────────┘ private Unix socket

Web traffic: browser → ssh → remote service; bypasses Rust
```

Each active session has one Rust supervisor and at most one direct SSH child process. Fixed and SOCKS ports share
the SSH connection. The supervisor owns the `Child` handle, live state, and control socket, and explicitly waits for,
terminates, and reaps SSH.[1]

Use one supervisor per session rather than a global persistent daemon. No Rust background process remains after the last
session closes. The list/close commands also exit after completing their work. For a small number of tunnels, this
avoids the installation and recovery complexity of a global service. Consider a shared supervisor only if measurements
show that managing many sessions requires it.

In background mode, the CLI starts an internal supervisor entry point in the same ford executable. Startup pipes carry
the request and acknowledgment. The supervisor detaches from the launching terminal, redirects standard I/O, and spawns
SSH. In foreground mode, the current ford process acts as the supervisor. The internal entry point is not a stable
public command.

The first release has no async runtime, named forwarding configuration files, database, HTTP proxy, or embedded SSH
library. It ships as one ford executable but still requires system OpenSSH at runtime; it is not fully self-contained.

Multiple `-L` options forward multiple ports over a single SSH connection. HTTP, HTTPS, and WebSocket traffic is carried
as TCP bytes. ford does not modify headers, TLS, or page content.[2]

## 3. First-Release Command Contract

```bash
# Create a named background session: local 3000 → remote 127.0.0.1:3000
ford devbox 3000 --name web

# Local 8080 → remote 127.0.0.1:300
ford user@example.com 8080:300

# Forward multiple ports over one SSH connection
ford devbox 3000 5173 8080:8000

# Run the supervisor in the foreground; Ctrl+C closes this session
ford devbox 3000 --foreground

ford list
ford list --all
ford close web
ford close <SESSION_ID>
ford close --all
ford logs web
ford logs web --lines 100
ford list --json

ford --help
ford --version
ford update
ford update --check
```

Creation syntax: `ford <HOST> [PORT|LOCAL:REMOTE|LOCAL:TARGET:REMOTE...] [--socks PORT] [--reverse-socks PORT]`
`[--jump HOST] [--bind IPV4] [--name NAME] [--retry[=N]] [--foreground]`. At least one fixed mapping or SOCKS
listener is required. The explicit form is `ford open <HOST> ...`. Reserved names are `open`, `update`, `list`,
`close`, `check`, `group`, and `logs`.
For an SSH alias with a reserved name, use the explicit form, such as `ford open list 3000`.

- `HOST` accepts SSH configuration aliases, hostnames, IPv4 addresses, and `user@host`. Use an SSH configuration alias
  for IPv6 destinations in the first release to avoid introducing additional address syntax.
- `PORT` means `PORT:PORT`. Without a target, a mapping connects to `127.0.0.1` on the remote machine.
  `LOCAL:TARGET:REMOTE` connects to `TARGET:REMOTE` from the SSH host, which resolves `TARGET`, as `ssh -L` does.
  `TARGET` is a hostname or IPv4 address of ASCII letters, digits, `.`, `-`, and `_`, at most 253 bytes, not starting
  with `-` or `.`. It travels inside the single `-L` argument, but `:`, brackets, and whitespace are still rejected,
  so IPv6 targets are not supported. Session state and saved groups store it in an optional per-mapping
  `target_host` field; records without it use `127.0.0.1`. SSH encrypts traffic only up to the SSH host.
- `--bind IPV4` sets the address for all fixed mappings and local SOCKS listeners in the session. The default is
  `127.0.0.1`. `0.0.0.0` listens on all local IPv4 interfaces. Only sessions with a local listener accept this option.
  Session state and saved groups store non-default binds in an optional `bind` field. Older records use loopback.
- Ports must be decimal integers in `1..=65535`. Reject zero, missing fields, extra separators, and duplicate local
  ports. Different local ports may map to the same remote port.
- Do not bind and release a port in advance as an availability guarantee. The actual SSH bind determines the outcome.
  Report conflicts without silently choosing another port.
- The OS determines permission to bind low-numbered ports. ford does not elevate privileges automatically.
- Use SSH configuration for target login ports, keys, and complex routes. `--jump` (`-J`) selects one SSH jump host,
  accepting an alias, hostname, IPv4 address, or `user@host[:port]`. Use an SSH alias for IPv6 jump addresses.
  This option is passed as one `ssh -J` argument and overrides configured `ProxyJump`/`ProxyCommand` routes.
  Both the jump host and target require SSH access. The target remains the SSH destination, and port mappings still
  address its `127.0.0.1`. No remote shell commands, configuration edits, or agent forwarding are needed.
  ford does not pass through arbitrary SSH arguments.
- Run in the background by default and return a session ID. `--foreground` streams logs to the terminal. Both modes
  support list/close from another terminal.
- `--name` is optional; every session has a unique ID that is never reused. Restrict the name character set and never
  use names to construct paths. Reject an active name conflict for the current user instead of overwriting the session.
- `--retry` enables up to ten SSH restarts; `--retry=N` selects 0 through 100. Absence or zero disables retrying.
  Browser opening and automatic port selection remain outside the current implementation.
- `--socks PORT` requests a local SOCKS listener whose connections exit through the final SSH host.
  `--reverse-socks PORT` requests a listener on that host whose connections exit through the machine running ford.
  Both options are repeatable, accept decimal ports in `1..=65535`, and may coexist with fixed mappings.
  Fixed local and local SOCKS
  listeners share a port namespace. Reverse SOCKS ports have a separate namespace on the SSH host.

Example background creation output:

```text
Session: 7f0a9c... (web)
Requested: 127.0.0.1:8080 -> devbox:127.0.0.1:300
State: running (SSH process alive; forwarding unverified)
```

The user can then try `http://127.0.0.1:8080` in a browser. ford does not detect HTTP versus HTTPS. Use `https://` for
an HTTPS service; certificate validation remains the browser's responsibility.

## 4. SSH Arguments and Configuration Boundaries

The intended arguments for `ford devbox 8080:300` are equivalent to:

```bash
ssh -N -T \
  -o BatchMode=yes \
  -o ExitOnForwardFailure=yes \
  -o ServerAliveInterval=15 \
  -o ServerAliveCountMax=3 \
  -o ConnectTimeout=10 \
  -o Compression=no \
  -o ControlMaster=no \
  -o ControlPath=none \
  -o ControlPersist=no \
  -o ForkAfterAuthentication=no \
  -o ForwardAgent=no \
  -o ForwardX11=no \
  -o PermitLocalCommand=no \
  -o RemoteCommand=none \
  -o ClearAllForwardings=no \
  -L 127.0.0.1:8080:127.0.0.1:300 \
  -- devbox
```

A mapping with a target, such as `15900:192.168.50.20:5900`, changes only its forward to
`-L 127.0.0.1:15900:192.168.50.20:5900`.

This shell representation is for review only. Execute an argument array without a shell. Pass the host as a separate
final argument. Reject hosts beginning with `-` or containing whitespace or control characters, and do not append a
remote command.

Read normal SSH configuration and preserve `HostName`, `User`, `Port`, `IdentityFile`, `ProxyJump`, `ProxyCommand`,
agent, and known_hosts behavior. SSH obtains values from command-line options, user configuration, and system
configuration in that order.[3]

ford explicitly overrides the options shown above to fix keepalive and compression settings, retain supervisor control
over the lifecycle, and disable agent/X11 forwarding and `LocalCommand`/`RemoteCommand`. SSH itself remains in the
foreground of the supervisor's execution model; the Rust supervisor handles background operation. Neither mode uses `ssh
-f`.

`ForkAfterAuthentication` was added in OpenSSH 8.7. Resolve the SSH executable to an absolute path once per supervisor,
then use that path for startup and every retry. Before each attempt, inspect its defaults with
`ssh -G -T -F /dev/null ford-config-probe.invalid`. This prints configuration without connecting or reading user SSH
configuration. Include `ForkAfterAuthentication=no` only when the dump exposes that option; otherwise omit it entirely.
The command example above shows a supporting client. ford never supplies `-f` or uses `IgnoreUnknown` to hide options.

Run the capability probe as an owned child with a two-second execution deadline, bounded 64 KiB stdout, and explicit
termination and reaping. Preserve its stderr in the session log. Log the supervisor build version, process ID,
selected SSH executable, attempt number, and structured SSH arguments before each tunnel spawn. Only ford's arguments
are logged; do not dump user SSH configuration, environment, passwords, or key contents. The actual tunnel still uses
normal user SSH configuration. A different binary or capability result on retry remains visible in these logs.

The first release uses `BatchMode=yes` in both modes, with SSH stdin redirected to the null device. It supports
configured keys and agent authentication without waiting for passwords, passphrases, or host key confirmation in the
background. Before first use, run a normal `ssh devbox` to establish trust and prepare the agent. Foreground mode
provides observation and control, not interactive authentication. Preserve host key verification; do not automatically
accept unknown or changed host keys.[3]

Disable connection sharing in the first release so the current supervisor owns the SSH connection and forwarding cannot
remain attached to another master after session closure. `ControlMaster=no` alone does not disable sharing, so also set
`ControlPath=none`.[3]

Configuration compatibility has a specific limitation: OpenSSH also reads existing `LocalForward`, `RemoteForward`, and
`DynamicForward` directives. They may add listeners or cause the entire command to fail on a conflict. The first release
does not isolate these directives; use an SSH alias without additional forwarding configuration.
`ClearAllForwardings=yes` would also remove forwarding requested on the command line, so it cannot selectively filter
inherited forwards.[3]

SSH configuration is trusted user configuration. Directives such as `ProxyCommand` and `Match exec` can still execute
configured programs. ford neither interpolates the supplied host into a command string nor modifies that configuration.

## 5. State, Failures, and Lifecycle

### SOCKS Forwarding

Use OpenSSH `-D 127.0.0.1:PORT` for local SOCKS and `-R 127.0.0.1:PORT` without a fixed destination for reverse SOCKS.
OpenSSH implements SOCKS negotiation, DNS resolution, and byte forwarding. Rust only supervises the child. No new
dependencies, remote commands, or remote ford installation are required. These are application-selected SOCKS proxies,
not an HTTP CONNECT server, URL-based reverse proxy, or a system routing change.[2]

For reverse SOCKS, the SSH client must support dynamic remote forwarding, and the server must permit remote TCP
forwarding. Require server `GatewayPorts no` or `clientspecified`: `yes` forces a wildcard listener regardless of the
requested loopback address. Display this prerequisite at creation because the client cannot verify the remote bind
address. Do not claim actual remote exposure or listener establishment from process liveness.[5]

Startup and list output distinguish `socks:PORT` from `reverse-socks:PORT`. Display the SSH host and which side provides
egress. Reuse the same retry and shutdown lifecycle; retries recreate all requested listeners with unchanged arguments.
Remote listener removal is performed by sshd when its connection closes; ford confirms the owned local child has been
reaped, not remote cleanup over a broken connection. The server's keepalive policy determines cleanup of an orphaned
remote listener after a network partition. A subsequent remote bind conflict remains visible as an SSH failure.

Persist optional `socks` and `reverse_socks` port arrays, omitted when empty. Existing fixed-mapping records and groups
remain readable. SOCKS has no single target to probe: reject `ford check` for proxy-only sessions and proxy ports.
In mixed sessions, record HTTP results only for fixed mappings, keeping proxy health `unverified` and the aggregate
result `mixed` once fixed mappings are checked. Users test selected destinations through a SOCKS-aware application.

### Lifecycle States

```text
starting → running → closing → closed
              ↕          ↑
           retrying ──────┘
starting / running / retrying / closing → failed
```

- **State: `starting`**
  - Meaning supported by evidence: The supervisor is registered and is preparing or starting SSH
- **State: `running`**
  - Meaning supported by evidence: The supervisor owns an SSH child that has not exited. This state does not establish
    forwarding or target availability.
- **State: `retrying`**
  - Meaning supported by evidence: The previous SSH attempt was cleaned up and reaped; the same supervisor is waiting
    to start another attempt. There is no current SSH PID. Names and requested ports remain reserved in ford's index,
    although the OS listener is absent and another process could bind it.
- **State: `closing`**
  - Meaning supported by evidence: Shutdown has been accepted; child termination and reaping are in progress
- **State: `closed`**
  - Meaning supported by evidence: The user requested closure, the owned SSH child has exited and been reaped, and
    normal cleanup is complete
- **State: `failed`**
  - Meaning supported by evidence: Startup failed, retrying is disabled or exhausted, or cleanup failed; exit details
    and logs are retained
- **State: `unreachable`**
  - Meaning supported by evidence: The CLI could not contact the supervisor within the deadline; live state is unknown.
    This is an observation, not proof of process exit

An SSH exit without a user shutdown request is unexpected even if its exit code is 0. Store the original exit code or
signal separately. Do not mark a session `closed` before cleanup completes.

The state machine describes lifecycle, not service health. `forwarding` stays `unverified`. The `target` result is
`unverified` until an on-demand HTTP check records an observation. Do not infer readiness from SSH log messages or
from a process surviving a fixed sleep.

`ExitOnForwardFailure=yes` detects forwarding setup failures such as a local port conflict. It does not guarantee target
reachability or server permission for every subsequent forwarded connection. A successful local TCP handshake alone also
does not prove the remote web service is available.[3]

### On-demand HTTP checks

`ford check SESSION [--port LOCAL] --http PATH [--expect-status CODE]` performs one HTTP GET through a selected
mapping. The port is required for multiple mappings. Any complete HTTP response establishes HTTP reachability;
`--expect-status` additionally requires an exact status code. Missing responses are recorded as timeouts or
connection errors. Probe results do not change the lifecycle state or cause reconnection.

The CLI queries the live supervisor for the SSH PID and mapping. It uses `lsof` to confirm SSH owns the requested IPv4
listener before and after the request. The HTTP probe connects to the bind address, using `127.0.0.1` for a wildcard
listener. `curl` makes the HTTP request with a three-second transfer timeout, without proxies, user curl configuration,
or redirect following. These system tools supply listener ownership and HTTP handling
that the Rust standard library does not provide. They are needed only for `ford check` and add no work to idle sessions.

The CLI submits the observation through the existing private control socket, including the SSH PID and retry count
observed before the probe. The supervisor accepts it only for the same attempt and a matching mapping in a running
session, and persists the result atomically. The retry count rejects stale observations even if a PID is reused.
The probe itself runs outside the
supervisor, so a slow HTTP response does not delay status or close requests. The result and Unix timestamp are kept
per local port in `target_checks`; the request path and response body are not stored. Text output shows the result age.
Completed sessions retain check history. An unverified listener produces an error and leaves that history intact.

### Creation and Shutdown

Background creation first allocates an ID, reserves the name, records `starting`, and launches the supervisor. The
supervisor establishes its control socket, spawns SSH, updates state, and acknowledges through the startup pipe. The CLI
returns the ID after acknowledgment. Exit 0 means the session creation request was accepted, not that the tunnel is
ready. If SSH has already failed and no retry is scheduled, return a failure and the log location. With retrying
enabled, creation may acknowledge a session already waiting in `retrying`.

Startup exchanges have a 10-second timeout. On timeout, print the allocated session ID and direct the user to list
to verify the outcome rather than blindly creating another session. If the startup pipe disconnects before
acknowledgment, the supervisor
cancels the incomplete startup and cleans up; do not leave an unreported active session behind.

`ford close <ID|NAME>` sends a control request. The supervisor that owns the child performs shutdown:

1. Enter `closing` through serialized state handling and cancel pending retries. Merge concurrent close requests
   into the same shutdown operation. During backoff, close directly after confirming no child remains.
2. Send SIGTERM to the owned SSH process group and wait up to 5 seconds.
3. If it has not exited, send SIGKILL to the still-owned process group, then wait for and reap the direct SSH child.
4. Confirm cleanup, persist the terminal state, respond to requests, remove the control socket, and exit the supervisor.

Place SSH and its ordinary jump/proxy children in a dedicated process group. Never signal the user's shell or unrelated
SSH process groups. Signals must rely on ownership held by the live supervisor; do not signal a historical PGID after
reaping. If a custom `ProxyCommand` deliberately leaves the process group, the first release cannot guarantee control
over that external program's lifecycle.

Send a successful close response only after SSH has been reaped and required cleanup is complete. If the final wait also
times out, return nonzero and retain `closing` or failure details rather than reporting closure. If the client times
out, the supervisor continues shutdown and the client can query again.

Briefly retain the response channel after normal shutdown so accepted concurrent requests receive the result. Completed
sessions can return an idempotent "already closed" response based on a complete terminal snapshot. Resolve names to
active sessions first. If only historical records exist and the name is ambiguous, require an ID. A name may be reused
after the previous session is confirmed terminated; an `unreachable` session still reserves its name.

Foreground Ctrl+C and SIGTERM to either a foreground or background supervisor enter the same shutdown flow. Do not
perform complex I/O or exit directly inside a signal handler. Signal handling only notifies the normal control flow to
perform cleanup.

### Exit Contract and Failure Boundaries

- **Situation: Help, version, or list completes normally**
  - CLI behavior: Exit 0; display individual unreachable entries honestly
- **Situation: Invalid input**
  - CLI behavior: Exit 2 without creating a session
- **Situation: SSH not found / cannot execute**
  - CLI behavior: Creation exits 127 / 126 and retains a recognizable failure reason
- **Situation: Background creation accepted**
  - CLI behavior: Return the ID and exit 0; show later errors through list/logs
- **Situation: Foreground SSH exits unexpectedly**
  - CLI behavior: Apply the configured retry policy, preserving diagnostics. On exhaustion, return the last SSH exit
    code, or 1 for a signal or unexpected exit 0; user Ctrl+C exits 130 after cleanup
- **Situation: Close cannot find a session, lacks permission, times out over IPC, or fails to shut down**
  - CLI behavior: Return nonzero with a specific reason; unknown state is not successful closure

Keepalives use a 15-second interval and a maximum of 3 unanswered probes to detect an unresponsive SSH connection.
They do not establish HTTP health. Reconnection starts only after SSH exits.[3]

### Bounded Reconnection

Retrying is opt-in. `--retry` allows ten replacement SSH processes, and `--retry=N` selects 0 through 100.
The budget covers the entire session lifetime; it does not reset when a child remains alive. Process liveness alone
cannot establish a successful SSH connection. The first three waits are 1, 2, and 5 seconds for brief interruptions.
Later waits are 15, 30, 60, 120, then 300 seconds; all subsequent waits remain at 300 seconds. The default ten retries
provide 1,133 seconds (18 minutes 53 seconds) of waiting, plus the time spent in SSH attempts. Explicit limits use
the same schedule and stop after exactly that many replacements. Use monotonic deadlines for scheduling and a Unix
timestamp only for display. Existing supervisors keep their previous policy until restarted; saved groups retain
their explicit retry limits and use the current schedule when reopened.

An unexpected SSH exit, including exit 0 or 255, is eligible while budget remains. Do not classify network,
authentication, host key, or port bind errors by parsing stderr. All remain visible and consume the same finite
budget. No trust or authentication settings change between attempts. Spawn errors, log failures, or uncertain
cleanup stop the session without retrying.

Before scheduling another attempt, terminate remaining owned process-group helpers, reap the direct child, and drain
its logs. Keep the same session ID, supervisor, and socket. In `retrying`, clear `ssh_pid`, clear target observations,
reset `target` and `forwarding` to `unverified`, and retain the previous exit details and retry reason. Increment
`retry_count` when starting a replacement; set its PID and return to `running` without claiming connection readiness.
On exhaustion, persist `failed` with the final SSH exit and stop the supervisor.

Status and close remain available during backoff. Process close requests and termination signals before starting a
replacement. Explicit shutdown never triggers reconnection. Existing TCP and WebSocket connections break; only new
connections can use the replacement tunnel. Existing sessions must be restarted with a retry policy to enable it.

SIGKILL, a system crash, or an inability to write state can prevent cleanup, and SSH may remain running. List reports
`unreachable`; close returns an uncertainty error instead of forcibly killing a PID from disk. The first release does
not automatically adopt orphaned sessions. Report the session ID, last known PIDs, and log location for manual
inspection. Deleting a socket or metadata is not equivalent to stopping forwarding.

The target service may not be running, may live in another container network namespace, or may listen on a different
address. These are remote reachability issues. TCP tunneling also does not automatically fix absolute URLs, OAuth
callbacks, TLS certificates, or extra development-server ports.

## 6. List, Control Channel, and Local State

`ford list` enumerates the current user's session index and requests status from each active supervisor. By default,
show active and unreachable sessions; `--all` also includes completed sessions. Example:

```text
ID         NAME  HOST    MAPPINGS        STATE        TARGET
7f0a9c...  web   devbox  8080:300        running      unverified
ac13e2...  api   devbox  9000:9000       unreachable  unverified
```

IDs may be abbreviated for display. Commands accept unique prefixes and must reject ambiguous matches. Record the host,
mappings, name, creation/update times, supervisor PID, SSH PID, exit code/signal, error summary, and log path. Optional
`retry` holds the lifetime limit, `retry_count` counts replacements started, and `retry_at` gives the next attempt's
Unix timestamp. Default values are omitted from JSON. PIDs are
diagnostic information, not proof of control authority.

### Control Protocol

- Use one Unix socket per session through standard-library `UnixListener`/`UnixStream`.[4]
- The protocol supports `status`, `close`, and recording target checks, carrying a protocol version, full session ID,
  request ID, and result. Encode messages as JSON lines. Older sessions remain readable; restart them to record checks.
- Limit request sizes and set read/write timeouts. List uses bounded concurrency and an overall deadline so one stuck
  session cannot block other results.
- Restrict access to the current user: parent directories use mode 0700, sockets and metadata use 0600. Check directory
  ownership and reject unsafe paths or symbolic links. Do not expose the control protocol through a public or LAN TCP
  listener.
- The session ID returned by the socket must match the index. Reject incompatible protocols or identity mismatches;
  never fall back to control by bare PID.

### Storage and Concurrency

Use `$XDG_RUNTIME_DIR/ford` for runtime files when set; reject invalid ownership, permissions, or symbolic links.
When unset, use `~/.ford/run`. Store persistent state under `$XDG_STATE_HOME/ford`, falling back to
`~/.local/state/ford`
when unset. Validate Unix socket path lengths and report excessive lengths rather than silently falling back to an
unsafe shared directory.

Use a random session ID that is never reused and include a schema version in metadata. Update indexes and snapshots
through a temporary file in the same directory followed by atomic rename, so readers never see partial JSON. Use
short-lived file locks for name reservations and shared index changes; never wait for network operations or SSH
authentication while holding those locks.

An already-open read-only snapshot remains valid if atomic replacement unlinks its inode before metadata validation.
Allow zero links for these handles while retaining ownership, private permissions, regular-file, and no-symlink checks.
Reject multiple hard links; writers and lock handles still require exactly one link.

The supervisor holds the session lock and writes its live and terminal state. The CLI must not infer live state from
modification times or PID liveness tests. Old unresponsive records can be identified as stale, but cannot be deleted and
have their names released without evidence. Recovery and cleanup of abnormal sessions require a later design.

`ford close --all` closes only active sessions enumerated when the command begins. Report each result separately and
return nonzero overall if any closure cannot be confirmed. Do not affect sessions created during execution or the user's
other SSH connections.

### Logs

Continuously drain SSH stderr into bounded session logs; in foreground mode, also stream it to the terminal. A full pipe
must not stall SSH. `ford logs <ID|NAME>` shows the latest 200 lines by default and works after the supervisor exits.
Cap each session log at 1 MiB with one rotated backup to prevent unlimited growth.
Append diagnostics across SSH attempts and include retry scheduling and start markers. Only append markers between
attempts after the old log writer has finished; never interleave independent rotating writers.

Do not log passwords, private key contents, the complete environment, or agent data. Preserve original SSH diagnostics.
Structured state supplements exit information; unreliable classification of stderr text must not replace the original
errors.

## 7. Saved Mapping Groups

`ford group save NAME SESSION...` snapshots selected configurations, including completed sessions. `--all` saves
only sessions confirmed running or retrying through live status queries. Existing groups require `--force` for
replacement.
`group list [--json]` and `group show NAME` inspect saved groups; `group remove NAME` deletes a group without closing
its sessions. Group names follow session-name validation.

Groups contain a schema version, name, save timestamp, and saved sessions. Each entry contains its SSH host, fixed
mappings, SOCKS port arrays and their direction, and optional session name, jump host, retry limit, and local bind.
Process IDs, session IDs, retry counters, logs, and health observations are excluded. Reopening uses the current SSH
configuration and creates fresh session IDs and retry budgets.

Store groups under the private state directory in `groups/NAME.json`. Use owner-only files, reject symlinks and unsafe
ownership or permissions, and publish updates by atomic rename. Limit group files to 64 KiB and each saved session
configuration to 32 KiB, leaving room for lifecycle metadata and protocol envelopes. Revalidate all fields on read.
Reject empty groups, duplicate session names, and duplicate local port numbers within a group across bind addresses.
Local SOCKS and fixed mappings share this local namespace. Reject duplicate reverse SOCKS ports for the same SSH host
string, while allowing the same port on different hosts or on opposite sides. Alias equivalence is not inferred.

`ford group open NAME` queries current sessions before launching anything. Matching running or retrying configurations
are reused. Names, host, jump host, retry limits, local bind, fixed mappings, and SOCKS ports and directions must match.
Known conflicting names, local ports, or reverse SOCKS ports on the same host, and matching unreachable/closing
sessions cause an error before new sessions are created. SSH still determines actual bind success.
New sessions launch independently; synchronous launch errors are reported with a nonzero aggregate exit code, and
successful launches remain running. SSH can fail after startup acknowledgment; report that through ordinary session
state and logs. This is not an atomic transaction or automatic orphan recovery.

`ford group close NAME` closes only current sessions whose configuration matches a saved entry, using the existing
supervisor control channel. Groups are reusable templates, so the same matching session can be represented in several
groups. Closing it affects that shared session. Removing or updating a group changes only its saved configuration.

Serialize operations on one group with a retained private lock file. Keep these locks separate from the session
registry lock, which is released before supervisor startup. Concurrent opens of the same group cannot duplicate
anonymous mappings; different groups can launch independently and ordinary SSH bind failures remain possible.

## 8. Future Releases

- **Stage: v0.1**
  - Scope: Spawn-based supervision, foreground/background modes, multiple ports, list, close, logs
  - Requirements: Implement truthful state, process ownership, concurrency, and cleanup together
- **Stage: v0.2**
  - Scope: On-demand HTTP target checks and explicit SSH jump hosts
  - Requirements: Keep health separate from liveness and retain final-target semantics
- **Stage: v0.3**
  - Scope: Saved mapping groups and bounded `--retry`
  - Requirements: Preserve ownership, cancel retries promptly, and invalidate checks across attempts
- **Stage: v0.4**
  - Scope: Local and reverse SOCKS forwarding, application updates, and static musl releases
  - Requirements: Distinguish listener sides and egress, keep checks truthful, and document remote bind policy
- **Stage: Future options**
  - Scope: Optional `--open` and periodic checks (remote target hosts and local bind options are implemented)
  - Requirements: Define exposure boundaries and health policies before implementation
- **Stage: Later**
  - Scope: Abnormal session recovery and history cleanup
  - Requirements: Never treat metadata cleanup as process shutdown
- **Stage: As needed**
  - Scope: ford-owned SSH connection sharing, native Windows support
  - Requirements: Validate lifecycle and platform behavior independently

If connection sharing is introduced, use ford-owned control sockets and never terminate
masters shared by the user's other terminals.

## 9. Project Structure and Validation

Start implementation with one Cargo binary crate. Split into `cli`, `mapping`, `ssh`, `supervisor`, `control`, and
`state` modules as needed. Do not build a multi-crate workspace or generic backend abstraction in advance. Commit the
application's `Cargo.lock`; select, pin, and validate the toolchain and dependency versions when initializing code.

Required checks are `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`, and `cargo test`. Validate at two
levels:

1. Local automated tests: mapping syntax, dangerous host inputs, and SSH argument boundaries. Use a controlled SSH
   substitute to verify background startup acknowledgments, live list results, close by name/ID, idempotent and
   concurrent closure, timeout escalation, error exits, stale sockets, abnormal supervisor termination, log limits, and
   atomic metadata updates.
2. Isolated SSH integration tests: a temporary sshd and test service with test keys and an independent known_hosts file.
   Verify real byte round trips for single/multiple ports, an unavailable target, port conflicts, authentication
   failures, and forwarding permission restrictions. Check process reaping, port release, and ordinary jump-child
   cleanup after foreground interruption and background close. Do not bypass configuration by disabling host key
   verification.
   For SOCKS, verify hostname requests and binary HTTP payloads, coexistence with fixed mappings, reverse listener
   bind failures, forwarding denial, reconnection, saved-group restoration, and release of both listener types.

Default tests must not require personal host aliases or public network access. Report Linux and macOS validation
separately. Static inspection or a test on one platform does not establish cross-platform success.
Use `scripts/test-ssh.py --ssh /path/to/ssh` for compatibility checks with a specific client. The isolated suite also
requests SSH backgrounding in one alias and verifies ford keeps the child supervised and releases the port on close.

## 10. Performance Validation

Do not state timings, memory use, binary sizes, or throughput figures before measuring them. For the initial
implementation, record the platform, Rust/OpenSSH versions, build configuration, and test conditions. At minimum,
compare:

- Repeated cold/warm startup times for `ford --help` and release binary size.
- Time to background creation acknowledgment, first successful HTTP request, list completion, and close completion
  separately. Acceptance by a management process is not web service readiness.
- Throughput and request latency for direct `ssh` versus ford with identical options, including actual HTTP and
  WebSocket behavior.
- The full process tree, total RSS, idle CPU, and thread count during steady-state forwarding. Measure 1, 10, and 50
  sessions, including Rust supervisors and SSH/jump processes. Confirm no management process remains after the last
  session closes.

Establish a default release baseline before measuring the size and startup effects of LTO, stripping, or optimization
levels. Do not sacrifice authentication, trust verification, truthful state, or cleanup to improve performance figures.

## 11. Agreed Scope

Rust with system SSH and a retained spawn-based supervisor is agreed. List/close belong in the first release and must
not be removed to reduce initial scope or overhead.

The implementation supports Linux and macOS. Each session has one supervisor and defaults to background operation.
Authentication is noninteractive in both modes. Fixed mappings target `127.0.0.1` on the SSH host. Local listeners
default to loopback and accept an explicit IPv4 bind. Each SOCKS request selects its destination. Reverse SOCKS
listeners request loopback, subject to the documented remote sshd policy. The running state means only that the SSH
process is alive. An on-demand check records HTTP reachability separately.

## 12. Application Updates

`ford update` installs the latest stable GitHub release in place. `ford update --check` reports availability without
replacing the executable or requiring a writable installation directory. Both return 0 on a successful check;
absence of a newer version is a successful no-op. Compare version components numerically, ignore build metadata,
allow a prerelease to advance to the same stable version, and never downgrade a newer build.

Embed `scripts/install.sh` in the executable. Run that bundled script through `Command` argument arrays with `sh`;
never download and execute a script, interpolate shell commands, or use `sh -c`. Reuse the installer's HTTPS-only
download policy, platform selection, checksum manifest, SHA256 checks, executable version check, and atomic rename.
The resolver mode downloads only the manifest; the install step pins its tag and validates the matching manifest
again. No new Rust dependency is needed: standard-library processes and files orchestrate the existing system tools.

Resolve symlinks to the actual executable and require the installed filename `ford`. Stage a private temporary
directory beside that executable for updates, or in the system temporary directory for check-only mode. Hold a retained
private `.ford-update.lock` file lock in the installation directory through version lookup and replacement. Concurrent
update attempts wait at most two seconds for the lock. Temporary files are removed on normal success and error paths.

The installer update mode changes only the binary. Do not modify PATH, shell startup files, session state, or groups;
running supervisors and SSH children continue using their existing processes. Never elevate privileges automatically.
Report unwritable installation directories explicitly. Checksum, download, extraction, and binary validation failures
occur before replacement and preserve the installed file. If the installer exits unsuccessfully, retain its diagnostics
and direct the user to confirm the installed version rather than claiming a replacement could not have happened.

## 13. Linux Release Compatibility

Publish GNU and musl archives for both Linux architectures. Build musl with the pinned Rust toolchain's bundled linker
and an explicit static C runtime. Packaging permits a musl target on a GNU host only for the same architecture.
Before archiving, inspect the ELF program and dynamic headers with `readelf`; reject an interpreter or shared-library
dependency. Execute the binary's version/help checks and run native musl lifecycle and isolated SSH tests in release CI.

The installer and embedded self-updater prefer musl on Linux whenever its archive appears in the checksum manifest.
Fall back to GNU only if that release has no matching musl entry, with an explicit glibc compatibility notice.
Malformed checksums, failed musl downloads, and validation errors must never silently select GNU. `--libc musl` and
`--libc gnu` require a specific variant; reject these overrides on macOS. macOS selection is unchanged.

Static musl releases avoid dependence on the host glibc. Linux kernel compatibility and the system OpenSSH client
remain runtime requirements. Do not claim arbitrary old Linux versions are supported merely because linking is static.

## 14. macOS Menu Bar App

`macos/` contains a SwiftUI menu bar app (`FordBar`, packaged as `ford.app`) for saving and toggling forwarding
rules. It is a front end to the CLI, not a second implementation: every action runs the `ford` executable through
`Process` argument arrays (`open`, `list --all --json`, `close ID`, `logs ID`), never through a shell. Supervisors,
SSH processes, state files, and control sockets are unchanged, so sessions opened in the app appear in `ford list`
in a terminal and vice versa. The terminal CLI remains a complete, independent interface.

- **Rules:** A rule holds a session name, host, optional jump host, fixed mappings, local and reverse SOCKS ports,
  optional IPv4 bind, and optional retry limit. Rules are templates stored in
  `~/Library/Application Support/ford/rules.json` (schema 1, mode 0600, atomic rename). They are separate from
  `ford group` files and contain no credentials. A rules file that fails to load is never overwritten.
- **Session link:** Opening a rule runs `ford open HOST ... --name NAME`. The rule name, which must be unique among
  rules, identifies its session: an active session with that name, otherwise the newest completed one. If the
  running session's configuration differs from the saved rule, the app says so instead of restarting it.
  ford's active-name conflict check still decides whether a launch succeeds.
- **Groups and batch actions:** A rule may carry an optional group label (1 to 64 characters, no control characters,
  no surrounding spaces). Groups are app-only display and batch scopes; they are unrelated to `ford group` files and
  add an optional field to rules schema 1, so older rule files still load. The menu lists groups by name with
  ungrouped rules last, each with an active count and open-all/close-all buttons; the header has the same actions
  for every rule. Open All refreshes `ford list`, then runs `ford open` one rule at a time for rules without an
  active session. Running sessions are never restarted, even if their settings differ. Close All runs `ford close`
  for each active rule session. Failures do not stop the batch: each is shown beside its rule, with a summary such
  as "opened 2 of 3; failed: db". Successful opens remain running; a batch is not a transaction.
- **SSH host picker:** The host and jump host fields offer aliases read from `~/.ssh/config`, following `Include`
  (relative to `~/.ssh`, with globs and cycle protection). Wildcard, negated, and option-like patterns are skipped, and
  `Match` blocks are ignored. `HostName`, `User`, and `Port` are shown for orientation only; ssh resolves the alias.
  The file is read when the editor opens or on request, and is never modified. Typing any host remains possible.
- **SSH agent:** Apps launched from Finder inherit launchd's environment, not the login shell's, so an
  `SSH_AUTH_SOCK` exported in `~/.zshrc` (Secretive's documented setup) does not reach ssh. Each rule may store an
  agent socket: the default (the app's own `SSH_AUTH_SOCK`), a known Secretive or 1Password socket, or a custom
  absolute path. Hosts often need different agents, so the choice belongs to the rule, not the app. A stored socket
  is passed to that rule's ford commands as `SSH_AUTH_SOCK`, so the supervisor and ssh inherit it; `IdentityAgent` in
  the SSH configuration still takes precedence. Opening is refused with a visible error if the socket does not exist.
  Rules store only the socket path; keys and prompts stay with the agent. Running sessions keep their agent, and
  `ford list` does not report it, so changing it does not mark a running session as different. Version 0.5.1 kept
  one app-wide choice; it is copied to rules without an agent on first launch and then removed.
- **Blocked container reads:** macOS protects other apps' containers, and ssh started by the app is attributed to the
  app rather than to a terminal (observed in TCC logs on macOS 27). Before `ford open`, the app runs `ssh -G` for the
  host and jump host with the rule's environment and collects each `IdentityFile` and `CertificateFile` that lies in
  `~/Library/Containers` or `~/Library/Group Containers`. For an ad hoc signed build, macOS 27 did not ask the user
  ("does not allow prompting") and records a refusal instead, and a recorded refusal kept blocking the app after Full
  Disk Access was switched on, through several relaunches, until `tccutil reset All` for the app and a new grant
  (observed on a user's Mac). So the app first checks whether it has Full Disk Access, by opening, not reading, the
  system TCC database, which only such processes may open. Without it, the app does not open the files and asks for
  Full Disk Access; Try Again checks again, and after a failed retry the request offers Reopen ford. With it, the app
  opens each file: if one is still refused, the request explains the recorded refusal and offers Reset Permissions,
  which runs `/usr/bin/tccutil reset All <bundle id>` and then asks the user to add ford to Full Disk Access again and
  reopen it; nothing is opened in between. If Full Disk Access cannot be determined, the app opens the files as before.
  Reopen ford records the rule, starts a new instance, and quits; the new instance opens that rule once. Supervisors
  keep their sessions across the relaunch. The menu updates or clears the request quietly once access works. Through
  0.5.4 releases were signed ad hoc, so macOS tied a grant to one build and dropped it on update. Since 0.5.5 they
  share a self-signed certificate, which gives every version the same designated requirement. The rule editor also
  offers the alternative that needs no permission, a copyable `cp` command for moving the public key into `~/.ssh`; the
  user then edits `IdentityFile`, since the app never edits the SSH configuration. Files the check cannot see, for
  example from `Match exec`, still fail in ssh, and logs keep the hint beside ssh's unchanged diagnostic.
- **Validation:** The editor mirrors ford's host, jump, name, port, target host, and bind rules for early feedback;
  ford validates again on open. ford's stderr is shown verbatim on failure.
- **State display:** The app polls `ford list --all --json` every 5 seconds and on demand. It shows ford's lifecycle
  states, describing `running` as "SSH process alive; forwarding unverified". It never reports a service as ready.
  A failed or timed-out `list` is shown as an error rather than as closed sessions.
- **Lifecycle:** The app holds no session processes. Quitting it leaves sessions running; closing a session uses
  `ford close`, which confirms SSH exit and reaping. A timed-out CLI call terminates only that `ford` CLI process and
  reports the outcome as unknown. Deleting a rule does not close its session.
- **Executable lookup:** The bundled `Contents/MacOS/ford`, then `FORD_BIN` (absolute path), then `~/.local/bin`,
  `~/.cargo/bin`, `/opt/homebrew/bin`, and `/usr/local/bin`. Apps launched from Finder do not inherit the login
  shell's environment: ford then finds `ssh` through the default `PATH` (normally `/usr/bin/ssh`), and a shell-only
  `XDG_RUNTIME_DIR` or `XDG_STATE_HOME` makes the app and terminal use different state directories.
- **Exposure:** Binds default to `127.0.0.1`; any other address must be typed explicitly, and the editor notes that
  `0.0.0.0` exposes listeners to the network.
- **Updates:** The app reads `releases/latest/download/SHA256SUMS`, the same manifest as the CLI installer, so no
  GitHub API call or token is used. It checks 30 seconds after launch and then daily; failures of these automatic
  checks stay silent, while a check from the menu reports them. The manifest must list exactly one
  `ford-vX.Y.Z-macos-arm64.dmg`, and only a strictly newer version is offered, never a downgrade. Installing downloads
  the image, verifies its SHA-256, mounts it read-only (`hdiutil`, no browse or auto-open), and copies `ford.app` with
  `ditto` beside the installed app. The copy must have the app's bundle identifier, the expected version in its
  Info.plist and from its bundled `ford --version`, and a valid code signature (`codesign --verify --deep --strict`).
  `renamex_np` with `RENAME_SWAP` then exchanges the two bundles atomically, so any earlier failure leaves the
  installed app unchanged. The previous bundle is deleted, the new app is opened as a new instance, and the old one
  quits. Running sessions are untouched: supervisors are separate processes, and the control protocol is versioned.
  The checksum comes from the same HTTPS origin as the image, so it detects corruption and mismatched files, not a
  compromised release; an app the updater downloads itself is not quarantined, so Gatekeeper does not ask again.
  Updating is refused for App Translocation paths and for locations the user cannot write; the app then points to a
  manual download.

`scripts/build-macos-app.sh` builds the release CLI and app for the host architecture and writes `Info.plist` with
`LSUIElement` (no Dock icon). The app icon is an Icon Composer document, `macos/AppIcon.icon`: a brand-blue gradient
fill, a translucent water layer, and a glass "crossing" layer (a local port on the near bank and an arc that lands as
an arrow on the far bank, for ford/forward). `actool` compiles it into `Assets.car` for the layered Liquid Glass icon
and `AppIcon.icns` as the flat fallback; the release packager requires both. It signs ad hoc by default, or with the
certificate in `FORD_CODESIGN_IDENTITY` and the hardened runtime. Releases use one self-signed certificate. They
publish `ford-vX.Y.Z-macos-arm64.dmg` alongside the CLI archives; see
[releasing.md](releasing.md#macos-app-disk-image). The image is notarized only when signing secrets are configured;
otherwise the release notes say so. Universal (Intel) app builds are not provided. The bundled ford is private to the
app and is not put on PATH. It must not run `ford update` in place, because that would modify the signed bundle; the
app updates by replacing the whole bundle from a newer image. Requires macOS 26 or later.

The interface uses the macOS 26 Liquid Glass design: glass is applied to controls (buttons, the header symbol, toolbars,
and the system sidebar), while rule rows are quiet fill cards so glass is never stacked on the menu's own glass panel.
Rows share fixed column metrics (status dot, text inset, trailing control width) so titles, port chips, status text,
and switches align across rules and other sessions. A non-loopback bind is highlighted as an exposure warning.

## References

1. [Rust Child](https://doc.rust-lang.org/std/process/struct.Child.html): spawned child process management, exit, and
   reaping responsibilities.
2. [OpenSSH ssh(1)](https://man.openbsd.org/ssh): `-N`, `-T`, `-L`, and multiple port forwards.
3. [OpenSSH ssh_config(5)](https://man.openbsd.org/ssh_config): BatchMode, configuration precedence, keepalives,
   forwarding failures, and connection sharing.
4. [Rust UnixStream](https://doc.rust-lang.org/std/os/unix/net/struct.UnixStream.html): the local Unix socket control
   channel.
5. [OpenSSH sshd_config(5)](https://man.openbsd.org/sshd_config): remote forwarding permission and GatewayPorts policy.
