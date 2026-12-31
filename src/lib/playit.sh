#!/bin/bash

declare -r PLAYIT_API="https://api.playit.gg"
declare -r PLAYIT_VERSION="2.1.1"
declare -r PLAYIT_DIR="data/playit"
declare -r PLAYIT_SECRET="$PLAYIT_DIR/playit.toml"
declare -r PLAYIT_AGENT="playitd-$PLAYIT_VERSION"
declare -r PLAYIT_SESSION="playit_agent"
declare -r PLAYIT_AGENTS="$PLAYIT_DIR/agents"
declare -r PLAYIT_JQ='def local_port: first(.agent_config.fields[] | select(.name == "local_port") | .value)
    // (.display_address | split(":")[1]);'

_playit_explain() {
    case "$1" in
        *EmailMustBeVerified*|*RequiresVerifiedAccount*|*GuestAccountNotAllowed*)
            echo "Verify the email address of your playit account first: https://playit.gg/account" ;;
        *'"auth"'*)            echo "The key of this agent does not work anymore. Add the agent again in Settings, Playit, Agent." ;;
        *Premium*)             echo "This needs playit Premium." ;;
        *AgentVersionTooOld*|*'"validation"'*|*path-not-found*)
            echo "playit has changed and this app does not fit anymore. Update this app." ;;
        ""|*'"internal"'*)     echo "playit has a problem right now. Try again later." ;;
    esac
}

_playit_api() {
    local response auth="" data reason
    [ -f "$PLAYIT_SECRET" ] && auth="header = \"Authorization: Agent-Key $(< "$PLAYIT_SECRET")\""
    if ! response=$(curl -sS --proto '=https' --connect-timeout 10 --max-time 30 -A "minecraft-server-manager/1.0" \
        -H "Content-Type: application/json" -d "$2" -K - "$PLAYIT_API/$1" <<< "$auth"); then
        ui_err "playit could not be reached."
        return 1
    fi
    if ! jq -e '.status == "success"' <<< "$response" >/dev/null 2>&1; then
        data=$(jq -c '.data // empty' <<< "$response" 2>/dev/null)
        reason=$(_playit_explain "$data")
        [ -z "$reason" ] || ui_err "$reason"
        ui_err "playit refused $1: ${data:-no readable answer}"
        return 1
    fi
    jq -c '.data' <<< "$response"
}

_playit_install() {
    local arch sha256
    case "$(uname -m)" in
        x86_64)        arch=amd64   sha256=b7ec3d5894257881b47b0955f67c5e23961338c934e5fdbbabfe44ad9330eb09 ;;
        aarch64|arm64) arch=aarch64 sha256=99e3ad83e8c84976be530cd16f08edf952319cb4f3a3e84d2a2117e689c6373f ;;
        armv7l)        arch=armv7   sha256=0ecfa2fb75d829ee25a1f75a488fd45bb1d4828cd7b3a99092ea1257235be843 ;;
        i?86)          arch=i686    sha256=78dd23b3b40c1367d92768a477b7a6c4f4c1bfd79bf02a7bbd009094e9ad6c7e ;;
        *) ui_err "playit has no download for $(uname -m)."; return 1 ;;
    esac
    mkdir -p -m 700 "$PLAYIT_DIR" || return 1
    _install_verified "https://github.com/playit-cloud/playit-agent/releases/download/v$PLAYIT_VERSION/playit-linux-$arch" \
        "$sha256" "$PLAYIT_DIR/$PLAYIT_AGENT" && chmod u+x "$PLAYIT_DIR/$PLAYIT_AGENT"
}

_playit_need_agent() {
    [ -x "$PLAYIT_DIR/$PLAYIT_AGENT" ] || ui_spin "Downloading playit" _playit_install
}

_playit_claim() {
    local code="$1" target="$2" state secret
    local -i i
    for (( i = 0; i < 150; i++ )); do
        state=$(_playit_api claim/setup \
            "{\"code\":\"$code\",\"agent_type\":\"self-managed\",\"version\":\"playit $PLAYIT_VERSION\"}") || return 1
        case "$state" in
            '"UserAccepted"')
                secret=$(_playit_api claim/exchange "{\"code\":\"$code\"}" | jq -r '.secret_key // empty')
                [[ "$secret" =~ ^[0-9a-fA-F]+$ ]] || return 1
                (umask 077; printf '%s\n' "$secret" > "$target")
                return
                ;;
            '"UserRejected"')
                ui_err "The link was rejected in the browser."
                return 1
                ;;
        esac
        sleep 2
    done
    ui_err "Nobody approved the link in time."
    return 1
}

