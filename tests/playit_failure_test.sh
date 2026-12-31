#!/bin/bash
source "$(dirname "$0")/playit_common.sh"

make pub vanilla 41061
pub="$root/vanilla/pub"

_open_srv_set_meta "$pub" playit true
start pub vanilla 41061 || fail "a missing playit account blocked the start"
[ "$(playit_label "$pub" running)" = "on, restart the server to apply" ] || fail "label without an account: $(playit_label "$pub" running)"
_open_srv_stop "$pub" pub > /dev/null

[ "$(_open_srv_ram "$pub")" = 1024 ] || fail "the playit setting changed the memory"
_open_srv_set_meta "$pub" playit false
playit_toggle "$pub" < /dev/null > /dev/null || fail "linking an account"
[ "$(< "$PLAYIT_SECRET")$(_open_srv_meta "$pub" playit)" = 5ec7e7true ] || fail "the account was not saved"

touch "$api.down"
start pub vanilla 41061 || fail "an outage of playit blocked the start"
[ -z "$(_open_srv_meta "$pub" playit_address)" ] || fail "an address is shown during an outage"
echo "OK"
