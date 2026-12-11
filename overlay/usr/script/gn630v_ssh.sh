#!/bin/sh
# gn630v-stock-mod: Dropbear SSH on the LAN, public-key login only.
# Started in the background near the end of /usr/etc/init.d/rcS.
# Host keys and authorized_keys persist in /usr/ubifs/dropbear (the jffs2 that
# rcS mounts read-write); the image's /usr/etc/dropbear/authorized_keys seeds
# authorized_keys on first boot.

D=/usr/ubifs/dropbear
n=0
while ! grep -q ' /usr/ubifs ' /proc/mounts; do
	n=$((n + 1))
	if [ $n -ge 60 ]; then D=/tmp/dropbear; break; fi
	sleep 1
done
mkdir -p "$D"
chmod 700 "$D"
[ -s "$D/authorized_keys" ] || cp /usr/etc/dropbear/authorized_keys "$D/authorized_keys"
chmod 600 "$D/authorized_keys"
[ -s "$D/dropbear_ed25519_host_key" ] || /usr/bin/dropbearkey -t ed25519 -f "$D/dropbear_ed25519_host_key" >/dev/null 2>&1
[ -s "$D/dropbear_ecdsa_host_key" ] || /usr/bin/dropbearkey -t ecdsa -s 384 -f "$D/dropbear_ecdsa_host_key" >/dev/null 2>&1

start_dropbear() {
	/usr/sbin/dropbear -s -p 22 -D "$D" -P /tmp/dropbear.pid \
		-r "$D/dropbear_ed25519_host_key" -r "$D/dropbear_ecdsa_host_key"
}

# Stock rebuilds its iptables chains when its configuration changes, so keep
# one LAN accept rule for tcp/22 at the top of INPUT, and restart Dropbear if
# it exits.
RULE="-i br+ -p tcp --dport 22 -j ACCEPT"
while true; do
	pid=$(cat /tmp/dropbear.pid 2>/dev/null)
	if [ -z "$pid" ] || ! kill -0 "$pid" 2>/dev/null; then start_dropbear; fi
	if ! iptables -nvL INPUT 1 2>/dev/null | grep -q 'ACCEPT.*br+.*dpt:22'; then
		while iptables -D INPUT $RULE 2>/dev/null; do :; done
		iptables -I INPUT 1 $RULE
	fi
	sleep 60
done
