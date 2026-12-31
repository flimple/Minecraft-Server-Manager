#!/bin/bash

_backup_dir() { printf '%s/backups/%s/%s' "$SRV_ROOT" "$2" "${1##*/}"; }

_backup_wait_saved() {
    local -i i offset="$2"
    for (( i = 0; i < 60; i++ )); do
        tail -c +"$(( offset + 1 ))" "$1" 2>/dev/null | grep -qE 'Saved the (game|world)' && return 0
        sleep 0.5
    done
    return 1
}

_backup_write() {
    local dir="$1" out="$2" session="$3" log="$1/logs/msm.log" rc=0
    local -i offset

    mkdir -p "${out%/*}" || return 1
    if [ -n "$session" ]; then
        offset=$(stat -c %s "$log" 2>/dev/null)
        tmux send-keys -t "=$session:" -l "save-off"
        tmux send-keys -t "=$session:" Enter
        tmux send-keys -t "=$session:" -l "save-all flush"
        tmux send-keys -t "=$session:" Enter
        if ! _backup_wait_saved "$log" "$offset"; then
            ui_err "The server did not confirm that it saved the world."
            rc=2
        fi
    fi
    if (( rc == 0 )); then
        tar -czf "$out.part" --exclude=./.msm.running --exclude=./.msm-run.sh -C "$dir" .
        rc=$?
        (( rc == 1 )) && [ -n "$session" ] && rc=0
    fi
    if [ -n "$session" ]; then
        tmux send-keys -t "=$session:" -l "save-on"
        tmux send-keys -t "=$session:" Enter
    fi
    if (( rc != 0 )); then
        rm -f "$out.part"
        return 1
    fi
    mv "$out.part" "$out"
}

backup_run() {
    local dir="$1" out session=""
    servers_refresh_state "$dir"
    [ "$SRV_STATE" = running ] && session="$SRV_SESSION"
    out="$(_backup_dir "$dir" "$2")/$(date +%Y-%m-%d_%H-%M-%S).tar.gz"
    ui_spin "Backing up ${dir##*/}" _backup_write "$dir" "$out" "$session" || return 1
    ui_info "$out ($(du -h "$out" | cut -f1))"
}

_backup_swap() {
    local archive="$1" dir="$2" tmp
    mkdir -p "$SRV_ROOT/temp" "${dir%/*}" || return 1
    tmp=$(mktemp -d "$SRV_ROOT/temp/restore.XXXXXX") || return 1
    mkdir "$tmp/new"
    if ! tar -xzf "$archive" -C "$tmp/new"; then
        rm -rf "$tmp"
        return 1
    fi
    if [ -d "$dir" ] && ! mv "$dir" "$tmp/old"; then
        rm -rf "$tmp/new"
        return 1
    fi
    if ! mv "$tmp/new" "$dir"; then
        [ -d "$tmp/old" ] && mv "$tmp/old" "$dir"
        return 1
    fi
    rm -rf "$tmp"
}

backup_restore() {
    local archive="$1" dir="$2" type="$3"
    servers_refresh_state "$dir"
    if [ "$SRV_STATE" != stopped ]; then
        ui_err "'${dir##*/}' is $SRV_STATE. Stop it before restoring a backup."
        return 1
    fi
    if [ -d "$dir" ]; then
        ui_info "The current files are backed up first, so this can be undone."
        backup_run "$dir" "$type" || return 1
    fi
    ui_spin "Restoring ${archive##*/}" _backup_swap "$archive" "$dir"
}

_backup_server_menu() {
    local dir="$1" type="$2" name="${1##*/}" folder archive
    local -a archives labels
    folder=$(_backup_dir "$dir" "$type")

    while true; do
        archives=() labels=()
        if [ -d "$dir" ]; then
            archives+=("") labels+=("New backup — back up $name now")
        fi
        while IFS= read -r archive; do
            archives+=("$archive")
            labels+=("$(basename "$archive" .tar.gz) — $(du -h "$archive" | cut -f1)")
        done < <(find "$folder" -maxdepth 1 -name '*.tar.gz' 2>/dev/null | sort -r)

        nav_pick_list "$(display_sub_title "Backups")
  $type/$name" 15 -- "${labels[@]}" || return 0
        archive="${archives[NAV_PICK_INDEX]}"
        if [ -z "$archive" ]; then
            echo ""
            backup_run "$dir" "$type"
            ui_pause
            continue
        fi

        nav_pick_list "$(display_sub_title "Backups")
  ${archive##*/}" -- "Restore — replace the files of $name with this backup" "Delete — remove this backup" "Back" || continue
        echo ""
        case "$NAV_PICK_INDEX" in
            0) nav_confirm_yn "Restore $name from this backup?" n && { backup_restore "$archive" "$dir" "$type"; ui_pause; } ;;
            1) nav_confirm_yn "Permanently delete this backup?" n && rm -f -- "$archive" ;;
        esac
    done
}

backups_menu() {
    local i folder rel
    local -a labels=() dirs=() types=()
    local -A known=()

    servers_discover
    for i in "${!SRV_DIRS[@]}"; do
        folder=$(_backup_dir "${SRV_DIRS[i]}" "${SRV_TYPES[i]}")
        known["$folder"]=1
        dirs+=("${SRV_DIRS[i]}") types+=("${SRV_TYPES[i]}")
        labels+=("${SRV_NAMES[i]} — ${SRV_TYPES[i]}, $(find "$folder" -maxdepth 1 -name '*.tar.gz' 2>/dev/null | wc -l) backups")
    done
    for folder in "$SRV_ROOT"/backups/*/*/; do
        folder="${folder%/}"
        [ -d "$folder" ] && [ -z "${known[$folder]:-}" ] || continue
        [ -n "$(find "$folder" -maxdepth 1 -name '*.tar.gz' -print -quit)" ] || continue
        rel="${folder#"$SRV_ROOT"/backups/}"
        dirs+=("$SRV_ROOT/servers/$rel") types+=("${rel%%/*}")
        labels+=("${rel#*/} — ${rel%%/*}, deleted server")
    done

    if (( ${#dirs[@]} == 0 )); then
        ui_clear
        display_sub_title "Backups"
        echo ""
        ui_info "There is nothing to back up yet."
        ui_pause
        return 0
    fi
    nav_pick_list "$(display_sub_title "Backups")" 15 -- "${labels[@]}" || return 0
    _backup_server_menu "${dirs[NAV_PICK_INDEX]}" "${types[NAV_PICK_INDEX]}"
}
