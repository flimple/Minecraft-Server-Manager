#!/bin/bash

NET_CHECKED="" NET_TAILSCALE="" NET_PUBLIC=""

as_root() {
    if (( EUID == 0 )); then "$@"; else sudo "$@"; fi
}

net_load() {
    [ -n "$NET_CHECKED" ] && (( SECONDS - NET_CHECKED < 600 )) && return 0
    NET_CHECKED=$SECONDS
    NET_TAILSCALE=$(tailscale ip -4 2>/dev/null | head -n 1)
    NET_PUBLIC=$(curl -fs4 --proto '=https' --max-time 3 https://api.ipify.org 2>/dev/null)
    [[ "$NET_PUBLIC" =~ ^[0-9.]{7,15}$ ]] || NET_PUBLIC=""
}

net_rows() {
    local port="$1" playit="$2" tailscale="not connected" public="unknown"
    [ -n "$NET_TAILSCALE" ] && tailscale="$NET_TAILSCALE:$port"
    [ -n "$NET_PUBLIC" ] && public="$NET_PUBLIC:$port, if your router forwards TCP port $port"
    box_row "playit" "$playit"
    box_row "tailscale" "$tailscale"
    [ -n "$DASH_USER" ] || box_row "public ip" "$public"
}
