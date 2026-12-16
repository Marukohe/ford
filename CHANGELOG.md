# Changelog

Notable changes in each version of ford.

## [Unreleased]

## [0.5.5]

### Changed

- Sign every Mac app release with the same self-signed certificate, so macOS can recognize updates as the same app and
  keep permissions such as Full Disk Access. Updating to this version changes the signature once: remove ford from
  Full Disk Access with −, add it again, and reopen ford. The app is still not notarized by Apple.

## [0.5.4]

### Added

- Forward to another host reachable from the SSH server with `LOCAL:HOST:REMOTE`, for example
  `ford personal 15900:192.168.50.20:5900`, as with `ssh -L`. The Mac app's rule editor accepts the same form.

### Fixed

- Fix ssh staying blocked from a Secretive key after Full Disk Access is switched on. When the Mac app first read
  the key without Full Disk Access, macOS recorded a refusal that kept applying after the grant. The app now checks
  for Full Disk Access before touching such files, so no refusal is recorded. If one was recorded earlier, the request
  offers Reset Permissions, which clears ford's privacy settings with `tccutil`, and Reopen ford, which reopens the app
  and retries the rule. Sessions keep running.

## [0.5.3]

### Changed

- Ask for access instead of failing when ssh needs a key inside another app's container, such as a Secretive public
  key named by `IdentityFile`. The Mac app checks before opening the rule and shows a request with Allow Access, which
  opens Full Disk Access, and Try Again.

## [0.5.2]

### Added

- Update the Mac app in place. It checks for a new release daily, or on demand from the menu, then downloads,
  verifies, and installs it and restarts. Running sessions keep running. Apps older than this version still need
  this one update downloaded by hand.

### Changed

- Choose the SSH agent per rule in the Mac app instead of once for the whole app, since hosts often use different
  agents. The app-wide choice from 0.5.1 is copied to existing rules that have none, and the Settings window is
  removed.

### Fixed

- Explain "Operation not permitted" when ssh started by the Mac app cannot read a key inside another app's container,
  such as a Secretive public key named by `IdentityFile`. The hint appears beside open errors and in the logs.

## [0.5.1]

### Added

- Give the Mac app its own icon: a Liquid Glass design of a port crossing the water, for ford and forward.

### Fixed

- The Mac app can now use SSH agents that your shell sets up, such as Secretive or 1Password. Apps opened from Finder
  do not read `~/.zshrc`, so sessions used macOS's default agent and could not reach those keys or show the Touch ID
  prompt. Choose the agent in Settings (⌘,); the app offers a detected agent once.

## [0.5.0]

### Added

- ford for Mac: a native menu bar app for macOS 26+ on Apple silicon. Save forwarding rules and switch tunnels on
  and off from the menu bar; sessions it opens also appear in `ford list` and can be closed from either place.
  Download `ford-v0.5.0-macos-arm64.dmg` from the release, or build it with `scripts/build-macos-app.sh`.
- Pick SSH hosts and jump hosts from `~/.ssh/config` in the app, or type any host.
- Group rules and open or close a whole group, or every rule, in one click. Running sessions are never restarted.
- Releases now include the Mac app disk image alongside the command-line archives; `SHA256SUMS` covers both.

## [0.4.5]

### Added

- Use `--bind 0.0.0.0` to listen on all local IPv4 interfaces, or pass a specific IPv4 address. This works for fixed
  forwards and local SOCKS. The default is `127.0.0.1`. Reconnects and saved groups preserve the address.

## [0.4.4]

### Changed

- Keep automatic reconnection alive through longer outages: `--retry` now allows ten restarts, with three quick
  attempts followed by increasing waits capped at five minutes. The default waits total about 19 minutes.
- Keep explicit `--retry=N` limits and saved group limits while applying the longer retry schedule to new sessions.

## [0.4.3]

### Fixed

- Omit `ForkAfterAuthentication` completely for SSH clients that do not advertise support, including during retries.
- Keep one resolved SSH executable path across reconnects and log the supervisor version and arguments for each attempt.
- Reject an unmapped HTTP check port before contacting the supervisor, keeping invalid-input errors consistent.

## [0.4.2]

### Fixed

- Start tunnels with OpenSSH clients older than 8.7 while still disabling configured SSH backgrounding on newer clients.
## [0.4.1]

### Added

- Update to the latest stable release in place with `ford update`, or check availability with `ford update --check`.
- Verify update checksums and binary versions before replacement, preserving custom paths and shell configuration.
- Proxy selected outbound requests through an SSH host with `--socks PORT`.
- Expose a SOCKS proxy on an SSH host with `--reverse-socks PORT`, using the machine running ford as the exit.
- Save and restore SOCKS ports and directions in groups, with separate local and remote port conflict checks.
- Manage proxy sessions with the existing list, close, logs, jump hosts, and bounded reconnection options.
- Publish static musl binaries for Linux x86_64 and ARM64 alongside the GNU and macOS archives.

### Fixed

- Prefer musl automatically in the Linux installer and self-updater, avoiding newer glibc requirements on older systems.
- Keep atomically replaced state snapshots readable during concurrent list requests without relaxing write protections.

### Upgrade Notes

- Rerun the install command to upgrade from older releases that do not have `ford update`.
- The installer falls back to GNU only when an older release has no musl archive. Use `--libc musl` to require musl,
  or `--libc gnu` to select GNU explicitly.
- System OpenSSH is still required. Static linking applies to ford itself.

## [0.3.0]

### Added

- Save named groups of session mappings and reopen them with one command, including jump hosts.
- List, inspect, update, close, and remove groups without replacing unrelated or unreachable sessions.
- Reconnect SSH sessions with opt-in `--retry[=N]`, bounded exponential backoff, and cancellable retry waits.
- Keep retry policies in saved groups and invalidate target checks when replacing an SSH attempt.

### Upgrade Notes

- Retry support is opt-in. Restart existing sessions with `--retry` or `--retry=N` to enable it.
- Restart sessions created by older versions before using `ford check` with the updated CLI.
- Reconnection restores new connections; existing TCP and WebSocket connections must reopen.

## [0.2.0]

### Added

- Check an HTTP path through a tunnel with `ford check` and show the latest result per mapping in `ford list`.
- Reach a target SSH server through an explicit jump host with `--jump` (`-J`), including a custom jump login port.

### Changed

- Show a progress bar while the installer downloads a release archive.

### Upgrade Notes

- HTTP target checks require `curl` and `lsof` on PATH.
- Restart sessions created by v0.1.0 before using `ford check`. Target checks are on demand.

## [0.1.0]

### Added

- Forward remote TCP services to local ports through system OpenSSH, including different local and remote ports.
- Share one SSH connection across multiple port mappings.
- Create named background sessions or run a supervisor in the foreground.
- Query live sessions with `ford list`, including structured JSON output and completed-session history.
- Close sessions by name, ID, unique ID prefix, or `--all`, with confirmed SSH cleanup and forced termination if needed.
- Inspect bounded, rotating SSH diagnostics with `ford logs`.
- Reuse SSH aliases, configured identities, agents, login ports, and jump hosts.
- Report unreachable supervisors without killing processes from stale PID records.
- Build native Linux and macOS release archives for x86_64 and ARM64, with SHA256 checksums.
- Install release binaries with platform detection, SHA256 verification, and automatic shell PATH setup.

### Requirements and Limits

- System OpenSSH with configured key or agent authentication and an established host key.
- Local listeners and remote target addresses are fixed to `127.0.0.1`.
- `running` reports SSH process liveness; target availability remains `unverified`.
- Automatic reconnection, orphan adoption, and native Windows support are not included.
