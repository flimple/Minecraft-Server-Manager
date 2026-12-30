#!/bin/bash

_open_srv_pid_file() {
    local srv_dir="$1"
    printf '%s/.msm.pid\n' "$srv_dir"
}

_open_srv_session_name() {
    local srv_name="$1"
    local clean
    clean=$(printf '%s' "$srv_name" | tr -cs 'A-Za-z0-9_-' '_')
    printf 'msm_%s\n' "$clean"
}

_open_srv_is_running() {
    local srv_dir="$1" srv_name="$2" session pid_file pid

    session=$(_open_srv_session_name "$srv_name")
    if command -v tmux >/dev/null 2>&1 && tmux has-session -t "$session" 2>/dev/null; then
        return 0
    fi
    if command -v screen >/dev/null 2>&1 && screen -ls 2>/dev/null | grep -q "[[:space:]]${session}[[:space:]]"; then
        return 0
    fi

    pid_file=$(_open_srv_pid_file "$srv_dir")
    if [ -f "$pid_file" ]; then
        pid=$(< "$pid_file")
        if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
            return 0
        fi
    fi
    return 1
}

_open_srv_find_jar() {
    local srv_dir="$1"
    local candidate

    for candidate in "$srv_dir/server.jar" "$srv_dir/fabric-server-launch.jar" "$srv_dir/run.jar"; do
        if [ -f "$candidate" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done

    candidate=$(find "$srv_dir" -maxdepth 1 -name '*.jar' ! -name '*installer*' 2>/dev/null | sort | head -n 1)
    if [ -n "$candidate" ]; then
        if [ ! -e "$srv_dir/server.jar" ] && mv "$candidate" "$srv_dir/server.jar" 2>/dev/null; then
            printf '%s\n' "$srv_dir/server.jar"
        else
            printf '%s\n' "$candidate"
        fi
    fi
}

_open_srv_download_fabric_jar() {
    local srv_dir="$1" mc_version="$2" meta_file="$1/server.meta.json"
    local cfg_file="lib/server/servers_config.json"
    local loader_ver installer_ver url tmp_jar

    loader_ver=""
    installer_ver="2.0.1"
    if [ -f "$meta_file" ] && command -v jq >/dev/null 2>&1; then
        loader_ver=$(jq -r '.loader // empty' "$meta_file" 2>/dev/null)
    fi
    if [ -z "$loader_ver" ] && [ -f "$cfg_file" ] && command -v jq >/dev/null 2>&1; then
        loader_ver=$(jq -r '.fabric.loader // empty' "$cfg_file" 2>/dev/null)
    fi
    [ -z "$loader_ver" ] && loader_ver="0.20.1"

    if [ -z "$mc_version" ] || [ "$mc_version" = "unknown" ]; then
        echo "${C_ERR}Cannot auto-download Fabric jar: Minecraft version is unknown.${C_OFF}"
        return 1
    fi

    url="https://meta.fabricmc.net/v2/versions/loader/${mc_version}/${loader_ver}/${installer_ver}/server/jar"
    tmp_jar="$srv_dir/.server.jar.tmp"

    echo "Downloading Fabric server launcher (${mc_version}, loader ${loader_ver})..."
    if ! curl -fsSL --proto '=https' --retry 2 --connect-timeout 10 -A "minecraft-server-manager/1.0" -o "$tmp_jar" "$url"; then
        rm -f "$tmp_jar"
        echo "${C_ERR}Failed to download Fabric server jar from $url.${C_OFF}"
        return 1
    fi
    mv -f "$tmp_jar" "$srv_dir/server.jar" || { rm -f "$tmp_jar"; return 1; }
    printf '%s\n' "$srv_dir/server.jar"
}


_open_srv_start() {
    local srv_dir="$1" srv_name="$2" ram_mb="$3"
    local srv_type="${4:-fabric}" srv_version="${5:-}"
    local jar="" session cmd

    # tmux is required for this workflow.
    if ! command -v tmux >/dev/null 2>&1; then
        echo "${C_ERR}tmux is not installed. Install it before starting servers.${C_OFF}"
        return 1
    fi

    # If already running, attach instead of creating another session.
    if tmux has-session -t "$(_open_srv_session_name "$srv_name")" 2>/dev/null; then
        _open_srv_attach "$srv_name"
        return $?
    fi

    if ! command -v java >/dev/null 2>&1; then
        echo "${C_ERR}Java is not installed or not in PATH.${C_OFF}"
        return 1
    fi

    if [ -f "$srv_dir/eula.txt" ] && ! grep -qE '^eula=true\s*$' "$srv_dir/eula.txt"; then
        echo "${C_ERR}eula.txt is not set to true in $srv_dir.${C_OFF}"
        nav_confirm_yn "Accept EULA now?" || return 1
        printf 'eula=true\n' > "$srv_dir/eula.txt"
    fi

    mkdir -p "$srv_dir/logs"
    session=$(_open_srv_session_name "$srv_name")

    # Find the server executable.
    if [ ! -x "$srv_dir/run.sh" ]; then
        jar=$(_open_srv_find_jar "$srv_dir")

        if [ -z "$jar" ] && [ "${srv_type,,}" = "fabric" ]; then
            if nav_confirm_yn "No server.jar found. Download Fabric server launcher now?"; then
                jar=$(_open_srv_download_fabric_jar "$srv_dir" "$srv_version") || return 1
            fi
        fi

        if [ -z "$jar" ]; then
            echo "${C_ERR}No server .jar (or executable run.sh) found in $srv_dir.${C_OFF}"
            return 1
        fi

        # Convert the JAR path to an absolute path before the launcher changes directory.
        if [ -n "$jar" ]; then
            jar=$(realpath -e -- "$jar") || {
                echo "${C_ERR}Could not resolve server JAR: $jar${C_OFF}"
                return 1
            }
        fi
    fi

    # Generate a persistent launcher inside the server directory.
    cat > "$srv_dir/.msm-run.sh" <<'RUNNER'
#!/usr/bin/env bash

cd -- "$(dirname -- "$0")" || exit 1

ram_mb="${1:-4096}"
jar="${2:-}"
log_file="logs/msm.log"

mkdir -p logs

{
    echo ""
    echo "=================================================="
    echo "Server session started: $(date '+%Y-%m-%d %H:%M:%S')"
    echo "RAM: ${ram_mb} MB"
    echo "=================================================="
} >> "$log_file"

echo "Starting Minecraft server..."
echo "Output is being recorded in logs/msm.log."
echo ""

running_file=".msm.running"
touch "$running_file"

if [ -x "./run.sh" ]; then
    ./run.sh 2>&1 | tee -a "$log_file"
    server_status=${PIPESTATUS[0]}
else
    java -Xms"${ram_mb}"M -Xmx"${ram_mb}"M -jar "$jar" nogui 2>&1 | tee -a "$log_file"
    server_status=${PIPESTATUS[0]}
fi

rm -f "$running_file"

echo "" | tee -a "$log_file"

if (( server_status == 0 )); then
    message="Server process exited normally."
else
    message="SERVER CRASHED OR EXITED WITH ERROR (code: $server_status)."
fi

echo "[$(date '+%Y-%m-%d %H:%M:%S')] $message" | tee -a "$log_file"

echo ""
echo "Server process has ended."
echo "Exit code: $server_status"
echo "The tmux session will remain open."
echo ""

read -r -p "Press Enter to close this session..." _

exec bash -i
RUNNER

    if [ $? -ne 0 ]; then
        echo "${C_ERR}Failed to create server launcher.${C_OFF}"
        return 1
    fi

    # Construct the tmux command safely.
    printf -v cmd 'bash .msm-run.sh %q %q' "$ram_mb" "$jar"

    if ! tmux new-session -d -s "$session" -c "$srv_dir" "$cmd"; then
        echo "${C_ERR}Failed to create tmux session.${C_OFF}"
        return 1
    fi

    echo "${C_OK}Server session created. Attaching...${C_OFF}"

    # Attach immediately. Ctrl+B followed by D detaches.
    _open_srv_attach "$srv_name"
}


# Attach to an existing server session.
_open_srv_attach() {
    local srv_name="$1"
    local session

    session=$(_open_srv_session_name "$srv_name")

    if ! command -v tmux >/dev/null 2>&1; then
        echo "${C_ERR}tmux is not installed.${C_OFF}"
        return 1
    fi

    if ! tmux has-session -t "$session" 2>/dev/null; then
        echo "${C_ERR}No tmux session exists for $srv_name.${C_OFF}"
        return 1
    fi

    tmux attach-session -t "$session"
}

# Display the custom manager log.
_open_srv_view_log() {
    local srv_dir="$1"
    local log_file="$srv_dir/logs/msm.log"

    clear
    display_sub_title "Server Custom Log"

    if [ ! -f "$log_file" ]; then
        echo "${C_ERR}No custom log exists yet.${C_OFF}"
    else
        echo "File: $log_file"
        echo "---------------------------------------------"
        tail -n 100 "$log_file"
        echo "---------------------------------------------"
    fi

    read -r -p "Press Enter to return..." _
}





_open_srv_stop() {
    local srv_dir="$1" srv_name="$2"
    local session running_file pid_file pid elapsed

    session=$(_open_srv_session_name "$srv_name")

    # Handle tmux-managed servers.
    if command -v tmux >/dev/null 2>&1 &&
        tmux has-session -t "$session" 2>/dev/null; then

        running_file="$srv_dir/.msm.running"

        # Minecraft has already exited; only the tmux shell remains.
        if [ ! -f "$running_file" ]; then
            tmux kill-session -t "$session" 2>/dev/null
            echo "${C_OK}Closed inactive tmux session '$session'.${C_OFF}"
            return 0
        fi

        tmux send-keys -t "$session" "stop" Enter 2>/dev/null || return 1

        echo "${C_KEY}Waiting for Minecraft to stop...${C_OFF}"

        for ((elapsed = 0; elapsed < 60; elapsed++)); do
            [ ! -f "$running_file" ] && break
            sleep 1
        done

        if [ -f "$running_file" ]; then
            echo "${C_ERR}Server did not stop within 60 seconds. Tmux session left open.${C_OFF}"
            return 1
        fi

        tmux kill-session -t "$session" 2>/dev/null
        echo "${C_OK}$srv_name stopped and tmux session closed.${C_OFF}"
        return 0
    fi

    # Handle legacy screen sessions.
    if command -v screen >/dev/null 2>&1 &&
        screen -ls 2>/dev/null | grep -q "[[:space:]]${session}[[:space:]]"; then
        screen -S "$session" -X stuff "stop$(printf '\r')"
        echo "${C_OK}Sent stop command to screen session '$session'.${C_OFF}"
        return 0
    fi

    # Handle legacy PID-managed servers.
    pid_file=$(_open_srv_pid_file "$srv_dir")
    if [ -f "$pid_file" ]; then
        pid=$(< "$pid_file")

        if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
            kill "$pid" 2>/dev/null
            rm -f "$pid_file"
            echo "${C_OK}Stopped process $pid.${C_OFF}"
            return 0
        fi

        rm -f "$pid_file"
    fi

    echo "${C_KEY}$srv_name is not running.${C_OFF}"
    return 0
}



# Stops all running servers across tmux sessions, screen sessions, and .msm.pid files.
stop_all_servers() {
    local stopped=0
    local session pid_file pid srv_dir root type_dir entry_dir name

    clear
    display_sub_title "Stop All Servers"

    # 1. Stop tmux sessions matching msm_*
    if command -v tmux >/dev/null 2>&1; then
        while IFS= read -r session; do
            [ -z "$session" ] && continue

            srv_dir=$(tmux display-message -p -t "$session" '#{pane_current_path}' 2>/dev/null)
            running_file="$srv_dir/.msm.running"

            if [ -z "$srv_dir" ]; then
                echo "${C_ERR}Cannot determine directory for '$session'.${C_OFF}"
                continue
            fi

            # No running marker means Minecraft has already exited.
            if [ ! -f "$running_file" ]; then
                tmux kill-session -t "$session" 2>/dev/null
                echo "${C_OK}Closed inactive tmux session '$session'.${C_OFF}"
                stopped=$((stopped + 1))
                continue
            fi

            tmux send-keys -t "$session" "stop" Enter 2>/dev/null || continue

            echo "${C_KEY}Waiting for '$session' to stop...${C_OFF}"

            for ((elapsed = 0; elapsed < 60; elapsed++)); do
                [ ! -f "$running_file" ] && break
                sleep 1
            done

            if [ -f "$running_file" ]; then
                echo "${C_ERR}'$session' did not stop within 60 seconds. Session left open.${C_OFF}"
                continue
            fi

            # Minecraft has exited; close the tmux session.
            tmux kill-session -t "$session" 2>/dev/null

            echo "${C_OK}Stopped '$session' and closed its tmux session.${C_OFF}"
            stopped=$((stopped + 1))

        done < <(tmux list-sessions -F '#{session_name}' 2>/dev/null | grep -E '^msm_' || true)
    fi

    # 2. Stop screen sessions matching msm_*
    if command -v screen >/dev/null 2>&1; then
        while IFS= read -r session; do
            [ -z "$session" ] && continue
            screen -S "$session" -X stuff "stop$(printf '\r')" 2>/dev/null || true
            echo "${C_OK}Sent 'stop' to screen session '$session'.${C_OFF}"
            stopped=$((stopped + 1))
        done < <(screen -ls 2>/dev/null | awk '/\tmsm_/{split($1, a, "."); print a[1]}' | sort -u || true)
    fi

    # 3. Stop PID-tracked servers from discovered servers and servers root
    if declare -F servers_discover >/dev/null 2>&1; then
        servers_discover
        for srv_dir in "${SRV_DIRS[@]:-}"; do
            [ -n "$srv_dir" ] || continue
            pid_file=$(_open_srv_pid_file "$srv_dir")
            if [ -f "$pid_file" ]; then
                pid=$(< "$pid_file")
                if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
                    kill "$pid" 2>/dev/null && rm -f "$pid_file"
                    echo "${C_OK}Stopped PID $pid (${srv_dir}).${C_OFF}"
                    stopped=$((stopped + 1))
                else
                    rm -f "$pid_file"
                fi
            fi
        done
    fi

    if declare -F servers_resolve_root >/dev/null 2>&1; then
        root=$(servers_resolve_root)
        if [ -d "$root/servers" ]; then
            for type_dir in "$root/servers"/*; do
                [ -d "$type_dir" ] || continue
                for entry_dir in "$type_dir"/*; do
                    [ -d "$entry_dir" ] || continue
                    pid_file=$(_open_srv_pid_file "$entry_dir")
                    [ -f "$pid_file" ] || continue
                    pid=$(< "$pid_file")
                    name="${entry_dir##*/}"
                    if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
                        kill "$pid" 2>/dev/null && rm -f "$pid_file"
                        echo "${C_OK}Stopped '$name' (PID $pid).${C_OFF}"
                        stopped=$((stopped + 1))
                    else
                        rm -f "$pid_file"
                    fi
                done
            done
        fi
    fi

    if (( stopped == 0 )); then
        echo "${C_KEY}No running servers found.${C_OFF}"
    fi

    read -r -p "Press Enter to continue..." _ || return 0
    clear
}

