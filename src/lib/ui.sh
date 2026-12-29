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
declare -r CONFIG_FILE="lib/server/nav_config.json"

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

open_box(){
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
    title="${1:-MINECRAFT}"
    title="${1^^}"
    printf '%s' "$C_TITLE"
    if command -v figlet >/dev/null 2>&1; then figlet -f slant "$title"; else echo "$title"; fi
    printf '%s' "$C_OFF"
    return 0
}

display_sub_title(){
    local sub="$1"
    sub="${1:-Server Management}"
    printf '%s' "$C_TITLE"
    if command -v figlet >/dev/null 2>&1; then figlet -f small "$sub"; else echo "$sub"; fi
    printf '%s' "$C_OFF"
    return 0
}

close_box() {
    box_line "└" "┘"
    return 0
}

# Crucial variables
declare -i navigation_level=0
declare -i last_nav_level=0
declare -A nav_commands=( 
    ["refresh"]=continue
    ["exit"]=break 
    ["servers"]="change_nav_level 1" 
    ["backups"]="change_nav_level 2" 
    ["options"]="change_nav_level 3" 
    ["menu"]="change_nav_level 0" 
    ["back"]="go_back_nav_level" 
    ["desc"]=toggle_desc
    ["descriptions"]=toggle_desc
    ["mods"]=install_mods
    ["create"]=create_server_menu
    ["open"]=open_server_menu
)
declare -r nav_commands

analyze_input() {
    local input="${1,,}"
    local resolved=""

    # 1. Exact match in nav_commands
    if [ -n "${nav_commands[$input]+x}" ]; then
        printf '%s\n' "${nav_commands[$input]}"
        return 0
    fi

    # 2. Match button name or abrv for the current navigation level
    if [ -f "$CONFIG_FILE" ] && command -v jq >/dev/null 2>&1; then
        resolved=$(jq -r --arg lvl "$navigation_level" --arg inp "$input" '
            .[$lvl].buttons // {}
            | to_entries[]
            | select(.key == $inp or ((.value.abrv // []) | index($inp) != null))
            | .key
        ' "$CONFIG_FILE" | head -n 1)
    fi

    if [ -n "$resolved" ] && [ -n "${nav_commands[$resolved]+x}" ]; then
        printf '%s\n' "${nav_commands[$resolved]}"
        return 0
    fi

    return 0
}

# Needs to be below the nav_level var
display_current_level() {
    # Preload actions
    mapfile -t pre_load_actions < <(jq -r --arg lvl "$navigation_level" '.[$lvl].button_pre_load_actions[]' "$CONFIG_FILE")
    for action in "${pre_load_actions[@]}"; do
        $action
    done

    # Buttons display
    local display description
    while IFS=$'\t' read -r display description; do
        (( descriptions )) || description=""
        box_row "$display" "$description"
    done < <(jq -r --arg lvl "$navigation_level" '.[$lvl].buttons[] | [.display, .description] | @tsv' "$CONFIG_FILE")

    # Postload actions
    mapfile -t post_load_actions < <(jq -r --arg lvl "$navigation_level" '.[$lvl].button_post_load_actions[]' "$CONFIG_FILE")
    for action in "${post_load_actions[@]}"; do
        $action
    done
    return 0
}

change_nav_level() {
    local new_level="$1"
    last_nav_level="$navigation_level"
    navigation_level="$new_level"
    return 0
}

go_back_nav_level() {
    local temp="$navigation_level"
    navigation_level="$last_nav_level"
    last_nav_level="$temp"
    return 0
}

launch_navigation() {
    # The first clear is for clearing the terminal completely before even starting the nav
    clear
    navigation_level=0

    local input="" command="" k desc

    while true; do
        # Default: arrow/WASD picker via lib/nav.sh (if loaded)
        if declare -F nav_pick_list >/dev/null 2>&1 && [ -f "$CONFIG_FILE" ] && command -v jq >/dev/null 2>&1; then
            local -a lvl_keys=() lvl_labels=()
            local header

            mapfile -t lvl_keys < <(jq -r --arg lvl "$navigation_level" '.[$lvl].buttons // {} | keys[]' "$CONFIG_FILE" 2>/dev/null)
            for k in "${lvl_keys[@]}"; do
                desc=$(jq -r --arg lvl "$navigation_level" --arg k "$k" '.[$lvl].buttons[$k].description // ""' "$CONFIG_FILE" 2>/dev/null)
                (( descriptions )) || desc=""
                if [ -n "$desc" ]; then
                    lvl_labels+=("$k — $desc")
                else
                    lvl_labels+=("$k")
                fi
            done

            if (( ${#lvl_keys[@]} > 0 )); then
                header=$(
                    display_current_level
                    printf '  %s(type c for command prompt)%s' "$C_KEY" "$C_OFF"
                )
                if nav_pick_list "$header" 10 -- "${lvl_labels[@]}"; then
                    input="${lvl_keys[$NAV_PICK_INDEX]}"
                else
                    # Esc/q: let the user type a command or abbreviation directly
                    display_current_level
                    read -r -p "> Enter a command [default : refresh] : " input || return 0
                    [ -z "$input" ] && input="refresh"
                fi

                if [ "${input,,}" = "c" ] || [ "${input,,}" = "cmd" ]; then
                    display_current_level
                    read -r -p "> Enter a command [default : refresh] : " input || return 0
                    [ -z "$input" ] && input="refresh"
                fi

                command=$(analyze_input "$input")
                if [ -z "$command" ]; then
                    echo "${C_ERR}The command '$input' is not available.${C_OFF}"
                    read -r -p "Press Enter to continue..." _ || return 0
                    continue
                fi
                $command
                continue
            fi
        fi

        # Fallback if nav_pick_list isn't loaded or config has no buttons
        display_current_level
        read -r -p "> Enter a command [default : refresh] : " input || return 0
        [ -z "$input" ] && input="refresh"

        command=$(analyze_input "$input")
        if [ -z "$command" ]; then
            echo "${C_ERR}The command '$input' is not available.${C_OFF}"
            continue
        fi
        $command
    done
    return 0
}