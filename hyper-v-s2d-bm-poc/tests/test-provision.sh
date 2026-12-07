#!/usr/bin/env bash
#
# Tests for provision.sh and teardown.sh against a fake ibmcloud.
# Nothing here talks to IBM Cloud: the fake is first on PATH and every call
# goes to tests/fake-ibmcloud/ibmcloud.
#
# Usage: ./tests/test-provision.sh
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
FAKE_BIN="$HERE/fake-ibmcloud"
WORK="$(mktemp -d)"
trap 'rm -r "$WORK"' EXIT

PASSWORD="S3cret&Pw'x"
echo "ssh-ed25519 AAAAFAKEKEY test@example" > "$WORK/key.pub"

PASS=0
FAIL=0
FAILED_NAMES=()
CURRENT=""

ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$CURRENT: $1"); printf '  FAIL %s\n' "$1"; }
check() { # description, command...
    local d="$1"; shift
    if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi
}
# shellcheck disable=SC2329,SC2317  # used through check()
has()   { grep -q -- "$2" "$1"; }   # file pattern
# shellcheck disable=SC2329,SC2317
lacks() { ! grep -q -- "$2" "$1"; }

# new_env NAME: fresh FAKE_DIR and results dir
new_env() {
    CURRENT="$1"
    printf '\n%s\n' "$1"
    E="$WORK/$1"; mkdir -p "$E"
    export FAKE_DIR="$E/fake"
    mkdir -p "$FAKE_DIR"
    : > "$FAKE_DIR/calls.log"
    CALLS="$FAKE_DIR/calls.log"
    LEDGER="$E/results/ledger.jsonl"
}

run_provision() { # extra args...
    PATH="$FAKE_BIN:$PATH" POLL_INTERVAL=0 "$ROOT/provision.sh" \
        --rg test-rg --prefix t --win-password "$PASSWORD" --ssh-pubkey "$WORK/key.pub" \
        --results-dir "$E/results" "$@" >"$E/out.txt" 2>"$E/err.txt"
    RC=$?
}

run_teardown() { # extra args...
    PATH="$FAKE_BIN:$PATH" POLL_INTERVAL=0 "$ROOT/teardown.sh" "$@" >"$E/tout.txt" 2>"$E/terr.txt"
    TRC=$?
}

check "fake ibmcloud is found first" \
    bash -c "PATH='$FAKE_BIN:$PATH' command -v ibmcloud | grep -q fake-ibmcloud"

# ---------------------------------------------------------------------------
new_env "1-both-nodes-in-eu-de-1"
run_provision
check "exits 0" test "$RC" -eq 0
check "newest available datacenter image used for nodes" has "$CALLS" "bare-metal-server-create.*--image img-dc-new"
check "deprecated image not used" lacks "$CALLS" "img-dc-dep"
check "newest standard image used for DC" has "$CALLS" "instance-create t-dc-01.*--image img-std-new"
check "two bare metal creates, both in eu-de-1" \
    bash -c "[[ \$(grep -c 'bare-metal-server-create.*--zone eu-de-1' '$CALLS') -eq 2 ]]"
check "profile bx3d-metal-48x256" has "$CALLS" "--profile bx3d-metal-48x256"
check "metadata service on" has "$CALLS" "bare-metal-server-create.*--metadata-service true"
check "one subnet created" bash -c "[[ \$(grep -c ' subnet-create' '$CALLS') -eq 1 ]]"
check "subnet is 10.10.0.0/24" has "$CALLS" "subnet-create.*10.10.0.0/24"
check "VPC uses manual address prefixes" has "$CALLS" "vpc-create t-vpc.*--address-prefix-management manual"
check "cluster IP reserved at 10.10.0.50" has "$CALLS" "subnet-reserved-ip-create.*--address 10.10.0.50 --name t-cluster-ip-0"
check "one cluster IP only" bash -c "[[ \$(grep -c 'subnet-reserved-ip-create' '$CALLS') -eq 1 ]]"
check "ledger lists both nodes" bash -c "[[ \$(jq -r 'select(.type==\"bare-metal-server\").name' '$LEDGER' | wc -l) -eq 2 ]]"
check "ledger lists vpc, sg, key, instance" \
    bash -c "for t in vpc security-group key instance; do jq -e --arg t \$t 'select(.type==\$t)' '$LEDGER' >/dev/null || exit 1; done"
check "output has configure command with -ClusterIP" bash -c "grep -q 'configure-and-test.ps1' '$E/out.txt' && grep -q -- '-ClusterIP 10.10.0.50' '$E/out.txt'"
check "output shows -Node1IP and -Node2IP" bash -c "grep -q -- '-Node1IP 10.10.0.5' '$E/out.txt' && grep -q -- '-Node2IP 10.10.0.6' '$E/out.txt'"
check "output shows DC IP" has "$E/out.txt" "10.10.0.4"

# ---------------------------------------------------------------------------
new_env "2-node1-capacity-fail-then-eu-de-2"
FAKE_CAP_FAIL="t-node-01@eu-de-1" run_provision
check "exits 0" test "$RC" -eq 0
check "node 1 attempted in eu-de-1 first" \
    bash -c "grep 'bare-metal-server-create' '$CALLS' | head -1 | grep -q -- '--zone eu-de-1'"
check "failed server deleted" has "$CALLS" "bare-metal-server-delete bm-1"
check "ledger records the failed server" jq -e 'select(.type=="bare-metal-server" and .id=="bm-1")' "$LEDGER"
check "ledger records its deletion" jq -e 'select(.type=="deleted" and .id=="bm-1")' "$LEDGER"
check "eu-de-2 network created (10.10.1.0/24)" has "$CALLS" "subnet-create.*10.10.1.0/24"
check "eu-de-1 network created once, eu-de-2 once" bash -c "[[ \$(grep -c ' subnet-create' '$CALLS') -eq 2 ]]"
check "eu-de-2 subnet created after the first create failed" bash -c "
    a=\$(grep -n 'bare-metal-server-create' '$CALLS' | head -1 | cut -d: -f1)
    b=\$(grep -n 'subnet-create.*10.10.1.0/24' '$CALLS' | cut -d: -f1)
    [[ \$b -gt \$a ]]"
check "node 2 goes to eu-de-2 (same zone as node 1)" \
    bash -c "grep 'bare-metal-server-create.*t-node-02' '$CALLS' | grep -q -- '--zone eu-de-2'"
check "DC placed in node 1's zone" has "$CALLS" "instance-create t-dc-01 vpc-1 eu-de-2"
check "cluster IP at 10.10.1.50" has "$CALLS" "--address 10.10.1.50"

# ---------------------------------------------------------------------------
new_env "2b-node2-falls-to-other-zone"
FAKE_CAP_FAIL="t-node-02@eu-de-1" run_provision
check "exits 0" test "$RC" -eq 0
check "node 1 in eu-de-1, node 2 in eu-de-2" bash -c "
    grep 'bare-metal-server-create.*t-node-01' '$CALLS' | grep -q -- '--zone eu-de-1' &&
    grep 'bare-metal-server-create.*t-node-02' '$CALLS' | grep -q -- '--zone eu-de-2'"