_open_srv_send_cmd() {
    local srv_name="$1" line
    local session
    session=$(_open_srv_session_name "$srv_name")

    read -r -p "Console command (without leading /) : " line || return 0
    [ -z "$line" ] && return 0

    if command -v tmux >/dev/null 2>&1 && tmux has-session -t "$session" 2>/dev/null; then
        tmux send-keys -t "$session" "$line" Enter
        echo "${C_OK}Sent command.${C_OFF}"
    elif command -v screen >/dev/null 2>&1 && screen -ls 2>/dev/null | grep -q "[[:space:]]${session}[[:space:]]"; then
        screen -S "$session" -X stuff "$line$(printf '\r')"
        echo "${C_OK}Sent command.${C_OFF}"
    else
        echo "${C_ERR}Interactive console requires a running tmux or screen session.${C_OFF}"
    fi
}

_open_srv_edit_prop() {
    local props_file="$1" key current_val val tmp_file choice
    local -a common_keys=(
        "motd"
        "server-port"
        "gamemode"
        "difficulty"
        "max-players"
        "online-mode"
        "enable-command-block"
        "view-distance"
        "simulation-distance"
        "pvp"
        "spawn-protection"
        "white-list"
    )

    if [ ! -f "$props_file" ]; then
        echo "${C_ERR}server.properties not found at $props_file.${C_OFF}"
        return 1
    fi

    while true; do
        clear
        display_sub_title "Server Properties"
        open_box
        box_row "file" "$props_file"
        close_box

        local i=1 k v
        for k in "${common_keys[@]}"; do
            v=$(awk -F= -v target="$k" '$1 == target { sub(/^[^=]*=/, ""); print; exit }' "$props_file")
            printf '  %s%2d.%s %-22s = %s%s%s\n' "$C_KEY" "$i" "$C_OFF" "$k" "$C_OK" "${v:-<unset>}" "$C_OFF"
            ((i++))
        done

        echo ""
        echo "  ${C_KEY}c${C_OFF}) custom key   ${C_KEY}r${C_OFF}) raw view   ${C_KEY}q${C_OFF}) back"
        read -r -p "Select property number or action : " choice || return 0
        choice="${choice,,}"

        case "$choice" in
            ""|"q"|"back")
                return 0
                ;;
            "r"|"raw")
                clear
                display_sub_title "Raw Properties"
                grep -vE '^\s*(#|$)' "$props_file" | sed -n '1,40p'
                read -r -p "Press Enter to return..." _ || return 0
                continue
                ;;
            "c"|"custom")
                read -r -p "Property key : " key || return 0
                ;;
            *)
                if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#common_keys[@]} )); then
                    key="${common_keys[$((choice - 1))]}"
                else
                    echo "${C_ERR}Invalid selection.${C_OFF}"
                    sleep 1
                    continue
                fi
                ;;
        esac

        [[ "$key" =~ ^[A-Za-z0-9._-]+$ ]] || {
            echo "${C_ERR}Invalid key.${C_OFF}"
            sleep 1
            continue
        }

        current_val=$(awk -F= -v target="$key" '$1 == target { sub(/^[^=]*=/, ""); print; exit }' "$props_file")
        printf '  Current %s%s%s = %s\n' "$C_KEY" "$key" "$C_OFF" "${current_val:-<unset>}"
        read -r -p "New value (blank to cancel) : " val || return 0
        [ -z "$val" ] && continue

        cp -f "$props_file" "${props_file}.bak" 2>/dev/null || true
        tmp_file=$(mktemp) || return 1
        awk -v k="$key" -v v="$val" '
            BEGIN { updated = 0 }
            $0 ~ ("^" k "=") { print k "=" v; updated = 1; next }
            { print }
            END { if (!updated) print k "=" v }
        ' "$props_file" > "$tmp_file" && mv "$tmp_file" "$props_file"
        echo "${C_OK}Updated $key -> $val (backup: server.properties.bak).${C_OFF}"
        read -r -p "Press Enter to continue..." _ || return 0
    done
}


