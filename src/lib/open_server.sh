#!/bin/bash

_open_srv_valid_port() {
    [[ "$1" =~ ^[0-9]{4,5}$ ]] && (( 10#$1 >= 1024 && 10#$1 <= 65535 ))
}

_open_srv_meta() {
    [ -f "$1/server.meta.json" ] && jq -r --arg key "$2" '.[$key] // empty' "$1/server.meta.json" 2>/dev/null
}

_open_srv_ram() {
    local ram
    ram=$(_open_srv_meta "$1" ram_mb)
    [[ "$ram" =~ ^[0-9]+$ ]] || ram=4096
    printf '%s' "$ram"
}

_open_srv_pick_ram() {
    local -a values=(2048 4096 6144 8192 12288)
    nav_pick_list "$1" -- "2 GB" "4 GB — good for most servers" "6 GB" "8 GB" "12 GB" "Other — type an amount" || return 1
    if (( NAV_PICK_INDEX < ${#values[@]} )); then
        RAM_PICK="${values[NAV_PICK_INDEX]}"
        return 0
    fi
    while true; do
        echo ""
        ui_ask "Memory in MB (blank to go back)"
        [ -z "$REPLY" ] && return 1
        RAM_PICK="$REPLY"
        [[ "$RAM_PICK" =~ ^[1-9][0-9]{2,6}$ ]] && (( RAM_PICK >= 512 )) && return 0
        ui_err "Enter a number of at least 512."
    done
}

_open_srv_set_meta() {
    local meta="$1/server.meta.json" new
    if [ -f "$meta" ]; then
        new=$(jq --arg key "$2" --argjson value "$3" '.[$key] = $value' "$meta") || return 1
    else
        new=$(jq -n --arg key "$2" --argjson value "$3" '{($key): $value}') || return 1
    fi
    printf '%s\n' "$new" > "$meta"
}

_open_srv_find_jar() {
    local dir="$1" name
    for name in quilt-server-launch.jar fabric-server-launch.jar server.jar run.jar; do
        if [ -f "$dir/$name" ]; then
            printf '%s' "$name"
            return 0
        fi
    done
    find "$dir" -maxdepth 1 -name '*.jar' ! -name '*installer*' -printf '%f\n' | sort | head -n 1
}

_open_srv_new_session() {
    local base session
    local -i n=2
    base="msm_$(printf '%s' "$1" | tr -cs 'A-Za-z0-9_-' '_')"
    session="$base"
    while tmux has-session -t "=$session" 2>/dev/null; do
        session="${base}_$(( n++ ))"
    done
    printf '%s' "$session"
}

_open_srv_send() {
    local text="$1"
    [[ "$text" == *\; ]] && text="${text%;}\\;"
    tmux send-keys -t "=$SRV_SESSION:" -l -- "$text" && tmux send-keys -t "=$SRV_SESSION:" Enter
}

_open_srv_write_runner() {
    cat > "$1/.msm-run.sh" <<'RUNNER'
#!/usr/bin/env bash
cd -- "$(dirname -- "$0")" || exit 1
ram_mb="$1"
jar="$2"
log="logs/msm.log"
trap 'rm -f .msm.running' EXIT
trap : INT

printf '\n=== %s: started with %s MB ===\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$ram_mb" >> "$log"
if [ -f run.sh ]; then
    JDK_JAVA_OPTIONS="-Xms${ram_mb}M -Xmx${ram_mb}M -Dlog4j2.formatMsgNoLookups=true ${JDK_JAVA_OPTIONS:-}" bash run.sh nogui 2>&1 | tee -ai "$log"
else
    java -Xms"${ram_mb}M" -Xmx"${ram_mb}M" -Dlog4j2.formatMsgNoLookups=true -jar "$jar" nogui 2>&1 | tee -ai "$log"
fi
status=${PIPESTATUS[0]}
rm -f .msm.running

case "$status" in
    0|130|143)
        printf '=== %s: stopped ===\n' "$(date '+%Y-%m-%d %H:%M:%S')" >> "$log"
        ;;
    *)
        printf '=== %s: crashed (exit code %s) ===\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$status" | tee -a "$log"
        read -r -p "Press Enter to close this session..." _
        ;;
esac
RUNNER
}

_open_srv_wait_ready() {
    local dir="$1" log="$1/logs/msm.log"
    local -i i offset="$2"
    for (( i = 0; i < 300; i++ )); do
        tail -c +"$(( offset + 1 ))" "$log" 2>/dev/null | grep -qE 'Done \([0-9.,]+m?s\)' && return 0
        servers_refresh_state "$dir"
        [ "$SRV_STATE" = running ] || return 1
        sleep 1
    done
    return 2
}

_open_srv_start() {
    local dir="$1" name="$2" type="$3" version="$4" port="$5"
    local jar="" session cmd ram rc missing address reason
    local -i offset

    for missing in tmux java; do
        if ! command -v "$missing" >/dev/null 2>&1; then
            ui_err "$missing is not installed. Install it before starting servers."
            return 1
        fi
    done

    servers_refresh_state "$dir"
    if [ "$SRV_STATE" = running ]; then
        ui_info "'$name' is already running."
        return 0
    fi
    [ "$SRV_STATE" = crashed ] && tmux kill-session -t "=$SRV_SESSION" 2>/dev/null

    if (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; then
        ui_err "Port $port is already in use. Stop the other server or change the port in Settings."
        return 1
    fi

    if ! grep -qE '^eula=true[[:space:]]*$' "$dir/eula.txt" 2>/dev/null; then
        ui_info "Minecraft EULA: https://aka.ms/MinecraftEULA"
        nav_confirm_yn "Do you accept the EULA?" n || { ui_err "A server cannot start without accepting the EULA."; return 1; }
        echo "eula=true" > "$dir/eula.txt"
    fi

    if [ ! -f "$dir/run.sh" ]; then
        jar=$(_open_srv_find_jar "$dir")
        if [ -z "$jar" ]; then
            install_server_spin "$dir" "$type" "$version" || return 1
            jar=$(_open_srv_find_jar "$dir")
        fi
        if [ -z "$jar" ] && [ ! -f "$dir/run.sh" ]; then
            ui_err "There is no server jar or run.sh in $dir."
            return 1
        fi
    fi

    mkdir -p "$dir/logs" && _open_srv_write_runner "$dir" || return 1
    playit_apply "$dir" "$port"
    ram=$(_open_srv_ram "$dir")
    offset=$(stat -c %s "$dir/logs/msm.log" 2>/dev/null)
    session=$(_open_srv_new_session "$name")
    printf -v cmd 'exec bash .msm-run.sh %q %q' "$ram" "$jar"

    touch "$dir/.msm.running"
    if ! tmux new-session -d -s "$session" -c "$dir" "$cmd"; then
        rm -f "$dir/.msm.running"
        ui_err "Could not create a tmux session."
        return 1
    fi
    tmux set-option -t "=$session:" status-right-length 50 2>/dev/null
    tmux set-option -t "=$session:" status-right " Ctrl+B then D: leave it running " 2>/dev/null

    UI_SKIP=1 ui_spin "Starting $name" _open_srv_wait_ready "$dir" "$offset"
    rc=$?
    case $rc in
        0) ui_info "Players can join on port $port."
           address=$(_open_srv_meta "$dir" playit_address)
           [ -n "$address" ] && ui_info "Public address: $address" ;;
        1) reason=$(errors_explain "$dir/logs/msm.log")
           [ -z "$reason" ] || errors_print "$reason"
           ui_err "'$name' stopped while starting. The last lines of its log:"
           tail -n 12 "$dir/logs/msm.log" | _open_srv_clean_log ;;
        *) ui_info "'$name' is still starting in the background."; rc=0 ;;
    esac
    return $rc
}

_open_srv_attach() {
    servers_refresh_state "$1"
    if [ -z "$SRV_SESSION" ]; then
        ui_err "The server has no open console."
        return 1
    fi
    if [ -n "${TMUX:-}" ]; then
        tmux switch-client -t "=$SRV_SESSION"
    else
        tmux attach-session -t "=$SRV_SESSION"
    fi
    printf '\e[?25l'
}

_open_srv_wait_stopped() {
    local -i i
    for (( i = 0; i < 120; i++ )); do
        servers_refresh_state "$1"
        [ "$SRV_STATE" != running ] && return 0
        sleep 0.5
    done
    return 1
}

_open_srv_stop() {
    local dir="$1" name="$2"
    servers_refresh_state "$dir"
    case "$SRV_STATE" in
        stopped) ui_info "'$name' is not running."; return 0 ;;
        running)
            _open_srv_send stop || return 1
            if ! ui_spin "Stopping $name" _open_srv_wait_stopped "$dir"; then
                ui_err "'$name' did not stop within 60 seconds."
                nav_confirm_yn "Force it to close? Unsaved progress can be lost." n || return 1
            fi
            servers_refresh_state "$dir"
            ;;
    esac
    [ -n "$SRV_SESSION" ] && tmux kill-session -t "=$SRV_SESSION" 2>/dev/null
    playit_stop_unused
    return 0
}