_playit_on_port() {
    jq -c --arg port "$1" "$PLAYIT_JQ"'[.tunnels[] | select(.port_type != "udp" and local_port == $port)]'
}

_playit_create() {
    _playit_api v1/tunnels/create "$(jq -n --arg agent "$1" --arg port "$2" --arg ip "$3" '{
        name: "mcsm-\($port)", enabled: true,
        protocol: {type: "tunnel-type", details: "minecraft-java"},
        endpoint: {type: "region", details: {region: "global", port: null}},
        origin: {type: "agent", data: {agent_id: $agent, config: {fields: [
            {name: "local_ip", value: $ip}, {name: "local_port", value: $port}]}}}}')" | jq -er '.id'
}

_playit_point() {
    _playit_api v1/tunnels/config "$(jq -c --arg port "$2" --arg ip "$3" '{tunnel_id: .id, new_agent_id: null,
        new_config: {fields: ([.agent_config.fields[] | select(.name != "local_ip" and .name != "local_port")]
            + [{name: "local_ip", value: $ip}, {name: "local_port", value: $port}])}}' <<< "$1")" >/dev/null
}

_playit_enable() {
    _playit_api tunnels/enable "{\"tunnel_id\":\"$1\",\"enabled\":$2}" >/dev/null
}

_playit_open() {
    local port="$1" ip="$2" wanted="${3:-}" taken="${4:-}" run tunnel id reason="it is still being set up" moved="" changed=""
    local -i i
    for (( i = 0; i < 15; i++ )); do
        (( i )) && sleep 2
        run=$(_playit_api v1/agents/rundata '{}') || return 1
        if [ -n "$wanted" ] && ! jq -e --arg id "$wanted" 'any(.tunnels[], .pending[]; .id == $id)' <<< "$run" >/dev/null; then
            wanted=""
        fi
        if [ -n "$wanted" ]; then
            tunnel=$(jq -c --arg id "$wanted" '.tunnels[] | select(.id == $id)' <<< "$run")
        else
            tunnel=$(_playit_on_port "$port" <<< "$run" | jq -c --arg taken "$taken" \
                'map(select(.id as $id | $taken | split(" ") | index($id) | not)) | sort_by(.disabled_reason != null)[0] // empty') || return 1
        fi
        if [ -z "$tunnel" ]; then
            if [ -z "$wanted$changed" ] && ! jq -e --arg name "mcsm-$port" --arg taken "$taken" \
                'any(.pending[]; .name == $name and (.id as $id | $taken | split(" ") | index($id) | not))' <<< "$run" >/dev/null; then
                _playit_create "$(jq -r '.agent_id' <<< "$run")" "$port" "$ip" >/dev/null || return 1
            fi
            changed=1
            continue
        fi
        id=$(jq -r '.id' <<< "$tunnel")
        reason=$(jq -r '.disabled_reason // "it is still being set up"' <<< "$tunnel")
        if [ "$(jq -r "$PLAYIT_JQ local_port" <<< "$tunnel")" != "$port" ]; then
            [ -n "$moved" ] || _playit_point "$tunnel" "$port" "$ip" || return 1
            moved=1
            continue
        fi
        if jq -e '.disabled_reason == null' <<< "$tunnel" >/dev/null; then
            [ -z "$wanted" ] || _playit_close "$port" "$wanted" || ui_err "Another tunnel to port $port may still be open."
            jq -r '.display_address' <<< "$tunnel"
            return 0
        fi
        [ -n "$changed" ] || _playit_enable "$id" true || return 1
        changed=1
    done
    ui_err "The playit tunnel is not ready: $reason. See https://playit.gg/account"
    return 1
}

_playit_close() {
    local run ids id failed=0
    run=$(_playit_api v1/agents/rundata '{}') || return 1
    ids=$(_playit_on_port "$1" <<< "$run" |
        jq -r --arg keep "${2:-}" '.[] | select(.disabled_reason == null and .id != $keep) | .id') || return 1
    for id in $ids; do
        _playit_enable "$id" false || failed=1
    done
    return $failed
}

