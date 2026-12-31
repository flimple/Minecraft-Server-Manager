#!/bin/bash
source "$(dirname "$0")/common.sh"

cat > "$work/bin/curl" <<'CURL'
#!/bin/bash
while (( $# )); do [ "$1" = -o ] && out="$2"; url="$1"; shift; done
case "$url" in
    *pack.zip*) printf 'PK\003\004pack' > "$out" ;;
    *page*)     printf '<html>' > "$out" ;;
    *)          exit 22 ;;
esac
CURL
chmod +x "$work/bin/curl"

make sur vanilla 41051
props="$root/vanilla/sur/server.properties"
before=$(< "$props")
for bad in "ftp://x/pack.zip" "https://x/pack.zip y" 'https://x/pack\.zip' https://x/page https://x/missing; do
    resource_pack_set "$props" "$bad" > /dev/null 2>&1 && fail "accepted $bad"
done
[ "$(< "$props")" = "$before" ] || fail "a refused pack changed server.properties"

resource_pack_set "$props" "https://x/pack.zip?a=1&b=2" > /dev/null || fail "set a pack"
[ "$(_servers_read_prop "$props" resource-pack)" = "https://x/pack.zip?a=1&b=2" ] || fail "link"
[ "$(_servers_read_prop "$props" resource-pack-sha1)" = "$(printf 'PK\003\004pack' | sha1sum | cut -d' ' -f1)" ] || fail "sha1"

printf data > "$work/sum"
_install_fetch() { cp "$work/sum" "$2"; }
_install_verified https://x "$(sha256sum < "$work/sum" | cut -d' ' -f1)" "$work/out" || fail "a valid sha256 was refused"
_install_verified https://x "$(printf bad | sha256sum | cut -d' ' -f1)" "$work/out2" 2> /dev/null && fail "a wrong sha256 was accepted"
echo "OK"
