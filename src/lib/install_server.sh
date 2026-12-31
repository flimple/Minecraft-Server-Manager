#!/bin/bash

declare -r FABRIC_META="https://meta.fabricmc.net/v2/versions"
declare -r MOJANG_MANIFEST="https://piston-meta.mojang.com/mc/game/version_manifest_v2.json"
declare -r FORGE_MAVEN="https://maven.minecraftforge.net/net/minecraftforge/forge"
declare -r NEOFORGE_MAVEN="https://maven.neoforged.net"
declare -r QUILT_META="https://meta.quiltmc.org/v3/versions"
declare -r PAPER_API="https://fill.papermc.io/v3/projects/paper"
declare -r SPIGOT_TOOLS="https://hub.spigotmc.org/jenkins/job/BuildTools/lastSuccessfulBuild/artifact/target/BuildTools.jar"
declare -r FORGE_PROMOS="https://files.minecraftforge.net/net/minecraftforge/forge/promotions_slim.json"

_install_fetch() {
    curl -fsSL --proto '=https' --retry 2 --connect-timeout 10 -A "minecraft-server-manager/1.0" "$@"
}

_install_neoforge_versions() {
    _install_fetch "$NEOFORGE_MAVEN/api/maven/versions/releases/net/neoforged/$1" | jq -r '.versions[]'
}

install_list_versions() {
    set -o pipefail
    case "$1" in
        fabric)  _install_fetch "$FABRIC_META/game" | jq -r '.[] | select(.stable) | .version' ;;
        vanilla) _install_fetch "$MOJANG_MANIFEST" | jq -r '.versions[] | select(.type == "release") | .id' ;;
        forge)   _install_fetch "$FORGE_PROMOS" | jq -r '.promos | keys[] | split("-")[0]' |
                    grep -E '^(1\.(1[2-9]|2[0-9])|[2-9][0-9])(\.|$)' | sort -Vru ;;
        neoforge) { _install_neoforge_versions neoforge && echo 20.1.0; } | grep -vF + | awk -F'[.-]' '
                        $1 >= 26 { print $1 "." $2 ($3 > 0 ? "." $3 : "") }
                        $1 >= 20 && $1 < 26 { print "1." $1 ($2 > 0 ? "." $2 : "") }' | sort -Vru ;;
        quilt)   _install_fetch "$QUILT_META/game" | jq -r '.[] | select(.stable) | .version' ;;
        paper)   _install_fetch "$PAPER_API" | jq -r '.versions[][] | select(test("^[0-9.]+$"))' ;;
        spigot)  _install_fetch https://hub.spigotmc.org/versions/ | grep -oE '"[0-9]+(\.[0-9]+)+\.json"' | tr -d '"' |
                    sed 's/\.json$//' | grep -E '^(1\.(1[2-9]|2[0-9])|[2-9][0-9])(\.|$)' | sort -Vru ;;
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
    local prefix versions
    case "$1" in
        fabric) _install_fetch "$FABRIC_META/loader/$2" | jq -r '(map(select(.loader.stable)) + .)[0].loader.version // empty' ;;
        forge)  _install_fetch "$FORGE_PROMOS" | jq -r --arg v "$2" '.promos | .[$v + "-recommended"] // .[$v + "-latest"] // empty' ;;
        quilt)  _install_fetch "$QUILT_META/loader/$2" | jq -r '[.[].loader.version] | (map(select(contains("-") | not)) | select(length > 0)) // . | .[]' |
                    sort -V | tail -n 1 ;;
        neoforge)
            if [ "$2" = 1.20.1 ]; then
                _install_neoforge_versions forge | sed -n 's/^1\.20\.1-//p' | sort -V | tail -n 1
                return
            fi
            prefix="$2"
            [[ "$prefix" == *.*.* ]] || prefix+=".0"
            prefix="${prefix#1.}."
            versions=$(_install_neoforge_versions neoforge | awk -v prefix="$prefix" 'index($0, prefix) == 1' | grep -vF + | sort -V)
            { grep -- - <<< "$versions"; grep -v -- - <<< "$versions"; } | grep . | tail -n 1
            ;;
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

_install_java() {
    command -v java >/dev/null 2>&1 && return 0
    ui_err "The $1 installer needs Java. Install Java first."
    return 1
}

_install_with_jar() {
    local dir="$1" name="$2" url="$3" sha1 log="$1/logs/$2-install.log"
    _install_java "$name" || return 1
    sha1=$(_install_fetch "$url.sha1") || { ui_err "Could not download $url"; return 1; }
    _install_verified "$url" "$sha1" "$dir/$name-installer.jar" || return 1
    mkdir -p "$dir/logs"
    if ! (cd "$dir" && java -jar "$name-installer.jar" --installServer) > "$log" 2>&1; then
        ui_err "The $name installer failed, see $log"
        return 1
    fi
    rm -f "${dir:?}/${name:?}-installer.jar" "${dir:?}/${name:?}-installer.jar.log"
}

