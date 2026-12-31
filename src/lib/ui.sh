#!/bin/bash

mkdir -p data

_ui_load_flag() {
    local value=""
    [ -f "$1" ] && value=$(< "$1")
    [[ "$value" =~ ^[01]$ ]] || value=1
    printf '%s' "$value"
}

declare -i descriptions animations
descriptions=$(_ui_load_flag data/ui_desc.dat)
animations=$(_ui_load_flag data/ui_anim.dat)

C_TITLE="" C_SOIL="" C_BOX="" C_KEY="" C_OK="" C_ERR="" C_DIM="" C_SEL="" C_OFF=""
if [ -t 1 ] && [ -z "$NO_COLOR" ]; then
    C_TITLE=$'\e[1;32m' C_SOIL=$'\e[33m' C_BOX=$'\e[36m' C_KEY=$'\e[1;33m' C_OK=$'\e[32m'
    C_ERR=$'\e[1;31m' C_DIM=$'\e[2m' C_SEL=$'\e[1;7;32m' C_OFF=$'\e[0m'
fi

declare -i UI_COLS=80 UI_LINES=24
UI_OUT="" UI_PLAIN="" UI_PADDED="" UI_TEXT=""
DASH_USER=""

toggle_desc() {
    descriptions=$(( ! descriptions ))
    echo "$descriptions" > data/ui_desc.dat
}

toggle_anim() {
    animations=$(( ! animations ))
    echo "$animations" > data/ui_anim.dat
}

ui_is_tty() { [ -t 0 ] && [ -t 1 ]; }

ui_size() {
    local rows="" cols=""
    [ -t 1 ] || return 0
    read -r rows cols < <(stty size 2>/dev/null </dev/tty)
    UI_LINES=${rows:-24} UI_COLS=${cols:-80}
    (( UI_LINES > 0 )) || UI_LINES=24
    (( UI_COLS > 0 )) || UI_COLS=80
}

ui_enter() {
    ui_is_tty || return 0
    ui_size
    printf '\e[?1049h\e[?25l'
    trap ui_leave EXIT
}

ui_leave() { printf '\e[0m\e[?25h\e[?1049l'; }

ui_nap() {
    (( animations )) && ui_is_tty || return 0
    read -t 0 && return 0
    sleep "$1"
}

ui_clear() { [ -t 1 ] && printf '\e[H\e[2J'; return 0; }

