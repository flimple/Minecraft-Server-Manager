#!/bin/bash

nav_read_key() {
    local esc_timeout="${1:-0.25}" idle="${2:-}"
    local key rest ch seq rc

    IFS= read -rsn1 ${idle:+-t "$idle"} key
    rc=$?
    if (( rc > 128 )); then
        echo TICK
        return 0
    elif (( rc != 0 )); then
        echo ESC
        return 0
    fi

    if [[ "$key" == $'\x1b' ]]; then
        IFS= read -rsn1 -t "$esc_timeout" rest || { echo ESC; return 0; }
        [[ "$rest" == '[' || "$rest" == 'O' ]] || { echo OTHER; return 0; }
        seq=""
        while IFS= read -rsn1 -t 0.1 ch; do
            seq+="$ch"
            [[ "$ch" =~ [A-Za-z~] ]] && break
        done
        case "$seq" in
            *A) echo UP ;;
            *B) echo DOWN ;;
            *C) echo RIGHT ;;
            *D) echo LEFT ;;
            *)  echo OTHER ;;
        esac
        return 0
    fi

    case "$key" in
        ''|$'\n'|$'\r') echo ENTER ;;
        $'\t')          echo TAB ;;
        [wWkK])         echo UP ;;
        [sSjJ])         echo DOWN ;;
        [qQ])           echo ESC ;;
        *)              printf '%s\n' "$key" ;;
    esac
}

nav_hint() {
    local out="  "
    local -i used=2
    while (( $# )); do
        used=$(( used + ${#1} + ${#2} + 4 ))
        (( used > UI_COLS )) && break
        out+="${C_KEY}$1${C_OFF} ${C_DIM}$2${C_OFF}   "
        shift 2
    done
    printf '%s\n' "$out"
}

nav_row() {
    local label="$2" desc="$3"
    local -i number="$1" selected="$4" label_width="$5"
    local -i width=$(( UI_COLS < 100 ? UI_COLS - 3 : 97 ))
    local num

    printf -v num '%2d' "$number"
    ui_pad "$label" "$label_width"
    label="$UI_PADDED"
    ui_pad "$desc" $(( width - label_width - 9 > 1 ? width - label_width - 9 : 1 ))
    desc="$UI_PADDED"

    if (( selected )); then
        printf ' %s ► %s  %s  %s%s\n' "$C_SEL" "$num" "$label" "$desc" "$C_OFF"
    else
        desc="${desc//●/${C_OFF}${C_OK}●${C_OFF}${C_DIM}}"
        printf '    %s%s%s  %s  %s%s%s\n' "$C_KEY" "$num" "$C_OFF" "$label" "$C_DIM" "$desc" "$C_OFF"
    fi
}

_nav_render_list() {
    local -i i end label_width=0
    local -a labels=() descs=() head
    local item

    for item in "${items[@]}"; do
        labels+=("${item%% — *}")
        if [[ "$item" == *" — "* ]]; then descs+=("${item#* — }"); else descs+=(""); fi
        (( ${#labels[-1]} > label_width )) && label_width=${#labels[-1]}
    done
    (( label_width > UI_COLS - 14 )) && label_width=$(( UI_COLS - 14 ))

    mapfile -t head <<< "$header"
    fit=$(( UI_LINES - ${#head[@]} - 5 ))
    (( fit > visible )) && fit=$visible
    (( fit < 1 )) && fit=1
    (( idx < top )) && top=$idx
    (( idx >= top + fit )) && top=$(( idx - fit + 1 ))
    end=$(( top + fit < count ? top + fit : count ))

    frame="$header"$'\n\n'
    (( top > 0 )) && frame+="    ${C_DIM}▲ $top more${C_OFF}"
    frame+=$'\n'
    for (( i = top; i < end; i++ )); do
        frame+="$(nav_row $(( i + 1 )) "${labels[i]}" "${descs[i]}" $(( i == idx )) "$label_width")"$'\n'
    done
    (( end < count )) && frame+="    ${C_DIM}▼ $(( count - end )) more${C_OFF}"
    frame+=$'\n'"$(nav_hint "↑↓" move "1-$(( count < 9 ? count : 9 ))" pick Enter select Esc back)"
}

nav_pick_list() {
    local header="$1" key frame first=1
    local -i visible=10 count idx=${NAV_START_INDEX:-0} top=0 fit=0
    local -a items=()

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
    (( idx < count )) || idx=0

    while true; do
        ui_size
        if [ -n "${NAV_LIVE:-}" ]; then
            header=$("$NAV_LIVE") || return 2
        fi
        _nav_render_list
        ui_paint "$frame" "$first"
        first=""

        key=$(nav_read_key 0.25 "${NAV_LIVE:+1}")
        case "$key" in
            UP)    idx=$(( (idx - 1 + count) % count )) ;;
            DOWN)  idx=$(( (idx + 1) % count )) ;;
            ESC)   return 1 ;;
            [1-9]) (( key <= count )) || continue
                   idx=$(( key - 1 ))
                   _nav_render_list
                   ui_paint "$frame"
                   key=ENTER ;;
        esac
        if [ "$key" = ENTER ]; then
            C_SEL="$C_KEY" _nav_render_list
            ui_paint "$frame"
            ui_nap 0.07
            NAV_PICK_INDEX=$idx
            NAV_PICK_VALUE="${items[idx]}"
            return 0
        fi
    done
}

nav_confirm_yn() {
    local prompt="${1:-Confirm?}" key yes no
    local -i choice=0
    [ "${2:-y}" = n ] && choice=1

    while true; do
        yes="  Yes  " no="  No  "
        if (( choice == 0 )); then yes="$C_SEL$yes$C_OFF"; else no="$C_SEL$no$C_OFF"; fi
        printf '\r  %s  %s %s  %s(←→, y/n, Enter)%s' "$prompt" "$yes" "$no" "$C_DIM" "$C_OFF"

        key=$(nav_read_key)
        case "$key" in
            UP|DOWN|LEFT|RIGHT|TAB) choice=$(( ! choice )) ;;
            ENTER)                  echo ""; return $choice ;;
            [yY])                   echo ""; return 0 ;;
            [nN]|ESC)               echo ""; return 1 ;;
        esac
    done
}
