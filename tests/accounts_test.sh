#!/bin/bash
source "$(dirname "$0")/common.sh"

accounts_ensure_admin || fail "create admin"
accounts_verify admin admin || fail "admin/admin"
[ "$(_accounts_get .users.admin.must_change)" = true ] || fail "the default password does not have to be changed"
accounts_set_password bob 'pa$$ word' || fail "create bob"
grep -q 'pa\$\$' "$ACCOUNTS_DB" && fail "the password is stored readable"
accounts_verify bob 'pa$$ word' || fail "sign in"
for user in nobody "" 'bob"' '../bob'; do accounts_verify "$user" "" && fail "signed in as '$user'"; done
accounts_verify bob "" && fail "an empty password was accepted"
[ "$(_accounts_get '.users | keys | join(" ")')" = "admin bob" ] || fail "a wrong username became an account: $(_accounts_get '.users | keys | join(" ")')"
[ "$(_accounts_get '.attempts | keys | join(" ")')" = "bob nobody" ] || fail "attempts: $(_accounts_get -c .attempts)"

_accounts_update '.users.ghost = {failed: 3}'
_accounts_clean
accounts_exists ghost && fail "an empty account was kept"
[ "$(_accounts_get .attempts.ghost.count)" = 3 ] && accounts_exists bob || fail "cleaning up empty accounts"
accounts_new nobody <<< $'password1\npassword1' > /dev/null || fail "adding an attempt as an account"
accounts_verify nobody password1 && [ "$(_accounts_get .attempts.nobody)" = null ] || fail "the added account"

one="$root/vanilla/one" two="$root/vanilla/two"
accounts_can bob "$one" see && fail "access by default"
accounts_toggle_perm bob "$one" start
accounts_can bob "$one" start && accounts_can bob "$one" see || fail "granting start"
accounts_can bob "$one" stop && fail "stop was not granted"
accounts_toggle_perm bob "$two" restart
DASH_USER=bob
dash_allows Restart "$two" || fail "restart is not allowed"
for action in Start Stop Command Logs; do dash_allows "$action" "$two" && fail "restart also gives $action"; done
DASH_USER=""
accounts_can bob "$two" start && fail "access leaks to another server"
DASH_USER=bob
dash_allows Start "$one" || fail "start is not allowed"
for action in Stop Restart Command Console Settings Memory Mods Backup Properties Players Logs Unknown; do
    dash_allows "$action" "$one" && fail "$action is allowed"
done
DASH_USER=""
accounts_set_password bob another-password
accounts_can bob "$one" start || fail "a new password removed the access"
accounts_toggle_perm bob "$one" see
accounts_can bob "$one" start && fail "start without see"
accounts_toggle_perm bob "$one" stop
accounts_forget_server "$one"
accounts_can bob "$one" stop && fail "access to a deleted server"

for i in 1 2 3 4 5; do accounts_verify bob wrong; done
accounts_verify bob another-password && fail "no lock after 5 wrong passwords"
accounts_verify admin admin || fail "the lock hit another account"
echo "OK"