_install_forge() {
    local dir="$1" version="$2" loader="$3"
    [ "$loader" = latest ] && loader=$(install_latest_loader forge "$version")
    if [ -z "$loader" ]; then
        ui_err "Forge has no version for Minecraft $version, or could not be reached."
        return 1
    fi
    _install_with_jar "$dir" forge "$FORGE_MAVEN/$version-$loader/forge-$version-$loader-installer.jar"
}

_install_neoforge() {
    local dir="$1" version="$2" loader="$3" name=neoforge
    [ "$loader" = latest ] && loader=$(install_latest_loader neoforge "$version")
    if [ -z "$loader" ]; then
        ui_err "NeoForge has no version for Minecraft $version, or could not be reached."
        return 1
    fi
    [ "$version" = 1.20.1 ] && name=forge loader="1.20.1-${loader#1.20.1-}"
    _install_with_jar "$dir" neoforge "$NEOFORGE_MAVEN/releases/net/neoforged/$name/$loader/$name-$loader-installer.jar"
}

_install_quilt() (
    dir="$1" version="$2" loader="$3" log="$1/logs/quilt-install.log"
    _install_java Quilt || return 1
    [ "$loader" = latest ] && loader=$(install_latest_loader quilt "$version")
    IFS=$'\t' read -r url sha256 < <(_install_fetch "$QUILT_META/installer" | jq -r '.[0] | [.url, .hashes.sha256] | @tsv')
    if [ -z "$loader" ] || [[ ! "$url" =~ ^https://maven\.quiltmc\.org/ || -z "$sha256" ]]; then
        ui_err "Quilt has no loader for Minecraft $version, or could not be reached."
        return 1
    fi
    mkdir -p "$dir/logs" && tmp=$(mktemp -d "$dir/.msm.XXXXXX") || return 1
    trap 'rm -rf "${tmp:?}"' EXIT
    _install_verified "$url" "$sha256" "$tmp/installer.jar" || return 1
    if ! (cd "$tmp" && java -jar installer.jar install server "$version" "$loader" --install-dir=server --download-server) > "$log" 2>&1 ||
        [ ! -f "$tmp/server/quilt-server-launch.jar" ] || [ ! -f "$tmp/server/server.jar" ]; then
        ui_err "The Quilt installer failed, see $log"
        return 1
    fi
    cp -r "$tmp/server/libraries" "$dir/" && mv -f "$tmp/server/quilt-server-launch.jar" "$dir/" && mv -f "$tmp/server/server.jar" "$dir/"
)

_install_paper() {
    local dir="$1" version="$2" channel="" url="" sha256=""
    IFS=$'\t' read -r channel url sha256 < <(_install_fetch "$PAPER_API/versions/$version/builds" | jq -r '
        (map(select(.channel == "STABLE" or .channel == "RECOMMENDED")) + .)[0] | select(.)
        | .channel, .downloads["server:default"].url, .downloads["server:default"].checksums.sha256' | paste -sd'\t')
    if [[ ! "$url" =~ ^https://fill-data\.papermc\.io/ || -z "$sha256" ]]; then
        ui_err "Paper has no build for Minecraft $version, or could not be reached."
        return 1
    fi
    [[ "$channel" =~ ^(STABLE|RECOMMENDED)$ ]] || ui_err "Paper for Minecraft $version is still ${channel,,}, so make backups often."
    _install_verified "$url" "$sha256" "$dir/server.jar"
}

_install_spigot() (
    dir="$1" version="$2" log="$1/logs/spigot-build.log"
    for tool in git java javac; do
        command -v "$tool" >/dev/null 2>&1 && continue
        ui_err "Building Spigot needs git and a full JDK: sudo apt install git default-jdk-headless"
        return 1
    done
    mkdir -p "$dir/logs" && tmp=$(mktemp -d "$dir/.msm.XXXXXX") || return 1
    trap 'rm -rf "${tmp:?}"' EXIT
    _install_verified "$SPIGOT_TOOLS" "" "$tmp/BuildTools.jar" || return 1
    if ! (cd "$tmp" && java -jar BuildTools.jar --rev "$version" --compile spigot) > "$log" 2>&1 || [ ! -f "$tmp/spigot-$version.jar" ]; then
        grep -m 1 'requires Java versions' "$log" >&2
        ui_err "Spigot could not be built, see $log. Paper runs the same plugins and needs no build."
        return 1
    fi
    mv -f "$tmp/spigot-$version.jar" "$dir/server.jar"
)

install_server_files() {
    local dir="$1" type="$2" version="$3" loader
    loader=$(jq -r '.loader // empty' "$dir/server.meta.json" 2>/dev/null)
    if [ -z "$version" ] || [ "$version" = unknown ]; then
        ui_err "The Minecraft version of this server is unknown, add its jar manually."
        return 1
    fi
    case "$type" in
        vanilla|fabric|forge|neoforge|quilt|paper|spigot) "_install_$type" "$dir" "$version" "${loader:-latest}" ;;
        *) ui_err "Cannot download the files of a '$type' server."; return 1 ;;
    esac
}

install_server_spin() {
    [ "$2" = spigot ] && ui_info "Spigot has no downloads, so it is built on this machine. That can take 10 minutes or more."
    ui_spin "Installing the $2 $3 server" install_server_files "$1" "$2" "$3"
}
