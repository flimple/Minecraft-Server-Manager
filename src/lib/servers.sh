#!/bin/bash

declare -r SERVERS_DAT="data/servers.dat"
declare -r SERVERS_CONFIG="lib/server/servers_config.json"

SRV_NAMES=() SRV_TYPES=() SRV_VERSIONS=() SRV_PORTS=() SRV_DIRS=()
SRV_ROOT="" SRV_STATE="" SRV_SESSION=""
declare -A SRV_SESSIONS=()

servers_resolve_root() {
    local root
    root=$(jq -r '.servers_root // empty' data/config.json 2>/dev/null)
    realpath -m -- "${root:-../env}"
}

_servers_read_prop() {
    [ -f "$1" ] || return 0
    awk -v key="$2" 'index($0, key "=") == 1 { sub(/\r$/, ""); print substr($0, length(key) + 2); exit }' "$1"
}

_servers_detect_version() {
    local dir="$1" ver=""
    if [ -d "$dir/versions" ]; then
        ver=$(find "$dir/versions" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort -V | tail -n 1)
    fi
    if [ -z "$ver" ] && [ -f "$dir/logs/latest.log" ]; then
        ver=$(grep -m 1 -oE 'Starting minecraft server version [0-9]+(\.[0-9]+)+' "$dir/logs/latest.log" | awk '{ print $NF }')
    fi
    if [ -z "$ver" ]; then
        ver=$(find "$dir" -maxdepth 1 -name '*.jar' -printf '%f\n' | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -n 1)
    fi
    printf '%s' "${ver:-unknown}"
}

servers_discover() {
    local name type ver port dir
    local -a dirs=()
    local -A seen=()

    SRV_NAMES=() SRV_TYPES=() SRV_VERSIONS=() SRV_PORTS=() SRV_DIRS=()
    SRV_ROOT=$(servers_resolve_root)

    for dir in "$SRV_ROOT"/servers/*/*/; do
        [ -d "$dir" ] && dirs+=("${dir%/}")
    done
    if [ -f "$SERVERS_DAT" ]; then
        while IFS=$'\t' read -r name type ver port dir; do
            [ -n "$dir" ] && [ -d "$dir" ] && dirs+=("$(realpath -m -- "$dir")")
        done < "$SERVERS_DAT"
    fi

    for dir in "${dirs[@]}"; do
        [ -n "${seen[$dir]:-}" ] && continue
        seen["$dir"]=1

        name="" type="" ver="" port=""
        if [ -f "$dir/server.meta.json" ]; then
            IFS='|' read -r name type ver port < <(jq -r \
                '[.name, .type, .version, .port] | map(. // "" | tostring | gsub("[|[:cntrl:]]"; "")) | join("|")' \
                "$dir/server.meta.json" 2>/dev/null)
        fi
        type="${type:-$(basename "$(dirname "$dir")")}"
        [ -z "$ver" ] || [ "$ver" = unknown ] && ver=$(_servers_detect_version "$dir")
        local prop_port
        prop_port=$(_servers_read_prop "$dir/server.properties" server-port)
        [[ "$prop_port" =~ ^[0-9]+$ ]] && port="$prop_port"

        SRV_NAMES+=("${name:-${dir##*/}}")
        SRV_TYPES+=("${type,,}")
        SRV_VERSIONS+=("$ver")
        SRV_PORTS+=("${port:-25565}")
        SRV_DIRS+=("$dir")
    done
}

servers_load_sessions() {
    local session path
    SRV_SESSIONS=()
    while IFS='|' read -r session path; do
        [[ "$session" == msm_* && -n "$path" ]] && SRV_SESSIONS["$path"]="$session"
    done < <(tmux list-sessions -F '#{session_name}|#{session_path}' 2>/dev/null)
}

servers_state() {
    SRV_SESSION="${SRV_SESSIONS[$1]:-}"
    if [ -z "$SRV_SESSION" ]; then
        SRV_STATE=stopped
    elif [ -f "$1/.msm.running" ]; then
        SRV_STATE=running
    else
        SRV_STATE=crashed
    fi
}

servers_refresh_state() {
    servers_load_sessions
    servers_state "$1"
}

servers_pulse() {
    if (( animations && SECONDS % 2 )); then printf '○'; else printf '●'; fi
}

servers_describe() {
    local -i i="$1"
    local mark="○"
    servers_state "${SRV_DIRS[i]}"
    [ "$SRV_STATE" = running ] && mark="●"
    printf '%s %-8s %s %s, port %s' "$mark" "$SRV_STATE" "${SRV_TYPES[i]}" "${SRV_VERSIONS[i]}" "${SRV_PORTS[i]}"
}

