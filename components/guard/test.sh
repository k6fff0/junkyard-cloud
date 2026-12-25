#!/bin/sh
# Tests jc-guard with real packets inside a throwaway privileged container, never on the real firewall:
#   docker run --rm --privileged -v "$PWD":/t:ro alpine:3.22 sh /t/test.sh
# Three "containers" (network namespaces) sit on two bridges, next to a pretend home network and internet.
set -eu
apk add --no-cache iptables iproute2 python3 >/dev/null
pass=0
ok() { pass=$((pass + 1)); }
no() { iptables -S; echo "FAIL: $*"; exit 1; }

ip addr flush dev eth0                       # the real docker0 has the same addresses as the pretend one below
echo 1 > /proc/sys/net/ipv4/ip_forward
iptables -N DOCKER-USER
iptables -A DOCKER-USER -j RETURN            # as some Docker versions leave it
iptables -A FORWARD -j DOCKER-USER

bridge() { ip link add "$1" type bridge; ip addr add "$2" dev "$1"; ip link set "$1" up; }
node() { # name bridge address gateway
  ip netns add "$1"; ip link add "v$1" type veth peer name eth0 netns "$1"
  ip link set "v$1" master "$2"; ip link set "v$1" up
  ip -n "$1" addr add "$3" dev eth0; ip -n "$1" link set eth0 up; ip -n "$1" link set lo up
  ip -n "$1" route add default via "$4"; }
bridge br-a 172.30.100.1/24; bridge br-b 172.30.101.1/24; bridge docker0 172.17.0.1/16
bridge lan0 192.168.1.2/24; bridge wan0 203.0.113.1/24
node n8n br-a 172.30.100.10/24 172.30.100.1
node other br-a 172.30.100.20/24 172.30.100.1
node vault br-b 172.30.101.5/24 172.30.101.1
node build docker0 172.17.0.9/16 172.17.0.1
node router lan0 192.168.1.1/24 192.168.1.2
node web wan0 203.0.113.9/24 203.0.113.1

cat > /tmp/listen.py <<'PY'
import socket, sys, threading
def serve(p):
    s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("0.0.0.0", p)); s.listen(50)
    while True: s.accept()[0].close()
for p in sys.argv[1:]: threading.Thread(target=serve, args=(int(p),)).start()
PY
python3 /tmp/listen.py 22 9000 &                                  # the server itself
for n in "other 80" "vault 80" "router 53 80" "web 443"; do
  set -- $n; ns=$1; shift; ip netns exec "$ns" python3 /tmp/listen.py "$@" & done
# the vault publishes 80 as 172.17.0.1:8222 and 8223, the way Docker does
for p in 8222 8223; do
  iptables -t nat -A PREROUTING -d 172.17.0.1 -p tcp --dport $p -j DNAT --to 172.30.101.5:80; done
sleep 1

