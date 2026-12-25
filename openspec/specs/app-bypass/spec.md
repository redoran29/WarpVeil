# app-bypass Specification

## Purpose

Выбранные владельцем приложения ходят в сеть напрямую, а всё остальное остаётся в туннеле VPN.

## Requirements

### Requirement: Apps on the list go direct
The tunnel SHALL route every TCP and UDP connection opened by an executable inside a listed app's bundle to the direct
outbound, and SHALL leave the routing of every other process unchanged.

#### Scenario: Torrent client on the list
- **WHEN** Transmission is on the list, bypass is on and the tunnel is up
- **THEN** its connections to peers, TCP and UDP, leave through `direct`
- **THEN** another app's connections still leave through the VPN server

#### Scenario: Bypass turned off
- **WHEN** the bypass toggle is off
- **THEN** listed apps go through the VPN like everything else

### Requirement: The app list is edited on the Routing page
The Routing page SHALL let the user add apps with a file picker and remove them, and a change to the list MUST reach a
running tunnel by a reconnect.

#### Scenario: App missing
- **WHEN** a listed app is no longer at its path
- **THEN** its row says it is not found and connecting still works
