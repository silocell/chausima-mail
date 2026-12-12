#!/usr/bin/env bash
# Is the old copy of the mail server (stalwart-old) answering some of Chausima Mail's requests?
# Read-only unless you add --stop-old. Never touches the firewall or any mail data.
#   Look:            sudo bash two-servers.sh
#   Stop the old one (only after "look" shows it's in the way):  sudo bash two-servers.sh --stop-old
#     It is only stopped and kept (docker start stalwart-old brings it back), and the morning "wake" job
#     is told to leave it off from now on.
CF=/etc/caddy/Caddyfile
mask() { sed -E 's/[A-Za-z0-9._%+-]+@/•••@/g; s/(secret|password|token)[^,]*/\1 = •••/Ig'; }
echo "== the mail server containers"
docker ps -a --filter name=stalwart --format '{{.Names}} | {{.Status}} | {{.Image}} | ports: {{.Ports}}'
for c in stalwart stalwart-old; do
  docker inspect "$c" >/dev/null 2>&1 || continue
  echo "-- $c: network $(docker inspect -f '{{range $k,$v := .NetworkSettings.Networks}}{{$k}}({{$v.IPAddress}}) {{end}}' $c), host-network: $(docker inspect -f '{{.HostConfig.NetworkMode}}' $c), restart: $(docker inspect -f '{{.HostConfig.RestartPolicy.Name}}' $c)"
  docker inspect -f '{{range .Mounts}}   data: {{.Source}} -> {{.Destination}}{{"\n"}}{{end}}' $c
done
echo; echo "== what the web server sends mail.chausima.com to"
awk '/mail\.chausima\.com/{f=1} f&&/reverse_proxy|to |lb_|handle|@page|}/{print "   " $0} f&&/^}/{f=0}' $CF | head -30
echo; echo "== who answers on each address (no password sent)"
for c in stalwart stalwart-old; do
  ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' $c 2>/dev/null | awk '{print $1}')
  [ -n "$ip" ] && for p in 8080 443 80; do r=$(curl -sk -o /dev/null -m 4 -w '%{http_code}' http://$ip:$p/jmap/session); [ "$r" != 000 ] && echo "   $c $ip:$p -> $r"; done
done
for p in 8080 18080 8081 9080; do r=$(curl -sk -o /dev/null -m 4 -w '%{http_code}' http://127.0.0.1:$p/jmap/session); [ "$r" != 000 ] && echo "   host 127.0.0.1:$p -> $r ($(ss -ltnp 2>/dev/null | grep ":$p " | grep -oE 'users:\(\("[^"]+"' | head -1 | cut -d'"' -f2))"; done
echo; echo "== internet addresses (iPads/phones often use IPv6)"
echo "   mail.chausima.com IPv4: $(getent ahostsv4 mail.chausima.com | awk 'NR==1{print $1}')  IPv6: $(getent ahostsv6 mail.chausima.com 2>/dev/null | awk 'NR==1{print $1}')"
echo "   this server IPv6: $(ip -6 addr show scope global 2>/dev/null | awk '/inet6/{print $2}' | head -2 | tr '\n' ' ')"
ss -ltnp 2>/dev/null | grep -E ':(443|80) ' | awk '{print "   listening " $4 " " $6}' | sed -E 's/users:\(\("([^"]+)".*/\1/'
echo; echo "== sign-ins turned down by the OLD copy, last 12 hours"
docker logs stalwart-old --since 12h 2>&1 | grep -iE 'auth\.(failed|error)|authentication failed|unauthor' | cut -c1-200 | mask | tail -8
echo "   (count: $(docker logs stalwart-old --since 12h 2>&1 | grep -ciE 'auth\.(failed|error)|authentication failed|unauthor'))"
echo "== and by the real one"
docker logs stalwart --since 12h 2>&1 | grep -iE 'auth\.(failed|error)|authentication failed|unauthor' | cut -c1-200 | mask | tail -5
echo "   (count: $(docker logs stalwart --since 12h 2>&1 | grep -ciE 'auth\.(failed|error)|authentication failed|unauthor'))"

if [ "${1:-}" = "--stop-old" ]; then
  [ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
  echo; echo "== stopping the old copy (kept, not deleted)"
  docker update --restart=no stalwart-old >/dev/null && docker stop -t 30 stalwart-old >/dev/null && echo "   stalwart-old stopped, and set not to start by itself"
  echo "   the morning wake job only starts stopped containers that are set to restart, so it stays off now"
  echo "   undo: sudo docker update --restart=unless-stopped stalwart-old && sudo docker start stalwart-old"
  sleep 2; docker ps -a --filter name=stalwart --format '   {{.Names}}: {{.Status}}'
  echo "   real mail server: $(curl -s -o /dev/null -w '%{http_code}' https://mail.chausima.com/jmap/session) (401 = up and asking for a sign-in, as it should)"
fi
echo; echo "done"