servers_stop_all() {
    local i failed=0
    local -a running=()
    servers_discover
    servers_load_sessions
    for i in "${!SRV_DIRS[@]}"; do
        servers_state "${SRV_DIRS[i]}"
        [ "$SRV_STATE" = stopped ] && continue
        [ "$SRV_STATE" = running ] && _open_srv_send stop
        running+=("$i")
    done
    if (( ${#running[@]} == 0 )); then
        ui_info "No server is running."
        return 0
    fi
    for i in "${running[@]}"; do
        if ui_spin "Stopping ${SRV_NAMES[i]}" _open_srv_wait_stopped "${SRV_DIRS[i]}"; then
            servers_refresh_state "${SRV_DIRS[i]}"
            [ -n "$SRV_SESSION" ] && tmux kill-session -t "=$SRV_SESSION" 2>/dev/null
        else
            ui_err "'${SRV_NAMES[i]}' did not stop within 60 seconds and was left open."
            failed=1
        fi
    done
    playit_stop_unused
    return $failed
}

stop_all_servers() {
    ui_clear
    display_sub_title "Stop All"
    echo ""
    nav_confirm_yn "Stop every running server?" && servers_stop_all
    ui_pause
}

_open_srv_command() {
    local command="$2"
    servers_refresh_state "$1"
    if [ "$SRV_STATE" != running ]; then
        ui_err "The server is not running."
        return 1
    fi
    local log="$1/logs/msm.log" offset
    offset=$(stat -c %s "$log" 2>/dev/null)
    dash_log "$1: $command"
    _open_srv_send "$command" || return 1
    sleep 0.6
    tail -c +"$(( offset + 1 ))" "$log" | tail -n 15
}

_open_srv_console_cmd() {
    ui_ask "Command, without the /"
    [ -z "$REPLY" ] && return 0
    _open_srv_command "$1" "$REPLY" | _open_srv_clean_log
}

_open_srv_players() {
    local dir="$1" name="$2" command
    nav_pick_list "$(display_sub_title "Players")
  $name" -- "Online — who is playing now" "Kick" "Ban" "Unban" "Allow — add to the whitelist" \
        "Disallow — remove from the whitelist" "Whitelist on — only listed players can join" \
        "Whitelist off — everyone can join" "Back" || return 0
    echo ""
    case "${NAV_PICK_VALUE%% — *}" in
        Online)          command="list" ;;
        Kick)            command="kick" ;;
        Ban)             command="ban" ;;
        Unban)           command="pardon" ;;
        Allow)           command="whitelist add" ;;
        Disallow)        command="whitelist remove" ;;
        "Whitelist on")  command="whitelist on" ;;
        "Whitelist off") command="whitelist off" ;;
        Back)            return 0 ;;
    esac
    if [[ "$command" =~ ^(kick|ban|pardon|whitelist\ (add|remove))$ ]]; then
        ui_ask "Player name (blank to cancel)"
        [ -z "$REPLY" ] && return 0
        if [[ ! "$REPLY" =~ ^[A-Za-z0-9_.]{1,32}$ ]]; then
            ui_err "That is not a player name."
            ui_pause
            return 0
        fi
        command+=" $REPLY"
    fi
    if [ -n "$DASH_USER" ] && ! dash_allows Players "$dir"; then
        ui_err "You may not do that anymore."
    else
        _open_srv_command "$dir" "$command" | grep -vE '/[0-9a-fA-F.:[]+:[0-9]+' | _open_srv_clean_log
    fi
    ui_pause
}