servers_print() {
    local i
    servers_discover
    servers_load_sessions
    for i in "${!SRV_DIRS[@]}"; do
        printf '%s/%s\t%s\n' "${SRV_TYPES[i]}" "${SRV_NAMES[i]}" "$(servers_describe "$i")"
    done
}

_servers_set_selection() {
    SRV_SEL_NAME="${SRV_NAMES[$1]}"
    SRV_SEL_TYPE="${SRV_TYPES[$1]}"
    SRV_SEL_VERSION="${SRV_VERSIONS[$1]}"
    SRV_SEL_PORT="${SRV_PORTS[$1]}"
    SRV_SEL_DIR="${SRV_DIRS[$1]}"
}

servers_find() {
    local i
    local -a matches=()
    servers_discover
    for i in "${!SRV_DIRS[@]}"; do
        if [ "$1" = "${SRV_NAMES[i]}" ] || [ "$1" = "${SRV_TYPES[i]}/${SRV_NAMES[i]}" ]; then
            matches+=("$i")
        fi
    done
    if (( ${#matches[@]} == 0 )); then
        ui_err "No server is named '$1'. See: ./serv.sh list"
        return 1
    elif (( ${#matches[@]} > 1 )); then
        ui_err "Several servers are named '$1'. Use type/name."
        return 1
    fi
    _servers_set_selection "${matches[0]}"
}

servers_select() {
    local title="$1" mode="${2:-}" i rc
    local -a labels=() picks=()

    SRV_SEL_NAME="" SRV_SEL_TYPE="" SRV_SEL_VERSION="" SRV_SEL_PORT="" SRV_SEL_DIR=""
    servers_discover
    servers_load_sessions

    for i in "${!SRV_DIRS[@]}"; do
        [ "$mode" = mods ] && [[ ! "${SRV_TYPES[i]}" =~ ^(fabric|forge)$ ]] && continue
        labels+=("${SRV_NAMES[i]} — $(servers_describe "$i")")
        picks+=("$i")
    done
    if [ "$mode" = mods ]; then
        labels+=("Other folder — type the path of a server kept elsewhere")
    elif (( ${#picks[@]} == 0 )); then
        ui_clear
        display_sub_title "$title"
        echo ""
        ui_info "There are no servers yet. Pick Create in the main menu to make one."
        ui_pause
        return 1
    fi

    nav_pick_list "$(display_sub_title "$title")" 15 -- "${labels[@]}" || return 1
    (( NAV_PICK_INDEX == ${#picks[@]} )) && return 2
    _servers_set_selection "${picks[NAV_PICK_INDEX]}"
}

_servers_remove_from_dat() {
    local name type ver port dir tmp
    [ -f "$SERVERS_DAT" ] || return 0
    tmp=$(mktemp) || return 1
    while IFS=$'\t' read -r name type ver port dir; do
        [ -n "$dir" ] && [ "$(realpath -m -- "$dir")" != "$1" ] &&
            printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$type" "$ver" "$port" "$dir" >> "$tmp"
    done < "$SERVERS_DAT"
    cat "$tmp" > "$SERVERS_DAT"
    rm -f "$tmp"
}

delete_server_menu() {
    servers_select "Delete Server" || return 0
    ui_clear
    display_sub_title "Delete Server"
    echo ""

    servers_refresh_state "$SRV_SEL_DIR"
    if [ "$SRV_STATE" != stopped ]; then
        ui_err "'$SRV_SEL_NAME' is $SRV_STATE. Stop it before deleting it."
        ui_pause
        return 0
    fi

    ui_info "This permanently deletes $SRV_SEL_DIR"
    if nav_confirm_yn "Back it up first?"; then
        backup_run "$SRV_SEL_DIR" "$SRV_SEL_TYPE" || { ui_err "Nothing was deleted."; ui_pause; return 0; }
    fi
    ui_ask "Type '$SRV_SEL_NAME' to delete it"
    if [ "$REPLY" != "$SRV_SEL_NAME" ]; then
        ui_info "Cancelled, nothing was deleted."
    elif rm -rf -- "$SRV_SEL_DIR"; then
        _servers_remove_from_dat "$SRV_SEL_DIR"
        accounts_forget_server "$SRV_SEL_DIR"
        ui_ok "Deleted '$SRV_SEL_NAME'."
    else
        ui_err "Could not delete all of $SRV_SEL_DIR."
    fi
    ui_pause
}
