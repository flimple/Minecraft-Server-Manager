# Minecraft Server Manager (Global)

## About

Minecraft server management has been a real challenge to set up manually for me. So I decided to make this project to manage all possible servers and scenarios I would need.

### Planned Features

I plan to include multi server management, multi server hosting, server version updating along with its resource packs and mods (or migrating in another word), status checker for all servers, the ability to add apis for starting and stopping the servers, the ability to include vpns or domains for the hosting and secure access/ relay access.

### Current State

- Menu navigation and options work.
- Mods can be searched and installed from Modrinth, for Fabric and Forge servers.
- Creating, opening, deleting and stopping servers from the menu is not implemented yet.

### Work Plan

Currently the script shall only feature multi server management and a single server to be hosted while switching between which one is hosted. After that I will work towards expanding the mod management and adding auto modpack creation and installation. Then I will focus on the multi server hosting if possible, that solely depends on the support this project receives once it goes public.

## Languages

Shell (Bash)

## Installation

Requires Ubuntu 24.04 or newer (the menus need `jq` 1.7+).

```bash
sudo apt update && sudo apt install git jq
git clone "https://github.com/flimple/Minecraft-Server-Manager"
cd Minecraft-Server-Manager
./setup.sh
```

Then follow the prompted instructions. The setup installs the other dependencies (`figlet` and `curl`).

## Usage

Start the app from the `src` folder:

```bash
cd src
./serv.sh
```

Navigate by typing the name of a command, for example `servers`, not its number.

### Installing mods

1. Type `servers`, then `mods`.
2. Enter the folder of an existing server, its mod loader (`fabric` or `forge`) and its Minecraft version.
3. Search for a mod, enter its number and confirm.
4. Restart the server.

Required dependencies are installed too. If an older version of a mod is replaced, its file is kept in the `mods` folder as `.jar.disabled`.

## Tests

Run `bash tests/mods_test.sh` from the root of the repo. It works offline.
