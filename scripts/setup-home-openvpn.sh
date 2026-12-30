#!/usr/bin/env bash
# Ubuntu 22.04, OpenVPN 2.5. Run on the ECS as root, never on the Mac.
set -euo pipefail
umask 077
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
die() { echo "$*" >&2; exit 1; }
resume=false
if [[ ${1:-} == --resume ]]; then
    resume=true
    shift
fi
[[ $EUID == 0 && $# == 2 ]] || die "Usage: sudo bash $0 [--resume] PUBLIC_IPV4 SSH_USER"
endpoint=$1
owner=$2
[[ $endpoint =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || die "Invalid IP"
[[ $owner =~ ^[a-z_][a-z0-9_-]*$ ]] || die "Invalid SSH account"
id "$owner" >/dev/null || die "Unknown SSH account"
unit=openvpn-server@home.service
base=/etc/openvpn/server
dropin=/etc/systemd/system/$unit.d
rsa=/usr/share/easy-rsa/easyrsa
[[ -c /dev/net/tun && -x $rsa && -d $base ]] || die "Check TUN, OpenVPN and Easy-RSA"
for cmd in openvpn openssl ip ss iptables ip6tables sysctl systemctl; do
    command -v "$cmd" >/dev/null || die "Missing $cmd"
done
cd "$base"
if ! $resume; then
    for path in home home.conf "$dropin"; do
        [[ ! -e $path && ! -L $path ]] || die "$path exists. Refusing to overwrite."
    done
    [[ -z $(ss -Hlun 'sport = :1194') ]] || die "UDP 1194 in use"
    routes=$(ip -4 route show match 10.8.0.0/24; ip -4 route show root 10.8.0.0/24)
    if grep -qv '^default ' <<<"$routes" && [[ -n $routes ]]; then
        die "VPN network overlaps an existing route"
    fi
    ip link show tun-ha >/dev/null 2>&1 && die "tun-ha already exists"
    iptables -w -S >/dev/null
    ip6tables -w -S >/dev/null

    # Keep CA and private keys root-only. Only the address assignments need to be
    # readable after OpenVPN drops privileges. No dynamically assigned clients.
    mkdir home
    cd home
    export EASYRSA_PKI=$PWD/pki EASYRSA_BATCH=1
    "$rsa" init-pki
    "$rsa" --req-cn=Home-VPN-CA build-ca nopass
    "$rsa" build-server-full home-vpn nopass
    for device in mac iphone; do
        "$rsa" build-client-full "$device" nopass
        openssl verify -CAfile pki/ca.crt -purpose sslclient "pki/issued/$device.crt"
    done
    openssl verify -CAfile pki/ca.crt -purpose sslserver pki/issued/home-vpn.crt
    openvpn --genkey secret tls-crypt.key
    mkdir ccd
    echo 'ifconfig-push 10.8.0.2 255.255.255.0' >ccd/mac
    echo 'ifconfig-push 10.8.0.3 255.255.255.0' >ccd/iphone
    chmod 700 pki
    chmod 755 . ccd
    chmod 644 ccd/mac ccd/iphone

    # Filter in the kernel. OpenVPN's internal client-to-client forwarding
    # bypasses these rules. Never change the host-wide forwarding policy.
    cat >filter.sh <<'FILTER'
#!/bin/bash
set -eu
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
action=$1
rule() {
    tool=$1 chain=$2
    shift 2
    set -- -m comment --comment openvpn-home "$@"
    if "$tool" -w -C "$chain" "$@" 2>/dev/null; then
        if [ "$action" = stop ]; then "$tool" -w -D "$chain" "$@"; fi
    elif [ "$action" = tun-ha ]; then
        "$tool" -w -I "$chain" 1 "$@"
    fi
}
for fw in iptables ip6tables; do
    rule "$fw" INPUT -i tun-ha -j DROP
    rule "$fw" FORWARD -i tun-ha -j DROP
    rule "$fw" FORWARD -o tun-ha -j DROP
done
rule iptables FORWARD -i tun-ha -o tun-ha -p tcp -s 10.8.0.3 -d 10.8.0.2 --dport 8123 -m conntrack --ctstate NEW,ESTABLISHED -j ACCEPT
rule iptables FORWARD -i tun-ha -o tun-ha -p tcp -s 10.8.0.2 -d 10.8.0.3 --sport 8123 -m conntrack --ctstate ESTABLISHED -j ACCEPT
if [ "$action" = tun-ha ]; then
    sysctl -qw net.ipv4.conf.tun-ha.send_redirects=0
    sysctl -qw net.ipv4.conf.tun-ha.forwarding=1
fi
FILTER
    chmod 700 filter.sh
    mkdir -m 755 "$dropin"
    printf '[Service]\nExecStopPost=/etc/openvpn/server/home/filter.sh stop\n' >"$dropin/filter.conf"
    chmod 644 "$dropin/filter.conf"
    cat >../home.conf <<'SERVER'
dev tun-ha
proto udp4
port 1194
topology subnet
server 10.8.0.0 255.255.255.0 nopool
client-config-dir home/ccd
ccd-exclusive
max-routes-per-client 1
ca home/pki/ca.crt
cert home/pki/issued/home-vpn.crt
key home/pki/private/home-vpn.key
dh none
tls-crypt home/tls-crypt.key
tls-version-min 1.2
remote-cert-tls client
data-ciphers AES-256-GCM:AES-128-GCM
script-security 2
up /etc/openvpn/server/home/filter.sh
user nobody
group nogroup
keepalive 10 60
persist-key
persist-tun
verb 3
SERVER
    systemctl daemon-reload
else
    # Only finish an existing installation. Leave all keys and settings intact.
    for path in home.conf "$dropin/filter.conf" home/filter.sh home/tls-crypt.key \
                home/ccd/{mac,iphone} home/pki/ca.crt \
                home/pki/private/{mac,iphone,home-vpn}.key home/pki/issued/{mac,iphone,home-vpn}.crt; do
        [[ -f $path && -s $path ]] || die "Cannot resume: missing $path"
    done
    cd home
    openssl verify -CAfile pki/ca.crt -purpose sslclient pki/issued/{mac,iphone}.crt
fi

# OpenVPN 2.5 can notify systemd before the TUN interface and UDP socket exist.
vpn_ready() {
    local pid
    systemctl is-active --quiet "$unit" || return 1
    pid=$(systemctl show "$unit" -p MainPID --value) || return 1
    [[ $pid =~ ^[1-9][0-9]*$ ]] || return 1
    ip -o -4 addr show dev tun-ha 2>/dev/null | grep -Fq ' inet 10.8.0.1/24 ' || return 1
    [[ $(sysctl -n net.ipv4.conf.tun-ha.forwarding 2>/dev/null) == 1 ]] || return 1
    ss -Hlunp 'sport = :1194' | grep -Fq "pid=$pid,"
}

show_failure() {
    ip -br addr show tun-ha >&2 || true
    sysctl net.ipv4.conf.tun-ha.forwarding >&2 || true
    ss -Hlunp 'sport = :1194' >&2 || true
    journalctl -u "$unit" -n 30 --no-pager >&2 || true
    die "OpenVPN is not ready. After fixing the issue, run again with --resume."
}

if ! systemctl is-active --quiet "$unit"; then
    systemctl start "$unit" || show_failure
fi
deadline=$((SECONDS + 30))
until vpn_ready; do
    if (( SECONDS >= deadline )) || systemctl is-failed --quiet "$unit"; then
        show_failure
    fi
    sleep 1
done
ip -br addr show tun-ha
sysctl net.ipv4.conf.tun-ha.forwarding
ss -Hlun 'sport = :1194'
systemctl enable "$unit"

# Export only the two individual profiles, outside the server configuration.
out=$(mktemp -d /var/tmp/home-vpn.XXXXXXXX)
for device in mac iphone; do
    profile=$out/$device.ovpn
    cat >"$profile" <<CLIENT
client
dev tun
proto udp
remote $endpoint 1194
nobind
remote-cert-tls server
verify-x509-name home-vpn name
tls-version-min 1.2
CLIENT
    {
        echo '<ca>'
        cat pki/ca.crt
        echo '</ca>'
        echo '<cert>'
        openssl x509 -in "pki/issued/$device.crt"
        echo '</cert>'
        echo '<key>'
        cat "pki/private/$device.key"
        echo '</key>'
        echo '<tls-crypt>'
        cat tls-crypt.key
        echo '</tls-crypt>'
    } >>"$profile"
    chmod 600 "$profile"
    chown "$owner" "$profile"
done
chown "$owner" "$out"
cat <<DONE
在 Mac 的新终端执行以下命令，将配置保存在个人目录下：
umask 077
scp -r $owner@$endpoint:$out ~/
open ~/${out##*/}
确认已下载后，在 ECS 上清理临时副本：
rm -- $out/mac.ovpn $out/iphone.ovpn && rmdir -- $out
DONE
