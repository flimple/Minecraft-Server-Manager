#!/bin/bash

declare -i descriptions=1
if [ ! -d "data/" ]; then
    create_folder "data/"
    echo 0 > "data/ui_desc.dat"
elif [ ! -f "data/ui_desc.dat" ]; then
    echo 1 > "data/ui_desc.dat"
else
    descriptions=$(< "data/ui_desc.dat")
    [[ "$descriptions" =~ ^[01]$ ]] || descriptions=1
fi
declare -r UI_CONFIG_FILE="${UI_CONFIG_FILE:-${NAV_CONFIG_FILE:-lib/server/nav_config.json}}"

# Only the 16 basic colors, the console of a server has no more. Off when piped or when NO_COLOR is set.
if [ -t 1 ] && [ -z "$NO_COLOR" ]; then
    C_TITLE=$'\e[1;32m' C_BOX=$'\e[36m' C_KEY=$'\e[1;33m' C_OK=$'\e[32m' C_ERR=$'\e[1;31m' C_OFF=$'\e[0m'
fi

toggle_desc() {
    descriptions=$(( ! descriptions ))
    echo "$descriptions" > "data/ui_desc.dat"
    return 0
}

display_app_title() {
    echo "┌────────────────────────────────────────────────────────┐"
    figlet -f slant "MINECRAFT"
    figlet -f small "Server Management"
    echo "└────────────────────────────────────────────────────────┘"
    return 0
}

declare -i box_width=79

# Usage: box_line <left corner> <right corner>
box_line() {
    local line
    printf -v line '%*s' $(( box_width - 2 )) ''
    echo "${C_BOX}$1${line// /─}$2${C_OFF}"
}

# Usage: box_row <label> [text]
box_row() {
    local -i text_width=$(( box_width - 20 ))
    printf '%s│%s %s%-16s%s%-*s %s│%s\n' "$C_BOX" "$C_OFF" "$C_KEY" "$1" "$C_OFF" \
        "$text_width" "${2:0:text_width}" "$C_BOX" "$C_OFF"
}

open_box() {
    local -i cols
    cols=$(tput cols 2>/dev/null)
    # Serial consoles report 0 columns.
    (( cols == 0 )) && cols=80
    box_width=$(( cols < 79 ? cols : 79 ))
    (( box_width < 30 )) && box_width=30
    box_line "┌" "┐"
    return 0
}

display_title() {
    local title="$1"
    title="${title:-MINECRAFT}"
    title="${title^^}"
    printf '%s' "$C_TITLE"
    if command -v figlet >/dev/null 2>&1; then figlet -f slant "$title"; else echo "$title"; fi
    printf '%s' "$C_OFF"
    return 0
}

display_sub_title() {
    local sub="$1"
    sub="${sub:-Server Management}"
    printf '%s' "$C_TITLE"
    if command -v figlet >/dev/null 2>&1; then figlet -f small "$sub"; else echo "$sub"; fi
    printf '%s' "$C_OFF"
    return 0
}

close_box() {
    box_line "└" "┘"
    return 0
}

display_current_level() {
    local cfg="$UI_CONFIG_FILE"
    local lvl="${navigation_level:-0}"
    local -a pre_load_actions=() post_load_actions=()
    local action display description

    clear
    # Preload actions
    mapfile -t pre_load_actions < <(jq -r --arg lvl "$lvl" '.[$lvl].button_pre_load_actions[]' "$cfg" 2>/dev/null)
    for action in "${pre_load_actions[@]}"; do
        $action
    done

    # Buttons display
    while IFS=$'\t' read -r display description; do
        (( descriptions )) || description=""
        box_row "$display" "$description"
    done < <(jq -r --arg lvl "$lvl" '.[$lvl].buttons[] | [.display, .description] | @tsv' "$cfg" 2>/dev/null)

    # Postload actions
    mapfile -t post_load_actions < <(jq -r --arg lvl "$lvl" '.[$lvl].button_post_load_actions[]' "$cfg" 2>/dev/null)
    for action in "${post_load_actions[@]}"; do
        $action
    done
    return 0
}