# Remote host rows

Each `*.json` here is one server that makes this Mac reachable from another machine. `Sources/Core/Know/MMRemote.m` reads them, `../remote-schema.json` describes the fields, and build.sh ships every row. Insomnia shows which are available and attached, and suggests Server Mode while one is available; a host never keeps the Mac awake by itself. Only facts a Senses sample already holds are used: process names, parents and children, the args and TCP sockets of our own processes, and launchd's override file, read again only when it changes.

| Row | Available when | Attached session | Confidence |
|---|---|---|---|
| `rex` | `rex server run` has an ESTABLISHED TCP connection to port 443, its relay | each `login` child of the server (Rex's `rex-login`) | verified on this Mac |
| `remote-login` | launchd's override has `com.openssh.sshd` enabled (it ships disabled) | each `sshd-session` or `sshd` whose parent is launchd | documented |
| `screen-sharing` | launchd has `com.apple.screensharing` enabled, or ARDAgent listens (Remote Management) | `screensharingd` runs | verified on this Mac |
| `tailscale-ssh` | only while a session is open: tailscaled runs as root, so `--ssh` cannot be read | `login` or `tailscaled be-child` children of tailscaled | documented |
| `vscode-tunnel` | `code tunnel` or `code-tunnel tunnel` connected over 443 | not counted: its server outlives the client | documented |
| `cursor-tunnel` | `cursor-tunnel tunnel` connected over 443 | not counted | inferred |
| `jump-desktop` | Jump Desktop Connect runs | not counted | documented |
| `parsec` | parsecd from Parsec.app runs; Apple's own parsecd is told apart by its path | not counted | documented |
| `rustdesk` | `RustDesk --server` runs | each `RustDesk --cm` | documented |
| `anydesk` | AnyDesk runs | not counted | documented |
| `teamviewer` | TeamViewer_Service runs | not counted | documented |
| `chrome-remote-desktop` | remoting_me2me_host runs | not counted | documented |
