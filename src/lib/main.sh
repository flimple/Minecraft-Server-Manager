#!/bin/bash

declare -i navigation_level=0
declare -i last_nav_level=0
declare -r NAV_CONFIG_FILE="${NAV_CONFIG_FILE:-lib/server/nav_config.json}"

declare -A nav_commands=(
    ["refresh"]="NAV_FLOW=continue"
    ["exit"]="NAV_FLOW=break"
    ["servers"]="change_nav_level 1"
    ["backups"]="change_nav_level 2"
    ["options"]="change_nav_level 3"
    ["menu"]="change_nav_level 0"
    ["back"]="go_back_nav_level"
    ["desc"]="toggle_desc"
    ["descriptions"]="toggle_desc"
    ["mods"]="install_mods"
    ["create"]="create_server_menu"
    ["open"]="open_server_menu"
    ["delete"]="delete_server_menu"
    ["stop-all"]="stop_all_servers"
)
declare -r nav_commands

analyze_input() {
    local input="${1,,}"
    local resolved=""

    if [ -n "${nav_commands[$input]+x}" ]; then
        printf '%s\n' "${nav_commands[$input]}"
        return 0
    fi

    if [ -f "$NAV_CONFIG_FILE" ] && command -v jq >/dev/null 2>&1; then
        resolved=$(jq -r --arg lvl "$navigation_level" --arg inp "$input" '
            .[$lvl].buttons // {}
            | to_entries[]
            | select(.key == $inp or ((.value.abrv // []) | index($inp) != null))
            | .key
        ' "$NAV_CONFIG_FILE" | head -n 1)
    fi

    if [ -n "$resolved" ] && [ -n "${nav_commands[$resolved]+x}" ]; then
        printf '%s\n' "${nav_commands[$resolved]}"
        return 0
    fi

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
    navigation_level=0

    local input="" command="" NAV_FLOW=""
    local cached_lvl=-1 cached_desc=-1 cached_title=""
    local -a cached_keys=() cached_labels=()

    while true; do
        NAV_FLOW=""

        if declare -F nav_pick_list >/dev/null 2>&1 && [ -f "$NAV_CONFIG_FILE" ] && command -v jq >/dev/null 2>&1; then
            local -a lvl_keys=() lvl_labels=()
            local key display desc title_text
            local -i cur_desc="${descriptions:-1}"

            if (( navigation_level != cached_lvl || cur_desc != cached_desc )); then
                cached_keys=()
                cached_labels=()
                cached_title=$(jq -r --arg lvl "$navigation_level" '.[$lvl].name // .[$lvl].title // "MCSM"' "$NAV_CONFIG_FILE" 2>/dev/null)

                while IFS=$'\t' read -r key display desc; do
                    (( cur_desc )) || desc=""
                    # Strip leading config numbering (e.g. "0. back") so nav_pick_list owns 1..N.
                    display="${display#"${display%%[![:space:]]*}"}"
                    local num_prefix_re='^[0-9]+[.)][[:space:]]*(.*)$'
                    if [[ "$display" =~ $num_prefix_re ]]; then
                        display="${BASH_REMATCH[1]}"
                    fi
                    [ -z "$display" ] && display="$key"
                    cached_keys+=("$key")
                    if [ -n "$desc" ]; then
                        cached_labels+=("$display — $desc")
                    else
                        cached_labels+=("$display")
                    fi
                done < <(jq -r --arg lvl "$navigation_level" '
                    .[$lvl].buttons // {}
                    | to_entries[]
                    | [.key, (.value.display // .key), (.value.description // "")]
                    | @tsv
                ' "$NAV_CONFIG_FILE" 2>/dev/null)

                cached_lvl=$navigation_level
                cached_desc=$cur_desc
            fi

            lvl_keys=("${cached_keys[@]}")
            lvl_labels=("${cached_labels[@]}")
            title_text="$cached_title"

            if (( ${#lvl_keys[@]} > 0 )); then
                local menu_header
                menu_header="$(display_title "$title_text")"
                if nav_pick_list "$menu_header" 10 -- "${lvl_labels[@]}"; then
                    input="${lvl_keys[$NAV_PICK_INDEX]}"
                elif (( navigation_level != 0 )); then
                    go_back_nav_level
                    continue
                else
                    input="refresh"
                fi

                command=$(analyze_input "$input")
                if [ -z "$command" ]; then
                    echo "${C_ERR}The command '$input' is not available.${C_OFF}"
                    read -r -p "Press Enter to continue..." _ || return 0
                    continue
                fi
                eval "$command"
                case "$NAV_FLOW" in
                    break)
                        clear
                        echo "${C_KEY}Exited MCSM.${C_OFF}"
                        return 0
                        ;;
                    continue) continue ;;
                esac
                continue
            fi
        fi

        open_box
        display_current_level
        close_box
        read -r -p "> Enter a command [default : refresh] : " input || return 0
        [ -z "$input" ] && input="refresh"
        command=$(analyze_input "$input")
        if [ -n "$command" ]; then
            eval "$command"
            case "$NAV_FLOW" in
                break)    return 0 ;;
                continue) continue ;;
            esac
        fi
    done
}