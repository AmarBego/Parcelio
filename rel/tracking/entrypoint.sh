#!/bin/sh
set -eu

# Chromium and carrier adapters may read arbitrary remote content. Permit only
# public web traffic from this network namespace before dropping every
# capability and starting the tracking process as the unprivileged node user.
iptables -P FORWARD DROP
iptables -P OUTPUT DROP
iptables -A OUTPUT -o lo -j ACCEPT
iptables -A OUTPUT -d 127.0.0.11 -p udp --dport 53 -j ACCEPT
iptables -A OUTPUT -d 127.0.0.11 -p tcp --dport 53 -j ACCEPT

for blocked in \
  0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 \
  172.16.0.0/12 192.0.0.0/24 192.0.2.0/24 192.168.0.0/16 \
  198.18.0.0/15 198.51.100.0/24 203.0.113.0/24 224.0.0.0/4 240.0.0.0/4
do
  iptables -A OUTPUT -d "$blocked" -j DROP
done

# Carrier traffic is limited to ordinary HTTP and HTTPS after private and
# reserved ranges are dropped.
iptables -A OUTPUT -p tcp --dport 80 -j ACCEPT
iptables -A OUTPUT -p tcp --dport 443 -j ACCEPT

if ip6tables -L >/dev/null 2>&1; then
  ip6tables -P FORWARD DROP
  ip6tables -P OUTPUT DROP
  ip6tables -A OUTPUT -o lo -j ACCEPT
  ip6tables -A OUTPUT -d 2001:db8::/32 -j DROP
  ip6tables -A OUTPUT -d fc00::/7 -j DROP
  ip6tables -A OUTPUT -d fe80::/10 -j DROP
  ip6tables -A OUTPUT -d ff00::/8 -j DROP
  ip6tables -A OUTPUT -p tcp -d 2000::/3 --dport 80 -j ACCEPT
  ip6tables -A OUTPUT -p tcp -d 2000::/3 --dport 443 -j ACCEPT
fi

exec setpriv \
  --reuid=1000 \
  --regid=1000 \
  --clear-groups \
  --bounding-set=-all \
  --inh-caps=-all \
  --ambient-caps=-all \
  --no-new-privs \
  "$@"
