#!/bin/sh
# gn630v-stock-mod: Dropbear SSH on the LAN, public-key login only.
# Started in the background near the end of /usr/etc/init.d/rcS.
# Host keys and authorized_keys persist in /usr/ubifs/dropbear (the jffs2 that
# rcS mounts read-write); the image's /usr/etc/dropbear/authorized_keys seeds
# authorized_keys on first boot.
# Progress goes to /tmp/gn630v.log, which the stock web server shows at
# http://<ONT>/gn630v.txt (log in to the web UI first).

LOG=/tmp/gn630v.log
log() { echo "$(cut -d' ' -f1 /proc/uptime)s ssh: $*" >> $LOG; }
log "start ($(cat /usr/etc/gn630v-stock-mod.version 2>/dev/null))"

D=/usr/ubifs/dropbear
n=0
while ! grep -q ' /usr/ubifs ' /proc/mounts; do
	n=`expr $n + 1`   # no $((...)): the stock busybox sh is built without arithmetic
	if [ $n -ge 60 ]; then D=/tmp/dropbear; log "/usr/ubifs not mounted after 60 s, keys in $D"; break; fi
	sleep 1
done
mkdir -p "$D"
chmod 700 "$D"
[ -s "$D/authorized_keys" ] || cp /usr/etc/dropbear/authorized_keys "$D/authorized_keys"
chmod 600 "$D/authorized_keys"
log "authorized_keys: $(grep -c . "$D/authorized_keys" 2>/dev/null) key(s) in $D"
log "dropbear -V: $(/usr/sbin/dropbear -V 2>&1 | head -n 1) (exit $?)"
for t in ed25519 ecdsa; do
	f="$D/dropbear_${t}_host_key"
	[ -s "$f" ] && continue
	if [ $t = ecdsa ]; then out=$(/usr/bin/dropbearkey -t ecdsa -s 384 -f "$f" 2>&1); else out=$(/usr/bin/dropbearkey -t $t -f "$f" 2>&1); fi
	log "dropbearkey $t: exit $? $(echo "$out" | sed -n '$p')"
done

lan_ip() { ifconfig br0 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p'; }

# LAN only: Dropbear listens on br0's IPv4 address alone (no IPv6 listener),
# and INPUT drops tcp/22 from anything but the LAN bridges. Both are needed:
# Linux accepts packets for the LAN address on any interface, and the stock
# IPv4 INPUT policy is ACCEPT with no rule for port 22 on its WAN interfaces.
start_dropbear() {
	ip=$(lan_ip)
	if [ -z "$ip" ]; then log "br0 has no IPv4 address yet; not starting dropbear"; return 1; fi
	/usr/sbin/dropbear -F -E -s -p "$ip:22" -D "$D" \
		-r "$D/dropbear_ed25519_host_key" -r "$D/dropbear_ecdsa_host_key" 2>> $LOG &
	echo $! > /tmp/dropbear.pid
	echo "$ip" > /tmp/dropbear.ip
	log "dropbear started on $ip:22, pid $!"
}

ACCEPT_RULE="-i br+ -p tcp --dport 22 -j ACCEPT"
DROP_RULE="-p tcp --dport 22 -j DROP"
rules_ok() {
	iptables -nvL INPUT 1 2>/dev/null | grep -q 'ACCEPT.*br+.*dpt:22' &&
	iptables -nvL INPUT 2 2>/dev/null | grep -q 'DROP.*dpt:22'
}

# Stock rebuilds its iptables chains when its configuration changes, so every
# 10 s put the two rules back at the top of INPUT if they are gone, restart
# Dropbear if it exited, and move it if the LAN address changed.
first=1
while true; do
	pid=$(cat /tmp/dropbear.pid 2>/dev/null)
	if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && [ "$(lan_ip)" != "$(cat /tmp/dropbear.ip 2>/dev/null)" ]; then
		log "LAN address changed to $(lan_ip); restarting dropbear"
		kill "$pid"; sleep 1; pid=""
	fi
	if [ -z "$pid" ] || ! kill -0 "$pid" 2>/dev/null; then
		[ -n "$pid" ] && log "dropbear (pid $pid) exited, restarting"
		start_dropbear
	fi
	if ! rules_ok; then
		while iptables -D INPUT $ACCEPT_RULE 2>/dev/null; do :; done
		while iptables -D INPUT $DROP_RULE 2>/dev/null; do :; done
		iptables -I INPUT 1 $ACCEPT_RULE
		iptables -I INPUT 2 $DROP_RULE
		if rules_ok; then log "iptables: tcp/22 accepted from br+ and dropped from elsewhere"
		else log "iptables: could not put the tcp/22 rules at the top of INPUT"; fi
	fi
	if [ $first = 1 ]; then
		sleep 5
		log "listening: $(netstat -ltn 2>/dev/null | grep ':22 ' | awk '{printf "%s ", $4}')"
		log "INPUT head: $(iptables -nvL INPUT 2>/dev/null | awk 'NR>=3 && NR<=5 {$1=$1; printf "%s | ", $0}')"
		first=0
	fi
	sleep 10
done
