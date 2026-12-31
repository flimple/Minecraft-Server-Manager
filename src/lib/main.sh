#!/bin/bash

declare -i navigation_level=0
declare -r NAV_CONFIG_FILE="lib/server/nav_config.json"

declare -rA nav_commands=(
    [open]="open_server_menu"
    [create]="create_server_menu"
    [mods]="install_mods"
    [backups]="backups_menu"
    [stop-all]="stop_all_servers"
    [accounts]="accounts_menu"
    [guard]="guard_menu"
    [delete]="delete_server_menu"
    [options]="change_nav_level 1"
    [back]="change_nav_level 0"
    [desc]="toggle_desc"
    [anim]="toggle_anim"
)

change_nav_level() { navigation_level="$1"; }

_nav_header() {
    local dir running=0 disk
    if (( navigation_level == 1 )); then
        display_sub_title "Options"
        open_box
        box_row "descriptions" "$( (( descriptions )) && echo on || echo off )"
        box_row "animations" "$( (( animations )) && echo on || echo off )"
        close_box
        return 0
    fi

    display_title "McSM"
    servers_load_sessions
    for dir in "${SRV_DIRS[@]}"; do
        servers_state "$dir"
        [ "$SRV_STATE" = running ] && running=$(( running + 1 ))
    done
    disk=$(df -hP "$SRV_ROOT" 2>/dev/null | awk 'NR == 2 { print $4 }')
    open_box
    if (( running )); then
        box_row "servers" "${#SRV_DIRS[@]} total, ${C_OK}$(servers_pulse) $running running${C_OFF}"
    else
        box_row "servers" "${#SRV_DIRS[@]} total, none running"
    fi
    box_row "disk free" "${disk:-unknown}"
    box_row "folder" "$SRV_ROOT"
    close_box
}

launch_navigation() {
    local key display desc input
    local -i start=0 rc last_level=0
    local -a keys labels

    ui_enter
    while true; do
        servers_discover
        keys=() labels=()
        while IFS=$'\t' read -r key display desc; do
            keys+=("$key")
            (( descriptions )) && display+=" — $desc"
            labels+=("$display")
        done < <(jq -r --arg lvl "$navigation_level" '.[$lvl].buttons | to_entries[]
            | [.key, .value.display, .value.description] | @tsv' "$NAV_CONFIG_FILE")

        (( navigation_level == last_level )) || start=0
        last_level=$navigation_level
        NAV_START_INDEX=$start NAV_LIVE=_nav_header nav_pick_list "" -- "${labels[@]}"
        rc=$?
        if (( rc == 0 )); then
            start=$NAV_PICK_INDEX
            input="${keys[NAV_PICK_INDEX]}"
        elif (( navigation_level != 0 )); then
            input="back"
        else
            input="exit"
        fi
        [ "$input" = "exit" ] && return 0
        ${nav_commands[$input]}
    done
}