ui_paint() {
    local -a lines
    local -i i last
    mapfile -t lines <<< "$1"
    last=$(( ${#lines[@]} < UI_LINES ? ${#lines[@]} : UI_LINES ))
    [ -n "${2:-}" ] && ui_clear
    printf '\e[H'
    for (( i = 0; i < last; i++ )); do
        (( i )) && printf '\n'
        printf '%s\e[K' "${lines[i]}"
        [ -n "${2:-}" ] && ui_nap 0.012
    done
    printf '\e[J'
}

ui_strip() {
    UI_PLAIN="$1"
    while [[ "$UI_PLAIN" =~ $'\e'\[[0-9\;]*m ]]; do
        UI_PLAIN="${UI_PLAIN/"${BASH_REMATCH[0]}"/}"
    done
}

ui_pad() {
    local text="$1" fill
    local -i width="$2"
    ui_strip "$text"
    if (( ${#UI_PLAIN} > width )); then
        text="${UI_PLAIN:0:width-1}…"
        UI_PLAIN="$text"
    fi
    printf -v fill '%*s' $(( width - ${#UI_PLAIN} )) ''
    UI_PADDED="$text$fill"
}

ui_private() {
    UI_TEXT="$1"
    [ -z "$DASH_USER" ] && return 0
    [ -n "$SRV_ROOT" ] && UI_TEXT="${UI_TEXT//"$SRV_ROOT"/…}"
    UI_TEXT="${UI_TEXT//"$PWD"/…}"
}

ui_ok()   { ui_private "$1"; printf '  %s√%s %s\n' "$C_OK" "$C_OFF" "$UI_TEXT"; }
ui_err()  { ui_private "$1"; printf '  %s! %s%s\n' "$C_ERR" "$UI_TEXT" "$C_OFF" >&2; }
ui_info() { ui_private "$1"; printf '  %s·%s %s\n' "$C_KEY" "$C_OFF" "$UI_TEXT"; }

ui_pause() {
    ui_is_tty || return 0
    printf '\n  %sPress any key to continue%s' "$C_DIM" "$C_OFF"
    nav_read_key >/dev/null
    echo ""
}

ui_ask() {
    local prompt="$1" default="${2:-}" rc
    REPLY=""
    [ -t 1 ] && printf '\e[?25h'
    printf '  %s%s%s' "$C_KEY" "$prompt" "$C_OFF"
    [ -n "$default" ] && printf ' %s[%s]%s' "$C_DIM" "$default" "$C_OFF"
    if [ -n "$DASH_USER" ]; then
        IFS= read -r -t 300 -n 1000 -p " : " REPLY
    else
        read -e -r -p " : " REPLY
    fi
    rc=$?
    REPLY="${REPLY//[[:cntrl:]]/}"
    [ -t 1 ] && printf '\e[?25l'
    REPLY="${REPLY:-$default}"
    return $rc
}

ui_ask_secret() {
    local rc
    printf '  %s%s%s : ' "$C_KEY" "$1" "$C_OFF"
    IFS= read -rs -t 300 -n 1000 REPLY
    rc=$?
    echo ""
    return $rc
}

ui_spin() {
    local message="$1" dir key rc frame
    local -a frames=("░  " "▒░ " "▓▒░" "█▓▒" "▓█▓" "▒▓█" "░▒▓" " ░▒" "  ░")
    local -i tick=0 started=$SECONDS pid
    shift

    if ! ui_is_tty || (( ! animations )); then
        ui_info "$message..."
        UI_OUT=$("$@")
        return
    fi

    dir=$(mktemp -d) || return 1
    "$@" > "$dir/out" 2> "$dir/err" < /dev/null &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        frame="${frames[tick++ % ${#frames[@]}]}"
        printf '\r  %s%s%s %s %s%ds%s%s\e[K' "$C_OK" "$frame" "$C_OFF" "$message" \
            "$C_DIM" $(( SECONDS - started )) "${UI_SKIP:+  (any key to skip)}" "$C_OFF"
        if read -rsn1 -t 0.09 key && [ -n "${UI_SKIP:-}" ]; then
            kill "$pid" 2>/dev/null
            wait "$pid" 2>/dev/null
            printf '\r\e[K'
            rm -rf "$dir"
            return 3
        fi
    done
    wait "$pid"
    rc=$?
    printf '\r\e[K'
    if (( rc == 0 )); then ui_ok "$message"; else ui_err "$message: failed"; fi
    ui_private "$(< "$dir/err")"
    [ -n "$UI_TEXT" ] && printf '%s\n' "$UI_TEXT" >&2
    UI_OUT=$(< "$dir/out")
    rm -rf "$dir"
    return $rc
}

declare -i box_width=79

box_line() {
    local line
    printf -v line '%*s' $(( box_width - 2 )) ''
    printf '%s%s%s%s%s\n' "$C_BOX" "$1" "${line// /─}" "$2" "$C_OFF"
}

box_row() {
    local label
    ui_pad "$1" 13
    label="$UI_PADDED"
    ui_pad "${2:-}" $(( box_width - 18 ))
    printf '%s│%s %s%s%s %s %s│%s\n' "$C_BOX" "$C_OFF" "$C_KEY" "$label" "$C_OFF" "$UI_PADDED" "$C_BOX" "$C_OFF"
}

open_box() {
    box_width=$(( UI_COLS < 79 ? UI_COLS : 79 ))
    (( box_width < 30 )) && box_width=30
    box_line "┌" "┐"
}

close_box() { box_line "└" "┘"; }

_ui_figlet() {
    local font="$1" text="$2" art="" line color
    local -i n=0
    if (( UI_LINES >= 30 )) && command -v figlet >/dev/null 2>&1; then
        art=$(figlet -w "$UI_COLS" -f "$font" "$text" 2>/dev/null)
        (( $(wc -l <<< "$art") > 7 )) && art=""
    fi
    if [ -z "$art" ]; then
        printf '%s▀▄▀ %s%s\n' "$C_TITLE" "$text" "$C_OFF"
        return 0
    fi
    while IFS= read -r line; do
        [ -z "${line// /}" ] && continue
        color="$C_TITLE"
        (( n++ >= 2 )) && color="$C_SOIL"
        printf '%s%s%s\n' "$color" "$line" "$C_OFF"
    done <<< "$art"
}

display_title() { _ui_figlet slant "${1:-McSM}"; }

display_sub_title() { _ui_figlet small "${1:-Server Management}"; }
