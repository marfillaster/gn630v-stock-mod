#!/bin/sh
# Exercise overlay/usr/script/gn630v_rules.sh against a fake iptables that keeps
# INPUT as a list of "iptables -nvL"-style lines. Run in a busybox container:
#   container run --rm -v "$PWD:/repo" docker.io/library/alpine:3.22 sh /repo/tests/test-rules.sh
set -u
T=$(mktemp -d); FAIL=0
export GN630V_RULES="$T/rules" CHAIN="$T/chain"
mkdir -p "$T/bin"; export PATH="$T/bin:$PATH"
cat > "$T/bin/iptables" <<'EOS'
#!/bin/sh
# fake: -nvL INPUT <n> | -I INPUT <n> <rule> | -D INPUT <rule>
show() { # rule args -> "0 0 TARGET PROT -- IN * 0.0.0.0/0 0.0.0.0/0 EXTRA"
	in='*'; p=all; x=''; t=''
	while [ $# -gt 0 ]; do case "$1" in
		-i) in=$2; shift ;; -p) p=$2; shift ;; -j) t=$2; shift ;;
		--dport) x="$x $p dpt:$2"; shift ;; --syn) x="$x tcp flags:0x17/0x02" ;;
	esac; shift; done
	echo "0 0 $t $p -- $in * 0.0.0.0/0 0.0.0.0/0$x"
}
touch "$CHAIN"
case "$1" in
-nvL) sed -n "${3}p" "$CHAIN" ;;
-I) n=$3; shift 3; line=$(show "$@"); awk -v n="$n" -v l="$line" 'NR==n{print l} {print} END{if (NR<n) print l}' "$CHAIN" > "$CHAIN.t"; mv "$CHAIN.t" "$CHAIN" ;;
-D) shift 2; line=$(show "$@"); grep -qxF "$line" "$CHAIN" || exit 1
    awk -v l="$line" 'd==0 && $0==l {d=1; next} {print}' "$CHAIN" > "$CHAIN.t"; mv "$CHAIN.t" "$CHAIN" ;;
esac
EOS
chmod 755 "$T/bin/iptables"
. /repo/overlay/usr/script/gn630v_rules.sh
ok() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; FAIL=1; fi; }
stock() { printf '%s\n' "0 0 DROP tcp -- nas1_1 * 0.0.0.0/0 0.0.0.0/0 tcp dpt:22666" "0 0 ACCEPT tcp -- nas0_0 * 0.0.0.0/0 0.0.0.0/0 tcp dpt:443" > "$CHAIN"; }

BLOCK_ISP_INBOUND=0; write_rules; stock
ok "flag off: 2 rules" '[ $(grep -c . "$RULES") = 2 ]'
ok "flag off: stock chain is not ok" '! rules_ok'
apply_rules
ok "flag off: rules ok after apply" 'rules_ok'
ok "flag off: stock rules kept below" '[ $(grep -c . "$CHAIN") = 4 ] && sed -n 3p "$CHAIN" | grep -q 22666'

BLOCK_ISP_INBOUND=1; write_rules
ok "flag on: 6 rules" '[ $(grep -c . "$RULES") = 6 ]'
ok "flag on: chain from flag-off is not ok" '! rules_ok'
apply_rules
ok "flag on: rules ok after apply" 'rules_ok'
ok "flag on: no duplicate SSH rules" '[ $(grep -c "dpt:22$" "$CHAIN") = 2 ]'
ok "flag on: ISP drops above the stock 443 accept" '[ $(grep -n "nas+.*flags" "$CHAIN" | cut -d: -f1) -lt $(grep -n "nas0_0.*dpt:443" "$CHAIN" | cut -d: -f1) ]'

stock; ok "stock rebuild (flush): not ok" '! rules_ok'; apply_rules; ok "re-applied after flush" 'rules_ok'
iptables -I INPUT 1 -i nas0_0 -p tcp --dport 80 -j ACCEPT
ok "stock rule inserted above ours: not ok" '! rules_ok'
apply_rules
ok "re-applied: ours on top again" 'rules_ok && sed -n 1p "$CHAIN" | grep -q "br+.*dpt:22"'
ok "re-applied: no duplicates" '[ $(grep -c "flags:" "$CHAIN") = 2 ] && [ $(grep -c "udp dpt:7547" "$CHAIN") = 2 ]'
echo "--- chain:"; cat "$CHAIN"
rm -rf "$T"
[ "$FAIL" = 0 ] && echo "all rules tests passed" || { echo "rules tests FAILED"; exit 1; }
