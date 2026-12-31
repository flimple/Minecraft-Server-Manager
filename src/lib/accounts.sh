#!/bin/bash

declare -r ACCOUNTS_DB="data/accounts.json"
declare -ra ACCOUNT_PERMS=(see start stop restart console logs players mods properties backup)
declare -rA ACCOUNT_PERM_TEXT=(
    [see]="the server is on their dashboard"
    [start]="start the server"
    [stop]="stop the server"
    [restart]="restart the server while it runs or after a crash, without start or stop"
    [console]="send any command as the server, and read the log"
    [logs]="read the log, including the IPs of players"
    [players]="whitelist, kick and ban"
    [mods]="install and toggle mods or plugins. They can run any code on this machine"
    [properties]="change the common server.properties"
    [backup]="create backups"
)

_accounts_hash() {
    openssl passwd -6 ${2:+-salt "$2"} -stdin <<< "$1"
}

_accounts_get() {
    [ -f "$ACCOUNTS_DB" ] && jq -r "$@" "$ACCOUNTS_DB"
}

_accounts_update() (
    umask 077
    exec 9> "$ACCOUNTS_DB.lock" && flock 9 || return 1
    [ -s "$ACCOUNTS_DB" ] || echo '{"users":{}}' > "$ACCOUNTS_DB"
    jq "$@" "$ACCOUNTS_DB" > "$ACCOUNTS_DB.new" && mv -f "$ACCOUNTS_DB.new" "$ACCOUNTS_DB"
)

accounts_exists() { _accounts_get -e --arg user "$1" '.users | has($user)' >/dev/null; }

accounts_set_password() {
    local hash
    hash=$(_accounts_hash "$2") && [ -n "$hash" ] || return 1
    HASH="$hash" _accounts_update --arg user "$1" --argjson change "${3:-false}" \
        '.users[$user] = ({servers: {}} + (.users[$user] // {}) + {hash: env.HASH, must_change: $change, failed: 0, locked_until: 0})'
}

accounts_ensure_admin() {
    accounts_exists admin || accounts_set_password admin admin true
}

