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

start_dropbear() {
	/usr/sbin/dropbear -F -E -s -p 22 -D "$D" \
		-r "$D/dropbear_ed25519_host_key" -r "$D/dropbear_ecdsa_host_key" 2>> $LOG &
	echo $! > /tmp/dropbear.pid
	log "dropbear started, pid $!"
}

# Stock rebuilds its iptables chains when its configuration changes, so keep
# one LAN accept rule for tcp/22 at the top of INPUT, and restart Dropbear if
# it exits.
RULE="-i br+ -p tcp --dport 22 -j ACCEPT"
first=1
while true; do
	pid=$(cat /tmp/dropbear.pid 2>/dev/null)
	if [ -z "$pid" ] || ! kill -0 "$pid" 2>/dev/null; then
		[ -n "$pid" ] && log "dropbear (pid $pid) exited, restarting"
		start_dropbear
	fi
	if ! iptables -nvL INPUT 1 2>/dev/null | grep -q 'ACCEPT.*br+.*dpt:22'; then
		while iptables -D INPUT $RULE 2>/dev/null; do :; done
		iptables -I INPUT 1 $RULE
		log "iptables: inserted LAN accept for tcp/22 (exit $?)"
	fi
	if [ $first = 1 ]; then
		sleep 5
		log "listening: $(netstat -ltn 2>/dev/null | grep -c ':22 ') socket(s) on :22; LAN: $(ifconfig 2>/dev/null | awk '/^br/ {printf "%s ", $1}')"
		log "INPUT head: $(iptables -nvL INPUT 2>/dev/null | awk 'NR>=3 && NR<=5 {$1=$1; printf "%s | ", $0}')"
		first=0
	fi
	sleep 60
done