_open_srv_clean_log() {
    local line
    while IFS= read -r line || [ -n "$line" ]; do
        ui_strip "$line"
        ui_private "$UI_PLAIN"
        line="${UI_TEXT//[[:cntrl:]]/}"
        line="${line:0:UI_COLS-4}"
        case "$line" in
            *ERROR*|*FATAL*|*Exception*|*crashed*) printf '  %s%s%s\n' "$C_ERR" "$line" "$C_OFF" ;;
            *WARN*)                                printf '  %s%s%s\n' "$C_KEY" "$line" "$C_OFF" ;;
            *)                                     printf '  %s\n' "$line" ;;
        esac
    done
}

_open_srv_logs() {
    local dir="$1" name="$2" log="$1/logs/msm.log" frame first=1 key
    [ -f "$log" ] || log="$dir/logs/latest.log"
    if [ ! -f "$log" ]; then
        ui_info "There are no logs yet."
        return 0
    fi
    while true; do
        ui_size
        frame="$(printf '%s%s, live log%s' "$C_TITLE" "$name" "$C_OFF")"$'\n\n'
        frame+="$(tail -n $(( UI_LINES - 5 )) "$log" | _open_srv_clean_log)"$'\n\n'"$(nav_hint Esc back)"
        ui_paint "$frame" "$first"
        first=""
        key=$(nav_read_key 0.25 1)
        [[ "$key" == ESC || "$key" == ENTER ]] && return 0
    done
}

