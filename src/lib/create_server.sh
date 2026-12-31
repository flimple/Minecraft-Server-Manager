#!/bin/bash

_create_clean_name() {
    printf '%s' "$1" | tr -cs 'A-Za-z0-9._-' '-' | sed 's/^[-.]*//; s/[-.]*$//'
}

_create_free_port() {
    local -i port=25565
    while [[ " ${SRV_PORTS[*]} " == *" $port "* ]]; do port=$(( port + 1 )); done
    printf '%d' "$port"
}

_create_header() {
    display_sub_title "Create Server"
    open_box
    [ -z "$PACK_NAME" ] || box_row "modpack" "$PACK_NAME $PACK_VERSION"
    box_row "type" "${type:--}"
    box_row "version" "${version:--}"
    [[ "$type" =~ ^(fabric|forge)$ ]] && box_row "loader" "${loader:--}"
    box_row "name" "${name:--}"
    box_row "port" "${port:--}"
    box_row "memory" "${ram:--}${ram:+ MB}"
    close_box
    printf '  %s%s%s\n' "$C_KEY" "$1" "$C_OFF"
}

_create_ask() {
    ui_size
    ui_clear
    _create_header "$1"
    [ -n "$error" ] && ui_err "$error"
    error=""
    ui_ask "$2" "${3:-}"
}

create_server_files() {
    local dir="$1" name="$2" type="$3" version="$4" loader="$5" port="$6" ram="$7" eula="$8"

    mkdir -p "$dir/logs" || return 1
    [[ "$type" =~ ^(fabric|forge)$ ]] && mkdir -p "$dir/mods"
    printf 'eula=%s\n' "$eula" > "$dir/eula.txt"
    printf 'motd=%s\nserver-port=%s\nonline-mode=true\nenable-command-block=false\nmax-players=20\n' \
        "$name" "$port" > "$dir/server.properties"
    jq -n --arg name "$name" --arg type "$type" --arg version "$version" --arg loader "$loader" \
        --argjson port "$port" --argjson ram_mb "$ram" --arg created_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '{name: $name, type: $type, version: $version, loader: $loader, port: $port, ram_mb: $ram_mb, created_at: $created_at}' \
        > "$dir/server.meta.json" || return 1
    printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$type" "$version" "$port" "$dir" >> "$SERVERS_DAT"
}

create_server_menu() {
    _create_server_steps
    modpack_forget
    [ -z "$CREATED_DIR" ] || _open_srv_manage "$CREATED_DIR" "$CREATED_NAME" "$CREATED_TYPE" "$CREATED_VERSION" "$CREATED_PORT"
}

_create_server_steps() {
    local type="" version="" loader="" name="" port="" ram="" eula=false error="" dir total_ram
    local -i step=1 direction=1
    local -a types versions

    CREATED_DIR=""
    servers_discover
    mapfile -t types < <(jq -r 'keys[]' "$SERVERS_CONFIG")
    total_ram=$(awk '/^MemTotal:/ { print int($2 / 1024) }' /proc/meminfo 2>/dev/null)

    while (( step >= 1 && step <= 7 )); do
        ui_size
        case $step in
            1)
                type="" version="" loader=""
                modpack_forget
                nav_pick_list "$(_create_header "Which kind of server?")" -- "${types[@]}" "modpack — a server with a pack from Modrinth" || return 0
                if (( NAV_PICK_INDEX == ${#types[@]} )); then
                    echo ""
                    modpack_pick || continue
                    type="$PACK_TYPE" version="$PACK_MC" loader="$PACK_LOADER" step=4
                    continue
                fi
                type="${types[NAV_PICK_INDEX]}"
                ui_clear
                _create_header "Which Minecraft version?"
                versions=()
                if ui_spin "Loading $type versions" install_list_versions "$type"; then
                    mapfile -t versions <<< "$UI_OUT"
                else
                    versions=("$(jq -r --arg t "$type" '.[$t].latest_version' "$SERVERS_CONFIG")")
                fi
                version="" loader=""
                direction=1
                ;;
            2)
                version=""
                if nav_pick_list "$(_create_header "Which Minecraft version?")" 12 -- "${versions[@]}" "Other — type a version"; then
                    direction=1
                    if (( NAV_PICK_INDEX < ${#versions[@]} )); then
                        version="${versions[NAV_PICK_INDEX]}"
                    else
                        _create_ask "Which Minecraft version?" "Version"
                        version="$REPLY"
                        [[ "$version" =~ ^[A-Za-z0-9._-]+$ ]] || direction=0
                    fi
                else
                    direction=-1
                fi
                ;;
            3)
                loader=""
                if [ "$type" != vanilla ]; then
                    if nav_pick_list "$(_create_header "Which $type loader version?")" -- "latest — the newest stable one for $version" "Other — type a version"; then
                        direction=1
                        loader=latest
                        if (( NAV_PICK_INDEX == 1 )); then
                            _create_ask "Which $type loader version?" "Loader version" latest
                            loader="$REPLY"
                            [[ "$loader" =~ ^[A-Za-z0-9._-]+$ ]] || direction=0
                        fi
                    else
                        direction=-1
                    fi
                fi
                ;;
            4)
                name=""
                _create_ask "What is the server called? (blank to go back)" "Name"
                name=$(_create_clean_name "$REPLY")
                dir="$SRV_ROOT/servers/$type/$name"
                if [ -z "$REPLY" ]; then
                    direction=-1
                elif [ -z "$name" ]; then
                    error="Use letters, digits, dots, dashes or underscores." direction=0
                elif [ -e "$dir" ]; then
                    error="A $type server named '$name' already exists." direction=0
                else
                    direction=1
                fi
                ;;
            5)
                port=""
                _create_ask "Which port? (each server that runs at the same time needs its own)" "Port" "$(_create_free_port)" || return 0
                port="$REPLY"
                direction=1
                if ! _open_srv_valid_port "$port"; then
                    error="The port must be between 1024 and 65535." direction=0
                fi
                ;;
            6)
                ram=""
                if _open_srv_pick_ram "$(_create_header "How much memory? (this machine has ${total_ram:-?} MB)")"; then
                    ram="$RAM_PICK" direction=1
                else
                    direction=-1
                fi
                ;;
            7)
                ui_clear
                _create_header "Ready to create"
                ui_info "Minecraft EULA: https://aka.ms/MinecraftEULA"
                eula=false
                nav_confirm_yn "Do you accept the EULA?" n && eula=true
                nav_confirm_yn "Create this server?" || { ui_info "Cancelled."; ui_pause; return 0; }
                direction=1
                ;;
        esac
        step=$(( step + direction ))
        [ "$type" = vanilla ] && (( step == 3 )) && step=$(( step + direction ))
        [ -n "$PACK_NAME" ] && (( step == 3 )) && step=1
    done

    if ! create_server_files "$dir" "$name" "$type" "$version" "$loader" "$port" "$ram" "$eula"; then
        ui_err "Could not create the server in $dir."
        ui_pause
        return 1
    fi
    ui_ok "Created '$name'."
    if ! ui_spin "Downloading the $type $version server" install_server_files "$dir" "$type" "$version"; then
        ui_info "The download is tried again when you start the server."
    fi
    if [ -n "$PACK_NAME" ] && ! modpack_install "$dir"; then
        ui_info "The server has no mods yet. Try again in its Modpack page."
    fi
    ui_pause
    CREATED_DIR="$dir" CREATED_NAME="$name" CREATED_TYPE="$type" CREATED_VERSION="$version" CREATED_PORT="$port"
}
