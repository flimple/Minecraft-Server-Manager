Bash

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
    local type_choice server_type default_version mc_version
    local server_name safe_name port ram_mb eula_choice target_dir meta_file

    display_sub_title "Create Server"

    if [ ! -f "$config_file" ]; then
        echo "${C_ERR}Missing $config_file.${C_OFF}"
        return 1
    fi

    mapfile -t server_types < <(jq -r 'keys[]' "$config_file")
    if (( ${#server_types[@]} == 0 )); then
        echo "${C_ERR}No server types defined in $config_file.${C_OFF}"
        return 1
    fi

    echo "${C_KEY}Available server types:${C_OFF}"
    local i
    for i in "${!server_types[@]}"; do
        local t="${server_types[$i]}"
        local v
        v=$(jq -r --arg k "$t" '.[$k].latest_version // "latest"' "$config_file")
        printf '  %d) %s (default version: %s)\n' "$((i + 1))" "$t" "$v"
    done

    read -r -p "Select server type [1-${#server_types[@]} or name, blank to cancel] : " type_choice || return 0
    [ -z "$type_choice" ] && { echo "Cancelled."; return 0; }

    if [[ "$type_choice" =~ ^[0-9]+$ ]] && (( type_choice >= 1 && type_choice <= ${#server_types[@]} )); then
        server_type="${server_types[$((type_choice - 1))]}"
    else
        server_type="${type_choice,,}"
    fi

    if ! jq -e --arg k "$server_type" 'has($k)' "$config_file" >/dev/null 2>&1; then
        echo "${C_ERR}Unknown server type '$server_type'.${C_OFF}"
        return 1
    fi

    default_version=$(jq -r --arg k "$server_type" '.[$k].latest_version // ""' "$config_file")
    read -r -p "Minecraft version [default: ${default_version:-latest}] : " mc_version || return 0
    mc_version="${mc_version:-$default_version}"
    if [[ ! "$mc_version" =~ ^[A-Za-z0-9._-]+$ ]]; then
        echo "${C_ERR}Invalid Minecraft version.${C_OFF}"
        return 1
    fi

    read -r -p "Server name (e.g. survival-smp) : " server_name || return 0
    safe_name=$(printf '%s' "$server_name" | tr -cs 'A-Za-z0-9._-' '-' | sed 's/^-//;s/-$//')
    if [ -z "$safe_name" ]; then
        echo "${C_ERR}Invalid server name.${C_OFF}"
        return 1
    fi

    read -r -p "Server port [default: 25565] : " port || return 0
    port="${port:-25565}"
    if [[ ! "$port" =~ ^[0-9]+$ ]] || (( port < 1024 || port > 65535 )); then
        echo "${C_ERR}Port must be between 1024 and 65535.${C_OFF}"
        return 1
    fi

    read -r -p "Memory allocation in MB [default: 4096] : " ram_mb || return 0
    ram_mb="${ram_mb:-4096}"
    if [[ ! "$ram_mb" =~ ^[0-9]+$ ]] || (( ram_mb < 512 )); then
        echo "${C_ERR}RAM must be at least 512 MB.${C_OFF}"
        return 1
    fi

    read -r -p "Accept Minecraft EULA? (y/N) : " eula_choice || return 0
    eula_choice="${eula_choice,,}"

    servers_root=$(resolve_servers_root)
    target_dir="${servers_root}/servers/${server_type}/${safe_name}"

    if [ -e "$target_dir" ]; then
        echo "${C_ERR}A server already exists at $target_dir.${C_OFF}"
        return 1
    fi

    echo ""
    echo "  Type:    $server_type"
    echo "  Version: $mc_version"
    echo "  Name:    $safe_name"
    echo "  Port:    $port"
    echo "  RAM:     ${ram_mb}M"
    echo "  Path:    $target_dir"
    echo "  EULA:    $([ "$eula_choice" = "y" ] && echo "accepted" || echo "false")"

    read -r -p "Create this server? (y/N) : " confirm || return 0
    [ "${confirm,,}" = "y" ] || { echo "Cancelled."; return 0; }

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
        --argjson port "$port" \
        --argjson ram_mb "$ram_mb" \
        --arg dir "$target_dir" \
        --arg created_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '{name: $name, type: $type, version: $version, port: $port, ram_mb: $ram_mb, dir: $dir, created_at: $created_at}' \
        > "$meta_file"

    servers_dat="data/servers.dat"
    mkdir -p "data"
    touch "$servers_dat"
    printf '%s\t%s\t%s\t%s\t%s\n' "$safe_name" "$server_type" "$mc_version" "$port" "$target_dir" >> "$servers_dat"

    echo "${C_OK}Created server '$safe_name' at $target_dir.${C_OFF}"
    if [ "$server_type" = "fabric" ] || [ "$server_type" = "forge" ]; then
        read -r -p "Install mods from Modrinth now? (y/N) : " mod_now || return 0
        if [ "${mod_now,,}" = "y" ] && declare -F modrinth_install >/dev/null 2>&1; then
            local project_slug
            read -r -p "Modrinth project slug or ID (e.g. fabric-api, lithium) : " project_slug || return 0
            [ -n "$project_slug" ] && modrinth_install "$target_dir" "$server_type" "$mc_version" "$project_slug"
        fi
    fi
}