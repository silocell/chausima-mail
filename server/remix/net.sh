#!/usr/bin/env bash
# The wall around Remix jobs. Their network (chz-remix, 172.31.77.0/24) can reach the internet, but nothing on
# this computer except the AI proxy (port 8790), and no private address anywhere (our other containers, the
# cloud's metadata service, the local network). Safe to run again; rules are added only when missing.
# Never reloads the firewall.
set -euo pipefail
NET=chz-remix; SUB=172.31.77.0/24; BR=br-chzremix
docker network inspect $NET >/dev/null 2>&1 || docker network create --driver bridge --subnet $SUB --gateway 172.31.77.1 \
  -o com.docker.network.bridge.name=$BR -o com.docker.network.bridge.enable_icc=false $NET >/dev/null
iptables -nL DOCKER-USER >/dev/null 2>&1 || { iptables -N DOCKER-USER; iptables -I FORWARD 1 -j DOCKER-USER; }
for R in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16 100.64.0.0/10 127.0.0.0/8; do
  iptables -C DOCKER-USER -s $SUB -d $R -j DROP 2>/dev/null || iptables -I DOCKER-USER 1 -s $SUB -d $R -j DROP
done
# this computer: only the AI proxy (the rule order matters: accept first, then drop the rest)
iptables -C INPUT -i $BR -j DROP 2>/dev/null || iptables -I INPUT 1 -i $BR -j DROP
iptables -C INPUT -i $BR -p tcp --dport 8790 -j ACCEPT 2>/dev/null || iptables -I INPUT 1 -i $BR -p tcp --dport 8790 -j ACCEPT
# DNS for the job comes from Docker's own resolver inside the job's network (not through this computer's ports)
echo "wall: up"
