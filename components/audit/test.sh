#!/bin/sh
# Tests jc-audit and jc-guard together against real containers, inside a throwaway Docker-in-Docker container:
#   docker run --rm --privileged -v "$PWD/..":/c:ro docker:29-dind sh /c/audit/test.sh
set -eu
export DOCKER_HOST=unix:///var/run/docker.sock DOCKER_TLS_CERTDIR=
apk add --no-cache python3 iproute2 iptables util-linux-misc >/dev/null
dockerd >/var/log/dockerd.log 2>&1 &
for i in $(seq 1 60); do docker info >/dev/null 2>&1 && break; sleep 1; done
D=$(ip -4 -o addr show docker0 | sed 's/.*inet \([0-9.]*\).*/\1/')      # 172.17.0.1 on a real server
pass=0
ok() { pass=$((pass + 1)); }
no() { cat /tmp/report; echo "FAIL: $*"; exit 1; }
audit() { python3 /c/audit/jc-audit --offline > /tmp/report 2>&1 || true; }
says() { grep -Eq -- "$1" /tmp/report && ok || no "missing: $1"; }
silent() { if grep -Eq -- "$1" /tmp/report; then no "must not be there: $1"; else ok; fi; }

mkdir -p /etc/junkyard/isolate /opt/junkyard/shop /opt/junkyard/notes
chmod 755 /etc/junkyard /opt/junkyard /opt/junkyard/shop
echo "DB_PASSWORD=x" > /opt/junkyard/shop/.env; chmod 644 /opt/junkyard/shop/.env
cat > /opt/junkyard/shop/compose.yml <<'YML'
name: shop
services:
  web:
    image: busybox:1.37
    container_name: shop-web
    command: httpd -f -p 80
    ports: ["8080:80"]
    volumes: ["/mnt:/mnt:ro"]
    networks: [shop]
  db:
    image: redis:7-alpine
    container_name: shop-db
    networks: [shop]
networks:
  shop: {name: shop, driver_opts: {com.docker.network.bridge.name: br-shop}, ipam: {config: [{subnet: 172.30.50.0/24}]}}
YML
cat > /opt/junkyard/notes/compose.yml <<'YML'
name: notes
services:
  web:
    image: busybox:1.37
    container_name: notes-web
    command: httpd -f -p 80
    ports: ["172.17.0.1:3010:80"]
    networks:
      shop: {}
      notes: {ipv4_address: 172.30.51.10}
networks:
  shop: {external: true}
  notes: {name: notes, driver_opts: {com.docker.network.bridge.name: br-notes}, ipam: {config: [{subnet: 172.30.51.0/24}]}}
YML
sed -i "s/172.17.0.1/$D/" /opt/junkyard/notes/compose.yml
docker compose -f /opt/junkyard/shop/compose.yml up -d >/dev/null 2>&1
docker compose -f /opt/junkyard/notes/compose.yml up -d >/dev/null 2>&1

# 1. a careless server: every mistake is named
audit
says 'FAIL +files: .*/opt/junkyard/shop/.env'
says 'FAIL +port: shop-web publishes 8080 on every address'
says 'WARN +container: shop-web sees all of /mnt'
says 'WARN +database: shop-db shares a network with notes-web'
says 'FAIL +guard: DOCKER-USER does not send br-\+ to JC-GUARD'
says "FAIL +isolation: shop-web can reach .*$D:3010"

# 2. put right: own networks, one listed connection, the guard on
chmod 700 /opt/junkyard/shop
sed -i -e 's/"8080:80"/"127.0.0.1:8080:80"/' -e '/volumes:/d' /opt/junkyard/shop/compose.yml
sed -i -e '/^      shop: {}$/d' -e '/^  shop: {external: true}$/d' /opt/junkyard/notes/compose.yml
docker compose -f /opt/junkyard/notes/compose.yml up -d >/dev/null 2>&1
docker compose -f /opt/junkyard/shop/compose.yml up -d >/dev/null 2>&1
echo "172.30.51.10|$D|8099|notes: a listed connection" > /etc/junkyard/guard.allow
docker run -d --name listed -p "$D":8099:80 busybox:1.37 httpd -f -p 80 >/dev/null
sh /c/guard/jc-guard >/dev/null
audit
says 'OK +isolation: 4 of 4 containers'
silent '(files|port|database|guard|container|isolation): .*(can read /opt|every address|shares|does not send|sees all|can reach)'
docker exec notes-web wget -q -T 3 -O /dev/null "http://$D:8099" 2>/tmp/err || grep -q 404 /tmp/err && ok || no "the listed connection must work"

# 3. a network without internet: the line alone is not enough, the guard has to run, and names are closed apart
echo '172.30.51.0/24|no-internet|-|notes: private' >> /etc/junkyard/guard.allow
audit
says 'FAIL +internet: notes-web reaches it'
sh /c/guard/jc-guard >/dev/null
audit
says 'WARN +internet: notes-web has none, but it can still look up names'
sed -i 's/^    networks:$/    dns: ["127.0.0.1"]\n    networks:/' /opt/junkyard/notes/compose.yml
docker compose -f /opt/junkyard/notes/compose.yml up -d >/dev/null 2>&1
audit
says 'OK +internet: notes-web has none, as guard.allow says'
silent '(FAIL|WARN) +internet'
docker exec notes-web wget -q -T 3 -O /dev/null "http://$D:8099" 2>/tmp/err || grep -q 404 /tmp/err && ok || no "the listed connection must still work"

# 4. an accepted finding stays in the report with its reason
docker network connect shop notes-web
echo 'shop-db shares|notes keeps its cache there' > /etc/junkyard/audit.accept
audit
says 'ACCEPTED +database: shop-db shares a network with notes-web \(notes keeps its cache there\)'
silent 'WARN +database'
echo "OK: $pass checks passed"
