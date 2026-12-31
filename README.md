# Minecraft Server Manager (Global)

## About

Minecraft server management has been a real challenge to set up manually for me. So I decided to make this project to manage all possible servers and scenarios I would need.

### Planned Features

I plan to include multi server management, multi server hosting, server version updating along with its resource packs and mods (or migrating in another word), status checker for all servers, the ability to add apis for starting and stopping the servers, the ability to include vpns or domains for the hosting and secure access/ relay access.

### Current State

- Create vanilla, Fabric, Quilt, Forge, NeoForge, Paper and Spigot servers. The server files are downloaded for you, and Spigot is built on your machine.
- Start, stop, restart and watch several servers, each in its own `tmux` session.
- Edit `server.properties` and the memory of a server.
- Back up and restore servers, even while they run.
- Search, install, enable and disable mods and plugins from Modrinth.
- Give a server a public address with [playit.gg](https://playit.gg).
- Set the text and icon in the server list, and a server resource pack.
- Install Modrinth modpacks, and make a pack with the mods your players need.
- See in plain words why a server crashed.
- Let other people control chosen servers through an SSH dashboard, over Tailscale only.
- Block floods and common attacks that come from the internet.

### Work Plan

Currently the script shall only feature multi server management and a single server to be hosted while switching between which one is hosted. After that I will work towards expanding the mod management and adding auto modpack creation and installation. Then I will focus on the multi server hosting if possible, that solely depends on the support this project receives once it goes public.

## Languages

Shell (Bash)

## Installation

Requires Ubuntu 22.04 or newer.

```bash
sudo apt update && sudo apt install git jq
git clone "https://github.com/flimple/Minecraft-Server-Manager"
cd Minecraft-Server-Manager
./setup.sh
```

Then follow the prompted instructions. The setup installs what is missing: `curl`, `jq`, `tmux`, `figlet`, `unzip`, `zip` and Java. Recent Minecraft versions need a recent Java (26.x needs Java 25).

## Usage

```bash
./src/serv.sh
```

Move with the arrow keys or W/S, select with Enter or a number, and go back with Esc or Q.

In a server console, press `Ctrl+B` then `D` to leave it running and return to the menu. Servers also keep running when you close the app.

Animations and descriptions can be turned off in Options. Set `NO_COLOR=1` to turn off colors.

### Without the menu

```bash
./src/serv.sh list
./src/serv.sh start survival
./src/serv.sh stop survival
./src/serv.sh backup survival
./src/serv.sh stop-all
```

Use `type/name`, for example `fabric/survival`, when two servers share a name.

### Mods

Pick Mods in the main menu or in a server. `/` searches, Enter installs, and Tab shows the installed mods, where Enter turns a mod on or off. Restart the server to apply changes.

Required dependencies are installed too. If an older version of a mod is replaced, its file is kept in the `mods` folder as `.jar.disabled`.

Paper and Spigot servers have a Plugins page instead, which works the same way. Quilt servers can also use Fabric mods.

### Paper and Spigot

Pick Paper unless you need Spigot itself, because it runs the same plugins and is a normal download. Newest Minecraft versions can have only test builds of Paper, and the app says so.

Spigot may not be offered as a download. It is built with the official BuildTools when you create the server, which can take 10 minutes or more. It needs `git` and a JDK that fits the Minecraft version: `sudo apt install git default-jdk-headless`.

### Modpacks

Modrinth packs (`.mrpack`) for Fabric, Quilt, Forge and NeoForge are supported.

- **New server:** pick Create, then modpack. The Minecraft and loader versions come from the pack.
- **Existing server:** stop it, open it and pick Modpack, then Install. Only packs for the same Minecraft version are offered. The server is backed up first. Installing another version of the pack replaces its mods. The world, `server.properties`, whitelist and operators are kept, but config files can be replaced.
- **Player pack:** makes a `.mrpack` file in the server folder with the mods that players need. Send it to them, and they import it in the Modrinth App or Prism Launcher. Mods that only the server needs are left out. Mods that are not on Modrinth are copied into the file.

When the server turns a player away for missing or wrong mods, the Modpack row of the server says so. A game that closes the connection itself cannot be recognized.

### Text and icon

Open a server, pick Settings, then Appearance. Use `&` for colors, for example `&aGreen &lBold`. The icon can be a file or a link. A picture that is not a 64x64 PNG is resized if `imagemagick` is installed.

### Public address with playit

playit is off by default, because its relay adds some ping. Players who join over Tailscale or your own network are not affected, even while playit is on.

1. Open a server, pick Settings, then Playit.
2. Pick Turn on. The first time, open the link that is shown and approve it with your playit account.
3. Start or restart the server. Its address is shown in the `playit` row of the server.

By default a server uses the tunnel that leads to its port, or gets a new one. In Playit you can also:

- **Tunnel:** choose another tunnel for the server, or create, rename and delete tunnels. A chosen tunnel keeps its address when the port of the server changes. A running server that already has a playit address switches right away, without a restart.
- **Agent:** link more agents or playit accounts, and switch between them. All servers use the same agent. Removing an agent only forgets its key on this machine. Delete the agent itself at https://playit.gg/account/agents

Turning playit off takes effect at the next restart and closes the tunnel, without deleting it.

The keys of your agents are kept in `src/data/playit`. Do not share that folder.

### Accounts and the SSH dashboard

Accounts are for the people who help you run your servers. They are kept in `src/data/accounts.json`, with hashed passwords.

1. Pick Accounts in the main menu, then SSH dashboard, to turn it on. It needs `sudo`, Tailscale and `openssh-server`.
2. Open a server, pick Settings, then Access, to give a new or existing account permissions for that server.
3. They connect with `ssh mcsm@<tailscale ip>` and sign in with their username and password.

They only see their servers and the actions you allowed. The connection closes when they leave. An account is locked for 5 minutes after 5 wrong passwords. What they do is logged in `src/data/dashboard.log`. Failed sign-ins are listed under Accounts, Wrong attempts, where you can add an unknown name as an account.

The `admin` account can open the whole manager and a normal terminal as your user. Its first password is `admin`, which has to be changed before it can do anything. Your own SSH logins do not change.

`restart` lets someone restart a running or crashed server, without being able to start or stop it. Accounts with both `start` and `stop` can restart too.

Give `mods` only to people you trust with the whole machine, because a mod can run any code. `console` is the same as being an operator in the game, and includes stopping the server.

### Protection

Pick Protection in the main menu to turn it on. It needs `sudo` and installs a small firewall service, `mcsm-guard`, for the ports of your servers:

- Each IP can open about 30 connections a minute, and 10 at the same time. All of them together can open 50 a second.
- An IP is blocked for 1 hour after 5 broken packets or bad logins in a minute, and for 24 hours after a Log4Shell attempt.
- RCON ports are closed to the internet.

Tailscale and your own network are not limited. It works for players who join through playit too, which shows them as `127.x.x.x`. After an update of this app, pick Update there.

It cannot stop an attack that fills your whole internet connection. Only playit or your provider can. If that is a risk, use playit and do not share or forward your public IP.

### Resource pack

Open a server, pick Settings, then Resource pack, and enter a direct download link to the zip. The app downloads it once to check it and to fill in its SHA-1. Use Refresh when the file behind the link has changed.

### Backups

Backups are kept in the `backups` folder, next to `servers`. Restoring one first backs up the current files. Backups of a deleted server can still be restored. Old backups are not removed automatically.

## Tests

They work offline and need `tmux`, `jq`, `zip` and `unzip`. Run from the root of the repo:

```bash
for t in tests/*_test.sh; do bash "$t" & done; wait
```