_playit_agent_start() {
    _playit_need_agent || return 1
    tmux has-session -t "=$PLAYIT_SESSION" 2>/dev/null && return 0
    tmux new-session -d -s "$PLAYIT_SESSION" -c "$PWD/$PLAYIT_DIR" \
        "exec ./$PLAYIT_AGENT --secret-path playit.toml --socket-path playitd.sock --log-path playitd.log" || return 1
    sleep 3
    tmux has-session -t "=$PLAYIT_SESSION" 2>/dev/null && return 0
    ui_err "The playit agent stopped, see $PWD/$PLAYIT_DIR/playitd.log"
    return 1
}

playit_stop_unused() {
    local dir
    tmux has-session -t "=$PLAYIT_SESSION" 2>/dev/null || return 0
    servers_load_sessions
    for dir in "${!SRV_SESSIONS[@]}"; do
        [ -f "$dir/.msm.running" ] && [ -n "$(_open_srv_meta "$dir" playit_address)" ] && return 0
    done
    tmux kill-session -t "=$PLAYIT_SESSION"
}

_playit_taken() (
    servers_discover
    for dir in "${SRV_DIRS[@]}"; do
        [ "$dir" = "$1" ] || _open_srv_meta "$dir" playit_tunnel
    done | paste -sd' '
)

playit_apply() {
    local dir="$1" port="$2" ip address="" other online
    local -a others
    if [ "$(_open_srv_meta "$dir" playit)" = true ]; then
        ip=$(_servers_read_prop "$dir/server.properties" server-ip)
        if [ ! -f "$PLAYIT_SECRET" ]; then
            ui_err "playit has no agent. Pick one in Settings, Playit, Agent."
        elif _playit_agent_start && ui_spin "Opening the playit address" _playit_open "$port" "${ip:-127.0.0.1}" \
            "$(_open_srv_meta "$dir" playit_tunnel)" "$(_playit_taken "$dir")"; then
            address="$UI_OUT"
        else
            ui_err "The server starts without a playit address."
        fi
    elif [ -f "$PLAYIT_SECRET" ] && ! _playit_close "$port"; then
        ui_err "Could not make sure that playit is closed for port $port. An old playit address may still work."
    fi
    [ "$address" = "$(_open_srv_meta "$dir" playit_address)" ] ||
        _open_srv_set_meta "$dir" playit_address "\"$address\""
    [ -n "$address" ] && [ -n "$(_open_srv_meta "$dir" playit_tunnel)" ] || return 0
    mapfile -t others < <(_playit_users - "$address" | cut -f1 | grep -vxF -- "$dir")
    for other in "${others[@]}"; do
        online=$(_playit_online | grep -cxF -- "$other")
        _open_srv_set_meta "$other" playit_address '""'
        (( online )) && _playit_reapply "$other"
    done
    return 0
}

playit_label() {
    local dir="$1" state="$2" address enabled
    address=$(_open_srv_meta "$dir" playit_address)
    enabled=$(_open_srv_meta "$dir" playit)
    if [ "$enabled" = true ]; then
        if [ -n "$address" ]; then
            printf '%s' "$address"
        elif [ "$state" = running ]; then
            printf 'on, restart the server to apply'
        else
            printf 'on, the address is shown after the next start'
        fi
    elif [ "$state" = running ] && [ -n "$address" ]; then
        printf '%s, off after a restart' "$address"
    else
        printf 'off'
    fi
}

_playit_link() {
    local code
    mkdir -p -m 700 "$PLAYIT_DIR" && mkdir -p "$PLAYIT_AGENTS" || return 1
    code=$(od -An -N5 -tx1 /dev/urandom | tr -d ' \n')
    ui_info "Open this link and approve it: https://playit.gg/claim/$code"
    UI_SKIP=1 ui_spin "Waiting for your approval" _playit_claim "$code" "$PLAYIT_AGENTS/$1.toml"
}

_playit_activate() {
    (umask 077; cp "$PLAYIT_AGENTS/$1.toml" "$PLAYIT_SECRET.new") && mv -f "$PLAYIT_SECRET.new" "$PLAYIT_SECRET"
}

