# Minecraft Server Manager (Global)

## About

Minecraft server management has been a real challenge to set up manually for me. So I decided to make this project to manage all possible servers and scenarios I would need.

### Planned Features

I plan to include multi server management, multi server hosting, server version updating along with its resource packs and mods (or migrating in another word), status checker for all servers, the ability to add apis for starting and stopping the servers, the ability to include vpns or domains for the hosting and secure access/ relay access.

### Current State

- Create Fabric, Forge and vanilla servers. The server files are downloaded for you.
- Start, stop, restart and watch several servers, each in its own `tmux` session.
- Edit `server.properties` and the memory of a server.
- Back up and restore servers, even while they run.
- Search, install, enable and disable mods from Modrinth, for Fabric and Forge servers.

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

Then follow the prompted instructions. The setup installs what is missing: `curl`, `jq`, `tmux`, `figlet` and Java. Recent Minecraft versions need a recent Java (26.x needs Java 25).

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

### Backups

Backups are kept in the `backups` folder, next to `servers`. Restoring one first backs up the current files. Backups of a deleted server can still be restored. Old backups are not removed automatically.

## Tests

They work offline and need `tmux` and `jq`. Run from the root of the repo:

```bash
for t in tests/*_test.sh; do bash "$t" & done; wait
```