accounts_verify() {
    local user="$1" password="$2" hash="" salt
    if [[ "$user" =~ ^[a-z0-9_-]{1,32}$ ]]; then
        hash=$(_accounts_get --arg user "$user" '.users[$user] | select(.hash != null and .locked_until <= now) | .hash')
    fi
    salt=$(cut -d'$' -f3 <<< "$hash")
    if [ "$(_accounts_hash "$password" "${salt:-unknownuser}")" = "$hash" ] && [ -n "$hash" ]; then
        _accounts_update --arg user "$user" '.users[$user].failed = 0'
        return
    fi
    [[ "$user" =~ ^[a-z0-9_-]{1,32}$ ]] && _accounts_update --arg user "$user" --argjson counts "$([ -n "$hash" ] && echo true || echo false)" '
        .attempts[$user] = {count: ((.attempts[$user].count // 0) + 1), last: now}
        | .attempts |= (to_entries | sort_by(-.value.last) | .[:50] | from_entries)
        | if $counts and (.users | has($user)) then .users[$user] |= (.failed += 1
            | if .failed >= 5 then .failed = 0 | .locked_until = now + 300 else . end) else . end'
    return 1
}

_accounts_forget_attempt() {
    _accounts_update --arg user "$1" 'del(.attempts[$user])'
}

_accounts_clean() {
    _accounts_get -e 'any(.users[]; .hash == null)' >/dev/null || return 0
    _accounts_update 'reduce (.users | to_entries[] | select(.value.hash == null)) as $entry (.;
        .attempts[$entry.key] //= {count: ($entry.value.failed // 1), last: now} | del(.users[$entry.key]))'
}

accounts_can() {
    _accounts_get -e --arg user "$1" --arg dir "$2" --arg perm "$3" \
        '.users[$user].servers[$dir] // [] | index("see") != null and index($perm) != null' >/dev/null
}

accounts_toggle_perm() {
    _accounts_update --arg user "$1" --arg dir "$2" --arg perm "$3" '
        if .users | has($user) then .users[$user].servers |= (
            (.[$dir] // []) as $old
            | if $old | index($perm) then .[$dir] = $old - [$perm] else .[$dir] = $old + [$perm] end
            | if $perm != "see" and (.[$dir] | index($perm)) then .[$dir] = (.[$dir] + ["see"] | unique) else . end
            | if .[$dir] | index("see") then . else del(.[$dir]) end)
        else . end'
}

accounts_forget_server() {
    [ -f "$ACCOUNTS_DB" ] || return 0
    _accounts_update --arg dir "$1" 'del(.users[].servers[$dir])'
}

accounts_ask_password() {
    local first
    while true; do
        ui_ask_secret "New password, at least 8 characters (blank to cancel)"
        first="$REPLY"
        [ -z "$first" ] && return 1
        if (( ${#first} < 8 )); then
            ui_err "That is too short."
            continue
        fi
        ui_ask_secret "Repeat it"
        [ "$first" = "$REPLY" ] && return 0
        ui_err "The passwords are different."
    done
}

accounts_new() {
    local user="${1:-}"
    if [ -z "$user" ]; then
        ui_ask "Username, lowercase letters and digits (blank to cancel)"
        user="$REPLY"
    fi
    [ -z "$user" ] && return 1
    if [[ ! "$user" =~ ^[a-z0-9_-]{1,32}$ ]]; then
        ui_err "Use up to 32 lowercase letters, digits, dashes or underscores."
    elif accounts_exists "$user"; then
        ui_err "'$user' already exists."
    elif accounts_ask_password && accounts_set_password "$user" "$REPLY"; then
        ACCOUNT_NEW="$user"
        _accounts_forget_attempt "$user"
        ui_ok "Created '$user'."
        return 0
    fi
    ui_pause
    return 1
}

_accounts_perms_menu() {
    local user="$1" dir="$2" name="$3" perm
    local -i start=0
    local -a labels
    while true; do
        labels=()
        for perm in "${ACCOUNT_PERMS[@]}"; do
            if accounts_can "$user" "$dir" "$perm"; then labels+=("$perm — ● ${ACCOUNT_PERM_TEXT[$perm]}")
            else labels+=("$perm — ○ ${ACCOUNT_PERM_TEXT[$perm]}"); fi
        done
        NAV_START_INDEX=$start nav_pick_list "$(display_sub_title "Permissions")
  What $user can do with $name. Enter turns a permission on or off" -- "${labels[@]}" "Back" || return 0
        start=$NAV_PICK_INDEX
        (( start == ${#ACCOUNT_PERMS[@]} )) && return 0
        accounts_toggle_perm "$user" "$dir" "${ACCOUNT_PERMS[start]}" || { ui_err "Could not save."; ui_pause; }
    done
}

accounts_server_menu() {
    local dir="$1" name="$2" user perms
    local -a users labels
    _accounts_clean
    while true; do
        users=() labels=()
        while IFS=$'\t' read -r user perms; do
            users+=("$user")
            labels+=("$user — ${perms:-no access}")
        done < <(_accounts_get --arg dir "$dir" '.users | del(.admin) | to_entries[]
            | [.key, (.value.servers[$dir] // [] | join(", "))] | @tsv')
        nav_pick_list "$(display_sub_title "Access")
  Who can control $name from the SSH dashboard. The admin account can do everything" -- \
            "${labels[@]}" "New account — create one for this server" "Back" || return 0
        echo ""
        if (( NAV_PICK_INDEX < ${#users[@]} )); then
            user="${users[NAV_PICK_INDEX]}"
        elif (( NAV_PICK_INDEX == ${#users[@]} )); then
            accounts_new || continue
            user="$ACCOUNT_NEW"
        else
            return 0
        fi
        _accounts_perms_menu "$user" "$dir" "$name"
    done
}

_accounts_edit_menu() {
    local user="$1"
    local -a actions=("Password — set a new one")
    [ "$user" = admin ] || actions+=("Delete — remove the account and its access")
    nav_pick_list "$(display_sub_title "Accounts")
  $user" -- "${actions[@]}" "Back" || return 0
    echo ""
    case "${NAV_PICK_VALUE%% — *}" in
        Password)
            accounts_ask_password || return 0
            if accounts_set_password "$user" "$REPLY"; then ui_ok "Saved."; else ui_err "Could not save."; fi
            ui_pause
            ;;
        Delete)
            nav_confirm_yn "Delete the account '$user'?" n && _accounts_update --arg user "$user" 'del(.users[$user])'
            ;;
    esac
}

_accounts_attempts_menu() {
    local user text known
    local -a users labels actions
    while true; do
        users=() labels=()
        while IFS=$'\t' read -r user text; do
            users+=("$user")
            labels+=("$user — $text")
        done < <(_accounts_get '.users as $users | .attempts // {} | to_entries | sort_by(-.value.last)[]
            | [.key, "\(if $users[.key] then "wrong password" else "no such account" end), \(.value.count) times, last \(.value.last | strflocaltime("%Y-%m-%d %H:%M"))"] | @tsv')
        nav_pick_list "$(display_sub_title "Wrong Attempts")
  Failed sign-ins to the SSH dashboard$( (( ${#users[@]} )) || echo ". There are none")" 15 -- \
            "${labels[@]}" "Clear — forget all of them" "Back" || return 0
        echo ""
        if (( NAV_PICK_INDEX == ${#users[@]} )); then
            _accounts_update '.attempts = {}'
            continue
        elif (( NAV_PICK_INDEX > ${#users[@]} )); then
            return 0
        fi
        user="${users[NAV_PICK_INDEX]}"
        actions=("Add — create an account with this name")
        accounts_exists "$user" && actions=("Password — set a new one and unlock the account")
        nav_pick_list "$(display_sub_title "Wrong Attempts")
  $user" -- "${actions[@]}" "Dismiss — forget these attempts" "Back" || continue
        echo ""
        case "${NAV_PICK_VALUE%% — *}" in
            Add)
                accounts_new "$user" || continue
                ui_info "Give '$user' access to a server in the Settings of that server."
                ui_pause
                ;;
            Password)
                accounts_ask_password || continue
                if accounts_set_password "$user" "$REPLY" && _accounts_forget_attempt "$user"; then ui_ok "Saved."; else ui_err "Could not save."; fi
                ui_pause
                ;;
            Dismiss) _accounts_forget_attempt "$user" ;;
        esac
    done
}

accounts_menu() {
    local user count
    local -a users labels
    _accounts_clean
    while true; do
        users=() labels=()
        while IFS=$'\t' read -r user count; do
            users+=("$user")
            if [ "$user" = admin ]; then labels+=("admin — every server, and a normal terminal")
            else labels+=("$user — $count servers"); fi
        done < <(_accounts_get '.users | to_entries[] | [.key, (.value.servers | length)] | @tsv')
        nav_pick_list "$(display_sub_title "Accounts")
  Give an account access to a server in the Settings of that server" -- \
            "SSH dashboard — $(remote_label)" "New account" \
            "Wrong attempts — $(_accounts_get '.attempts // {} | length') names" "${labels[@]}" "Back" || return 0
        echo ""
        case "$NAV_PICK_INDEX" in
            0) remote_toggle; ui_pause ;;
            1) accounts_new && ui_pause ;;
            2) _accounts_attempts_menu ;;
            *) (( NAV_PICK_INDEX - 3 < ${#users[@]} )) || return 0
               _accounts_edit_menu "${users[NAV_PICK_INDEX - 3]}" ;;
        esac
    done
}
