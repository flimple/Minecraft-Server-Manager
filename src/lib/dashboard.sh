#!/bin/bash

dash_allows() {
    local perm
    [ -z "$DASH_USER" ] && return 0
    case "$1" in
        Back)       return 0 ;;
        Restart)    accounts_can "$DASH_USER" "$2" restart ||
                        { accounts_can "$DASH_USER" "$2" start && accounts_can "$DASH_USER" "$2" stop; }
                    return ;;
        Logs)       accounts_can "$DASH_USER" "$2" logs || accounts_can "$DASH_USER" "$2" console; return ;;
        Command)    perm=console ;;
        Plugins)    perm=mods ;;
        Start|Stop|Players|Mods|Properties|Backup) perm="${1,,}" ;;
        *)          return 1 ;;
    esac
    accounts_can "$DASH_USER" "$2" "$perm"
}

dash_log() {
    [ -z "$DASH_USER" ] && return 0
    (umask 077; printf '%(%Y-%m-%d %H:%M:%S)T %s %s\n' -1 "$DASH_USER" "$1" >> data/dashboard.log)
}

_dash_login() {
    local -i i
    local user
    for (( i = 0; i < 3; i++ )); do
        ui_ask "Username" || return 1
        user="$REPLY"
        ui_ask_secret "Password" || return 1
        if accounts_verify "$user" "$REPLY"; then
            REPLY=""
            DASH_USER="$user"
            dash_log "signed in"
            return 0
        fi
        sleep 2
        ui_err "Wrong username or password, or too many attempts. An account is locked for 5 minutes after 5."
    done
    return 1
}

_dash_change_password() {
    accounts_ask_password && accounts_set_password "$DASH_USER" "$REPLY" && dash_log "changed the password"
}

_dash_user() {
    local i
    local -a labels picks
    while accounts_exists "$DASH_USER"; do
        servers_discover
        servers_load_sessions
        labels=() picks=()
        for i in "${!SRV_DIRS[@]}"; do
            accounts_can "$DASH_USER" "${SRV_DIRS[i]}" see || continue
            labels+=("${SRV_NAMES[i]} — $(servers_describe "$i")")
            picks+=("$i")
        done
        nav_pick_list "$(display_title "McSM")
  Signed in as $DASH_USER$( (( ${#picks[@]} )) || echo ". No server is shared with you yet")" 15 -- \
            "${labels[@]}" "Password — change your password" "Exit — close the connection" || return 0
        if (( NAV_PICK_INDEX < ${#picks[@]} )); then
            _servers_set_selection "${picks[NAV_PICK_INDEX]}"
            _open_srv_manage "$SRV_SEL_DIR" "$SRV_SEL_NAME" "$SRV_SEL_TYPE" "$SRV_SEL_VERSION" "$SRV_SEL_PORT"
        elif (( NAV_PICK_INDEX == ${#picks[@]} )); then
            echo ""
            _dash_change_password && { ui_ok "Saved."; ui_pause; }
        else
            return 0
        fi
    done
}

_dash_admin() {
    while nav_pick_list "$(display_title "McSM")
  Signed in as admin" -- "Manager — every server, account and setting" "Terminal — a normal shell" \
        "Exit — close the connection"; do
        case "$NAV_PICK_INDEX" in
            0) navigation_level=0; launch_navigation ;;
            1) ui_leave
               cd ~ || return 1
               exec bash -l ;;
            2) return 0 ;;
        esac
    done
}

dashboard_main() {
    if ! ui_is_tty; then
        echo "Connect with a terminal, without a command." >&2
        return 1
    fi
    trap '' TSTP
    ui_enter
    ui_clear
    display_title "McSM"
    echo ""
    DASH_USER=login
    _dash_login || return 1

    if [ "$(_accounts_get --arg user "$DASH_USER" '.users[$user].must_change')" = true ]; then
        ui_info "Choose your own password before you continue."
        _dash_change_password || return 1
    fi
    if [ "$DASH_USER" = admin ]; then
        DASH_USER=""
        _dash_admin
    else
        _dash_user
    fi
}
