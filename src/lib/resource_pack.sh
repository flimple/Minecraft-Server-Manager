#!/bin/bash

_pack_sha1() {
    local file rc=1
    file=$(mktemp) || return 1
    if ! curl -fsSL --proto '=http,https' --connect-timeout 10 --max-time 600 --max-filesize 262144000 \
        -A "minecraft-server-manager/1.0" -o "$file" "$1"; then
        ui_err "Could not download the pack. Minecraft allows at most 250 MB."
    elif [ "$(head -c 2 "$file" | tr -d '\0')" != PK ]; then
        ui_err "That link does not lead to a zip file. Use the direct download link."
    else
        sha1sum < "$file" | cut -d' ' -f1
        rc=0
    fi
    rm -f "$file"
    return $rc
}

resource_pack_set() {
    local file="$1" url="$2"
    if [[ ! "$url" =~ ^https?://[^[:space:]\\]+$ ]]; then
        ui_err "The link must start with http:// or https://"
        return 1
    fi
    ui_spin "Checking the pack" _pack_sha1 "$url" || return 1
    _open_srv_set_prop "$file" resource-pack "$url" && _open_srv_set_prop "$file" resource-pack-sha1 "$UI_OUT"
}

_pack_header() {
    display_sub_title "Resource Pack"
    open_box
    box_row "server" "$name"
    box_row "pack" "${url:-none}"
    box_row "sha1" "${sha1:--}"
    box_row "required" "$required"
    close_box
    printf '  Restart the server to apply changes %s\n' "$note"
}

resource_pack_menu() {
    local file="$1/server.properties" name="$2" url sha1 required note=""
    local -a actions

    if [ ! -f "$file" ]; then
        ui_info "There is no server.properties yet, start the server once to generate it."
        ui_pause
        return 0
    fi

    while true; do
        url=$(_servers_read_prop "$file" resource-pack)
        url="${url//\\/}"
        sha1=$(_servers_read_prop "$file" resource-pack-sha1)
        required=no
        [ "$(_servers_read_prop "$file" require-resource-pack)" = true ] && required=yes
        actions=("Link — use the pack behind a direct download link")
        [ -n "$url" ] && actions+=("Refresh — the file behind the link has changed"
            "Required — turn away players who decline the pack" "Remove — stop sending a pack")
        actions+=("Back")

        nav_pick_list "$(_pack_header)" -- "${actions[@]}" || return 0
        note=""
        echo ""
        case "${NAV_PICK_VALUE%% — *}" in
            Link)
                ui_ask "Download link (blank to cancel)"
                [ -z "$REPLY" ] && continue
                resource_pack_set "$file" "$REPLY" || { ui_pause; continue; }
                ;;
            Refresh)  resource_pack_set "$file" "$url" || { ui_pause; continue; } ;;
            Required) _open_srv_set_prop "$file" require-resource-pack "$([ $required = yes ] && echo false || echo true)" ;;
            Remove)
                _open_srv_set_prop "$file" resource-pack "" && _open_srv_set_prop "$file" resource-pack-sha1 "" &&
                    _open_srv_set_prop "$file" require-resource-pack false
                ;;
            Back)     return 0 ;;
        esac
        if (( $? == 0 )); then note="${C_OK}√ saved${C_OFF}"; else note="${C_ERR}! Could not save.${C_OFF}"; fi
    done
}