open_server_menu() {
    local srv_name srv_type srv_version srv_port srv_dir ram_mb meta_file action status_label

    clear
    display_sub_title "Open Server"

    if ! declare -F servers_select >/dev/null 2>&1; then
        echo "${C_ERR}servers_select is not loaded. Source lib/servers.sh in lib/init.sh.${C_OFF}"
        return 1
    fi

    servers_select || { clear; return 0; }

    srv_name="$SRV_SEL_NAME"
    srv_type="$SRV_SEL_TYPE"
    srv_version="$SRV_SEL_VERSION"
    srv_port="$SRV_SEL_PORT"
    srv_dir="$SRV_SEL_DIR"
    ram_mb="4096"

    meta_file="$srv_dir/server.meta.json"

    if [ -f "$meta_file" ] && command -v jq >/dev/null 2>&1; then
        ram_mb=$(jq -r '.ram_mb // 4096' "$meta_file" 2>/dev/null)
    fi

    while true; do
        clear
        display_sub_title "$srv_name"

        if _open_srv_is_running "$srv_dir" "$srv_name"; then
            status_label="${C_OK}RUNNING${C_OFF}"
        else
            status_label="${C_ERR}STOPPED${C_OFF}"
        fi

        open_box
        box_row "status" "$status_label"
        box_row "type/ver" "$srv_type $srv_version (RAM ${ram_mb}M, :$srv_port)"
        box_row "path" "$srv_dir"
        close_box

        local -a menu_actions=(
            "start"
            "stop"
            "restart"
        )

        # Attach is only available while the tmux session exists.
        if command -v tmux >/dev/null 2>&1 &&
            tmux has-session -t "$(_open_srv_session_name "$srv_name")" 2>/dev/null; then
            menu_actions+=("attach")
        fi

        menu_actions+=(
            "console cmd"
            "tail logs"
            "custom log"
            "edit prop"
            "mods"
            "refresh"
            "back"
        )

        local header
        header=$(printf '%s\n' \
            "$(display_sub_title "$srv_name")" \
            "status: $status_label | $srv_type $srv_version (RAM ${ram_mb}M, :$srv_port) | $srv_dir")

        if ! nav_pick_list "$header" "${#menu_actions[@]}" -- "${menu_actions[@]}"; then
            clear
            return 0
        fi

        action="${menu_actions[$NAV_PICK_INDEX]}"

        case "$action" in
            "start")
                _open_srv_start "$srv_dir" "$srv_name" "$ram_mb" "$srv_type" "$srv_version"
                ;;
            "stop")
                _open_srv_stop "$srv_dir" "$srv_name"
                ;;
            "restart")
                _open_srv_stop "$srv_dir" "$srv_name"
                sleep 2
                _open_srv_start "$srv_dir" "$srv_name" "$ram_mb" "$srv_type" "$srv_version"
                ;;
            "attach")
                _open_srv_attach "$srv_name"
                ;;
            "console cmd")
                _open_srv_send_cmd "$srv_name"
                ;;
            "tail logs")
                if [ -f "$srv_dir/logs/latest.log" ]; then
                    tail -n 30 "$srv_dir/logs/latest.log"
                else
                    echo "${C_ERR}No logs/latest.log found yet.${C_OFF}"
                fi
                ;;
            "custom log")
                _open_srv_view_log "$srv_dir"
                ;;
            "edit prop")
                _open_srv_edit_prop "$srv_dir/server.properties"
                ;;
            "mods")
                if [ "$srv_type" != "fabric" ] && [ "$srv_type" != "forge" ]; then
                    echo "${C_ERR}$srv_type servers do not support mods.${C_OFF}"
                else
                    clear
                    display_sub_title "Mods"

                    if declare -F mods_list_formatted >/dev/null 2>&1; then
                        mods_list_formatted "$srv_dir"
                        echo ""
                    fi

                    if declare -F install_mods >/dev/null 2>&1 &&
                        nav_confirm_yn "Search & install a mod from Modrinth?"; then
                        install_mods "$srv_dir" "$srv_type" "$srv_version" "$srv_name" "$srv_port"
                    fi
                fi
                ;;
            "refresh")
                continue
                ;;
            "back")
                clear
                return 0
                ;;
        esac

        read -r -p "Press Enter to continue..." _ || return 0
    done
}
