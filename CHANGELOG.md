# Changelog

Each `## <version>` section is what `release.sh` publishes as that release's notes.

## 1.3.9

- **Apps can bypass the VPN.** Add an app on the Routing page, a torrent client for one, and everything it opens goes straight to the internet while the rest of the Mac stays in the tunnel. Your provider and the app's peers then see your home address.
- The first connect after this update asks for your password once, to install this version's helper.

## 1.3.8

- **Sites open faster.** The VPN server now finds each site's address near itself instead of using the one your home network found, which often pointed to a server in Europe while the VPN exits in the US. GitHub and Instagram reach their first byte in about 0.4 s instead of 0.7 s.
- The first connect after this update asks for your password once, to install this version's helper.

## 1.3.7

- **A newer xray engine (26.11.9).** It introduces itself to servers as a current Chrome, which Russia's filters do not slow down yet; the old one looked like Chrome 133, which they freeze for two minutes once a few connections open at once.
- The first connect after this update asks for your password once, to install this version's helper.

## 1.3.6

- **IPv6 servers show up.** A subscription that lists a server by its IPv6 address no longer loses it. Such a server connects only on a network that has IPv6.
- The first connect after this update asks for your password once, to install this version's helper.

## 1.3.5

- **Auto keeps your address.** It goes back to the server it was last on, and leaves one only when that stops answering, so sites stop signing you out. It no longer moves for a slower connection, and takes xhttp servers only when nothing else answers.
- The first connect after this update asks for your password once, to install this version's helper.

## 1.3.4

- **The window holds still.** The timer, the speed boxes and the location keep their place through a reconnect, and an update no longer slides the window's content under the title bar. That fix takes effect after this update: this one install can still slide it.
- **The sidebar's foot** shows the running version, when updates were last checked, and a button to check now.
- The first connect after this update asks for your password once, to install this version's helper.

## 1.3.3

- **xhttp servers open pages again.** Several at once no longer stall such a server for minutes. Heavy pages can still be slow on them; gRPC servers remain the faster choice.
- Settings a subscription sends for an xhttp server in its link are no longer dropped.
- The first connect after this update asks for your password once, to install this version's helper.

## 1.3.2

- **Connects after an update.** An app that had just updated itself could not install its helper and so could not connect; 1.3.2 fixes it. If 1.3.1 does not connect, install 1.3.2 from the banner.
- The first connect after this update asks for your password once, to install this version's helper.

## 1.3.1

- **Updates are seen.** When a new version is out, the connection panel — on every page — says so, with Install; a failed install says why there and can be tried again.
- **Server credentials stay off the disk.** The engines get their configs straight from the app instead of from files in the temporary folder.
- The first connect after this update asks for your password once, to install this version's helper.

## 1.3

- **Updates itself.** The app checks GitHub releases once a day and installs only a release signed with the project's key: Advanced → Updates, or "Update to …" in the menu-bar menu. This is the last version to install by hand.
- **Every server runs on xray.** Servers on Xray 26.7.11 and later refuse sing-box's REALITY client, so sing-box now only holds the tunnel. `vless://` and `vmess://` links, a panel's xray configs and a pasted xray JSON are taken; a pasted sing-box JSON is not.
- **Servers given by a hostname, and trojan, shadowsocks and socks servers, connect.** The name is resolved when you connect, and xray dials only the addresses the tunnel sends direct.
- **One password, once.** In 1.2 the passwordless helper took the program it ran as root from its caller, so any program running as you could run anything as root. Now root runs only its own copy of sing-box, on a config it has checked, and xray runs as you. The helper is no longer optional: the first connect of each version installs it with your password, and nothing after that asks — disconnecting included. Advanced shows it, with Remove.
- **A window.** Servers, Routing, Advanced and Logs in three columns, with the connection panel on the right; the menu-bar item keeps the status, connect/disconnect and Open WarpVeil.
- **Logs you can read.** Logs show what the app did — connects, restarts, the helper, errors — apart from the engines' traffic, which no longer pushes it out: Errors, Events (the default) or Everything, with the connection lines.
- **Server ping**: the real delay through each server, measured by the bundled engines, also while connected.
- **Routing**: bypass rules match again, domains are normalized as they are entered, a whole TLD is written `.ru`, and the tunnel's IPv6 follows your network's.
- **Reconnects** after sleep and when the network gains or loses IPv6; a routing change applies at once.
- Servers keep their identity across subscription refreshes, so the selected one stays selected.
- Requires macOS 15 or newer on Apple Silicon.
