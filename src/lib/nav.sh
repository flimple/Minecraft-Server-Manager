#!/bin/bash

# Reads a single key, arrow sequence, WASD/Vim alias, or Enter.
# Echoes: UP | DOWN | ENTER | ESC | CHAR
nav_read_key() {
    local timeout="${1:-0.25}"
    local key rest seq

    IFS= read -rsn1 key || {
        printf 'ESC\n'
        return 0
    }

    if [[ "$key" == $'\x1b' ]]; then
        rest=""
        IFS= read -rsn1 -t "$timeout" rest || {
            printf 'ESC\n'
            return 0
        }

        if [[ "$rest" == '[' || "$rest" == 'O' ]]; then
            seq="$rest"
            local ch
            while IFS= read -rsn1 -t 0.1 ch; do
                seq+="$ch"
                if [[ "$ch" =~ [A-Za-z~] ]]; then
                    break
                fi
            done

            case "$seq" in
                '[A'|'OA'|'['*A) printf 'UP\n'; return 0 ;;
                '[B'|'OB'|'['*B) printf 'DOWN\n'; return 0 ;;
                *)               printf 'ESC\n'; return 0 ;;
            esac
        fi

        # Handle raw/non-standard arrow sequences if split across bytes
        case "$rest" in
            'A') printf 'UP\n'; return 0 ;;
            'B') printf 'DOWN\n'; return 0 ;;
            *)   printf 'ESC\n'; return 0 ;;
        esac
    fi

    case "$key" in
        ''|$'\n'|$'\r') printf 'ENTER\n' ;;
        $'\t')           printf 'TAB\n' ;;
        'w'|'W'|'k'|'K') printf 'UP\n' ;;
        's'|'S'|'j'|'J') printf 'DOWN\n' ;;
        'q'|'Q')         printf 'ESC\n' ;;
        *)               printf '%s\n' "$key" ;;
    esac
}

# Interactive scrollable list picker.
# Sets: NAV_PICK_INDEX (0-based), NAV_PICK_VALUE.
# Returns: 0 on Enter, 1 on Esc/q/empty.
# Usage: nav_pick_list "Header line" [visible_rows] -- item1 item2 ...
nav_pick_list() {
    local header="$1"
    local -i visible=10
    local -a items=()
    local -i count idx=0 top=0 i end
    local key

    shift
    if [[ "${1:-}" =~ ^[0-9]+$ ]]; then
        visible="$1"
        shift
    fi
    [ "${1:-}" = "--" ] && shift
    items=("$@")
    count=${#items[@]}

    NAV_PICK_INDEX=-1
    NAV_PICK_VALUE=""
    (( count == 0 )) && return 1

    while true; do
        clear
        [ -n "$header" ] && printf '%s\n\n' "$header"

        if (( idx < top )); then
            top=$idx
        elif (( idx >= top + visible )); then
            top=$((idx - visible + 1))
        fi
        end=$((top + visible))
        (( end > count )) && end=$count

        for (( i = top; i < end; i++ )); do
            if (( i == idx )); then
                printf '  %s> %2d. %s%s\n' "$C_OK" "$((i + 1))" "${items[i]}" "$C_OFF"
            else
                printf '    %s%2d.%s %s\n' "$C_KEY" "$((i + 1))" "$C_OFF" "${items[i]}"
            fi
        done

        printf '\n  %s[↑/↓ or W/S]%s move   %s[1-%d / Enter]%s run   %s[Esc/Q]%s cancel\n' \
            "$C_KEY" "$C_OFF" "$C_KEY" "$(( count < 9 ? count : 9 ))" "$C_OFF" "$C_KEY" "$C_OFF"

        key=$(nav_read_key)
        case "$key" in
            UP)
                if (( idx > 0 )); then
                    idx=$((idx - 1))
                else
                    idx=$((count - 1))
                fi
                ;;
            DOWN)
                if (( idx < count - 1 )); then
                    idx=$((idx + 1))
                else
                    idx=0
                fi
                ;;
            [1-9])
                local -i pick_idx=$((10#$key - 1))
                if (( pick_idx < count )); then
                    NAV_PICK_INDEX=$pick_idx
                    NAV_PICK_VALUE="${items[pick_idx]}"
                    return 0
                fi
                ;;
            ENTER)
                NAV_PICK_INDEX=$idx
                NAV_PICK_VALUE="${items[idx]}"
                return 0
                ;;
            ESC)
                return 1
                ;;
        esac
    done
}

# Yes/No selector using arrows/WASD + Enter (also accepts y/n).
# Returns: 0 for Yes, 1 for No.
nav_confirm_yn() {
    local prompt="${1:-Confirm?}"
    local -i choice=0 # 0 = Yes, 1 = No
    local key

    while true; do
        if (( choice == 0 )); then
            printf '\r  %s   %s[ Yes ]%s    No     (↑/↓ or W/S + Enter, y/n)' \
                "$prompt" "$C_OK" "$C_OFF"
        else
            printf '\r  %s     Yes     %s[ No ]%s   (↑/↓ or W/S + Enter, y/n)' \
                "$prompt" "$C_ERR" "$C_OFF"
        fi

        key=$(nav_read_key)
        case "$key" in
            UP|DOWN)       choice=$((!choice)) ;;
            ENTER)         echo ""; return $choice ;;
            'y'|'Y')       echo ""; return 0 ;;
            'n'|'N'|ESC)   echo ""; return 1 ;;
        esac
    done
}