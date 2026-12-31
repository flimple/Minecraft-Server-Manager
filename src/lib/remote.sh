#!/bin/bash

declare -r REMOTE_USER="mcsm"
declare -r REMOTE_LOGIN="/usr/local/bin/mcsm-login"
declare -r REMOTE_SSHD="/etc/ssh/sshd_config.d/00-mcsm.conf"
declare -r REMOTE_SUDOERS="/etc/sudoers.d/mcsm"
declare -r REMOTE_NETS="100.64.0.0/10,fd7a:115c:a1e0::/48"

remote_label() {
    if [ ! -f "$REMOTE_SSHD" ]; then
        printf 'off, turn it on to let accounts sign in over Tailscale'
    else
        net_load
        printf 'on, ssh %s@%s' "$REMOTE_USER" "${NET_TAILSCALE:-(Tailscale is not connected)}"
    fi
}

_remote_sshd_config() {
    cat <<CONF
Match User $REMOTE_USER Address $REMOTE_NETS LocalAddress $1
    PasswordAuthentication yes
    PermitEmptyPasswords yes
    AuthenticationMethods any
    KbdInteractiveAuthentication no
    PubkeyAuthentication no
    DisableForwarding yes
    PermitUserRC no
    MaxSessions 1
    ClientAliveInterval 30
    ClientAliveCountMax 4
    ForceCommand $REMOTE_LOGIN
Match User $REMOTE_USER
    PasswordAuthentication no
    PermitEmptyPasswords no
    KbdInteractiveAuthentication no
    PubkeyAuthentication no
    DisableForwarding yes
    ForceCommand /bin/false
Match all
CONF
}

_remote_reload() {
    as_root systemctl try-reload-or-restart ssh.service 2>/dev/null || as_root systemctl try-reload-or-restart sshd.service
}

_remote_check() {
    local good="user=$REMOTE_USER,host=x,addr=$1,laddr=$1,lport=22" bad="user=$REMOTE_USER,host=x,addr=203.0.113.9,laddr=$1,lport=22"
    as_root sshd -t &&
        as_root sshd -T -C "$good" | grep -qx "permitemptypasswords yes" &&
        as_root sshd -T -C "$good" | grep -qxi "forcecommand $REMOTE_LOGIN" &&
        as_root sshd -T -C "$bad" | grep -qx "permitemptypasswords no" &&
        as_root sshd -T -C "user=root,host=x,addr=$1,laddr=$1,lport=22" | grep -qx "permitemptypasswords no"
}

remote_disable() {
    as_root rm -f "$REMOTE_SSHD" "$REMOTE_SUDOERS" || return 1
    _remote_reload
    if getent passwd "$REMOTE_USER" >/dev/null; then
        as_root pkill -KILL -u "$REMOTE_USER"
        sleep 0.5
        as_root userdel "$REMOTE_USER" || return 1
    fi
    as_root rm -f "$REMOTE_LOGIN"
}

remote_enable() {
    local owner app="$PWD/serv.sh" addresses first tmp
    owner=$(id -un)
    addresses=$(tailscale ip 2>/dev/null | paste -sd,)
    first="${addresses%%,*}"
    if [ -z "$addresses" ]; then
        ui_err "Tailscale is not connected. Install it and run: sudo tailscale up"
        return 1
    elif ! PATH="$PATH:/usr/sbin" command -v sshd >/dev/null || ! grep -qi '^Include /etc/ssh/sshd_config.d/' /etc/ssh/sshd_config; then
        ui_err "The OpenSSH server is needed: sudo apt install openssh-server"
        return 1
    elif [[ ! "$app" =~ ^[A-Za-z0-9\ ._/-]+$ || ! "$owner" =~ ^[A-Za-z0-9._-]+$ ]]; then
        ui_err "The folder of this app may only have letters, digits, spaces, dots, dashes and underscores."
        return 1
    elif [ ! -f "$REMOTE_SSHD" ] && getent passwd "$REMOTE_USER" >/dev/null; then
        ui_err "This machine already has a user named $REMOTE_USER."
        return 1
    fi

    accounts_ensure_admin || return 1
    if [ "$(_accounts_get '.users.admin.must_change')" = true ]; then
        ui_info "The admin account can open a normal terminal as $owner. Its password is now: admin"
        if accounts_ask_password; then
            accounts_set_password admin "$REPLY" || return 1
        else
            ui_err "Sign in as admin/admin right away and change it. Until then anyone on your Tailscale network can."
        fi
    fi

    tmp=$(mktemp -d) || return 1
    printf '#!/bin/bash\nexec sudo -n -u %q -- %q dashboard\n' "$owner" "$app" > "$tmp/login"
    printf '%s ALL=(%s) NOPASSWD: %s dashboard\n' "$REMOTE_USER" "$owner" "${app// /\\ }" > "$tmp/sudoers"
    _remote_sshd_config "$addresses" > "$tmp/sshd"
    if as_root visudo -cqf "$tmp/sudoers" &&
        as_root install -m 755 -o root -g root "$tmp/login" "$REMOTE_LOGIN" &&
        { getent passwd "$REMOTE_USER" >/dev/null ||
            as_root useradd --system --no-create-home --home-dir / --shell "$REMOTE_LOGIN" "$REMOTE_USER"; } &&
        as_root install -m 440 -o root -g root "$tmp/sudoers" "$REMOTE_SUDOERS" &&
        as_root install -m 644 -o root -g root "$tmp/sshd" "$REMOTE_SSHD" &&
        _remote_check "$first" && as_root passwd -d "$REMOTE_USER" >/dev/null && _remote_reload; then
        rm -rf "$tmp"
        ui_ok "Accounts can now sign in over Tailscale with: ssh $REMOTE_USER@$first"
        return 0
    fi
    rm -rf "$tmp"
    remote_disable
    ui_err "The SSH dashboard could not be set up. Everything was put back."
    return 1
}

remote_toggle() {
    if [ -f "$REMOTE_SSHD" ]; then
        nav_confirm_yn "Turn the SSH dashboard off?" n && remote_disable && ui_ok "The SSH dashboard is off."
        return
    fi
    ui_info "This adds a system user '$REMOTE_USER' that only opens the sign-in screen, and only over Tailscale."
    ui_info "Your own SSH logins do not change. It needs sudo."
    nav_confirm_yn "Turn it on?" && remote_enable
}