_playit_agents_load() {
    local file
    agents=() active=""
    for file in "$PLAYIT_AGENTS"/*.toml; do
        [ -f "$file" ] || continue
        file="${file##*/}"
        agents+=("${file%.toml}")
        [ -z "$active" ] && cmp -s "$PLAYIT_AGENTS/$file" "$PLAYIT_SECRET" && active="${file%.toml}"
    done
    [ -f "$PLAYIT_SECRET" ] && [ -z "$active" ] || return 0
    active=main
    [ -e "$PLAYIT_AGENTS/main.toml" ] && active="main-$(date +%s)"
    mkdir -p "$PLAYIT_AGENTS" && (umask 077; cp "$PLAYIT_SECRET" "$PLAYIT_AGENTS/$active.toml") || return 1
    agents+=("$active")
}

_playit_online() {
    local dir
    servers_load_sessions
    for dir in "${!SRV_SESSIONS[@]}"; do
        [ -f "$dir/.msm.running" ] && [ -n "$(_open_srv_meta "$dir" playit_address)" ] && printf '%s\n' "$dir"
    done
}

_playit_forget_address() {
    local dir
    servers_discover
    for dir in "${SRV_DIRS[@]}"; do
        [ -n "$(_open_srv_meta "$dir" playit_address)" ] || continue
        [ -z "${1:-}" ] || [ "$(_open_srv_meta "$dir" playit_address)" = "$1" ] || continue
        _open_srv_set_meta "$dir" playit_address '""'
    done
}

_playit_agent_stop() {
    tmux kill-session -t "=$PLAYIT_SESSION" 2>/dev/null
    _playit_forget_address
}

_playit_reapply() {
    local dir port
    for dir in "$@"; do
        port=$(_servers_read_prop "$dir/server.properties" server-port)
        playit_apply "$dir" "${port:-25565}"
    done
}

playit_agent_use() {
    local -a online
    mapfile -t online < <(_playit_online)
    _playit_activate "$1" || return 1
    _playit_agent_stop
    _playit_reapply "${online[@]}"
}

playit_agent_remove() {
    if [ "$1" = "$2" ]; then
        rm -f -- "$PLAYIT_SECRET" || return 1
        _playit_agent_stop
    fi
    rm -f -- "$PLAYIT_AGENTS/$1.toml"
}

_playit_agent_menu() {
    local agent="$1" active="$2" online
    local -a actions=()
    [ "$agent" = "$active" ] || actions+=("Use — switch every server to this agent")
    nav_pick_list "$(display_sub_title "Agent")
  $agent$([ "$agent" = "$active" ] && echo ", in use")" -- "${actions[@]}" "Remove — forget its key on this machine" "Back" || return 0
    echo ""
    online=$(_playit_online | wc -l)
    case "${NAV_PICK_VALUE%% — *}" in
        Use)
            if (( online )); then
                nav_confirm_yn "$online running servers get a new playit address, and players who use the old one are disconnected. Go on?" n || return 0
            fi
            if playit_agent_use "$agent"; then ui_ok "'$agent' is in use."; else ui_err "Could not switch the agent."; fi
            ui_pause
            ;;
        Remove)
            ui_info "The agent and its tunnels stay in your account. Delete them at https://playit.gg/account/agents"
            [ "$agent" = "$active" ] && (( online )) && ui_info "$online running servers lose their playit address."
            nav_confirm_yn "Remove '$agent' from this machine?" n || return 0
            playit_agent_remove "$agent" "$active" || { ui_err "Could not remove it."; ui_pause; }
            ;;
    esac
}

_playit_agent_add() {
    local name
    ui_ask "Name for the new agent (blank to cancel)"
    name="$REPLY"
    [ -z "$name" ] && return 0
    if [[ ! "$name" =~ ^[A-Za-z0-9_-]{1,32}$ ]]; then
        ui_err "Use letters, digits, dashes or underscores."
    elif [ -e "$PLAYIT_AGENTS/$name.toml" ]; then
        ui_err "'$name' already exists."
    elif _playit_link "$name"; then
        ui_ok "'$name' is linked. Pick it to switch to it."
        [ -f "$PLAYIT_SECRET" ] || _playit_activate "$name"
    fi
    ui_pause
}