_open_srv_set_prop() {
    local file="$1" key="$2" value="$3" new
    new=$(PROP_KEY="$key" PROP_VALUE="$value" awk '
        { sub(/\r$/, "") }
        index($0, ENVIRON["PROP_KEY"] "=") == 1 { print ENVIRON["PROP_KEY"] "=" ENVIRON["PROP_VALUE"]; done = 1; next }
        { print }
        END { if (!done) print ENVIRON["PROP_KEY"] "=" ENVIRON["PROP_VALUE"] }' "$file") || return 1
    cp -f "$file" "$file.bak" || return 1
    printf '%s\n' "$new" > "$file"
}

_open_srv_properties() {
    local file="$1/server.properties" name="$2" key value i note=""
    local -a keys values labels options
    local -a common=(motd server-port gamemode difficulty max-players online-mode white-list pvp
        view-distance simulation-distance spawn-protection enable-command-block)
    local -i start=0

    if [ ! -f "$file" ]; then
        ui_info "There is no server.properties yet, start the server once to generate it."
        ui_pause
        return 0
    fi

    while true; do
        keys=("${common[@]}") values=() labels=()
        while IFS= read -r key; do
            [[ " ${common[*]} " == *" $key "* ]] || keys+=("$key")
        done < <(sed -nE 's/^([A-Za-z0-9._-]+)=.*/\1/p' "$file")
        [ -n "$DASH_USER" ] && keys=(motd gamemode difficulty max-players white-list pvp
            view-distance simulation-distance spawn-protection)
        for i in "${!keys[@]}"; do
            values+=("$(_servers_read_prop "$file" "${keys[i]}")")
            labels+=("${keys[i]} — ${values[i]:-(not set)}")
        done

        NAV_START_INDEX=$start nav_pick_list "$(display_sub_title "Properties")
  $name, restart the server to apply changes $note" 20 -- "${labels[@]}" || return 0
        start=$NAV_PICK_INDEX
        key="${keys[start]}" value="${values[start]}" note=""

        options=()
        case "$key" in
            gamemode)   options=(survival creative adventure spectator) ;;
            difficulty) options=(peaceful easy normal hard) ;;
            online-mode|white-list|pvp|enable-command-block) [ -z "$value" ] && options=(true false) ;;
        esac
        if [ "$value" = true ]; then
            value=false
        elif [ "$value" = false ]; then
            value=true
        elif (( ${#options[@]} )); then
            nav_pick_list "$(display_sub_title "Properties")
  $key" -- "${options[@]}" || continue
            value="$NAV_PICK_VALUE"
        else
            echo ""
            ui_info "$key is now: ${value:-(not set)}"
            ui_ask "New value (blank to cancel)"
            [ -z "$REPLY" ] && continue
            value="$REPLY"
            if [ "$key" = server-port ] && ! _open_srv_valid_port "$value"; then
                note="${C_ERR}! The port must be between 1024 and 65535.${C_OFF}"
                continue
            fi
            [ "$key" = motd ] && value=$(motd_encode "$value")
        fi
        if ! dash_allows Properties "$1"; then
            note="${C_ERR}! You may not do that anymore.${C_OFF}"
        elif dash_log "$1: $key=$value" && _open_srv_set_prop "$file" "$key" "$value"; then
            note="${C_OK}√ $key = $value${C_OFF}"
        else
            note="${C_ERR}! Could not save $key.${C_OFF}"
        fi
    done
}

_open_srv_header() {
    local label
    servers_refresh_state "$dir"
    [ "$SRV_STATE" = "$shown_state" ] || return 1
    case "$SRV_STATE" in
        running) label="${C_OK}$(servers_pulse) RUNNING${C_OFF}" ;;
        crashed) label="${C_ERR}! CRASHED${C_OFF}" ;;
        *)       label="○ stopped" ;;
    esac
    display_sub_title "$name"
    open_box
    box_row "status" "$label"
    box_row "server" "$type $version"
    box_row "port" "$port"
    net_rows "$port" "$playit"
    box_row "memory" "$ram MB"
    [ -n "$DASH_USER" ] || box_row "folder" "$dir"
    close_box
    if [ -n "$problem" ]; then
        ui_private "$problem"
        fold -s -w $(( UI_COLS > 40 ? UI_COLS - 4 : 36 )) <<< "$UI_TEXT" | sed "s/^/  $C_ERR/; s/\$/$C_OFF/"
    fi
}

