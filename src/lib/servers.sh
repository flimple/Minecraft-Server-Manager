#!/bin/bash

# Resolves the root folder that holds servers/, backups/, temp/, and data/.
servers_resolve_root() {
    local configured_root=""

    if [ -f "data/config.json" ]; then
        configured_root=$(jq -r '.servers_root // empty' "data/config.json" 2>/dev/null)
    fi

    if [ -n "$configured_root" ] && [ -d "${configured_root%/}/servers" ]; then
        printf '%s\n' "${configured_root%/}"
    elif [ -d "../env/servers" ]; then
        printf '%s\n' "../env"
    elif [ -d "env/servers" ]; then
        printf '%s\n' "env"
    elif [ -d "servers" ]; then
        printf '%s\n' "."
    else
        printf '%s\n' "../env"
    fi
}

_servers_abs_path() {
    local p="$1"
    if command -v realpath >/dev/null 2>&1; then
        realpath -m "$p" 2>/dev/null && return 0
    fi
    if [ -d "$p" ]; then
        (cd "$p" && pwd)
    else
        printf '%s\n' "$p"
    fi
}

# Populates parallel arrays:
#   SRV_NAMES, SRV_TYPES, SRV_VERSIONS, SRV_PORTS, SRV_DIRS, SRV_EXISTS
# Merges data/servers.dat with on-disk folders under <root>/servers/<type>/.
servers_discover() {
    local servers_dat="data/servers.dat"
    local config_file="lib/server/servers_config.json"
    local root type_dir entry_dir name stype ver port abs_dir meta_file
    local -a known_types=()
    local -A seen_paths=()

    SRV_NAMES=()
    SRV_TYPES=()
    SRV_VERSIONS=()
    SRV_PORTS=()
    SRV_DIRS=()
    SRV_EXISTS=()

    root=$(servers_resolve_root)

    # 1. Load recorded entries from data/servers.dat and prune missing folders
    if [ -s "$servers_dat" ]; then
        local kept_dat="" pruned=0
        while IFS=$'\t' read -r name stype ver port entry_dir; do
            [ -z "$entry_dir" ] && continue
            if [ ! -d "$entry_dir" ]; then
                pruned=1
                continue
            fi
            kept_dat+="${name}"$'\t'"${stype}"$'\t'"${ver}"$'\t'"${port}"$'\t'"${entry_dir}"$'\n'
            stype="${stype:-unknown}"
            ver="${ver:-unknown}"
            port="${port:-25565}"
            name="${name:-${entry_dir##*/}}"
            abs_dir=$(_servers_abs_path "$entry_dir")

            if [ -z "${seen_paths[$abs_dir]+x}" ]; then
                seen_paths["$abs_dir"]=1
                SRV_NAMES+=("$name")
                SRV_TYPES+=("$stype")
                SRV_VERSIONS+=("$ver")
                SRV_PORTS+=("$port")
                SRV_DIRS+=("$entry_dir")
                SRV_EXISTS+=(1)
            fi
        done < "$servers_dat"

        if (( pruned )); then
            printf '%s' "$kept_dat" > "$servers_dat"
        fi
    fi

    # 2. Scan configured server type folders (fabric, forge, vanilla, etc.)
    if [ -f "$config_file" ]; then
        mapfile -t known_types < <(jq -r 'keys[]' "$config_file" 2>/dev/null)
    fi
    if [ -d "$root/servers" ]; then
        for type_dir in "$root/servers"/*; do
            [ -d "$type_dir" ] || continue
            stype="${type_dir##*/}"
            for entry_dir in "$type_dir"/*; do
                [ -d "$entry_dir" ] || continue
                abs_dir=$(_servers_abs_path "$entry_dir")
                [ -n "${seen_paths[$abs_dir]+x}" ] && continue
                seen_paths["$abs_dir"]=1

                name="${entry_dir##*/}"
                ver="unknown"
                port="25565"
                meta_file="$entry_dir/server.meta.json"

                if [ -f "$meta_file" ] && command -v jq >/dev/null 2>&1; then
                    name=$(jq -r --arg d "$name" '.name // $d' "$meta_file" 2>/dev/null)
                    ver=$(jq -r '.version // "unknown"' "$meta_file" 2>/dev/null)
                    port=$(jq -r '.port // 25565' "$meta_file" 2>/dev/null)
                else
                    # 1. Port from server.properties
                    if [ -f "$entry_dir/server.properties" ]; then
                        port=$(awk -F= '/^server-port=/{print $2; exit}' "$entry_dir/server.properties")
                        port="${port:-25565}"
                    fi

                    # 2. Detect version from versions/ folder (Vanilla/Fabric 1.18+)
                    if [ -d "$entry_dir/versions" ]; then
                        ver=$(find "$entry_dir/versions" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort -V | tail -n 1)
                    fi

                    # 3. Fallback: read version from latest.log
                    if [ -z "$ver" ] || [ "$ver" = "unknown" ]; then
                        if [ -f "$entry_dir/logs/latest.log" ]; then
                            ver=$(grep -m 1 -oE 'Starting minecraft server version [0-9]+\.[0-9]+(\.[0-9]+)?' "$entry_dir/logs/latest.log" | awk '{print $NF}')
                        fi
                    fi

                    # 4. Auto-detect server jar filename, normalize to server.jar, and fallback version
                    local detected_jar="" detected_path="" target_jar="$entry_dir/server.jar"
                    for candidate_jar in "$target_jar" "$entry_dir/fabric-server-launch.jar" "$entry_dir/run.jar"; do
                        if [ -f "$candidate_jar" ]; then
                            detected_path="$candidate_jar"
                            detected_jar="${candidate_jar##*/}"
                            break
                        fi
                    done
                    if [ -z "$detected_path" ]; then
                        detected_jar=$(find "$entry_dir" -maxdepth 1 -name '*.jar' ! -name '*installer*' -printf '%f\n' 2>/dev/null | sort | head -n 1)
                        [ -n "$detected_jar" ] && detected_path="$entry_dir/$detected_jar"
                    fi
                    if [ -n "$detected_path" ] && [ "$detected_path" != "$target_jar" ] && [ ! -e "$target_jar" ]; then
                        if mv "$detected_path" "$target_jar" 2>/dev/null; then
                            detected_path="$target_jar"
                            detected_jar="server.jar"
                        fi
                    fi
                    if [ -n "$detected_jar" ] && { [ -z "$ver" ] || [ "$ver" = "unknown" ]; }; then
                        ver=$(printf '%s\n' "$detected_jar" | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -n 1)
                    fi

                    ver="${ver:-unknown}"
                fi

                SRV_NAMES+=("$name")
                SRV_TYPES+=("$stype")
                SRV_VERSIONS+=("$ver")
                SRV_PORTS+=("$port")
                SRV_DIRS+=("$entry_dir")
                SRV_EXISTS+=(1)
            done
        done
    fi
}

