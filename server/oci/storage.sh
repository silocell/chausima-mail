#!/usr/bin/env bash
# READ-ONLY: every disk in your Oracle account and how much of the free 200 GB of block storage it uses,
# plus backups and Object Storage. Run it in Oracle Cloud Shell (not on the server):  bash storage.sh
set -u
command -v oci >/dev/null || { echo "Run this in Oracle Cloud Shell."; exit 1; }
T=${OCI_TENANCY:-}
[ -n "$T" ] || T=$(oci iam compartment list --all 2>/dev/null | jq -r '.data[0]."compartment-id"')
echo "Looking through your Oracle account (takes about a minute)..."
COMPS=$( { echo "$T"; oci iam compartment list -c "$T" --compartment-id-in-subtree true --all --lifecycle-state ACTIVE 2>/dev/null | jq -r '.data[]?.id'; } | sort -u)
ADS=$(oci iam availability-domain list -c "$T" 2>/dev/null | jq -r '.data[].name')

# server names, so we can say which server each disk belongs to
declare -A SRV
for c in $COMPS; do
  while IFS=$'\t' read -r id name state; do [ -n "$id" ] && SRV[$id]="$name ($state)"; done < <(oci compute instance list -c "$c" --all 2>/dev/null | jq -r '.data[]? | [.id, ."display-name", ."lifecycle-state"] | @tsv')
done

total=0; rows=""
for c in $COMPS; do for ad in $ADS; do
  # boot disks
  while IFS=$'\t' read -r gb name state id; do
    [ -z "$id" ] && continue
    att=$(oci compute boot-volume-attachment list -c "$c" --availability-domain "$ad" --boot-volume-id "$id" 2>/dev/null | jq -r '[.data[]? | select(."lifecycle-state"=="ATTACHED") | ."instance-id"] | first // ""')
    who=${att:+${SRV[$att]:-a server}}; who=${who:-NOT ATTACHED to any server}
    total=$((total + gb)); rows+="boot disk\t$gb GB\t$name\t$state\t$who\n"
  done < <(oci bv boot-volume list -c "$c" --availability-domain "$ad" --all 2>/dev/null | jq -r '.data[]? | select(."lifecycle-state"!="TERMINATED") | [."size-in-gbs", ."display-name", ."lifecycle-state", .id] | @tsv')
done
  # extra disks (block volumes)
  while IFS=$'\t' read -r gb name state id; do
    [ -z "$id" ] && continue
    att=$(oci compute volume-attachment list -c "$c" --volume-id "$id" 2>/dev/null | jq -r '[.data[]? | select(."lifecycle-state"=="ATTACHED") | ."instance-id"] | first // ""')
    who=${att:+${SRV[$att]:-a server}}; who=${who:-NOT ATTACHED to any server}
    total=$((total + gb)); rows+="extra disk\t$gb GB\t$name\t$state\t$who\n"
  done < <(oci bv volume list -c "$c" --all 2>/dev/null | jq -r '.data[]? | select(."lifecycle-state"!="TERMINATED") | [."size-in-gbs", ."display-name", ."lifecycle-state", .id] | @tsv')
done

echo; echo "===== DISKS (these share the free 200 GB) ====="
tbl() { if command -v column >/dev/null; then column -t -s $'\t'; else tr '\t' '|'; fi; }
printf "TYPE\tSIZE\tNAME\tSTATE\tUSED BY\n$rows" | tbl
echo; echo "TOTAL: $total GB of the free 200 GB"
[ "$total" -gt 200 ] && echo ">>> $((total - 200)) GB OVER the free amount - Oracle may be charging for this. <<<"

echo; echo "===== BACKUPS (the free tier includes 5) ====="
n=0
for c in $COMPS; do
  while IFS=$'\t' read -r kind gb name made; do [ -z "$name" ] && continue; n=$((n+1)); echo "$kind  ${gb} GB  $name  (made $made)"; done < <(
    { oci bv backup list -c "$c" --all 2>/dev/null | jq -r '.data[]? | select(."lifecycle-state"!="TERMINATED") | ["disk backup", (."unique-size-in-gbs" // ."size-in-gbs"), ."display-name", ."time-created"[0:10]] | @tsv'
      oci bv boot-volume-backup list -c "$c" --all 2>/dev/null | jq -r '.data[]? | select(."lifecycle-state"!="TERMINATED") | ["boot backup", (."unique-size-in-gbs" // ."size-in-gbs"), ."display-name", ."time-created"[0:10]] | @tsv'; })
done
echo "backups: $n"

echo; echo "===== OBJECT STORAGE (separate: 20 GB free) ====="
NS=$(oci os ns get 2>/dev/null | jq -r .data)
for c in $COMPS; do
  for b in $(oci os bucket list -c "$c" --all 2>/dev/null | jq -r '.data[]?.name'); do
    oci os bucket get --bucket-name "$b" --namespace "$NS" --fields approximateSize --fields approximateCount 2>/dev/null | \
      jq -r '.data | "bucket \(.name): \(((."approximate-size" // 0) / 1073741824 * 100 | floor) / 100) GB, \(."approximate-count" // 0) files"'
  done
done
echo; echo "(Nothing was changed.)"
