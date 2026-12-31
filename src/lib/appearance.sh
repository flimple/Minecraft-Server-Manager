#!/bin/bash

declare -rA MOTD_COLORS=([0]=30 [1]=34 [2]=32 [3]=36 [4]=31 [5]=35 [6]=33 [7]=37 [8]=90 [9]=94
    [a]=92 [b]=96 [c]=91 [d]=95 [e]=93 [f]=97)
declare -rA MOTD_STYLES=([l]=1 [m]=9 [n]=4 [o]=3 [r]=0)

motd_decode() {
    jq -Rr '(. as $raw | try ("\"" + $raw + "\"" | fromjson) catch $raw)
        | split("\n")[:2] | map(gsub("[[:cntrl:]]"; "")) | join("\n")' <<< "$1"
}

motd_encode() {
    local text
    text=$(motd_decode "$1" | sed -E 's/&([0-9a-fk-or])/§\1/g' | jq -Rsa 'rtrimstr("\n")') || return 1
    printf '%s' "${text:1:${#text}-2}"
}

motd_preview() {
    local code
    local -a script=()
    if [ -n "$C_OFF" ]; then
        for code in "${!MOTD_COLORS[@]}"; do script+=(-e "s/§$code/"$'\e'"[0;${MOTD_COLORS[$code]}m/g"); done
        for code in "${!MOTD_STYLES[@]}"; do script+=(-e "s/§$code/"$'\e'"[${MOTD_STYLES[$code]}m/g"); done
    fi
    motd_decode "$1" | sed "${script[@]}" -e 's/§.//g' -e "s/\$/$C_OFF/"
}

_icon_ready() {
    [ "$(od -An -tx1 -N24 "$1" 2>/dev/null | tr -d ' \n')" = 89504e470d0a1a0a0000000d494844520000004000000040 ]
}

_icon_convert() {
    local file="$1" kind tool
    case "$(od -An -tx1 -N12 "$file" 2>/dev/null | tr -d ' \n')" in
        89504e47*)                kind=png ;;
        ffd8ff*)                  kind=jpeg ;;
        52494646????????57454250) kind=webp ;;
        *) ui_err "That is not a PNG, JPEG or WebP picture."; return 1 ;;
    esac
    _icon_ready "$file" && return 0
    tool=$(command -v magick || command -v convert) || {
        ui_err "The picture is not a 64x64 PNG. Resize it yourself, or let this app do it after: sudo apt install imagemagick"
        return 1
    }
    "$tool" "$kind:$file[0]" -background none -resize '64x64^' -gravity center -extent 64x64 "png32:$file.new" &&
        _icon_ready "$file.new" && mv -f "$file.new" "$file" && return 0
    ui_err "The picture could not be resized."
    return 1
}

icon_set() (
    dir="$1" source="$2"
    tmp=$(mktemp -d) || return 1
    trap 'rm -rf "$tmp"' EXIT
    if [[ "$source" =~ ^https?:// ]]; then
        if ! curl -fsSL --proto '=http,https' --connect-timeout 10 --max-time 60 --max-filesize 20971520 \
            -A "minecraft-server-manager/1.0" -o "$tmp/icon" "$source"; then
            ui_err "Could not download the picture."
            return 1
        fi
    elif ! cp -- "${source/#\~/$HOME}" "$tmp/icon" 2>/dev/null; then
        ui_err "There is no readable file at $source"
        return 1
    fi
    _icon_convert "$tmp/icon" || return 1
    [ ! -f "$dir/server-icon.png" ] || cp -f "$dir/server-icon.png" "$dir/server-icon.png.bak" || return 1
    cat "$tmp/icon" > "$dir/server-icon.png"
)

_appearance_header() {
    local -a lines
    mapfile -t lines < <(motd_preview "$motd")
    display_sub_title "Appearance"
    open_box
    box_row "server" "$name"
    box_row "motd" "${lines[0]:-(empty)}"
    [ -z "${lines[1]:-}" ] || box_row "" "${lines[1]}"
    box_row "icon" "$([ -f "$dir/server-icon.png" ] && echo "server-icon.png" || echo none)"
    close_box
    printf '  Restart the server to apply changes %s\n' "$note"
}

_appearance_motd() {
    local first
    ui_info "Colors: &0 to &9 and &a to &f. Styles: &l bold, &o italic, &n underlined, &m struck, &k random, &r normal."
    ui_info "Now: $(motd_decode "$motd" | sed 's/§/\&/g' | paste -sd'|')"
    ui_ask "First line (blank to cancel)"
    [ -n "$REPLY" ] || return 1
    first="$REPLY"
    ui_ask "Second line (blank for none)"
    motd=$(motd_encode "$first${REPLY:+\\n$REPLY}") && _open_srv_set_prop "$file" motd "$motd"
}

appearance_menu() {
    local dir="$1" name="$2" file="$1/server.properties" motd note=""
    local -a actions
    if [ ! -f "$file" ]; then
        ui_info "There is no server.properties yet, start the server once to generate it."
        ui_pause
        return 0
    fi
    while true; do
        motd=$(_servers_read_prop "$file" motd)
        actions=("Text — the message under the server name" "Icon — a picture file or link")
        [ -f "$dir/server-icon.png" ] && actions+=("Remove icon")
        nav_pick_list "$(_appearance_header)" -- "${actions[@]}" "Back" || return 0
        note=""
        echo ""
        case "${NAV_PICK_VALUE%% — *}" in
            Text) _appearance_motd || continue ;;
            Icon)
                ui_ask "Path or link of the picture (blank to cancel)"
                [ -n "$REPLY" ] || continue
                ui_spin "Setting the icon" icon_set "$dir" "$REPLY" || { ui_pause; continue; }
                ;;
            "Remove icon") mv -f "$dir/server-icon.png" "$dir/server-icon.png.bak" || { ui_pause; continue; } ;;
            Back) return 0 ;;
        esac
        note="${C_OK}√ saved${C_OFF}"
    done
}
