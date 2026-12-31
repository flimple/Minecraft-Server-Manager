#!/bin/bash

declare -r PACK_MANIFEST=".msm.modpack.json"
declare -r PACK_HOSTS='^https://(cdn\.modrinth\.com|github\.com|raw\.githubusercontent\.com|gitlab\.com)/[^[:space:]"\\]+$'
declare -r PACK_PATH='^[^/\\":]+(/[^/\\":]+)*$'
PACK_TMP="" PACK_TYPE="" PACK_MC="" PACK_LOADER="" PACK_NAME="" PACK_VERSION=""

modpack_supported() { [[ "$1" =~ ^(fabric|forge|neoforge|quilt)$ ]]; }

modpack_forget() {
    [ -z "$PACK_TMP" ] || rm -rf -- "$PACK_TMP"
    PACK_TMP="" PACK_TYPE="" PACK_MC="" PACK_LOADER="" PACK_NAME="" PACK_VERSION=""
}

_modpack_need() {
    command -v "$1" >/dev/null 2>&1 && return 0
    ui_err "Modpacks need $1. Install it with: sudo apt install $1"
    return 1
}

_modpack_path_ok() {
    [[ "$1" =~ $PACK_PATH && "/$1/" != */../* && "/$1/" != */./* ]]
}

_modpack_extract() {
    unzip -qq -o -P '' "$1" -d "$2" < /dev/null >&2
    if (( $? > 1 )) || [ ! -f "$2/modrinth.index.json" ]; then
        ui_err "That is not a valid .mrpack file."
        return 1
    fi
    if [ -n "$(find "$2" -type l -print -quit)" ]; then
        ui_err "The pack contains links to other files, so it was refused."
        return 1
    fi
}

modpack_open() {
    local file="$1"
    _modpack_need unzip || return 1
    PACK_TMP="${PACK_TMP:-$(mktemp -d)}" && [ -d "$PACK_TMP" ] || return 1
    ui_spin "Opening the pack" _modpack_extract "$file" "$PACK_TMP/pack" || return 1
    IFS='|' read -r PACK_TYPE PACK_MC PACK_LOADER PACK_NAME PACK_VERSION < <(jq -r '
        select(.formatVersion == 1 and .game == "minecraft") | .dependencies as $needs
        | ($needs | del(.minecraft) | keys[0] // "") as $loader
        | [($loader | sub("-loader$"; "")), $needs.minecraft, $needs[$loader], .name, .versionId]
        | map(. // "" | tostring | gsub("[|[:cntrl:]]"; " ")) | join("|")' "$PACK_TMP/pack/modrinth.index.json" 2>/dev/null)
    if ! modpack_supported "$PACK_TYPE"; then
        ui_err "This pack is for '${PACK_TYPE:-an unknown loader}'. Only Fabric, Forge, NeoForge and Quilt packs are supported."
        return 1
    elif [[ ! "$PACK_MC" =~ ^[A-Za-z0-9._-]+$ || ! "$PACK_LOADER" =~ ^[A-Za-z0-9._+-]+$ ]]; then
        ui_err "The pack does not say which Minecraft and loader version it needs."
        return 1
    fi
}

_modpack_search() {
    local loaders='"categories:fabric","categories:forge","categories:neoforge","categories:quilt"'
    [ -z "$2" ] || loaders="\"categories:$2\""
    modrinth_request search -G --data-urlencode "query=$1" --data-urlencode "limit=40" \
        --data-urlencode "facets=[[\"project_type:modpack\"],[$loaders]${3:+,[\"versions:$3\"]},[\"server_side:required\",\"server_side:optional\"]]"
}

_modpack_download_pack() {
    modrinth_download "$1" "$3" && [ "$(sha512sum < "$3" | cut -d' ' -f1)" = "$2" ] && return 0
    ui_err "The download of the pack failed."
    return 1
}

_modpack_choose() {
    local type="$1" version="$2" id text url sha
    local -a ids=() labels=() urls=() shas=()

    ui_ask "Search, or the path of a .mrpack file (blank for popular packs)"
    if [[ "$REPLY" == *.mrpack ]]; then
        modpack_open "${REPLY/#\~/$HOME}"
        return
    fi
    ui_spin "Searching Modrinth" _modpack_search "$REPLY" "$type" "$version" || { ui_err "Could not reach Modrinth."; return 1; }
    while IFS=$'\t' read -r id text; do
        ids+=("$id") labels+=("$text")
    done < <(jq -r '.hits[] | [.project_id, "\(.title) — \(.description)" | gsub("[[:cntrl:]\\\\]"; " ")] | @tsv' <<< "$UI_OUT")
    (( ${#ids[@]} )) || { ui_err "No server modpack matched."; return 1; }
    nav_pick_list "$(display_sub_title "Modpacks")" 12 -- "${labels[@]}" || return 2

    ui_clear
    display_sub_title "Modpacks"
    ui_spin "Loading the versions" modrinth_request "project/${ids[NAV_PICK_INDEX]}/version" || { ui_err "Could not reach Modrinth."; return 1; }
    labels=()
    while IFS=$'\t' read -r url sha text; do
        urls+=("$url") shas+=("$sha") labels+=("$text")
    done < <(jq -r --arg type "$type" --arg version "$version" '.[]
        | select(any(.loaders[]; IN("fabric", "forge", "neoforge", "quilt")) and ($type == "" or (.loaders | index($type)))
            and ($version == "" or (.game_versions | index($version))))
        | ((.files | map(select(.primary)) + .)[0]) as $file | select($file.filename | endswith(".mrpack"))
        | [$file.url, $file.hashes.sha512, ("\(.version_number) — \(.loaders | join(", ")) \(.game_versions | join(", ")), \(.version_type)" | gsub("[[:cntrl:]\\\\]"; " "))] | @tsv' <<< "$UI_OUT")
    (( ${#urls[@]} )) || { ui_err "This pack has no ${type:-supported} version${version:+ for Minecraft $version}."; return 1; }
    nav_pick_list "$(display_sub_title "Modpacks")
  Which version?" 12 -- "${labels[@]}" || return 2
    url="${urls[NAV_PICK_INDEX]}"
    [[ "$url" =~ $PACK_HOSTS ]] || { ui_err "Modrinth returned an unexpected link."; return 1; }
    echo ""
    PACK_TMP=$(mktemp -d) || return 1
    ui_spin "Downloading the pack" _modpack_download_pack "$url" "${shas[NAV_PICK_INDEX]}" "$PACK_TMP/pack.mrpack" &&
        modpack_open "$PACK_TMP/pack.mrpack"
}

modpack_pick() {
    local type="${1:-}" version="${2:-}" rc
    modpack_forget
    _modpack_choose "$type" "$version"
    rc=$?
    if (( rc == 0 )) && [ -n "$type" ] && [ "$PACK_TYPE $PACK_MC" != "$type $version" ]; then
        ui_err "This pack is for $PACK_TYPE $PACK_MC, but the server is $type $version. Create a new server for it."
        rc=1
    fi
    (( rc == 0 )) && return 0
    modpack_forget
    (( rc == 2 )) || ui_pause
    return 1
}

modpack_fetch_all() {
    curl -gfsSL --proto '=https' --proto-redir '=https' --retry 2 --connect-timeout 10 -A "$MODRINTH_AGENT" \
        --create-dirs --parallel --parallel-max 6 -K "$1"
}

_modpack_download_files() {
    local stage="$1" path sha url
    jq -r '.files[] | select(.env.server != "unsupported") | [.path, .hashes.sha512, .downloads[0]] | @tsv' \
        "$PACK_TMP/pack/modrinth.index.json" > "$stage/list" || return 1
    : > "$stage/curl"
    while IFS=$'\t' read -r path sha url; do
        if ! _modpack_path_ok "$path" || [[ ! "$sha" =~ ^[0-9a-f]{128}$ || ! "$url" =~ $PACK_HOSTS ]]; then
            ui_err "The pack lists an unsafe file: $path"
            return 1
        fi
        printf 'url = "%s"\noutput = "%s"\n' "$url" "$path" >> "$stage/curl"
    done < "$stage/list"
    [ -s "$stage/curl" ] || return 0
    (cd "$stage/files" && modpack_fetch_all ../curl)
    while IFS=$'\t' read -r path sha url; do
        [ "$(sha512sum < "$stage/files/$path" 2>/dev/null | cut -d' ' -f1)" = "$sha" ] && continue
        ui_err "The download of ${path##*/} failed."
        return 1
    done < "$stage/list"
}

_modpack_prepare() {
    local dir="$1" stage="$2" part path world
    for part in overrides server-overrides; do
        [ ! -d "$PACK_TMP/pack/$part" ] || cp -r "$PACK_TMP/pack/$part/." "$stage/files/" || return 1
    done
    (cd "$stage/files" && rm -rf -- .msm* server.meta.json server.properties eula.txt run.sh run.bat user_jvm_args.txt \
        server.jar fabric-server-launch.jar quilt-server-launch.jar libraries versions ops.json whitelist.json banned-ips.json banned-players.json) || return 1
    world=$(_servers_read_prop "$dir/server.properties" level-name)
    for path in "${world:-world}" server-icon.png; do
        _modpack_path_ok "$path" && [ -e "$dir/$path" ] && rm -rf -- "${stage:?}/files/$path"
    done
    (cd "$stage/files" && find . -path './mods/*' -name '*.jar' -printf '%P\n') | sort > "$stage/mods"
    while IFS= read -r path; do
        [ -e "$dir/$path.disabled" ] && [ ! -e "$dir/$path" ] && rm -f -- "$stage/files/$path"
    done < "$stage/mods"
    return 0
}

_modpack_old_mods() {
    [ -f "$1/$PACK_MANIFEST" ] && jq -r '.mods[]' "$1/$PACK_MANIFEST"
}

_modpack_set_loader() {
    local dir="$1" old
    old=$(_open_srv_meta "$dir" loader)
    [ "$old" = "$PACK_LOADER" ] && return 0
    _open_srv_set_meta "$dir" loader "\"$PACK_LOADER\"" || return 1
    if ui_spin "Installing $PACK_TYPE $PACK_LOADER" install_server_files "$dir" "$PACK_TYPE" "$PACK_MC"; then
        [ ! -f "$dir/fabric-server-launch.jar" ] || mv -f "$dir/fabric-server-launch.jar" "$dir/fabric-server-launch.jar.old"
        return
    fi
    _open_srv_set_meta "$dir" loader "\"${old:-latest}\""
    return 1
}

modpack_install() (
    dir="$1"
    stage=$(mktemp -d "$dir/.msm.XXXXXX") || return 1
    trap 'rm -rf "$stage"' EXIT
    mkdir -p "$stage/files" "$dir/mods" || return 1

    if ! ui_spin "Downloading the mods of $PACK_NAME" _modpack_download_files "$stage" || ! _modpack_prepare "$dir" "$stage" ||
        ! _modpack_set_loader "$dir"; then
        ui_err "The pack was not installed."
        return 1
    fi

    others=()
    for jar in "$dir"/mods/*.jar; do
        [ -f "$jar" ] && ! { _modpack_old_mods "$dir"; cat "$stage/mods"; } | grep -qxF -- "mods/${jar##*/}" && others+=("$jar")
    done
    if (( ${#others[@]} )) && nav_confirm_yn "${#others[@]} installed mods are not part of the pack. Turn them off?"; then
        for jar in "${others[@]}"; do mv --backup=numbered -- "$jar" "$jar.disabled" || return 1; done
    fi

    while IFS= read -r path; do
        _modpack_path_ok "$path" && [[ "$path" == mods/*.jar ]] && ! grep -qxF -- "$path" "$stage/mods" && rm -f -- "$dir/$path"
    done < <(_modpack_old_mods "$dir")
    jq -Rn --arg name "$PACK_NAME" --arg version "$PACK_VERSION" '{name: $name, version: $version, mods: [inputs]}' \
        < "$stage/mods" > "$dir/$PACK_MANIFEST" && cp -r "$stage/files/." "$dir/" || {
        ui_err "Not every file of the pack could be copied."
        return 1
    }
    ui_ok "Installed $PACK_NAME $PACK_VERSION with $(wc -l < "$stage/mods") mods."
)

_modpack_scan() {
    local dir="$1" tmp="$2" jar ids
    for jar in "$dir"/mods/*.jar; do
        [ -f "$jar" ] && printf '%s\t%s\n' "$(sha512sum < "$jar" | cut -d' ' -f1)" "${jar##*/}"
    done > "$tmp/jars"
    if [ ! -s "$tmp/jars" ]; then
        ui_err "This server has no mods that are turned on."
        return 1
    fi
    jq -Rn '{algorithm: "sha512", hashes: [inputs | split("\t")[0]]}' "$tmp/jars" > "$tmp/hashes"
    if ! modrinth_request version_files -H 'Content-Type: application/json' --data-binary "@$tmp/hashes" > "$tmp/known" ||
        ! ids=$(jq -c '[.[].project_id] | unique' "$tmp/known") ||
        ! modrinth_request projects -G --data-urlencode "ids=$ids" > "$tmp/projects"; then
        ui_err "Could not reach Modrinth."
        return 1
    fi
    jq -Rn --slurpfile known "$tmp/known" --slurpfile projects "$tmp/projects" '[inputs | split("\t") as [$sha, $jar]
        | $known[0][$sha] as $version
        | first(($version.files[]? | select(.hashes.sha512 == $sha)), null) as $file
        | first(($projects[0][] | select(.id == $version.project_id)), null) as $project
        | {jar: $jar, hashes: {sha1: $file.hashes.sha1, sha512: $sha}, url: $file.url, size: $file.size,
           side: (if $file then $project.client_side // "unknown" else "missing" end)}]' "$tmp/jars" > "$tmp/scan"
}

_modpack_loader() {
    local dir="$1" type="$2" version="$3" loader
    local -A folders=([forge]=net/minecraftforge/forge [neoforge]=net/neoforged/neoforge [quilt]=org/quiltmc/quilt-loader)
    [ "$version" = 1.20.1 ] && folders[neoforge]=net/neoforged/forge
    loader=$(_open_srv_meta "$dir" loader)
    if [ -n "${folders[$type]:-}" ] && [[ -z "$loader" || "$loader" = latest ]]; then
        loader=$(find "$dir/libraries/${folders[$type]}" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null | sort -V | tail -n 1)
        loader="${loader#"$version"-}"
    fi
    [[ -z "$loader" || "$loader" = latest ]] && loader=$(install_latest_loader "$type" "$version")
    [ -n "$loader" ] && printf '%s' "$loader"
}

modpack_export() (
    dir="$1" name="$2" type="$3" version="$4"
    out="$dir/$(_create_clean_name "$name")-players.mrpack"
    _modpack_need zip || return 1
    tmp=$(mktemp -d) || return 1
    trap 'rm -rf "$tmp"' EXIT
    ui_spin "Looking up the mods" _modpack_scan "$dir" "$tmp" || return 1
    if ! loader=$(_modpack_loader "$dir" "$type" "$version"); then
        ui_err "The version of the $type loader could not be found."
        return 1
    fi
    mkdir -p "$tmp/pack/overrides/mods"
    while IFS= read -r jar; do
        cp -- "$dir/mods/$jar" "$tmp/pack/overrides/mods/" || return 1
    done < <(jq -r '.[] | select(.side == "missing") | .jar' "$tmp/scan")
    jq --arg name "$name" --arg id "$(date +%Y.%m.%d-%H%M)" --arg mc "$version" --arg loader "$loader" \
        --arg key "$([[ "$type" =~ ^(fabric|quilt)$ ]] && echo "$type-loader" || echo "$type")" '{formatVersion: 1, game: "minecraft", versionId: $id, name: $name,
            files: [.[] | select(.side != "missing" and .side != "unsupported")
                | {path: ("mods/" + .jar), hashes, env: {client: "required", server: "required"}, downloads: [.url], fileSize: .size}],
            dependencies: {minecraft: $mc, ($key): $loader}}' "$tmp/scan" > "$tmp/pack/modrinth.index.json" || return 1
    (cd "$tmp/pack" && zip -qr ../pack.zip .) && cat "$tmp/pack.zip" > "$out" || { ui_err "Could not write $out"; return 1; }

    ui_ok "Saved $out"
    ui_info "$(jq '[.[] | select(.side != "unsupported")] | length' "$tmp/scan") mods for players, $(jq '[.[] | select(.side == "unsupported")] | length' "$tmp/scan") are only needed by the server and were left out."
    jq -e 'any(.[]; .side == "missing")' "$tmp/scan" >/dev/null &&
        ui_info "Not on Modrinth, so the files themselves are inside: $(jq -r '[.[] | select(.side == "missing") | .jar] | join(", ")' "$tmp/scan")"
    ui_info "Send the file to your players. They import it in the Modrinth App or Prism Launcher."
)

modpack_turned_away() {
    _errors_last_run "$1/logs/msm.log" |
        grep -iE '^\[[^]]*\] \[[^]]*\][^:]*: [^<].* lost connection: .*(\bmods?\b|fabric|forge|quilt|registry)' |
        sed -E 's/^\[([^]]*)\] [^:]*: /\1 /; s# \(/[^)]*\)##; s/ lost connection: /: /'
}

_modpack_header() {
    local pack
    pack=$(jq -r '"\(.name) \(.version), \(.mods | length) mods"' "$dir/$PACK_MANIFEST" 2>/dev/null)
    display_sub_title "Modpack"
    open_box
    box_row "server" "$name, $type $version"
    box_row "pack" "${pack:-none}"
    close_box
}

_modpack_install_menu() {
    servers_refresh_state "$dir"
    if [ "$SRV_STATE" != stopped ]; then
        ui_err "'$name' is $SRV_STATE. Stop it before installing a pack."
        ui_pause
        return 0
    fi
    modpack_pick "$type" "$version" || return 0
    ui_info "$PACK_NAME $PACK_VERSION can replace config files. The server is backed up first."
    if nav_confirm_yn "Install it on $name?" n; then
        if backup_run "$dir" "$type"; then modpack_install "$dir"; else ui_err "Nothing was installed."; fi
        ui_pause
    fi
    modpack_forget
}

modpack_menu() {
    local dir="$1" name="$2" type="$3" version="$4" away
    while true; do
        away=$(modpack_turned_away "$dir")
        nav_pick_list "$(_modpack_header)" -- "Install — find a pack on Modrinth, or open a .mrpack file" \
            "Player pack — make a file with the mods that players need" \
            "Turned away — $(grep -c . <<< "$away") times since the last start, for missing or wrong mods" "Back" || return 0
        echo ""
        case "$NAV_PICK_INDEX" in
            0) _modpack_install_menu ;;
            1) modpack_export "$dir" "$name" "$type" "$version"; ui_pause ;;
            2)
                if [ -n "$away" ]; then
                    tail -n 10 <<< "$away" | _open_srv_clean_log
                    ui_info "Make a player pack and send it to them."
                else
                    ui_info "The server turned nobody away. A game that closes the connection itself is not listed."
                fi
                ui_pause
                ;;
            *) return 0 ;;
        esac
    done
}