# Interactive picker.
# Usage: servers_select [--allow-custom] [--require-mods]
# Sets: SRV_SEL_NAME, SRV_SEL_TYPE, SRV_SEL_VERSION, SRV_SEL_PORT, SRV_SEL_DIR, SRV_SEL_CUSTOM
# Returns: 0 on selection, 1 on cancel/invalid, 2 if user chose custom path.
servers_select() {
    local allow_custom=0 require_mods=0 choice idx
    local -i i

    while (( $# )); do
        case "$1" in
            --allow-custom) allow_custom=1 ;;
            --require-mods) require_mods=1 ;;
        esac
        shift
    done

    SRV_SEL_NAME="" SRV_SEL_TYPE="" SRV_SEL_VERSION="" SRV_SEL_PORT="" SRV_SEL_DIR="" SRV_SEL_CUSTOM=0

    servers_discover

    if (( ${#SRV_DIRS[@]} == 0 )); then
        if (( allow_custom )); then
            SRV_SEL_CUSTOM=1
            return 2
        fi
        echo "${C_ERR}No servers found.${C_OFF}"
        return 1
    fi

    echo "${C_KEY}Detected servers:${C_OFF}"
    for i in "${!SRV_DIRS[@]}"; do
        local status=""
        if (( ! SRV_EXISTS[i] )); then
            status=" ${C_ERR}[missing folder]${C_OFF}"
        elif (( require_mods )) && [ "${SRV_TYPES[i]}" != "fabric" ] && [ "${SRV_TYPES[i]}" != "forge" ]; then
            status=" ${C_ERR}[no mod support]${C_OFF}"
        fi
        printf '  %s%d.%s %s (%s %s, :%s) -> %s%s\n' \
            "$C_KEY" "$((i + 1))" "$C_OFF" \
            "${SRV_NAMES[i]}" "${SRV_TYPES[i]}" "${SRV_VERSIONS[i]}" "${SRV_PORTS[i]}" \
            "${SRV_DIRS[i]}" "$status"
    done
    (( allow_custom )) && echo "  ${C_KEY}p.${C_OFF} Enter a custom server path"
    echo ""

    if (( allow_custom )); then
        read -r -p "Choose a server [1-${#SRV_DIRS[@]}, p for path, blank to cancel] : " choice || return 1
    else
        read -r -p "Choose a server [1-${#SRV_DIRS[@]}, blank to cancel] : " choice || return 1
    fi
    [ -z "$choice" ] && return 1

    if (( allow_custom )) && [ "${choice,,}" = "p" ]; then
        SRV_SEL_CUSTOM=1
        return 2
    fi

    if [[ ! "$choice" =~ ^[1-9][0-9]*$ ]] || (( choice > ${#SRV_DIRS[@]} )); then
        echo "${C_ERR}Invalid selection.${C_OFF}"
        return 1
    fi

    idx=$((choice - 1))
    if (( ! SRV_EXISTS[idx] )); then
        echo "${C_ERR}Folder not found: ${SRV_DIRS[idx]}${C_OFF}"
        return 1
    fi
    if (( require_mods )) && [ "${SRV_TYPES[idx]}" != "fabric" ] && [ "${SRV_TYPES[idx]}" != "forge" ]; then
        echo "${C_ERR}'${SRV_NAMES[idx]}' is a ${SRV_TYPES[idx]} server and cannot load mods.${C_OFF}"
        return 1
    fi

    SRV_SEL_NAME="${SRV_NAMES[idx]}"
    SRV_SEL_TYPE="${SRV_TYPES[idx],,}"
    SRV_SEL_VERSION="${SRV_VERSIONS[idx]}"
    SRV_SEL_PORT="${SRV_PORTS[idx]}"
    SRV_SEL_DIR="${SRV_DIRS[idx]}"
    return 0
}

# Removes a server entry from data/servers.dat by directory path.
_servers_remove_from_dat() {
    local target_dir="$1"
    local servers_dat="data/servers.dat"
    local target_abs entry_abs tmp_file name stype ver port entry_dir

    [ -f "$servers_dat" ] || return 0
    target_abs=$(_servers_abs_path "$target_dir")
    tmp_file=$(mktemp) || return 1

    while IFS=$'\t' read -r name stype ver port entry_dir; do
        [ -z "$entry_dir" ] && continue
        entry_abs=$(_servers_abs_path "$entry_dir")
        if [ "$entry_abs" = "$target_abs" ]; then
            continue
        fi
        printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$stype" "$ver" "$port" "$entry_dir" >> "$tmp_file"
    done < "$servers_dat"

    mv "$tmp_file" "$servers_dat"
}

# Interactive menu to delete a server folder and its data/servers.dat entry.
delete_server_menu() {
    local target_dir target_name

    clear
    display_sub_title "Delete Server"

    servers_discover
    if (( ${#SRV_DIRS[@]} == 0 )); then
        echo "${C_KEY}No servers to delete.${C_OFF}"
        read -r -p "Press Enter to continue..." _ || return 0
        clear
        return 0
    fi

    local -a labels=()
    local i
    for i in "${!SRV_DIRS[@]}"; do
        labels+=("${SRV_NAMES[i]} (${SRV_TYPES[i]} ${SRV_VERSIONS[i]}, :${SRV_PORTS[i]}) -> ${SRV_DIRS[i]}")
    done

    if ! nav_pick_list "$(display_sub_title "Delete Server")" 10 -- "${labels[@]}"; then
        clear
        return 0
    fi

    target_name="${SRV_NAMES[$NAV_PICK_INDEX]}"
    target_dir="${SRV_DIRS[$NAV_PICK_INDEX]}"

    clear
    display_sub_title "Delete Server"
    echo "  ${C_ERR}Target:${C_OFF} $target_name ($target_dir)"
    if ! nav_confirm_yn "Permanently delete this server folder?"; then
        echo "Cancelled."
        read -r -p "Press Enter to continue..." _ || return 0
        clear
        return 0
    fi

    if [ -d "$target_dir" ]; then
        rm -rf -- "$target_dir" || {
            echo "${C_ERR}Failed to delete $target_dir.${C_OFF}"
            read -r -p "Press Enter to continue..." _ || return 0
            return 1
        }
    fi
    _servers_remove_from_dat "$target_dir"
    echo "${C_OK}Deleted '$target_name'.${C_OFF}"
    read -r -p "Press Enter to continue..." _ || return 0
    clear
}