_playit_agents_menu() {
    local agent active
    local -a agents labels
    while true; do
        _playit_agents_load
        labels=()
        for agent in "${agents[@]}"; do
            if [ "$agent" = "$active" ]; then labels+=("$agent — ● in use"); else labels+=("$agent — ○"); fi
        done
        nav_pick_list "$(display_sub_title "Agents")
  All servers use the same agent. Each agent has its own tunnels" -- \
            "${labels[@]}" "Add — link another agent or account" "Back" || return 0
        echo ""
        if (( NAV_PICK_INDEX < ${#agents[@]} )); then
            _playit_agent_menu "${agents[NAV_PICK_INDEX]}" "$active"
        elif (( NAV_PICK_INDEX == ${#agents[@]} )); then
            _playit_agent_add
        else
            return 0
        fi
    done
}

_playit_users() (
    servers_discover
    for i in "${!SRV_DIRS[@]}"; do
        wanted=$(_open_srv_meta "${SRV_DIRS[i]}" playit_tunnel)
        address=$(_open_srv_meta "${SRV_DIRS[i]}" playit_address)
        if [ "$wanted" = "$1" ] || { [ -z "$wanted" ] && [ -n "$address" ] && [ "$address" = "$2" ]; }; then
            printf '%s\t%s\n' "${SRV_DIRS[i]}" "${SRV_NAMES[i]}"
        fi
    done
)

playit_tunnel_use() {
    local dir="$1" id="$2" other
    if [ -n "$id" ]; then
        while IFS=$'\t' read -r other _; do
            [ "$other" = "$dir" ] && continue
            [ "$(_open_srv_meta "$other" playit_tunnel)" = "$id" ] && _open_srv_set_meta "$other" playit_tunnel '""'
        done < <(_playit_users "$id" "")
    fi
    _open_srv_set_meta "$dir" playit_tunnel "\"$id\"" || return 1
    if _playit_online | grep -qxF -- "$dir"; then
        _playit_reapply "$dir"
    fi
}

playit_tunnel_delete() {
    local id="$1" address="$2" other
    _playit_api tunnels/delete "{\"tunnel_id\":\"$id\"}" >/dev/null || return 1
    while IFS=$'\t' read -r other _; do
        [ "$(_open_srv_meta "$other" playit_tunnel)" = "$id" ] && _open_srv_set_meta "$other" playit_tunnel '""'
    done < <(_playit_users "$id" "$address")
    [ -z "$address" ] || _playit_forget_address "$address"
}

_playit_tunnel_menu() {
    local dir="$1" name="$2" id="$3" title="$4" address="$5" proto="$6" others
    local -a actions=()
    others=$(_playit_users "$id" "$address" | awk -F'\t' -v dir="$dir" '$1 != dir { print $2 }' | paste -sd,)
    [ "$proto" = udp ] || actions+=("Use — make this the address of $name")
    nav_pick_list "$(display_sub_title "Tunnel")
  $title, ${address:-still being set up}${others:+, used by $others}" -- \
        "${actions[@]}" "Rename" "Delete — its address is gone for good" "Back" || return 0
    echo ""
    case "${NAV_PICK_VALUE%% — *}" in
        Use)
            if [ -n "$others" ]; then
                nav_confirm_yn "Take this address away from $others?" n || return 0
            fi
            if playit_tunnel_use "$dir" "$id"; then ui_ok "$name uses this tunnel."; else ui_err "Could not switch the tunnel."; fi
            ;;
        Rename)
            ui_ask "New name (blank to cancel)"
            [ -z "$REPLY" ] && return 0
            _playit_api tunnels/rename "$(jq -nc --arg id "$id" --arg name "$REPLY" '{tunnel_id: $id, name: $name}')" >/dev/null &&
                ui_ok "Renamed."
            ;;
        Delete)
            ui_info "Players who use ${address:-this tunnel} can no longer join${others:+. It is used by $others}."
            nav_confirm_yn "Delete this tunnel from your playit account?" n || return 0
            playit_tunnel_delete "$id" "$address" && ui_ok "Deleted. A server that used it gets a new address at its next start."
            ;;
        Back) return 0 ;;
    esac
    ui_pause
}

_playit_tunnel_new() {
    local dir="$1" port="$2" agent="$3" ip id
    ip=$(_servers_read_prop "$dir/server.properties" server-ip)
    id=$(_playit_create "$agent" "$port" "${ip:-127.0.0.1}") && [ -n "$id" ] && playit_tunnel_use "$dir" "$id"
}

_playit_tunnels_menu() {
    local dir="$1" name="$2" port="$3" run id title address to proto off wanted mark
    local -a ids titles addresses protos labels
    while true; do
        ui_clear
        ui_spin "Loading your tunnels" _playit_api v1/agents/rundata '{}' || { ui_pause; return 0; }
        run="$UI_OUT"
        wanted=$(_open_srv_meta "$dir" playit_tunnel)
        jq -e --arg id "$wanted" 'any(.tunnels[], .pending[]; .id == $id)' <<< "$run" >/dev/null || wanted=""
        ids=() titles=() addresses=() protos=() labels=()
        while IFS='|' read -r id title address to proto off; do
            ids+=("$id") titles+=("${title:-unnamed}") addresses+=("$address") protos+=("$proto")
            mark="○"
            [ "$id" = "$wanted" ] && mark="●"
            labels+=("${title:-unnamed} — $mark ${address:-still being set up}${to:+, to port $to}${off:+, closed}")
        done < <(jq -r "$PLAYIT_JQ"'def clean: map(. // "" | tostring | gsub("[|[:cntrl:]]"; " ")) | join("|");
            (.tunnels[] | [.id, .name, .display_address, local_port, .port_type, .disabled_reason] | clean),
            (.pending[] | [.id, .name, "", "", .port_type, ""] | clean)' <<< "$run")
        mark="○"
        [ -z "$wanted" ] && mark="●"
        nav_pick_list "$(display_sub_title "Tunnels")
  Which address should $name have? ● is chosen" 12 -- \
            "Automatic — $mark the tunnel that leads to port $port" "${labels[@]}" "New — create another tunnel for $name" "Back" || return 0
        echo ""
        if (( NAV_PICK_INDEX == 0 )); then
            playit_tunnel_use "$dir" "" || { ui_err "Could not save."; ui_pause; }
        elif (( NAV_PICK_INDEX <= ${#ids[@]} )); then
            id=$(( NAV_PICK_INDEX - 1 ))
            _playit_tunnel_menu "$dir" "$name" "${ids[id]}" "${titles[id]}" "${addresses[id]}" "${protos[id]}"
        elif (( NAV_PICK_INDEX == ${#ids[@]} + 1 )); then
            _playit_tunnel_new "$dir" "$port" "$(jq -r '.agent_id' <<< "$run")" && ui_ok "Created."
            ui_pause
        else
            return 0
        fi
    done
}

playit_menu() {
    local dir="$1" name="$2" port="$3" active
    local -a agents actions
    while true; do
        servers_refresh_state "$dir"
        _playit_agents_load
        if [ "$(_open_srv_meta "$dir" playit)" = true ]; then
            actions=("Turn off — close the public address at the next restart")
        else
            actions=("Turn on — give $name a public address")
        fi
        [ -n "$active" ] && actions+=("Tunnel — choose, create, rename or delete")
        nav_pick_list "$(display_sub_title "Playit"
            open_box
            box_row "server" "$name, port $port"
            box_row "address" "$(playit_label "$dir" "$SRV_STATE")"
            box_row "agent" "${active:-none}"
            close_box)" -- "${actions[@]}" "Agent — switch, add or remove" "Back" || return 0
        echo ""
        case "${NAV_PICK_VALUE%% — *}" in
            "Turn on"|"Turn off") playit_toggle "$dir" || ui_err "playit was not changed."; ui_pause ;;
            Tunnel) _playit_tunnels_menu "$dir" "$name" "$port" ;;
            Agent)  _playit_need_agent && _playit_agents_menu ;;
            Back)   return 0 ;;
        esac
    done
}

playit_toggle() {
    local dir="$1"
    if [ "$(_open_srv_meta "$dir" playit)" = true ]; then
        _open_srv_set_meta "$dir" playit false || return 1
        ui_ok "playit is off. A running server keeps its address until you restart it."
        return 0
    fi

    ui_info "playit gives the server a public address that anyone can join."
    ui_info "Its traffic takes a detour through playit, which adds some ping."
    ui_info "Players who join over Tailscale or your own network are not slowed down."
    if [ "$(_servers_read_prop "$dir/server.properties" online-mode)" = false ]; then
        ui_err "online-mode is off: anyone with the address can join under any name, even an operator's."
        nav_confirm_yn "Turn playit on anyway?" n || return 0
    fi
    _playit_need_agent || return 1
    if [ ! -f "$PLAYIT_SECRET" ]; then
        _playit_link main && _playit_activate main || return 1
    fi
    _open_srv_set_meta "$dir" playit true || return 1
    ui_ok "playit is on. Start or restart the server to get its address."
}
