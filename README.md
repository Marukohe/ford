# ford

## Why ford?

One CLI for remote ports, jump hosts, and outbound proxies. Short commands, with session management built in.

![SSH commands for four use cases compared with their shorter ford equivalents](assets/why-ford.svg)

The SSH examples spell out forwarding, noninteractive authentication, and keepalive settings that ford supplies
by default. ford also gives you named background sessions, logs, bounded retries, and saved groups.

Only SSH needs to be reachable. Keep your app's port private; no ford installation is needed on the SSH server.

**New: ford for Mac.** A native menu bar app for macOS 26+ that saves forwarding rules and turns tunnels on and off
with one click. It uses the same engine as the CLI. [Get the Mac app](#macos-menu-bar-app).

## Highlights

- **Port forwarding:** map one or several remote TCP ports to local ports of your choice.
- **Jump hosts:** reach internal machines through a bastion with `--jump` / `-J`.
- **SOCKS in both directions:** send selected requests through another machine, even when it must connect back to you.
- **Managed sessions:** named background tunnels, foreground mode, logs, JSON output, and explicit shutdown.
- **Saved groups:** save a set of mappings and restore them with one command.
- **Bounded reconnection:** opt into retries with increasing delays; cancel them with `close` or Ctrl+C.
- **Fits your SSH setup:** reuse aliases, keys, agents, and known hosts. One Rust executable, using system OpenSSH.
- **Self-updates:** install the latest stable release with `ford update`, with checksum verification.
- **Mac menu bar app:** save rules, pick hosts from `~/.ssh/config`, group rules, and open or close them in one click.

## Install

Two ways to get ford; both can be installed side by side and see the same sessions:

- **Command line** (Linux and macOS, x86_64 and ARM64): the installer below.
- **Mac app** (macOS 26+, Apple silicon): download `ford-vX.Y.Z-macos-arm64.dmg` from the
  [latest release](https://github.com/Marukohe/ford/releases/latest); see [macOS menu bar app](#macos-menu-bar-app).

Requires OpenSSH 7.6 or newer and an SSH server that allows TCP forwarding.

```bash
curl -fsSL https://raw.githubusercontent.com/Marukohe/ford/main/scripts/install.sh | sh
```

Installs the latest release to `~/.local/bin`, verifies its checksum, and configures PATH for Bash or zsh.
Open a new terminal or run the activation command printed by the installer. Run the same command to upgrade.
On Linux it automatically selects a static musl binary, avoiding a dependency on your system's glibc version.
GNU binaries remain available for manual download or with `sh scripts/install.sh --libc gnu`.

[Manual downloads](https://github.com/Marukohe/ford/releases) are also available. To build the current source with Rust:

```bash
git clone https://github.com/Marukohe/ford.git
cd ford
cargo install --path . --locked
```

First confirm that `ssh user@server` works with a key or agent and a trusted host key.
ford does not prompt for passwords.

## Update

```bash
ford update --check   # Check for a newer stable release
ford update           # Download, verify, and replace the current executable
```

Updates preserve your installation directory, PATH settings, and running sessions. The directory must be writable;
ford does not request administrator access. Requires `curl`, `tar`, and `sha256sum` or `shasum`.
Download and verification failures leave the existing binary in place. Current or newer versions are not reinstalled.

## Forward ports

Use `LOCAL:REMOTE`, or a single number for the same port on both machines. Add a host in the middle,
`LOCAL:HOST:REMOTE`, to reach another machine that the SSH host can connect to:

```bash
ford devbox 3000                              # localhost:3000 -> devbox:3000
ford devbox 8080:3000 --name web               # localhost:8080 -> devbox:3000
ford devbox 3000 5173 8080:8000 --name dev      # Several ports, one session
ford internal 8080:3000 --jump bastion         # SSH through bastion into internal
ford devbox 8080:3000 --bind 0.0.0.0 --name lan-web  # Listen on all local IPv4 interfaces
ford personal 15900:192.168.50.20:5900 --name vnc   # localhost:15900 -> 192.168.50.20:5900 via personal
```

Fixed mappings connect to `127.0.0.1` on the remote machine unless they name a target host. The SSH host resolves
and connects to that host, as with `ssh -L`; the hop from the SSH host to the target is not encrypted by SSH.
Local listeners default to `127.0.0.1`.
Use `--bind 0.0.0.0` to listen on all local IPv4 interfaces, or pass a specific local IPv4 address. Other devices
connect using your machine's IP and the local port, subject to your firewall. This option applies to all fixed
mappings and local SOCKS listeners in the session. Saved groups retain the bind address.
Use SSH configuration for login ports and identities; jump hosts also accept `user@host:port`.

## Proxy outbound requests

Choose the direction that matches your SSH access:

```bash
# Run on server: requests exit through server1
ford server1 --socks 1080 --name outbound --retry

# Alternatively, run on server1: expose a proxy on server, with egress through server1
ford server --reverse-socks 1080 --name outbound --retry
```

In either case, run selected requests **on server**:

```bash
curl --proxy socks5h://127.0.0.1:1080 https://example.com
```

`socks5h` also resolves destination hostnames on the exit machine. Only applications using the proxy are affected.
Manage the session on the machine where you launched ford. Both modes support jump hosts, groups, and retries;
repeat the options for more ports or combine them with fixed mappings.

Reverse SOCKS requires OpenSSH 7.6 or newer on the machine running ford, and remote TCP forwarding permission.
The SSH server must use
`GatewayPorts no` or `clientspecified`; `yes` overrides loopback binding. ford cannot verify that remote policy.
See [OpenSSH's GatewayPorts documentation](https://man.openbsd.org/sshd_config#GatewayPorts).

## Save mapping groups

```bash
ford group save work web dev       # Save existing sessions, including their jump and retry settings
ford group close work
ford group open work               # Restore the group; skip matching active sessions
ford group list
ford group show work
ford group remove work             # Remove the saved group; leave sessions running
```

Use `group save work --all --force` to replace a group with all running or retrying sessions. Groups retain fixed and
SOCKS mappings, survive restarts, and leave unrelated sessions alone. Resolve name or port conflicts before reopening.

## Reconnect automatically

```bash
ford devbox 8080:3000 --name web --retry       # Up to ten SSH restarts
ford devbox 8080:3000 --name web --retry=20    # Choose a lifetime limit from 0 to 100
```

Retries are off by default. `--retry` makes three quick attempts after **1s, 2s, and 5s**, then waits **15s, 30s, 1m,
2m, 5m, 5m, and 5m** for the remaining attempts. This allows about 19 minutes of waiting, plus SSH connection time.
`--retry=N` uses the same schedule, capped at five minutes between attempts. `ford list` shows `retrying`;
`ford list --json` includes the next attempt's `retry_at` timestamp. The budget does not reset after recovery;
errors remain in logs, and exhaustion ends the session.
`close` or foreground Ctrl+C cancels even a long wait immediately. Existing TCP/WebSocket connections must reopen.
Existing sessions need to be closed and recreated to use the new timing. Saved groups retain their retry count;
resave a group to change its limit.
Logs identify the supervisor version, SSH executable, and arguments for every attempt, including retries.

## Manage and check sessions

```bash
ford list                         # Current sessions; add --all for history or --json for scripts
ford logs web                     # Recent SSH diagnostics
ford check web --http / --expect-status 200
ford close web                    # Also accepts a session ID or unique ID prefix
ford close --all
ford devbox 3000 --foreground      # Stream logs; Ctrl+C closes the session
```

`running` means SSH is alive, not that your app is ready. `ford check` updates `TARGET` for fixed HTTP mappings;
use `--port LOCAL` when there are several. Any HTTP response counts as reachable unless an exact status is required.
Checks need `curl` and `lsof`; SOCKS ports remain `unverified` and should be tested with a proxy-aware client.

If a tunnel fails, use `list --all` and `logs` to inspect it. `unreachable` means ford cannot contact its supervisor;
closure cannot be confirmed. Reconnection requires a live supervisor and does not resume sessions after a reboot.

## macOS menu bar app

ford for Mac puts your tunnels in the menu bar. Save a rule once, then switch it on and off with a toggle.

- Pick SSH hosts and jump hosts from `~/.ssh/config`, or type any host.
- Group rules (for example *Work* and *Home Lab*), then open or close a whole group, or every rule, in one click.
- Live state for each rule, port chips, SSH logs, and errors shown next to the rule that failed.
- Sessions opened in the app appear in `ford list` in a terminal and vice versa; quitting the app leaves them running.
- Update in place: the app checks for a new release once a day, and on demand with the download button in the menu.

**Install:** download `ford-vX.Y.Z-macos-arm64.dmg` from the
[latest release](https://github.com/Marukohe/ford/releases/latest), open it, and drag **ford** into Applications.
Requires macOS 26 or later on Apple silicon. Check the image against `SHA256SUMS` from the same release:

```bash
shasum -a 256 --check --ignore-missing SHA256SUMS
```

If the release notes say the app is not notarized, macOS blocks the first launch. Allow it once in
**System Settings > Privacy & Security > Open Anyway**, or run `xattr -dr com.apple.quarantine /Applications/ford.app`.

**SSH agents such as Secretive or 1Password:** apps opened from Finder do not read `~/.zshrc`, so an
`SSH_AUTH_SOCK` exported there does not reach the app. Choose the agent for each rule under **SSH agent** in the rule
editor: Default, a detected Secretive or 1Password agent, or a custom socket. Alternatively, set `IdentityAgent` in
`~/.ssh/config`, which every SSH client honors.

If `IdentityFile` points into another app's container, as with a Secretive public key, macOS stops ssh started by
the app from reading it, even though Terminal can. ford checks before opening such a rule and shows **Allow ford
to read ... data**: **Allow Access…** opens Full Disk Access and shows ford in Finder so you can add it, and **Try
Again** opens the rule once access works. If Full Disk Access is not in effect yet, the request offers **Reopen
ford**. If macOS still refuses after access is on, it is keeping a refusal recorded earlier: **Reset Permissions**
clears ford's privacy settings (`tccutil reset All dev.ford.menubar`); then add ford to Full Disk Access again and
reopen it. macOS does not show its own dialog for this to an app without a registered developer signature.
Releases from 0.5.5 on share one signing certificate so that macOS can keep the permission across updates; when
updating from 0.5.4 or earlier, remove ford from the list with − and add it once more. To avoid the permission,
copy the `.pub` file into `~/.ssh` and point `IdentityFile` at the copy; the rule editor can copy the command.

The app includes its own copy of the `ford` CLI for its own use; it does not add `ford` to your PATH. Install the
command line separately with the installer above.

**Update:** when a newer release exists, the menu offers **Update and Restart**. The app downloads the new disk image,
checks it against the release's `SHA256SUMS`, verifies the new app, replaces itself, and restarts; running sessions
keep running. Like the CLI installer, it trusts the GitHub download over HTTPS and the checksum, not a publisher
signature, and macOS does not ask to allow the updated app again. The app must be in a folder you can write to, such
as Applications; otherwise download the DMG by hand. `ford update` updates only the command-line installation.

**Build from source** with Xcode 26 or later:

```bash
sh scripts/build-macos-app.sh            # writes target/macos/ford.app, signed ad hoc
open target/macos/ford.app
```

See [design section 14](docs/design.md#14-macos-menu-bar-app) for how the app works and its limitations.

[Changelog](CHANGELOG.md) · [Releases](https://github.com/Marukohe/ford/releases) ·
[Full behavior](docs/design.md) · [Release maintenance](docs/releasing.md)