try() { ip netns exec "$1" python3 -c "
import socket, sys
s = socket.socket(); s.settimeout(1)
try: s.connect(('$2', $3))
except Exception: sys.exit(1)"; }
open() { if try "$1" "$2" "$3"; then ok; else no "$1 -> $2:$3 must be open ($4)"; fi; }
shut() { if try "$1" "$2" "$3"; then no "$1 -> $2:$3 must be blocked ($4)"; else ok; fi; }

export JC_GUARD_ALLOW=/tmp/allow JC_ISOLATE_DIR=/tmp/isolate
mkdir -p $JC_ISOLATE_DIR
printf '# comment\n172.30.100.10 | 172.17.0.1 | 22 | jc-ops\r\n172.30.100.10|172.17.0.1|8222|no Enter at the end' > $JC_GUARD_ALLOW
printf 'BRIDGE=br-b\nSUBNET=172.30.101.0/24\nGATEWAY=172.17.0.1\nALLOW_HOST="any:9000"\n' > $JC_ISOLATE_DIR/vault.conf

# 1. before the guard everything is open: the checks below really test the guard
open other 172.17.0.1 22 "no guard yet"; open other 172.17.0.1 8222 "no guard yet"
open other 172.30.101.5 80 "no guard yet"; open other 192.168.1.1 80 "no guard yet"
open vault 203.0.113.9 443 "no guard yet"

sh /t/jc-guard | grep -q 'plus 3 listed' && ok || no "3 listed connections"
before=$(iptables -S)
sh /t/jc-guard >/dev/null
[ "$before" = "$(iptables -S)" ] && ok || no "running twice changes nothing"

# 2. what must keep working
open vault 203.0.113.9 443 "internet, until its line says no"; open other 203.0.113.9 443 "internet"; open n8n 172.30.100.20 80 "its own network"
open n8n 172.17.0.1 22 "listed"; open n8n 172.17.0.1 8222 "listed, published by another container"
open vault 172.17.0.1 9000 "an exception from its isolate file"; open build 192.168.1.1 53 "DNS for docker build"

# 3. what must be closed
shut other 172.17.0.1 22 "the server"; shut other 172.30.100.1 22 "the server by another address"
shut n8n 172.17.0.1 9000 "a port that is not listed"; shut n8n 172.17.0.1 8223 "a published port that is not listed"
shut other 172.17.0.1 8222 "listed for n8n only"; shut other 172.30.101.5 80 "another network"
shut n8n 172.30.101.5 80 "the same service by its inner address"; shut other 192.168.1.1 80 "the router"
shut vault 192.168.1.1 53 "DNS is for docker0 only"; shut build 192.168.1.1 80 "docker0 to the router"
shut build 172.17.0.1 22 "docker0 to the server"

# 4. a bad line is refused and the working rules stay as they were
now=$(iptables -S)
for bad in '172.30.100.10|172.17.0.1|22' '172.30.100.x|172.17.0.1|22|x' '172.30.100.10|172.17.0.0/16|22|x' \
           '172.30.100.10|172.17.0.1|22;80|x' '|172.17.0.1|22|x' '172.30.100.10|172.17.0.1||x' \
           '172.30.101.0/24|no-internet|443|x' '172.30.101.0/24|no-internet|-|' 'br-b|no-internet|-|x' '172.30.101.0/24|no-net|-|x'; do
  printf '172.30.100.10|172.17.0.1|22|good\n%s\n' "$bad" > $JC_GUARD_ALLOW
  if sh /t/jc-guard 2>/dev/null; then no "accepted: $bad"; else ok; fi
done
[ "$now" = "$(iptables -S)" ] && ok || no "a refused file must change nothing"

# 5. a removed line closes its connection
printf '172.30.100.10|172.17.0.1|8222|only this\n' > $JC_GUARD_ALLOW
sh /t/jc-guard >/dev/null
shut n8n 172.17.0.1 22 "its line was removed"; open n8n 172.17.0.1 8222 "still listed"

# 6. a network without internet: nothing goes out, listed connections (one is in its isolate file) and visitors still work
printf '172.30.101.0/24|no-internet|-|private files\n172.30.100.10|172.17.0.1|8222|its page\n' > $JC_GUARD_ALLOW
sh /t/jc-guard | grep -q 'plus 2 listed connections; networks without internet: 1' && ok || no "it says how many"
shut vault 203.0.113.9 443 "no-internet"; open other 203.0.113.9 443 "the other networks keep it"
open vault 172.17.0.1 9000 "its listed exception"; open n8n 172.17.0.1 8222 "a listed visitor"
ip netns exec router ip route add 172.30.101.0/24 via 192.168.1.2
python3 -c "import socket; socket.create_connection(('172.30.101.5', 80), 2)" && ok || no "the server must still open its page"
printf '172.30.100.10|172.17.0.1|8222|its page\n' > $JC_GUARD_ALLOW; sh /t/jc-guard >/dev/null
open vault 203.0.113.9 443 "its line was removed"

# 7. without Docker's chain it stops with a clear reason
iptables -F FORWARD; iptables -F DOCKER-USER; iptables -X DOCKER-USER
msg=$(sh /t/jc-guard 2>&1) && no "ran without DOCKER-USER" || true
echo "$msg" | grep -q "start Docker first" && ok || no "clear message: $msg"

echo "OK: $pass checks passed"
kill $(jobs -p) 2>/dev/null || true
