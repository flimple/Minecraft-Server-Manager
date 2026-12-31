#!/bin/bash
cd "$(dirname "$0")/../.." || exit 1
setup_path=$PWD

as_root() {
    if (( EUID == 0 )); then "$@"; else sudo "$@"; fi
}

packages=()
for tool in curl jq tmux figlet unzip zip; do
    command -v "$tool" >/dev/null 2>&1 || packages+=("$tool")
done
need_java=0
command -v java >/dev/null 2>&1 || need_java=1

if (( ${#packages[@]} || need_java )); then
    if ! command -v apt-get >/dev/null 2>&1; then
        echo "Install these with your package manager, then run the setup again: ${packages[*]}$( (( need_java )) && echo ' java')"
        exit 1
    fi
    as_root apt-get update || exit 1
    if (( need_java )); then
        java_package=$(apt-cache search --names-only '^openjdk-[0-9]+-jre-headless$' | cut -d' ' -f1 | sort -V | tail -n 1)
        [ -n "$java_package" ] && packages+=("$java_package")
    fi
    echo "Installing: ${packages[*]}"
    as_root apt-get install -y "${packages[@]}" || { echo "The dependencies could not be installed."; exit 1; }
fi

echo "The current directory is: $setup_path"
read -r -p "Folder for servers and backups [default: env] [cancel to cancel] : " target || exit 1
target="${target:-env}"
if [ "$target" = "cancel" ]; then
    echo "Cancelled the setup."
    exit 0
fi
target=$(realpath -m -- "${target/#\~/$HOME}")

if [ -n "$(ls -A "$target" 2>/dev/null)" ]; then
    read -r -p "$target is not empty. Existing files are kept, missing folders are added. Continue? (y/n) [default: n] : " choice
    if [[ ! "${choice,,}" =~ ^y(es)?$ ]]; then
        echo "Cancelled the setup."
        exit 1
    fi
fi

mkdir -p "$target"/{backups,temp} src/data || exit 1
for type in $(jq -r 'keys[]' src/lib/server/servers_config.json); do
    mkdir -p "$target/servers/$type" || exit 1
done
jq -n --arg root "$target" '{version: "0.1.0", setup: true, servers_root: $root}' > src/data/config.json || exit 1

echo "The setup is complete. Start the app with: ./src/serv.sh"
read -r -p "Open it now? (y/n) [default: n] : " choice
[[ "${choice,,}" =~ ^y(es)?$ ]] && exec bash src/serv.sh
exit 0