_open_srv_settings() {
    local dir="$1" name="$2" port="$3" ram
    local -i start=0

    while true; do
        servers_refresh_state "$dir"
        ram=$(_open_srv_ram "$dir")
        NAV_START_INDEX=$start nav_pick_list "$(display_sub_title "Settings"
            open_box
            net_rows "$port" "$(playit_label "$dir" "$SRV_STATE")"
            close_box)
  $name, restart the server to apply changes" -- \
            "Playit — $(playit_label "$dir" "$SRV_STATE")" \
            "Appearance — the text and icon in the server list" \
            "Resource pack — the pack that players are asked to download" \
            "Properties — edit server.properties" \
            "Memory — $ram MB" "Access — who can control this server over SSH" "Back" || return 0
        start=$NAV_PICK_INDEX
        echo ""
        case "${NAV_PICK_VALUE%% — *}" in
            Playit)          playit_menu "$dir" "$name" "$port" ;;
            Appearance)      appearance_menu "$dir" "$name" ;;
            "Resource pack") resource_pack_menu "$dir" "$name" ;;
            Properties)      _open_srv_properties "$dir" "$name" ;;
            Memory)
                if _open_srv_pick_ram "$(display_sub_title "Memory")
  $name now uses $ram MB, a change applies on the next start"; then
                    _open_srv_set_meta "$dir" ram_mb "$RAM_PICK" || { ui_err "Could not save the memory setting."; ui_pause; }
                fi
                ;;
            Access)          accounts_server_menu "$dir" "$name" ;;
            Back)            return 0 ;;
        esac
    done
}