check "two cluster IPs, one per subnet" bash -c "
    grep -q -- '--address 10.10.0.50' '$CALLS' && grep -q -- '--address 10.10.1.50' '$CALLS'"
check "output lists both cluster IPs" bash -c "grep -q -- '-ClusterIP.*10.10.0.50.*10.10.1.50' '$E/out.txt'"

# ---------------------------------------------------------------------------
new_env "3-node2-no-capacity-anywhere"
FAKE_CAP_FAIL="t-node-02@eu-de-1 t-node-02@eu-de-2 t-node-02@eu-de-3" run_provision
check "exits non-zero" test "$RC" -ne 0
check "message says no capacity and names the node" bash -c "grep -qi 'no capacity' '$E/err.txt' && grep -q 't-node-02' '$E/err.txt'"
check "message lists the zones tried" bash -c "grep -q 'eu-de-1' '$E/err.txt' && grep -q 'eu-de-3' '$E/err.txt'"
check "message points to teardown" has "$E/err.txt" "teardown.sh"
check "no DC created" lacks "$CALLS" "instance-create"
check "every created server is in the ledger" bash -c "
    for id in 1 2 3 4; do
        jq -e --arg i bm-\$id 'select(.type==\"bare-metal-server\" and .id==\$i)' '$LEDGER' >/dev/null || exit 1
    done"
check "four servers were created" bash -c "[[ \$(grep -c 'bare-metal-server-create' '$CALLS') -eq 4 ]]"
check "every capacity-failed server has a deleted line" bash -c "
    for id in 2 3 4; do jq -e --arg i bm-\$id 'select(.type==\"deleted\" and .id==\$i)' '$LEDGER' >/dev/null || exit 1; done"
check "node 1 is not deleted" bash -c "! jq -e 'select(.type==\"deleted\" and .id==\"bm-1\")' '$LEDGER'"
check "all three zone networks are in the ledger" bash -c "
    [[ \$(jq -r 'select(.type==\"subnet\").id' '$LEDGER' | wc -l) -eq 3 ]]"

# ---------------------------------------------------------------------------
new_env "4-other-failure-stops-at-once"
FAKE_OTHER_FAIL="t-node-01@eu-de-1" run_provision
check "exits non-zero" test "$RC" -ne 0
check "message shows the reason code" has "$E/err.txt" "internal_error"
check "only one bare metal create" bash -c "[[ \$(grep -c 'bare-metal-server-create' '$CALLS') -eq 1 ]]"
check "no second zone network" bash -c "[[ \$(grep -c ' subnet-create' '$CALLS') -eq 1 ]]"
check "failed server kept for inspection and is in the ledger" jq -e 'select(.type=="bare-metal-server")' "$LEDGER"
check "failed server not deleted" lacks "$CALLS" "bare-metal-server-delete"

# ---------------------------------------------------------------------------
new_env "5-dry-run"
run_provision --dry-run
check "exits 0" test "$RC" -eq 0
check "no write calls reached ibmcloud" bash -c "! grep -E 'create|delete|add|update|attach|detach' '$CALLS'"
check "no ledger written" test ! -e "$LEDGER"
check "dry run prints the planned create" has "$E/out.txt" "dry-run.*bare-metal-server-create"

