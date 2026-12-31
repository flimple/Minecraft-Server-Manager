#!/bin/bash

declare -r FABRIC_META="https://meta.fabricmc.net/v2/versions"
declare -r MOJANG_MANIFEST="https://piston-meta.mojang.com/mc/game/version_manifest_v2.json"
declare -r FORGE_MAVEN="https://maven.minecraftforge.net/net/minecraftforge/forge"
declare -r FORGE_PROMOS="https://files.minecraftforge.net/net/minecraftforge/forge/promotions_slim.json"

_install_fetch() {
    curl -fsSL --proto '=https' --retry 2 --connect-timeout 10 -A "minecraft-server-manager/1.0" "$@"
}

install_list_versions() {
    set -o pipefail
    case "$1" in
        fabric)  _install_fetch "$FABRIC_META/game" | jq -r '.[] | select(.stable) | .version' ;;
        vanilla) _install_fetch "$MOJANG_MANIFEST" | jq -r '.versions[] | select(.type == "release") | .id' ;;
        forge)   _install_fetch "$FORGE_PROMOS" | jq -r '.promos | keys[] | split("-")[0]' |
                    grep -E '^(1\.(1[2-9]|2[0-9])|[2-9][0-9])(\.|$)' | sort -Vru ;;
        *)       return 1 ;;
    esac
}

_install_verified() {
    local url="$1" sum="$2" target="$3" tool=sha1sum
    (( ${#sum} == 64 )) && tool=sha256sum
    if ! _install_fetch -o "$target.part" "$url"; then
        rm -f "$target.part"
        ui_err "Could not download $url"
        return 1
    fi
    if [ -n "$sum" ] && [ "$("$tool" < "$target.part" | cut -d' ' -f1)" != "$sum" ]; then
        rm -f "$target.part"
        ui_err "The download of ${target##*/} is corrupt, it was removed."
        return 1
    fi
    mv -f "$target.part" "$target"
}

_install_vanilla() {
    local dir="$1" version="$2" manifest url="" sha1=""
    manifest=$(_install_fetch "$MOJANG_MANIFEST" | jq -r --arg v "$version" '.versions[] | select(.id == $v) | .url')
    [ -n "$manifest" ] && read -r url sha1 < <(_install_fetch "$manifest" | jq -r '.downloads.server | "\(.url // "") \(.sha1 // "")"')
    if [ -z "$url" ]; then
        ui_err "Mojang has no server download for Minecraft $version."
        return 1
    fi
    _install_verified "$url" "$sha1" "$dir/server.jar"
}

install_latest_loader() {
    case "$1" in
        fabric) _install_fetch "$FABRIC_META/loader/$2" | jq -r '(map(select(.loader.stable)) + .)[0].loader.version // empty' ;;
        forge)  _install_fetch "$FORGE_PROMOS" | jq -r --arg v "$2" '.promos | .[$v + "-recommended"] // .[$v + "-latest"] // empty' ;;
    esac
}

_install_fabric() {
    local dir="$1" version="$2" loader="$3" installer
    [ "$loader" = latest ] && loader=$(install_latest_loader fabric "$version")
    installer=$(_install_fetch "$FABRIC_META/installer" | jq -r '(map(select(.stable)) + .)[0].version // empty')
    if [ -z "$loader" ] || [ -z "$installer" ]; then
        ui_err "Fabric has no loader for Minecraft $version, or could not be reached."
        return 1
    fi
    _install_verified "$FABRIC_META/loader/$version/$loader/$installer/server/jar" "" "$dir/server.jar"
}

_install_forge() {
    local dir="$1" version="$2" loader="$3" url sha1 log="$1/logs/forge-install.log"
    if ! command -v java >/dev/null 2>&1; then
        ui_err "The Forge installer needs Java. Install Java first."
        return 1
    fi
    [ "$loader" = latest ] && loader=$(install_latest_loader forge "$version")
    if [ -z "$loader" ]; then
        ui_err "Forge has no version for Minecraft $version, or could not be reached."
        return 1
    fi
    url="$FORGE_MAVEN/$version-$loader/forge-$version-$loader-installer.jar"
    sha1=$(_install_fetch "$url.sha1") || { ui_err "Could not download $url"; return 1; }
    _install_verified "$url" "$sha1" "$dir/forge-installer.jar" || return 1
    mkdir -p "$dir/logs"
    if ! (cd "$dir" && java -jar forge-installer.jar --installServer) > "$log" 2>&1; then
        ui_err "The Forge installer failed, see $log"
        return 1
    fi
    rm -f "$dir/forge-installer.jar" "$dir/forge-installer.jar.log"
}

install_server_files() {
    local dir="$1" type="$2" version="$3" loader
    loader=$(jq -r '.loader // empty' "$dir/server.meta.json" 2>/dev/null)
    if [ -z "$version" ] || [ "$version" = unknown ]; then
        ui_err "The Minecraft version of this server is unknown, add its jar manually."
        return 1
    fi
    case "$type" in
        vanilla|fabric|forge) "_install_$type" "$dir" "$version" "${loader:-latest}" ;;
        *) ui_err "Cannot download the files of a '$type' server."; return 1 ;;
    esac
}