_open_srv_manage() {
    local dir="$1" name="$2" type="$3" version="$4" port="$5"
    local shown_state ram action playit problem away
    local -a actions all

    net_load
    while true; do
        servers_refresh_state "$dir"
        shown_state="$SRV_STATE"
        ram=$(_open_srv_ram "$dir")
        port=$(_servers_read_prop "$dir/server.properties" server-port)
        port="${port:-$5}"
        playit=$(playit_label "$dir" "$shown_state")

        problem="" away=0
        [ "$shown_state" = crashed ] && dash_allows Logs "$dir" && problem=$(errors_explain "$dir/logs/msm.log")

        case "$shown_state" in
            running) actions=("Console — watch and type in the live console" "Command — send one command" "Stop" "Restart") ;;
            crashed) actions=("Logs — see what went wrong" "Start" "Console — open the closed session") ;;
            *)       actions=("Start") ;;
        esac
        [ "$shown_state" != crashed ] && actions+=("Logs — follow the server log")
        [ "$shown_state" = crashed ] && [ -n "$DASH_USER" ] && ! dash_allows Start "$dir" && actions+=("Restart")
        [ "$(mods_folder "$type")" = plugins ] && actions+=("Plugins — search, install and toggle plugins")
        if modpack_supported "$type"; then
            [ -n "$DASH_USER" ] || away=$(modpack_turned_away "$dir" | grep -c .)
            actions+=("Mods — search, install and toggle mods"
                "Modpack — $( (( away )) && echo "! players with missing mods were turned away $away times" || echo "install a pack, or make one for your players")")
        fi
        [ "$shown_state" = running ] && actions+=("Players — whitelist, kick and ban")
        actions+=("Settings — playit, text and icon, resource pack, properties, memory and access"
            "Backup — save a copy of the whole server" "Back")
        if [ -n "$DASH_USER" ]; then
            accounts_can "$DASH_USER" "$dir" see || return 0
            all=("${actions[@]}") actions=()
            for action in "${all[@]:0:${#all[@]}-1}" "Properties — edit the common settings" "Back"; do
                dash_allows "${action%% — *}" "$dir" && actions+=("$action")
            done
        fi

        NAV_LIVE=_open_srv_header nav_pick_list "" 12 -- "${actions[@]}"
        case $? in
            1) return 0 ;;
            2) continue ;;
        esac
        action="${NAV_PICK_VALUE%% — *}"
        echo ""
        dash_allows "$action" "$dir" || continue
        dash_log "$dir: $action"
        case "$action" in
            Start)      _open_srv_start "$dir" "$name" "$type" "$version" "$port"; ui_pause ;;
            Stop)       _open_srv_stop "$dir" "$name"; ui_pause ;;
            Restart)    _open_srv_stop "$dir" "$name" && _open_srv_start "$dir" "$name" "$type" "$version" "$port"; ui_pause ;;
            Console)    _open_srv_attach "$dir" || ui_pause ;;
            Command)    _open_srv_console_cmd "$dir"; ui_pause ;;
            Logs)       _open_srv_logs "$dir" "$name" ;;
            Mods|Plugins) install_mods "$dir" "$type" "$version" "$name" "$port" ;;
            Modpack)    modpack_menu "$dir" "$name" "$type" "$version" ;;
            Settings)   _open_srv_settings "$dir" "$name" "$port" ;;
            Players)    _open_srv_players "$dir" "$name" ;;
            Properties) _open_srv_properties "$dir" "$name" ;;
            Backup)     backup_run "$dir" "$type"; ui_pause ;;
            Back)       return 0 ;;
        esac
    done
}

open_server_menu() {
    while servers_select "Servers"; do
        _open_srv_manage "$SRV_SEL_DIR" "$SRV_SEL_NAME" "$SRV_SEL_TYPE" "$SRV_SEL_VERSION" "$SRV_SEL_PORT"
    done
}
