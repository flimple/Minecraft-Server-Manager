#!/bin/bash
source "$(dirname "$0")/common.sh"
make sur vanilla 41071
sur="$root/vanilla/sur" props="$root/vanilla/sur/server.properties"

[ "$(motd_encode '&aHi "you" \o/')" = '\u00a7aHi \"you\" \\o/' ] || fail "encode: $(motd_encode '&aHi "you" \o/')"
[ "$(motd_encode 'R&D é\n&lTwo\nthree')" = 'R&D \u00e9\n\u00a7lTwo' ] || fail "two lines: $(motd_encode 'R&D é\n&lTwo\nthree')"
[ "$(motd_encode "$(motd_encode '&aHi "you"')")" = '\u00a7aHi \"you\"' ] || fail "an encoded text was encoded twice"
[ "$(motd_encode '\u001b[31mx')" = '[31mx' ] || fail "control characters are kept"
[ "$(motd_preview '\u00a7aHi\n\u00a7lyou')" = $'Hi\nyou' ] || fail "preview: $(motd_preview '\u00a7aHi\n\u00a7lyou')"
_open_srv_set_prop "$props" motd "$(motd_encode '&6A=b')"
grep -qxF 'motd=\u00a76A=b' "$props" || fail "the text in server.properties"

png() { printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR\0\0\0%b\0\0\0%b%s' "$1" "$1" "$2"; }
png '\x40' one > "$work/my icon.png"
png '\x20' small > "$work/small.png"
echo '<svg/>' > "$work/evil.png"
icon_set "$sur" "$work/my icon.png" || fail "a good icon"
cmp -s "$work/my icon.png" "$sur/server-icon.png" || fail "the icon was changed"
printf '#!/bin/bash\nexit 1\n' > "$work/bin/magick"; chmod +x "$work/bin/magick"
for bad in "$work/small.png" "$work/evil.png" "$work/none.png"; do
    icon_set "$sur" "$bad" 2> /dev/null && fail "accepted $bad"
done
cmp -s "$work/my icon.png" "$sur/server-icon.png" || fail "a refused icon replaced the old one"
echo "OK"
