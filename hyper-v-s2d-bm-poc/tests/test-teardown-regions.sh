#!/usr/bin/env bash
#
# Tests that teardown.sh removes resources in more than one region, and a transit gateway
# connection recorded as "tgw-connection". Runs against the fake ibmcloud; nothing here talks
# to IBM Cloud. The ledger mirrors the lab ledger: servers and the witness in eu-de, and a DR
# VPC, host, VLAN interface and gateway connection in eu-es.
#
# Usage: ./tests/test-teardown-regions.sh
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
FAKE_BIN="$HERE/fake-ibmcloud"
WORK="$(mktemp -d)"
trap 'rm -r "$WORK"' EXIT

PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; }
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }

E="$WORK/env"; mkdir -p "$E/results"
export FAKE_DIR="$E/fake"
mkdir -p "$FAKE_DIR/res"
: > "$FAKE_DIR/calls.log"
CALLS="$FAKE_DIR/calls.log"
LEDGER="$E/results/ledger.jsonl"

for r in vpc-1 sg-1 key-1 tgc-1 vpc-dr sg-dr key-dr tgwc-1; do touch "$FAKE_DIR/res/$r"; done
for r in subnet-1 subnet-dr; do echo "10.10.0.0/24" > "$FAKE_DIR/res/$r"; done
echo "node-03b|eu-de-3|running||10.10.2.10" > "$FAKE_DIR/res/bm-1"; echo 0 > "$FAKE_DIR/polls-bm-1"
echo "dr-01|eu-es-1|running||10.10.50.4" > "$FAKE_DIR/res/bm-dr"; echo 0 > "$FAKE_DIR/polls-bm-dr"
echo "witness|10.10.0.12" > "$FAKE_DIR/res/ins-1"
for r in vpc-dr sg-dr key-dr subnet-dr bm-dr; do echo eu-es > "$FAKE_DIR/region-$r"; done
cat > "$LEDGER" <<'JSONL'
{"type":"resource-group","name":"rg","id":"rg-1"}
{"type":"vpc","name":"poc-s2d-bm-vpc","id":"vpc-1"}
{"type":"subnet","name":"poc-s2d-bm-subnet","id":"subnet-1"}
{"type":"security-group","name":"poc-s2d-bm-sg","id":"sg-1"}
{"type":"key","name":"poc-s2d-bm-spike-key","id":"key-1"}
{"type":"tg-connection","name":"poc-s2d-bm-vpc","id":"tgc-1","tgw":"tgw-1"}
{"type":"bare-metal-server","name":"poc-s2d-bm-node-03b","id":"bm-1","zone":"eu-de-3"}
{"type":"instance","name":"poc-s2d-bm-witness-01","id":"ins-1","zone":"eu-de-1"}
{"type":"vpc","name":"poc-s2d-bm-dr-vpc","id":"vpc-dr","region":"eu-es"}
{"type":"address-prefix","name":"poc-s2d-bm-dr-prefix-1","id":"pfx-dr","vpc":"vpc-dr","region":"eu-es"}
{"type":"subnet","name":"poc-s2d-bm-dr-subnet","id":"subnet-dr","region":"eu-es"}
{"type":"security-group","name":"poc-s2d-bm-dr-sg","id":"sg-dr","region":"eu-es"}
{"type":"key","name":"poc-s2d-bm-dr-key","id":"key-dr","region":"eu-es"}
{"type":"bare-metal-server","name":"poc-s2d-bm-dr-01","id":"bm-dr","zone":"eu-es-1"}
{"type":"tgw-connection","name":"poc-s2d-bm-dr-vpc","id":"tgwc-1","gateway":"tgw-1"}
{"type":"bm-vlan-interface","name":"vbr-hv-win01-dr-nic","id":"vlan-dr","server":"poc-s2d-bm-dr-01"}
JSONL

run_teardown() {
    PATH="$FAKE_BIN:$PATH" POLL_INTERVAL=0 "$ROOT/teardown.sh" "$@" >"$E/tout.txt" 2>"$E/terr.txt"
    TRC=$?
}

echo "plan"
run_teardown --ledger "$LEDGER"
check "plan exits 0" test "$TRC" -eq 0
for p in 'bare-metal-server poc-s2d-bm-node-03b' 'instance poc-s2d-bm-witness-01' 'bare-metal-server poc-s2d-bm-dr-01' \
         'tgw-connection poc-s2d-bm-dr-vpc' 'tg-connection poc-s2d-bm-vpc' 'vpc poc-s2d-bm-dr-vpc' \
         'subnet poc-s2d-bm-dr-subnet' 'security-group poc-s2d-bm-dr-sg' 'key poc-s2d-bm-dr-key' \
         'address-prefix poc-s2d-bm-dr-prefix-1' 'bm-vlan-interface vbr-hv-win01-dr-nic'; do
    check "plan lists: $p" grep -q -- "$p" "$E/tout.txt"
done
check "plan names the second region" grep -q 'eu-es' "$E/tout.txt"
check "plan made no calls" test ! -s "$CALLS"

echo "delete"
run_teardown --ledger "$LEDGER" --yes
check "teardown exits 0" test "$TRC" -eq 0
check "no failures reported" bash -c "! grep -q 'failures' '$E/terr.txt'"
check "every resource is gone from the fake" bash -c "[[ -z \$(ls '$FAKE_DIR/res') ]]"
check "the DR rows are deleted after the target moved to eu-es" bash -c "
    t=\$(grep -n 'target -r eu-es' '$CALLS' | head -1 | cut -d: -f1)
    v=\$(grep -n 'vpc-delete vpc-dr' '$CALLS' | head -1 | cut -d: -f1)
    [[ -n \$t && -n \$v && \$t -lt \$v ]]"
check "the DR gateway connection goes before the DR VPC" bash -c "
    c=\$(grep -n 'connection-delete tgw-1 tgwc-1' '$CALLS' | head -1 | cut -d: -f1)
    v=\$(grep -n 'vpc-delete vpc-dr' '$CALLS' | head -1 | cut -d: -f1)
    [[ -n \$c && -n \$v && \$c -lt \$v ]]"
check "the target is set back to eu-de at the end" bash -c "[[ \$(grep 'target -r' '$CALLS' | tail -1) == 'target -r eu-de' ]]"
check "every ledger row is marked deleted" bash -c "
    jq -s '(map(select(.type==\"deleted\")|.id)) as \$d | [.[] | select(.type!=\"deleted\" and .type!=\"resource-group\") | select(.id as \$i | (\$d|index(\$i))|not)] | length' '$LEDGER' | grep -qx 0"

echo "second run"
before=$(wc -l < "$CALLS")
run_teardown --ledger "$LEDGER" --yes
check "second run exits 0 and changes nothing" bash -c "[[ $TRC -eq 0 && \$(wc -l < '$CALLS') -eq $before ]]"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
