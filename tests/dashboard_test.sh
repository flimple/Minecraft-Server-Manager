#!/bin/bash
source "$(dirname "$0")/common.sh"

screen() { tmux capture-pane -p -t =ui: 2>/dev/null; }
wait_for() {
    local -i i
    for (( i = 0; i < 150; i++ )); do screen | grep -qF -- "$1" && return 0; sleep 0.1; done
    screen
    fail "'$1' did not appear"
}
key() { tmux send-keys -t =ui: "$@"; }
number() { screen | sed -nE "s/^[^0-9]*([0-9]) +$1( .*)?$/\1/p" | head -n 1; }
closed() {
    local -i i
    for (( i = 0; i < 80; i++ )); do tmux has-session -t =ui 2>/dev/null || return 0; sleep 0.1; done
    return 1
}

make one vanilla 41081
make two vanilla 41082
one="$root/vanilla/one"
accounts_ensure_admin
accounts_set_password bob password1
for perm in start console properties; do accounts_toggle_perm bob "$one" "$perm"; done
start one vanilla 41081 || fail "start"
echo 0 > data/ui_anim.dat

bash serv.sh dashboard < /dev/null > /dev/null 2>&1 && fail "opened without a terminal"
tmux new-session -d -s ui -x 110 -y 45 "EDITOR='touch $work/escaped;' bash serv.sh dashboard"
wait_for "Username"
key bob Enter; wait_for "Password"
key wrong Enter; wait_for "Wrong username"
key bob Enter; sleep 1
key password1 Enter; wait_for "Signed in as bob"
screen | grep -q "two" && fail "a server without access is listed"
key 1; wait_for "RUNNING"
screen | grep -qE "Settings|Backup|Mods|Stop|Restart|Console|folder|public ip|$work" && fail "too much is shown: $(screen)"

key "$(number Command)"; wait_for "Command, without"
key 'say $(touch '"$work"'/escaped);'
key C-x C-e; sleep 0.3
key M-C-e; sleep 0.3
key Enter; wait_for "Press any key"
[ ! -e "$work/escaped" ] || fail "the prompt ran a command"
grep -qF 'got say $(touch' "$one/logs/msm.log" || fail "the command did not arrive"
screen | grep -qF "$work/env" && fail "the log shows the server folder"

accounts_toggle_perm bob "$one" stop
key Space; wait_for "Restart"
accounts_toggle_perm bob "$one" stop
key "$(number Stop)"; sleep 2
[ "$(state "$one")" = running ] || fail "a removed permission still works"
key Escape; wait_for "Signed in as bob"
key Escape
closed || fail "leaving the dashboard did not close it"
grep -q "bob .*Command" data/dashboard.log || fail "nothing was logged"

tmux new-session -d -s ui -x 110 -y 45 "bash serv.sh dashboard"
wait_for "Username"; key admin Enter; wait_for "Password"; key admin Enter
wait_for "Choose your own password"
key Enter
closed || fail "admin got in with the default password"
echo "OK"
