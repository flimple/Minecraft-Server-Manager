#!/bin/bash

declare -r PLAYIT_API="https://api.playit.gg"
declare -r PLAYIT_VERSION="2.1.1"
declare -r PLAYIT_DIR="data/playit"
declare -r PLAYIT_SECRET="$PLAYIT_DIR/playit.toml"
declare -r PLAYIT_AGENT="playitd-$PLAYIT_VERSION"
declare -r PLAYIT_SESSION="playit_agent"

_playit_api() {
    local response auth=""
    [ -f "$PLAYIT_SECRET" ] && auth="header = \"Authorization: Agent-Key $(< "$PLAYIT_SECRET")\""
    if ! response=$(curl -sS --proto '=https' --connect-timeout 10 --max-time 30 -A "minecraft-server-manager/1.0" \
        -H "Content-Type: application/json" -d "$2" -K - "$PLAYIT_API/$1" <<< "$auth"); then
        ui_err "playit could not be reached."
        return 1
    fi
    if ! jq -e '.status == "success"' <<< "$response" >/dev/null 2>&1; then
        ui_err "playit refused $1: $(jq -c '.data' <<< "$response" 2>/dev/null)"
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
    local code="$1" state secret
    local -i i
    for (( i = 0; i < 150; i++ )); do
        state=$(_playit_api claim/setup \
            "{\"code\":\"$code\",\"agent_type\":\"self-managed\",\"version\":\"playit $PLAYIT_VERSION\"}") || return 1
        case "$state" in
            '"UserAccepted"')
                secret=$(_playit_api claim/exchange "{\"code\":\"$code\"}" | jq -r '.secret_key // empty')
                [[ "$secret" =~ ^[0-9a-fA-F]+$ ]] || return 1
                (umask 077; printf '%s\n' "$secret" > "$PLAYIT_SECRET")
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
    jq -c --arg port "$1" '[.tunnels[] | select(.port_type != "udp")
        | select((first(.agent_config.fields[] | select(.name == "local_port") | .value)
            // (.display_address | split(":")[1])) == $port)]'
}

_playit_create() {
    _playit_api v1/tunnels/create "$(jq -n --arg agent "$1" --arg port "$2" --arg ip "$3" '{
        name: "mcsm-\($port)", enabled: true, alloc: null, firewall_id: null,
        ports: {type: "tunnel-type", details: "minecraft-java"},
        origin: {type: "agent", data: {agent_id: $agent, config: {fields: [
            {name: "local_ip", value: $ip}, {name: "local_port", value: $port}]}}}}')" >/dev/null
}

_playit_open() {
    local port="$1" ip="$2" run tunnels id reason="it is still being set up" changed=""
    local -i i
    for (( i = 0; i < 15; i++ )); do
        (( i )) && sleep 2
        run=$(_playit_api v1/agents/rundata '{}') || return 1
        tunnels=$(_playit_on_port "$port" <<< "$run") || return 1
        if jq -er 'first(.[] | select(.disabled_reason == null)) | .display_address' <<< "$tunnels"; then
            return 0
        fi
        id=$(jq -r '.[0].id // empty' <<< "$tunnels")
        [ -n "$id" ] && reason=$(jq -r '.[0].disabled_reason' <<< "$tunnels")
        [ -n "$changed" ] && continue
        changed=1
        if [ -n "$id" ]; then
            _playit_api tunnels/enable "{\"tunnel_id\":\"$id\",\"enabled\":true}" >/dev/null || return 1
        elif ! jq -e --arg name "mcsm-$port" 'any(.pending[]; .name == $name)' <<< "$run" >/dev/null; then
            _playit_create "$(jq -r '.agent_id' <<< "$run")" "$port" "$ip" || return 1
        fi
    done
    ui_err "The playit tunnel is not ready: $reason. See https://playit.gg/account"
    return 1
}

_playit_close() {
    local run ids id failed=0
    run=$(_playit_api v1/agents/rundata '{}') || return 1
    ids=$(_playit_on_port "$1" <<< "$run" | jq -r '.[] | select(.disabled_reason == null) | .id') || return 1
    for id in $ids; do
        _playit_api tunnels/enable "{\"tunnel_id\":\"$id\",\"enabled\":false}" >/dev/null || failed=1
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

playit_apply() {
    local dir="$1" port="$2" ip address=""
    if [ "$(_open_srv_meta "$dir" playit)" = true ]; then
        ip=$(_servers_read_prop "$dir/server.properties" server-ip)
        if [ ! -f "$PLAYIT_SECRET" ]; then
            ui_err "playit is not linked to an account. Turn it off and on again in Settings."
        elif _playit_agent_start && ui_spin "Opening the playit address" _playit_open "$port" "${ip:-127.0.0.1}"; then
            address="$UI_OUT"
        else
            ui_err "The server starts without a playit address."
        fi
    elif [ -f "$PLAYIT_SECRET" ] && ! _playit_close "$port"; then
        ui_err "Could not make sure that playit is closed for port $port. An old playit address may still work."
    fi
    [ "$address" = "$(_open_srv_meta "$dir" playit_address)" ] && return 0
    _open_srv_set_meta "$dir" playit_address "\"$address\""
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

playit_toggle() {
    local dir="$1" code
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
        code=$(od -An -N5 -tx1 /dev/urandom | tr -d ' \n')
        ui_info "Open this link and approve it: https://playit.gg/claim/$code"
        UI_SKIP=1 ui_spin "Waiting for your approval" _playit_claim "$code" || return 1
    fi
    _open_srv_set_meta "$dir" playit true || return 1
    ui_ok "playit is on. Start or restart the server to get its address."
}
