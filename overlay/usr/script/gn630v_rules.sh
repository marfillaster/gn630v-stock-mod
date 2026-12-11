# gn630v-stock-mod: the iptables INPUT rules the mod keeps at the top of the
# chain, in this order. Sourced by gn630v_ssh.sh. Written for the stock
# busybox 1.00 sh: no $((...)), no arrays; "pattern|rule" lines in a file.
#   1. accept tcp/22 from the LAN bridges
#   2. drop tcp/22 from anything else
#   with BLOCK_ISP_INBOUND=1 (build.sh --block-isp-inbound), for nas+ and ppp+
#   (the WAN interfaces):
#   3. drop new inbound TCP: TR-069 connection requests (7547), the web UI the
#      stock firewall opens to the management VLAN (80/443), and anything else
#   4. drop UDP 7547 (TR-069 connection requests over UDP)
# The patterns match lines of "iptables -nvL INPUT <n>".

RULES="${GN630V_RULES:-/tmp/gn630v.rules}"

write_rules() {
	{
		echo 'ACCEPT.*br+.*dpt:22|-i br+ -p tcp --dport 22 -j ACCEPT'
		echo 'DROP.*dpt:22|-p tcp --dport 22 -j DROP'
		if [ "$BLOCK_ISP_INBOUND" = 1 ]; then
			for i in nas+ ppp+; do
				echo "DROP.*tcp.*$i.*flags:|-i $i -p tcp --syn -j DROP"
				echo "DROP.*udp.*$i.*dpt:7547|-i $i -p udp --dport 7547 -j DROP"
			done
		fi
	} > "$RULES"
}

# true when every rule sits at its position at the top of INPUT
rules_ok() {
	n=1
	while IFS='|' read pat args; do
		iptables -nvL INPUT $n 2>/dev/null | grep -q "$pat" || return 1
		n=`expr $n + 1`
	done < "$RULES"
	return 0
}

# remove every copy of the rules, then insert them at the top in order
apply_rules() {
	while IFS='|' read pat args; do
		while iptables -D INPUT $args 2>/dev/null; do :; done
	done < "$RULES"
	n=1
	while IFS='|' read pat args; do
		iptables -I INPUT $n $args
		n=`expr $n + 1`
	done < "$RULES"
}
