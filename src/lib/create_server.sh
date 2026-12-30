#!/bin/bash

# Resolves the root directory holding servers/, backups/, temp/, and data/.
resolve_servers_root() {
    local config_file="lib/server/servers_config.json"
    local configured_root=""

    if [ -f "data/config.json" ]; then
        configured_root=$(jq -r '.servers_root // empty' "data/config.json" 2>/dev/null)
    fi

    if [ -n "$configured_root" ]; then
        printf '%s\n' "${configured_root%/}"
    elif [ -d "../env/servers" ]; then
        printf '%s\n' "../env"
    else
        printf '%s\n' "."
    fi
}

# Writes a starter server.properties if one does not already exist.
write_default_properties() {
    local props_file="$1"
    local server_name="$2"
    local port="$3"

    [ -e "$props_file" ] && return 0

    cat > "$props_file" <<EOF
motd=${server_name}
server-port=${port}
online-mode=true
enable-command-block=false
max-players=20
EOF
}

# Interactive menu to create a new server folder, metadata, and starter files.
create_server_menu() {
    local config_file="lib/server/servers_config.json"
    local servers_root servers_dat
    local -a server_types=()
    local type_choice server_type default_version mc_version default_loader loader_ver
    local server_name safe_name port ram_mb eula_choice target_dir meta_file header

    header="$(display_sub_title "Create Server")"

    if [ ! -f "$config_file" ]; then
        echo "${C_ERR}Missing $config_file.${C_OFF}"
        return 1
    fi

    mapfile -t server_types < <(jq -r 'keys[]' "$config_file")
    if (( ${#server_types[@]} == 0 )); then
        echo "${C_ERR}No server types defined in $config_file.${C_OFF}"
        return 1
    fi

    local -a type_labels=()
    local i t v
    for i in "${!server_types[@]}"; do
        t="${server_types[$i]}"
        v=$(jq -r --arg k "$t" '.[$k].latest_version // "latest"' "$config_file")
        type_labels+=("$t (default version: $v)")
    done

    if ! nav_pick_list "$header" "${#type_labels[@]}" -- "${type_labels[@]}"; then
        echo "Cancelled."
        return 0
    fi
    server_type="${server_types[$NAV_PICK_INDEX]}"

    if ! jq -e --arg k "$server_type" 'has($k)' "$config_file" >/dev/null 2>&1; then
        echo "${C_ERR}Unknown server type '$server_type'.${C_OFF}"
        return 1
    fi

    # Minecraft version picker (arrows or custom manual input)
    default_version=$(jq -r --arg k "$server_type" '.[$k].latest_version // "26.4.1"' "$config_file")
    local -a candidate_versions=(
        "26.4.1" "26.4" "26.3" "26.2" "26.1.2" "26.1.1" "26.1"
        "1.21.11" "1.21.10" "1.21.8" "1.21.7" "1.21.4" "1.21.1" "1.21"
        "1.20.6" "1.20.4" "1.20.1"
        "1.19.4" "1.19.2"
        "1.18.2"
        "1.16.5"
    )
    local -a ver_options=("$default_version (default)")
    local -a ver_values=("$default_version")
    local ver_item
    for ver_item in "${candidate_versions[@]}"; do
        [ "$ver_item" = "$default_version" ] && continue
        ver_options+=("$ver_item")
        ver_values+=("$ver_item")
    done
    ver_options+=("Custom (type manually)")
    ver_values+=("__CUSTOM__")

    if ! nav_pick_list "$(printf '%s\n%s' "$header" "Select Minecraft version ($server_type):")" 12 -- "${ver_options[@]}"; then
        echo "Cancelled."
        return 0
    fi
    if [ "${ver_values[$NAV_PICK_INDEX]}" = "__CUSTOM__" ]; then
        read -r -p "Minecraft version [default: $default_version] : " mc_version || return 0
        mc_version="${mc_version:-$default_version}"
    else
        mc_version="${ver_values[$NAV_PICK_INDEX]}"
    fi
    if [[ ! "$mc_version" =~ ^[A-Za-z0-9._-]+$ ]]; then
        echo "${C_ERR}Invalid Minecraft version.${C_OFF}"
        return 1
    fi

    # Loader version picker for modded server types
    loader_ver=""
    default_loader=$(jq -r --arg k "$server_type" '.[$k].loader // ""' "$config_file")
    if [ "$server_type" = "fabric" ] || [ "$server_type" = "forge" ]; then
        local -a loader_options=() loader_values=()
        if [ -n "$default_loader" ]; then
            loader_options+=("$default_loader (default)")
            loader_values+=("$default_loader")
        fi
        loader_options+=("latest" "Custom (type manually)")
        loader_values+=("latest" "__CUSTOM__")

        if ! nav_pick_list "$(printf '%s\n%s' "$header" "Select $server_type loader version:")" 10 -- "${loader_options[@]}"; then
            echo "Cancelled."
            return 0
        fi
        if [ "${loader_values[$NAV_PICK_INDEX]}" = "__CUSTOM__" ]; then
            read -r -p "Loader version [default: ${default_loader:-latest}] : " loader_ver || return 0
            loader_ver="${loader_ver:-$default_loader}"
        else
            loader_ver="${loader_values[$NAV_PICK_INDEX]}"
        fi
    fi

    clear
    printf '%s\n\n' "$header"
    read -r -p "Server name (e.g. survival-smp) [blank to cancel] : " server_name || return 0
    [ -z "$server_name" ] && { echo "Cancelled."; return 0; }
    safe_name=$(printf '%s' "$server_name" | tr -cs 'A-Za-z0-9._-' '-' | sed 's/^-//;s/-$//')
    if [ -z "$safe_name" ]; then
        echo "${C_ERR}Invalid server name.${C_OFF}"
        return 1
    fi

    # Port picker (arrows or custom manual input)
    local -a port_options=("25565 (default)" "25566" "25567" "25568" "Custom (type manually)")
    local -a port_values=("25565" "25566" "25567" "25568" "__CUSTOM__")
    if ! nav_pick_list "$(printf '%s\n%s' "$header" "Select server port:")" 10 -- "${port_options[@]}"; then
        echo "Cancelled."
        return 0
    fi
    if [ "${port_values[$NAV_PICK_INDEX]}" = "__CUSTOM__" ]; then
        read -r -p "Server port [default: 25565] : " port || return 0
        port="${port:-25565}"
    else
        port="${port_values[$NAV_PICK_INDEX]}"
    fi
    if [[ ! "$port" =~ ^[0-9]+$ ]] || (( port < 1024 || port > 65535 )); then
        echo "${C_ERR}Port must be between 1024 and 65535.${C_OFF}"
        return 1
    fi

    # RAM picker (arrows or custom manual input)
    local -a ram_options=("2048 MB (2 GB)" "4096 MB (4 GB, default)" "6144 MB (6 GB)" "8192 MB (8 GB)" "Custom (type manually)")
    local -a ram_values=("2048" "4096" "6144" "8192" "__CUSTOM__")
    if ! nav_pick_list "$(printf '%s\n%s' "$header" "Select RAM allocation:")" 10 -- "${ram_options[@]}"; then
        echo "Cancelled."
        return 0
    fi
    if [ "${ram_values[$NAV_PICK_INDEX]}" = "__CUSTOM__" ]; then
        read -r -p "Memory allocation in MB [default: 4096] : " ram_mb || return 0
        ram_mb="${ram_mb:-4096}"
    else
        ram_mb="${ram_values[$NAV_PICK_INDEX]}"
    fi
    if [[ ! "$ram_mb" =~ ^[0-9]+$ ]] || (( ram_mb < 512 )); then
        echo "${C_ERR}RAM must be at least 512 MB.${C_OFF}"
        return 1
    fi

    clear
    printf '%s\n\n' "$header"
    if nav_confirm_yn "Accept Minecraft EULA?"; then
        eula_choice="y"
    else
        eula_choice="n"
    fi

    servers_root=$(resolve_servers_root)
    target_dir="${servers_root}/servers/${server_type}/${safe_name}"

    if [ -e "$target_dir" ]; then
        echo "${C_ERR}A server already exists at $target_dir.${C_OFF}"
        return 1
    fi

    echo ""
    echo "  Type:    $server_type"
    echo "  Version: $mc_version"
    [ -n "$loader_ver" ] && echo "  Loader:  $loader_ver"
    echo "  Name:    $safe_name"
    echo "  Port:    $port"
    echo "  RAM:     ${ram_mb}M"
    echo "  Path:    $target_dir"
    echo "  EULA:    $([ "$eula_choice" = "y" ] && echo "accepted" || echo "false")"

    nav_confirm_yn "Create this server?" || { echo "Cancelled."; return 0; }

    mkdir -p "$target_dir" || return 1
    [ "$server_type" = "fabric" ] || [ "$server_type" = "forge" ] && mkdir -p "$target_dir/mods"
    mkdir -p "$target_dir/backups" "$target_dir/logs"

    if [ "$eula_choice" = "y" ]; then
        printf 'eula=true\n' > "$target_dir/eula.txt"
    else
        printf 'eula=false\n' > "$target_dir/eula.txt"
    fi

    write_default_properties "$target_dir/server.properties" "$safe_name" "$port"

    meta_file="$target_dir/server.meta.json"
    jq -n \
        --arg name "$safe_name" \
        --arg type "$server_type" \
        --arg version "$mc_version" \
        --arg loader "$loader_ver" \
        --argjson port "$port" \
        --argjson ram_mb "$ram_mb" \
        --arg dir "$target_dir" \
        --arg created_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '{name: $name, type: $type, version: $version, loader: $loader, port: $port, ram_mb: $ram_mb, dir: $dir, created_at: $created_at}' \
        > "$meta_file"

    servers_dat="data/servers.dat"
    mkdir -p "data"
    touch "$servers_dat"
    printf '%s\t%s\t%s\t%s\t%s\n' "$safe_name" "$server_type" "$mc_version" "$port" "$target_dir" >> "$servers_dat"

    echo "${C_OK}Created server '$safe_name' at $target_dir.${C_OFF}"
    if [ "$server_type" = "fabric" ] || [ "$server_type" = "forge" ]; then
        if nav_confirm_yn "Install mods from Modrinth now?" && declare -F install_mods >/dev/null 2>&1; then
            install_mods "$target_dir" "$server_type" "$mc_version" "$safe_name" "$port"
        fi
    fi
}