# ---------------------------------------------------------------------------
new_env "6-teardown-from-ledger"
FAKE_CAP_FAIL="t-node-01@eu-de-1" run_provision --tgw tgw-1
check "provision ok" test "$RC" -eq 0
check "tgw connection created" has "$CALLS" "tg connection-create tgw-1 --name t-vpc --network-type vpc --network-id crn:v1:fake:vpc-1"
before=$(wc -l < "$CALLS")
run_teardown --ledger "$LEDGER"
check "without --yes: exits 0 and prints the plan" bash -c "[[ $TRC -eq 0 ]] && grep -qi 'plan' '$E/tout.txt'"
check "without --yes: no calls at all" bash -c "[[ \$(wc -l < '$CALLS') -eq $before ]]"
run_teardown --ledger "$LEDGER" --yes
check "teardown exits 0" test "$TRC" -eq 0
tail -n +"$((before + 1))" "$CALLS" > "$E/tcalls.log"
T="$E/tcalls.log"
check "already-deleted server bm-1 is skipped" lacks "$T" "bare-metal-server-delete bm-1"
check "servers stopped before they are deleted" bash -c "
    for id in ins-1 bm-2 bm-3; do
        s=\$(grep -n -- \"-stop \$id\" '$T' | head -1 | cut -d: -f1)
        d=\$(grep -n -- \"-delete \$id\" '$T' | head -1 | cut -d: -f1)
        [[ -n \$s && -n \$d && \$s -lt \$d ]] || { echo \"\$id: stop \$s delete \$d\"; exit 1; }
    done"
check "bare metal stop is a hard stop" has "$T" "bare-metal-server-stop bm-2 --type hard"
check "node servers deleted" bash -c "grep -q 'bare-metal-server-delete bm-2' '$T' && grep -q 'bare-metal-server-delete bm-3' '$T'"
check "order: instance, servers, tgw connection, detach, subnet, pgw, prefix, sg, vpc, key" bash -c "
    prev=0
    for p in 'instance-delete' 'bare-metal-server-delete' 'tg connection-delete' 'subnet-public-gateway-detach' ' subnet-delete' 'public-gateway-delete' 'vpc-address-prefix-delete' 'security-group-delete' ' vpc-delete' 'key-delete'; do
        n=\$(grep -n -- \"\$p\" '$T' | tail -1 | cut -d: -f1)
        [[ -n \$n && \$n -gt \$prev ]] || { echo \"bad order at \$p (\$n <= \$prev)\"; exit 1; }
        prev=\$n
    done"
check "all servers deleted before the first subnet delete" bash -c "
    last_bm=\$(grep -n 'bare-metal-server-delete' '$T' | tail -1 | cut -d: -f1)
    first_sn=\$(grep -n ' subnet-delete' '$T' | head -1 | cut -d: -f1)
    [[ \$last_bm -lt \$first_sn ]]"
check "detach uses -f" has "$T" "subnet-public-gateway-detach .* -f"
check "tgw connection deleted before the VPC" bash -c "
    t=\$(grep -n 'tg connection-delete' '$T' | cut -d: -f1)
    v=\$(grep -n ' vpc-delete' '$T' | cut -d: -f1)
    [[ \$t -lt \$v ]]"
check "reserved IPs deleted before subnets" bash -c "
    r=\$(grep -n 'subnet-reserved-ip-delete' '$T' | tail -1 | cut -d: -f1)
    s=\$(grep -n ' subnet-delete' '$T' | head -1 | cut -d: -f1)
    [[ -n \$r && \$r -lt \$s ]]"
check "ledger now marks the VPC deleted" jq -e 'select(.type=="deleted" and .id=="vpc-1")' "$LEDGER"
before2=$(wc -l < "$CALLS")
run_teardown --ledger "$LEDGER" --yes
check "second run: exits 0 with no calls" bash -c "[[ $TRC -eq 0 && \$(wc -l < '$CALLS') -eq $before2 ]]"

# ---------------------------------------------------------------------------
new_env "6b-teardown-lab-ledger"
mkdir -p "$E/results" "$FAKE_DIR/res" "$FAKE_DIR/tables" "$FAKE_DIR/routes"
echo "10.10.1.0/24" > "$FAKE_DIR/res/subnet-1"
for r in vpc-1 sg-1 key-1 vol-1 vol-2; do touch "$FAKE_DIR/res/$r"; done
echo "node-1|eu-de-1|running||10.10.1.5" > "$FAKE_DIR/res/bm-1"; echo 0 > "$FAKE_DIR/polls-bm-1"
echo "fs|10.10.1.4" > "$FAKE_DIR/res/ins-1"
echo bm-1 > "$FAKE_DIR/holds-rip-1"
echo ins-1 > "$FAKE_DIR/attach-vol-1"
printf 'rt-0|default|true\nrt-1|ingress|false\n' > "$FAKE_DIR/tables/vpc-1"
printf 'd1|user\nd2|service\nd3|user\n' > "$FAKE_DIR/routes/rt-0"
printf 'c1|user\n' > "$FAKE_DIR/routes/rt-1"
cat > "$LEDGER" <<'JSONL'
{"type":"resource-group","name":"rg","id":"rg-1"}
{"type":"vpc","name":"v","id":"vpc-1"}
{"type":"subnet","name":"s","id":"subnet-1"}
{"type":"security-group","name":"sg","id":"sg-1"}
{"type":"key","name":"k","id":"key-1"}
{"type":"routing-table","name":"ingress","id":"rt-1","vpc":"vpc-1"}
{"type":"bare-metal-server","name":"node-1","id":"bm-1"}
{"type":"bm-vlan-interface","name":"nic","id":"vlan-1","server":"node-1"}
{"type":"instance","name":"fs","id":"ins-1"}
{"type":"volume","name":"fs-data","id":"vol-1"}
{"type":"volume","name":"auto-boot","id":"vol-gone"}
{"type":"reserved-ip","name":"ip","id":"rip-1","subnet":"subnet-1"}
{"type":"reserved-ip","name":"-ip","id":"","subnet":""}
JSONL
run_teardown --ledger "$LEDGER"
check "dry run exits 0" test "$TRC" -eq 0
for p in 'routing-table ingress' 'bm-vlan-interface nic' 'volume fs-data' 'volume auto-boot' 'reserved-ip ip' 'bare-metal-server node-1' 'instance fs' 'subnet s'; do
    check "plan lists: $p" has "$E/tout.txt" "$p"
done
check "plan says the resource group is kept" bash -c "grep -i 'resource-group' '$E/tout.txt' | grep -qi 'keep'"
check "plan order: instance, server, vlan, volume, routing table, reserved ip, subnet, vpc" bash -c "
    prev=0
    for p in 'instance fs' 'bare-metal-server node-1' 'bm-vlan-interface nic' 'volume fs-data' 'routing-table ingress' 'reserved-ip ip' 'delete subnet s' 'delete vpc v'; do
        n=\$(grep -n -- \"\$p\" '$E/tout.txt' | head -1 | cut -d: -f1)
        [[ -n \$n && \$n -gt \$prev ]] || { echo \"bad order at \$p\"; exit 1; }
        prev=\$n
    done"
check "dry run made no calls" test ! -s "$CALLS"
run_teardown --ledger "$LEDGER" --yes
check "teardown exits 0" test "$TRC" -eq 0
T="$CALLS"
# order PATTERN... — first occurrences appear in this order in the call log
# shellcheck disable=SC2329,SC2317  # used through check()
order() {
    local prev=0 p n
    for p in "$@"; do
        n=$(grep -n -- "$p" "$T" | head -1 | cut -d: -f1)
        [[ -n $n && $n -gt $prev ]] || { echo "bad order at $p"; return 1; }
        prev=$n
    done
}
check "reserved IP deleted after the server that holds it" order 'bare-metal-server-delete bm-1' 'subnet-reserved-ip-delete subnet-1 rip-1' ' subnet-delete'
check "reserved IP row marked deleted" jq -e 'select(.type=="deleted" and .id=="rip-1")' "$LEDGER"
check "vlan interface row marked deleted" jq -e 'select(.type=="deleted" and .id=="vlan-1")' "$LEDGER"
check "no network interface delete call" lacks "$T" "network-interface"
check "volume deleted after the instance" order 'instance-delete ins-1' 'volume-delete vol-1 -f'
check "volume already gone: no delete call" lacks "$T" "volume-delete vol-gone"
check "volume already gone: marked deleted" jq -e 'select(.type=="deleted" and .id=="vol-gone")' "$LEDGER"
check "default table custom routes deleted" bash -c "grep -q 'vpc-routing-table-route-delete vpc-1 rt-0 d1 -f' '$T' && grep -q 'vpc-routing-table-route-delete vpc-1 rt-0 d3 -f' '$T'"
check "default table service route kept" lacks "$T" "route-delete vpc-1 rt-0 d2"
check "default table itself not deleted" lacks "$T" "vpc-routing-table-delete vpc-1 rt-0"
check "custom table route deleted before table" order 'route-delete vpc-1 rt-1 c1 -f' 'vpc-routing-table-delete vpc-1 rt-1 -f'
check "routing table deleted before VPC" order 'vpc-routing-table-delete vpc-1 rt-1' ' vpc-delete'
check "routing table row marked deleted" jq -e 'select(.type=="deleted" and .id=="rt-1")' "$LEDGER"
check "VPC row marked deleted" jq -e 'select(.type=="deleted" and .id=="vpc-1")' "$LEDGER"
check "resource group not deleted" bash -c "! jq -e 'select(.type==\"deleted\" and .id==\"rg-1\")' '$LEDGER'"
check "row with no id is not acted on" bash -c "! grep -q 'reserved-ip-delete  ' '$T'"

# ---------------------------------------------------------------------------
new_env "7-no-password-leaks"
run_provision
check "provision ok" test "$RC" -eq 0
check "password not in ledger" lacks "$LEDGER" "S3cret"
check "password not in call log" lacks "$CALLS" "S3cret"
check "password not on stdout or stderr" bash -c "! grep -q S3cret '$E/out.txt' '$E/err.txt'"
UD="$FAKE_DIR/userdata-t-node-01"
check "rendered user-data has the escaped password" has "$UD" "net user Administrator 'S3cret&Pw''x'"
check "rendered user-data has the public key" has "$UD" "AAAAFAKEKEY"
check "no placeholder left" bash -c "! grep -q '__' '$UD'"
check "every line ends in CRLF" bash -c "[[ \$(wc -l < '$UD') -eq \$(grep -c \$'\\r\$' '$UD') ]]"
check "template in repo has no password" bash -c "! grep -q 'S3cret' '$ROOT/userdata.ps1.tmpl'"

# ---------------------------------------------------------------------------
new_env "9-profile-fallback"
FAKE_CAP_FAIL="t-node-01@eu-de-1@p-a t-node-01@eu-de-2@p-a t-node-01@eu-de-3@p-a" run_provision --profiles "p-a p-b"
check "exits 0" test "$RC" -eq 0
check "node 1 tries every zone with p-a before p-b" bash -c "
    grep 'bare-metal-server-create.*t-node-01' '$CALLS' | awk '{print}' > '$E/n1.txt'
    [[ \$(grep -c -- '--profile p-a' '$E/n1.txt') -eq 3 ]] &&
    tail -1 '$E/n1.txt' | grep -q -- '--profile p-b' &&
    tail -1 '$E/n1.txt' | grep -q -- '--zone eu-de-1'"
check "node 2 uses node 1's profile only" bash -c "
    ! grep 'bare-metal-server-create.*t-node-02' '$CALLS' | grep -q -- '--profile p-a' &&
    grep 'bare-metal-server-create.*t-node-02' '$CALLS' | grep -q -- '--profile p-b'"
check "output names the profile used" has "$E/out.txt" "p-b"

new_env "9b-no-profile-has-capacity"
FAKE_CAP_FAIL="t-node-01@eu-de-1 t-node-01@eu-de-2 t-node-01@eu-de-3" run_provision --profiles "p-a p-b"
check "exits non-zero" test "$RC" -ne 0
check "message names both profiles" bash -c "grep -q 'p-a' '$E/err.txt' && grep -q 'p-b' '$E/err.txt'"
check "six creates: three zones x two profiles" bash -c "[[ \$(grep -c 'bare-metal-server-create.*t-node-01' '$CALLS') -eq 6 ]]"

# ---------------------------------------------------------------------------
new_env "8-input-checks"
FAKE_NO_RG=1 run_provision
check "missing resource group stops early" bash -c "[[ $RC -ne 0 ]] && ! grep -q 'vpc-create' '$CALLS'"
run_provision --win-password ""
check "empty password rejected" test "$RC" -ne 0

# seed_existing_servers: two running servers (node-a, node-b) in a VPC that
# already exists, as left behind by an earlier run.
seed_existing_servers() {
    local rg="${1:-test-rg}"
    mkdir -p "$FAKE_DIR/res" "$FAKE_DIR/tables" "$FAKE_DIR/routes"
    echo "10.10.0.0/24" > "$FAKE_DIR/res/subnet-1"
    for r in vpc-1 sg-1; do touch "$FAKE_DIR/res/$r"; done
    echo "rt-def-vpc-1|default|true" > "$FAKE_DIR/tables/vpc-1"   # every VPC has a default routing table
    echo "key-1|t-key" > "$FAKE_DIR/keys"
    echo "node-a|eu-de-1|running||10.10.0.5" > "$FAKE_DIR/res/bm-1"; echo 5 > "$FAKE_DIR/polls-bm-1"
    echo "node-b|eu-de-1|running||10.10.0.6" > "$FAKE_DIR/res/bm-2"; echo 5 > "$FAKE_DIR/polls-bm-2"
    echo "vpc-1|sg-1|rip-9|$rg|t-vpc|subnet-1|bx3d-metal-48x256" > "$FAKE_DIR/meta-bm-1"
    echo "vpc-1|sg-1|rip-8|$rg|t-vpc|subnet-1|bx3d-metal-48x256" > "$FAKE_DIR/meta-bm-2"
}

# ---------------------------------------------------------------------------
new_env "10-reuse-servers"
seed_existing_servers
run_provision --reuse-servers "node-a bm-2"
check "exits 0" test "$RC" -eq 0
check "never orders a server" lacks "$CALLS" "bare-metal-server-create"
check "creates no VPC, subnet, security group, gateway or key" bash -c "! grep -E 'vpc-create|subnet-create|security-group-create|public-gateway-create|key-create|address-prefix-create' '$CALLS'"
check "both servers hard-stopped" bash -c "grep -q 'bare-metal-server-stop bm-1 --type hard -f' '$CALLS' && grep -q 'bare-metal-server-stop bm-2 --type hard -f' '$CALLS'"
check "re-initialised with the newest datacenter image, the key and user data" bash -c "
    grep -q 'bare-metal-server-initialization-replace bm-1 --image img-dc-new --keys key-1 --user-data @' '$CALLS' &&
    grep -q 'bare-metal-server-initialization-replace bm-2 --image img-dc-new --keys key-1 --user-data @' '$CALLS'"
check "stop, then re-initialise, then start (each server)" bash -c "
    for id in bm-1 bm-2; do
        a=\$(grep -n \"stop \$id\" '$CALLS' | head -1 | cut -d: -f1)
        b=\$(grep -n \"initialization-replace \$id\" '$CALLS' | head -1 | cut -d: -f1)
        c=\$(grep -n \"server-start \$id\" '$CALLS' | head -1 | cut -d: -f1)
        [[ -n \$a && -n \$b && -n \$c && \$a -lt \$b && \$b -lt \$c ]] || exit 1
    done"
UD="$FAKE_DIR/userdata-node-a"
check "user data passed to the re-initialise has the password and key" bash -c "grep -q \"net user Administrator 'S3cret&Pw''x'\" '$UD' && grep -q AAAAFAKEKEY '$UD'"
check "SSH key reused, not registered again" has "$E/out.txt" "Reusing SSH key t-key"
check "ledger rows are reused-bare-metal-server" bash -c "
    [[ \$(jq -r 'select(.type==\"reused-bare-metal-server\").id' '$LEDGER' | sort | tr '\n' ' ') == 'bm-1 bm-2 ' ]] &&
    ! jq -e 'select(.type==\"bare-metal-server\")' '$LEDGER' >/dev/null"
check "DC created in the servers' subnet" has "$CALLS" "instance-create t-dc-01 vpc-1 eu-de-1 bx2-4x16 subnet-1"
check "DC uses the servers' security group" has "$CALLS" "instance-create t-dc-01.*--sgs sg-1"
check "cluster IP reserved in the servers' subnet" has "$CALLS" "subnet-reserved-ip-create subnet-1 --address 10.10.0.50"
check "output has the node names and IPs" bash -c "grep -q 'node-a' '$E/out.txt' && grep -q -- '-Node1IP 10.10.0.5' '$E/out.txt' && grep -q -- '-Node2IP 10.10.0.6' '$E/out.txt'"
check "password not in ledger, calls or output" bash -c "! grep -q S3cret '$LEDGER' '$CALLS' '$E/out.txt' '$E/err.txt'"
before=$(wc -l < "$CALLS")
run_teardown --ledger "$LEDGER" --yes
check "teardown of this ledger exits 0" test "$TRC" -eq 0
tail -n +"$((before + 1))" "$CALLS" > "$E/tcalls.log"
check "teardown deletes the DC but never stops or deletes the reused servers" bash -c "
    grep -q 'instance-delete ins-1' '$E/tcalls.log' && ! grep -E 'bare-metal-server-(stop|delete)' '$E/tcalls.log'"

new_env "10b-reuse-server-not-found"
seed_existing_servers
run_provision --reuse-servers "node-a nope"
check "exits non-zero" test "$RC" -ne 0
check "error names the missing server" bash -c "grep -q 'nope' '$E/err.txt' && grep -qi 'not found' '$E/err.txt'"
check "nothing changed: no stop, re-initialise or create" bash -c "! grep -E 'stop|initialization-replace|create' '$CALLS'"

new_env "10c-reuse-wrong-resource-group"
seed_existing_servers other-rg
run_provision --reuse-servers "node-a node-b"
check "exits non-zero and names both groups" bash -c "[[ $RC -ne 0 ]] && grep -q 'other-rg' '$E/err.txt' && grep -q 'test-rg' '$E/err.txt'"
check "nothing changed" bash -c "! grep -E 'stop|initialization-replace|create' '$CALLS'"

new_env "10d-reuse-needs-two-servers"
run_provision --reuse-servers "node-a"
check "exits non-zero before any call" bash -c "[[ $RC -ne 0 ]] && grep -q 'exactly two' '$E/err.txt' && [[ ! -s '$CALLS' ]]"

new_env "10e-reuse-already-stopped-server"
seed_existing_servers
touch "$FAKE_DIR/stopped-bm-2"
run_provision --reuse-servers "node-a node-b"
check "exits 0" test "$RC" -eq 0
check "stopped server is not stopped again" lacks "$CALLS" "bare-metal-server-stop bm-2"
check "stopped server is still re-initialised and started" bash -c "grep -q 'initialization-replace bm-2' '$CALLS' && grep -q 'server-start bm-2' '$CALLS'"

new_env "10f-reuse-dry-run"
seed_existing_servers
run_provision --dry-run --reuse-servers "node-a node-b"
check "exits 0" test "$RC" -eq 0
check "no write call reached ibmcloud" bash -c "! grep -E 'stop|initialization-replace|server-start|create|delete' '$CALLS'"
check "prints the planned re-initialise" has "$E/out.txt" "dry-run.*initialization-replace"
check "no ledger written" test ! -e "$LEDGER"

# ---------------------------------------------------------------------------
new_env "11-teardown-keep-servers"
mkdir -p "$E/results" "$FAKE_DIR/tables" "$FAKE_DIR/routes"
seed_existing_servers
echo "vpc-1|sg-1|rip-2|test-rg|t-vpc|subnet-1|bx3d-metal-48x256" > "$FAKE_DIR/meta-bm-1"
echo "10.10.1.0/24" > "$FAKE_DIR/res/subnet-2"
for r in pgw-1 pgw-2 pfx-1 conn-1 rip-1 rip-2; do touch "$FAKE_DIR/res/$r"; done
echo pgw-1 > "$FAKE_DIR/pgw-of-subnet-1"; echo pgw-2 > "$FAKE_DIR/pgw-of-subnet-2"
echo bm-1 > "$FAKE_DIR/holds-rip-2"
echo "fs|10.10.0.4" > "$FAKE_DIR/res/ins-1"
printf 'rt-0|default|true\nrt-1|ingress|false\n' > "$FAKE_DIR/tables/vpc-1"
printf 'd1|user\n' > "$FAKE_DIR/routes/rt-0"
printf 'c1|user\n' > "$FAKE_DIR/routes/rt-1"
cat > "$LEDGER" <<'JSONL'
{"type":"resource-group","name":"rg","id":"rg-1"}
{"type":"vpc","name":"v","id":"vpc-1"}
{"type":"address-prefix","name":"pfx","id":"pfx-1","vpc":"vpc-1"}
{"type":"public-gateway","name":"pg1","id":"pgw-1"}
{"type":"public-gateway","name":"pg2","id":"pgw-2"}
{"type":"subnet","name":"s1","id":"subnet-1"}
{"type":"subnet","name":"s2","id":"subnet-2"}
{"type":"security-group","name":"sg","id":"sg-1"}
{"type":"key","name":"k","id":"key-1"}
{"type":"routing-table","name":"ingress","id":"rt-1","vpc":"vpc-1"}
{"type":"bare-metal-server","name":"node-a","id":"bm-1"}
{"type":"reused-bare-metal-server","name":"node-b","id":"bm-2"}
{"type":"bm-vlan-interface","name":"nic","id":"nic-1","server":"node-a"}
{"type":"instance","name":"fs","id":"ins-1"}
{"type":"reserved-ip","name":"cluster","id":"rip-1","subnet":"subnet-1"}
{"type":"reserved-ip","name":"server-ip","id":"rip-2","subnet":"subnet-1"}
{"type":"tg-connection","name":"c","id":"conn-1","tgw":"tgw-1"}
JSONL
run_teardown --ledger "$LEDGER" --keep-servers
check "plan exits 0" test "$TRC" -eq 0
check "plan says the servers and their network are kept" bash -c "grep -i 'keep' '$E/tout.txt' | grep -q 'node-a' && grep -i 'keep' '$E/tout.txt' | grep -q 'vpc' && grep -i 'keep' '$E/tout.txt' | grep -q 'subnet s1'"
check "plan deletes the other subnet" has "$E/tout.txt" "delete subnet s2"
check "plan made no write call" bash -c "! grep -E 'stop|delete|detach' '$CALLS'"
run_teardown --ledger "$LEDGER" --keep-servers --yes
check "teardown exits 0" test "$TRC" -eq 0
T="$CALLS"
check "servers never stopped or deleted" bash -c "! grep -E 'bare-metal-server-(stop|delete)' '$T'"
check "servers' subnet, gateway, prefix, security group, VPC and key kept" bash -c "
    ! grep -E 'subnet-delete subnet-1|public-gateway-delete pgw-1|address-prefix-delete vpc-1 pfx-1|security-group-delete sg-1|vpc-delete vpc-1|key-delete key-1|detach subnet-1' '$T'"
check "DC deleted" has "$T" "instance-delete ins-1"
check "other subnet, its gateway deleted" bash -c "grep -q 'subnet-delete subnet-2' '$T' && grep -q 'public-gateway-delete pgw-2' '$T'"
check "cluster IP deleted, the IP bound to the server kept" bash -c "grep -q 'subnet-reserved-ip-delete subnet-1 rip-1' '$T' && ! grep -q 'rip-2' '$T'"
check "VLAN interface deleted from its server" has "$T" "bare-metal-server-network-interface-delete bm-1 nic-1"
check "VLAN interface removed before subnets" bash -c "
    a=\$(grep -n 'network-interface-delete' '$T' | cut -d: -f1); b=\$(grep -n 'subnet-delete' '$T' | head -1 | cut -d: -f1); [[ \$a -lt \$b ]]"
check "routes and custom routing table deleted" bash -c "
    grep -q 'route-delete vpc-1 rt-0 d1 -f' '$T' && grep -q 'route-delete vpc-1 rt-1 c1 -f' '$T' && grep -q 'vpc-routing-table-delete vpc-1 rt-1 -f' '$T'"
check "transit gateway connection kept by default" lacks "$T" "connection-delete"
check "kept rows not marked deleted" bash -c "
    for id in vpc-1 subnet-1 sg-1 key-1 pgw-1 pfx-1 bm-1 bm-2 conn-1 rip-2; do
        ! jq -e --arg i \$id 'select(.type==\"deleted\" and .id==\$i)' '$LEDGER' >/dev/null || exit 1
    done"
check "deleted rows marked" bash -c "
    for id in ins-1 rip-1 subnet-2 pgw-2 rt-1 nic-1; do
        jq -e --arg i \$id 'select(.type==\"deleted\" and .id==\$i)' '$LEDGER' >/dev/null || exit 1
    done"
run_teardown --ledger "$LEDGER" --keep-servers --delete-tgw --yes
check "with --delete-tgw the connection goes" has "$T" "tg connection-delete tgw-1 conn-1"
check "without --keep-servers, --delete-tgw is refused" bash -c "
    PATH='$FAKE_BIN:$PATH' '$ROOT/teardown.sh' --ledger '$LEDGER' --delete-tgw >/dev/null 2>&1; [[ \$? -ne 0 ]]"

# ---------------------------------------------------------------------------
# Platform: two security groups, VLAN allow list, IP spoofing, cluster IP routes
new_env "12-platform-defaults"
run_provision
check "exits 0" test "$RC" -eq 0
check "host security group t-sg and VM security group t-vm-sg created" bash -c "
    grep -q 'security-group-create t-sg vpc-1' '$CALLS' && grep -q 'security-group-create t-vm-sg vpc-1' '$CALLS'"
check "VM group allows 10.0.0.0/8 in and everything out" bash -c "
    [[ \$(grep -c 'security-group-rule-add sg-2 inbound all --remote 10.0.0.0/8' '$CALLS') -eq 1 &&
       \$(grep -c 'security-group-rule-add sg-2 outbound all --remote 0.0.0.0/0' '$CALLS') -eq 1 ]]"
check "ledger lists both security groups" bash -c "[[ \$(jq -r 'select(.type==\"security-group\").name' '$LEDGER' | sort | tr '\n' ' ') == 't-sg t-vm-sg ' ]]"
check "servers use the host group, not the VM group" bash -c "
    ! grep 'bare-metal-server-create' '$CALLS' | grep -q -- '--pnic-sgs sg-2' && grep 'bare-metal-server-create' '$CALLS' | grep -q -- '--pnic-sgs sg-1'"
check "VLANs 100,201,202 allowed on both PCI interfaces" bash -c "
    grep -q 'bare-metal-server-network-interface-update bm-1 pnic-bm-1 --name name-pnic-bm-1 --allowed-vlans 100,201,202' '$CALLS' &&
    grep -q 'bare-metal-server-network-interface-update bm-2 pnic-bm-2 --name name-pnic-bm-2 --allowed-vlans 100,201,202' '$CALLS'"
check "IP spoofing on for both PCI interfaces" bash -c "
    grep -q 'network-interface-update bm-1 pnic-bm-1 --name name-pnic-bm-1 --allow-ip-spoofing true' '$CALLS' &&
    grep -q 'network-interface-update bm-2 pnic-bm-2 --name name-pnic-bm-2 --allow-ip-spoofing true' '$CALLS'"
check "cluster IP route in every zone's view of the default table, next hop node 1" bash -c "
    for z in eu-de-1 eu-de-2 eu-de-3; do
        grep -q \"vpc-routing-table-route-create vpc-1 rt-def-vpc-1 --zone \$z --destination 10.10.0.50/32 --action deliver --next-hop 10.10.0.5 --name t-cip-0-\$z\" '$CALLS' || exit 1
    done"
check "no ingress table without --tgw" lacks "$CALLS" "vpc-routing-table-create"
check "ledger has three route rows with table and vpc" bash -c "
    [[ \$(jq -r 'select(.type==\"route\" and .vpc==\"vpc-1\" and .table==\"rt-def-vpc-1\").id' '$LEDGER' | wc -l) -eq 3 ]]"
check "routes and spoofing come after the servers run and the cluster IP is reserved" bash -c "
    a=\$(grep -n 'subnet-reserved-ip-create' '$CALLS' | head -1 | cut -d: -f1)
    b=\$(grep -n 'route-create' '$CALLS' | head -1 | cut -d: -f1)
    c=\$(grep -n 'allow-ip-spoofing true' '$CALLS' | head -1 | cut -d: -f1)
    d=\$(grep -n 'bare-metal-server-create.*t-node-02' '$CALLS' | head -1 | cut -d: -f1)
    [[ \$b -gt \$a && \$c -gt \$d ]]"
check "no mgmt subnet and the DC stays in node 1's subnet by default" bash -c "
    ! grep -q 'prefix-mgmt' '$CALLS' && grep -q 'instance-create t-dc-01 vpc-1 eu-de-1' '$CALLS'"

new_env "12b-allowed-vlans-option"
run_provision --allowed-vlans 100
check "exits 0" test "$RC" -eq 0
check "only VLAN 100 sent" bash -c "grep -Eq -- '--allowed-vlans 100( |\$)' '$CALLS' && ! grep -q -- '--allowed-vlans 100,' '$CALLS'"
run_provision --allowed-vlans "abc"
check "a bad VLAN list is refused before any call" bash -c "[[ $RC -ne 0 ]] && grep -qi 'allowed-vlans' '$E/err.txt'"

new_env "13-two-zones-routes"
FAKE_CAP_FAIL="t-node-02@eu-de-1" run_provision
check "exits 0" test "$RC" -eq 0
check "six default-table routes: two cluster IPs in three zones" bash -c "[[ \$(grep -c 'rt-def-vpc-1 --zone' '$CALLS') -eq 6 ]]"
check "10.10.1.50 goes to node 2 (10.10.1.7), 10.10.0.50 to node 1" bash -c "
    grep -q -- '--destination 10.10.1.50/32 --action deliver --next-hop 10.10.1.7' '$CALLS' &&
    grep -q -- '--destination 10.10.0.50/32 --action deliver --next-hop 10.10.0.5' '$CALLS'"

new_env "14-tgw-ingress-table"
run_provision --tgw tgw-1
check "exits 0" test "$RC" -eq 0
check "ingress table created for transit gateway traffic" has "$CALLS" "vpc-routing-table-create vpc-1 --name t-tgw-ingress --transit-gateway-ingress true"
check "ingress route in the zone of the cluster IP" has "$CALLS" "vpc-routing-table-route-create vpc-1 rt-1 --zone eu-de-1 --destination 10.10.0.50/32 --action deliver --next-hop 10.10.0.5 --name t-cip-0"
check "ledger has the routing table with its VPC" jq -e 'select(.type=="routing-table" and .name=="t-tgw-ingress" and .vpc=="vpc-1")' "$LEDGER"
check "ledger has the ingress route row" jq -e 'select(.type=="route" and .table=="rt-1")' "$LEDGER"
before=$(wc -l < "$CALLS")
run_teardown --ledger "$LEDGER" --yes
check "teardown exits 0" test "$TRC" -eq 0
tail -n +"$((before + 1))" "$CALLS" > "$E/tcalls.log"
T="$E/tcalls.log"
check "default table routes, ingress routes, ingress table and VPC deleted in order" bash -c "
    prev=0
    for p in 'route-delete vpc-1 rt-def-vpc-1' 'route-delete vpc-1 rt-1' 'vpc-routing-table-delete vpc-1 rt-1' ' vpc-delete'; do
        n=\$(grep -n -- \"\$p\" '$T' | head -1 | cut -d: -f1)
        [[ -n \$n && \$n -gt \$prev ]] || { echo \"bad order at \$p\"; exit 1; }
        prev=\$n
    done"
check "both security groups deleted" bash -c "grep -q 'security-group-delete sg-1' '$T' && grep -q 'security-group-delete sg-2' '$T'"
check "route rows marked deleted" bash -c "
    for id in \$(jq -r 'select(.type==\"route\").id' '$LEDGER'); do
        jq -e --arg i \$id 'select(.type==\"deleted\" and .id==\$i)' '$LEDGER' >/dev/null || exit 1
    done"

# ---------------------------------------------------------------------------
# Management subnet in a zone that holds no node, and the witness VSI
new_env "15-mgmt-subnet-auto"
run_provision --mgmt-zone auto
check "exits 0" test "$RC" -eq 0
check "mgmt zone is the first zone with no node: eu-de-2" has "$CALLS" "vpc-address-prefix-create t-prefix-mgmt vpc-1 eu-de-2 10.10.20.0/24"
check "mgmt subnet and its own public gateway created" bash -c "
    grep -q 'public-gateway-create t-pgw-mgmt-eu-de-2 vpc-1 eu-de-2' '$CALLS' &&
    grep -q 'subnet-create t-subnet-mgmt vpc-1 --zone eu-de-2 --ipv4-cidr-block 10.10.20.0/24' '$CALLS'"
check "DC is in the mgmt subnet and zone" bash -c "grep -q 'instance-create t-dc-01 vpc-1 eu-de-2 bx2-4x16 subnet-2' '$CALLS'"
check "only one node subnet and one cluster IP, and no cluster IP in the mgmt subnet" bash -c "
    [[ \$(grep -c 'subnet-reserved-ip-create' '$CALLS') -eq 1 ]] && ! grep 'subnet-reserved-ip-create subnet-2' '$CALLS'"
check "ledger rows: mgmt prefix (marked mgmt), subnet, gateway" bash -c "
    jq -e 'select(.type==\"address-prefix\" and .name==\"t-prefix-mgmt\" and .mgmt==\"true\")' '$LEDGER' >/dev/null &&
    jq -e 'select(.type==\"subnet\" and .name==\"t-subnet-mgmt\")' '$LEDGER' >/dev/null &&
    jq -e 'select(.type==\"public-gateway\" and .name==\"t-pgw-mgmt-eu-de-2\")' '$LEDGER' >/dev/null"
check "no witness VSI unless asked" lacks "$CALLS" "t-witness-01"
check "summary names the mgmt subnet" has "$E/out.txt" "Management subnet"

new_env "15b-mgmt-zone-skips-both-node-zones"
FAKE_CAP_FAIL="t-node-02@eu-de-1" run_provision --mgmt-zone auto
check "exits 0" test "$RC" -eq 0
check "nodes in eu-de-1 and eu-de-2, mgmt in eu-de-3" has "$CALLS" "vpc-address-prefix-create t-prefix-mgmt vpc-1 eu-de-3 10.10.20.0/24"

new_env "15c-mgmt-zone-explicit-and-cidr"
run_provision --mgmt-zone eu-de-3 --mgmt-cidr 10.10.30.0/24
check "exits 0" test "$RC" -eq 0
check "mgmt subnet in eu-de-3 with the given CIDR" has "$CALLS" "subnet-create t-subnet-mgmt vpc-1 --zone eu-de-3 --ipv4-cidr-block 10.10.30.0/24"
run_provision --mgmt-zone eu-de-9
check "a zone outside the region is refused before any call" bash -c "[[ $RC -ne 0 ]] && grep -q 'eu-de-9' '$E/err.txt'"

new_env "15d-witness-vsi"
run_provision --mgmt-zone auto --witness-vsi
check "exits 0" test "$RC" -eq 0
check "witness VSI in the mgmt subnet, third zone, host group" has "$CALLS" "instance-create t-witness-01 vpc-1 eu-de-2 bx2-2x8 subnet-2 --image img-std-new --keys key-1 --sgs sg-1"
check "witness has user data and the metadata service" has "$CALLS" "instance-create t-witness-01.*--user-data @.*--metadata-service true"
check "ledger lists the witness instance in eu-de-2" jq -e 'select(.type=="instance" and .name=="t-witness-01" and .zone=="eu-de-2")' "$LEDGER"
check "summary gives -WitnessIP" has "$E/out.txt" "-WitnessIP"
run_provision --witness-vsi
check "--witness-vsi alone implies --mgmt-zone auto" has "$CALLS" "instance-create t-witness-01 vpc-1 eu-de-2"

new_env "15e-teardown-mgmt-and-witness"
run_provision --tgw tgw-1 --mgmt-zone auto --witness-vsi
before=$(wc -l < "$CALLS")
run_teardown --ledger "$LEDGER" --yes
check "teardown exits 0" test "$TRC" -eq 0
tail -n +"$((before + 1))" "$CALLS" > "$E/tcalls.log"
T="$E/tcalls.log"
check "witness and DC deleted before the mgmt subnet; mgmt subnet before its gateway and prefix" bash -c "
    prev=0
    for p in 'instance-delete ins-2' 'instance-delete ins-1' ' subnet-delete subnet-2' 'public-gateway-delete pgw-2' 'vpc-address-prefix-delete vpc-1 pfx-2' ' vpc-delete'; do
        n=\$(grep -n -- \"\$p\" '$T' | head -1 | cut -d: -f1)
        [[ -n \$n && \$n -gt \$prev ]] || { echo \"bad order at \$p\"; exit 1; }
        prev=\$n
    done"

# ---------------------------------------------------------------------------
new_env "16-reuse-platform"
seed_existing_servers
echo "sg-9|t-vm-sg|vpc-1" > "$FAKE_DIR/sgs"
run_provision --reuse-servers "node-a node-b" --tgw tgw-1 --mgmt-zone auto --witness-vsi
check "exits 0" test "$RC" -eq 0
check "existing VM group reused, not created" bash -c "! grep -q 'security-group-create' '$CALLS' && grep -q 'Reusing security group t-vm-sg' '$E/out.txt'"
check "VLANs and spoofing set on the existing servers' PCI interfaces" bash -c "
    grep -q 'network-interface-update bm-1 pnic-on-subnet-1 --name name-pnic-on-subnet-1 --allowed-vlans 100,201,202' '$CALLS' &&
    grep -q 'network-interface-update bm-2 pnic-on-subnet-1 --name name-pnic-on-subnet-1 --allow-ip-spoofing true' '$CALLS'"
check "routes created in the existing VPC" has "$CALLS" "vpc-routing-table-route-create vpc-1 rt-def-vpc-1 --zone eu-de-2 --destination 10.10.0.50/32"
check "ingress table created, transit gateway connection not" bash -c "grep -q 'vpc-routing-table-create vpc-1 --name t-tgw-ingress' '$CALLS' && ! grep -q 'connection-create' '$CALLS'"
check "mgmt subnet and witness created next to the reused servers" bash -c "
    grep -q 'subnet-create t-subnet-mgmt' '$CALLS' && grep -q 'instance-create t-witness-01 vpc-1 eu-de-2' '$CALLS'"

new_env "16b-reuse-missing-vm-group-warns"
seed_existing_servers
run_provision --reuse-servers "node-a node-b"
check "exits 0 and creates no security group" bash -c "[[ $RC -eq 0 ]] && ! grep -q 'security-group-create' '$CALLS'"
check "warns that the VM group is missing" has "$E/err.txt" "No security group t-vm-sg"

# ---------------------------------------------------------------------------
new_env "17-teardown-keep-servers-platform"
mkdir -p "$E/results" "$FAKE_DIR/tables" "$FAKE_DIR/routes"
seed_existing_servers
echo "vpc-1|sg-1|rip-2|test-rg|t-vpc|subnet-1|bx3d-metal-48x256" > "$FAKE_DIR/meta-bm-1"
echo "10.10.20.0/24" > "$FAKE_DIR/res/subnet-2"
for r in pgw-1 pgw-2 pfx-1 pfx-2 rip-1 rip-2 sg-2; do touch "$FAKE_DIR/res/$r"; done
echo pgw-1 > "$FAKE_DIR/pgw-of-subnet-1"; echo pgw-2 > "$FAKE_DIR/pgw-of-subnet-2"
echo bm-1 > "$FAKE_DIR/holds-rip-2"
echo "witness|10.10.20.4" > "$FAKE_DIR/res/ins-2"
printf 'rt-0|default|true\nrt-1|ingress|false\n' > "$FAKE_DIR/tables/vpc-1"
printf 'r1|user\nr2|user\n' > "$FAKE_DIR/routes/rt-0"
printf 'r3|user\n' > "$FAKE_DIR/routes/rt-1"
cat > "$LEDGER" <<'JSONL'
{"type":"vpc","name":"v","id":"vpc-1"}
{"type":"address-prefix","name":"pfx","id":"pfx-1","vpc":"vpc-1"}
{"type":"address-prefix","name":"pfx-mgmt","id":"pfx-2","vpc":"vpc-1","mgmt":"true"}
{"type":"public-gateway","name":"pg1","id":"pgw-1"}
{"type":"public-gateway","name":"pg-mgmt","id":"pgw-2"}
{"type":"subnet","name":"s1","id":"subnet-1"}
{"type":"subnet","name":"s-mgmt","id":"subnet-2"}
{"type":"security-group","name":"host-sg","id":"sg-1"}
{"type":"security-group","name":"vm-sg","id":"sg-2"}
{"type":"key","name":"k","id":"key-1"}
{"type":"routing-table","name":"ingress","id":"rt-1","vpc":"vpc-1"}
{"type":"route","name":"cip-0-eu-de-1","id":"r1","vpc":"vpc-1","table":"rt-0"}
{"type":"route","name":"cip-0-eu-de-2","id":"r2","vpc":"vpc-1","table":"rt-0"}
{"type":"route","name":"cip-0","id":"r3","vpc":"vpc-1","table":"rt-1"}
{"type":"bare-metal-server","name":"node-a","id":"bm-1"}
{"type":"reused-bare-metal-server","name":"node-b","id":"bm-2"}
{"type":"instance","name":"witness","id":"ins-2"}
{"type":"reserved-ip","name":"cluster","id":"rip-1","subnet":"subnet-1"}
{"type":"reserved-ip","name":"server-ip","id":"rip-2","subnet":"subnet-1"}
JSONL
run_teardown --ledger "$LEDGER" --keep-servers
check "plan exits 0 and lists the route rows" bash -c "[[ $TRC -eq 0 ]] && grep -q 'delete route cip-0-eu-de-1' '$E/tout.txt'"
run_teardown --ledger "$LEDGER" --keep-servers --yes
check "teardown exits 0" test "$TRC" -eq 0
T="$CALLS"
check "host group (on the servers' interface) and VM group both kept" bash -c "
    ! grep -q 'security-group-delete' '$T'"
check "mgmt subnet, gateway and prefix deleted; the servers' prefix kept" bash -c "
    grep -q ' subnet-delete subnet-2' '$T' && grep -q 'public-gateway-delete pgw-2' '$T' &&
    grep -q 'vpc-address-prefix-delete vpc-1 pfx-2' '$T' && ! grep -q 'address-prefix-delete vpc-1 pfx-1' '$T'"
check "witness deleted" has "$T" "instance-delete ins-2"
check "all routes and the ingress table deleted" bash -c "
    for r in 'rt-0 r1' 'rt-0 r2' 'rt-1 r3'; do grep -q \"route-delete vpc-1 \$r -f\" '$T' || exit 1; done
    grep -q 'vpc-routing-table-delete vpc-1 rt-1 -f' '$T'"
check "route rows marked deleted" bash -c "
    for id in r1 r2 r3; do jq -e --arg i \$id 'select(.type==\"deleted\" and .id==\$i)' '$LEDGER' >/dev/null || exit 1; done"
check "servers, VPC and prefix rows not marked deleted" bash -c "
    for id in bm-1 bm-2 vpc-1 pfx-1 sg-1; do ! jq -e --arg i \$id 'select(.type==\"deleted\" and .id==\$i)' '$LEDGER' >/dev/null || exit 1; done"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if ((FAIL)); then printf 'FAILED: %s\n' "${FAILED_NAMES[@]}"; exit 1; fi
exit 0
