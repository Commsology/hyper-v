#!/usr/bin/env bash
#
# teardown.sh — remove what provision.sh created, using its ledger
#
# Reads ledger.jsonl (one JSON line per created resource, written by
# provision.sh), skips every id already marked {"type":"deleted"}, and deletes
# the rest in dependency order:
#
#   1. VSIs, then bare metal servers: stop each, delete it, wait until gone
#   2. VLAN interface rows: they go with their bare metal server, so they are
#      only marked deleted (no call)
#   3. volumes (after the VSIs they were attached to; a volume already gone,
#      such as an auto-deleted boot volume, is only marked deleted)
#   4. routing tables: custom routes of each VPC's default table, then each
#      custom table's routes, then the custom table (before the VPC). Route rows
#      (the cluster IP routes) are marked deleted once their table is cleared.
#   5. reserved IPs (after the servers: IBM Cloud refuses to delete one that is
#      bound to an interface)
#   6. transit gateway connection (before the VPC)
#   7. subnets (public gateway detached first); wait until they are gone
#   8. public gateways
#   9. address prefixes (before the VPC)
#  10. security group
#  11. VPC
#  12. SSH key
#
# Resources in another region (a ledger row with a "region", or a "zone" in that region,
# or a VLAN interface of a server there) are deleted in a second pass: the script sets the
# CLI target to that region, runs the same twelve steps, and sets the target back at the end.
# Rows with no region are deleted in the region the CLI targets when the script starts.
#
# With --keep-servers the bare metal servers stay (rows of type
# bare-metal-server and reused-bare-metal-server) and so does everything they
# need: the VPC and its address prefixes (but not the management subnet's prefix,
# which is deleted with the management subnet), the subnet and public gateway of each
# server, the security groups (the host group is on its interface; the VM group
# stays so that a rebuild finds it), the IP reserved for its interface, and the
# SSH key. A server cannot be moved to another subnet or VPC,
# so these cannot go while the server exists. Everything else is deleted as
# above, plus the VLAN interfaces on the servers (deleted from the server by a
# call). The transit gateway connection is kept unless --delete-tgw is also
# given. Rebuild on the same servers with provision.sh --reuse-servers.
#
# The resource group is never deleted: it may hold other things. Rows with no id
# (a create that failed) are skipped.
#
# Each successful delete appends {"type":"deleted","id":...} to the ledger, so a
# second run (or a run after a partial failure) only does what is left.
#
# Without --yes the script prints the plan and deletes nothing.
#
# Usage:
#   ./teardown.sh --ledger results/2026-11-27/ledger.jsonl          # plan only
#   ./teardown.sh --ledger results/2026-11-27/ledger.jsonl --yes    # delete
#
set -euo pipefail

LEDGER=""
YES=false
KEEP_SERVERS=false
DELETE_TGW=false
KEEP_JSON=""
KEPT_SERVERS="[]"
ALL_LIVE="[]"
POLL_INTERVAL="${POLL_INTERVAL:-15}"
DELETE_TIMEOUT=1800
FAILURES=()

if [[ -t 1 ]]; then
    C_BLUE=$'\033[1;34m'; C_YEL=$'\033[1;33m'; C_RED=$'\033[1;31m'; C_OFF=$'\033[0m'
else
    C_BLUE=""; C_YEL=""; C_RED=""; C_OFF=""
fi
log()  { printf '\n%s==>%s %s\n' "$C_BLUE" "$C_OFF" "$*"; }
info() { printf '  %s\n' "$*"; }
warn() { printf '  %sWARNING:%s %s\n' "$C_YEL" "$C_OFF" "$*" >&2; }
err()  { printf '%sERROR:%s %s\n' "$C_RED" "$C_OFF" "$*" >&2; exit 1; }

usage() {
    cat <<EOF
Usage: teardown.sh --ledger <file> [--yes] [--keep-servers [--delete-tgw]]

  --ledger <file>   ledger.jsonl written by provision.sh (required)
  --keep-servers    Keep the bare metal servers and what they depend on (their
                    VPC, subnets, public gateways, security group, key); delete
                    the rest. Then rebuild with provision.sh --reuse-servers.
  --delete-tgw      With --keep-servers: also delete the transit gateway
                    connection (kept by default)
  --yes             Actually delete. Without it, print the plan only.
  --dry-run         Same as leaving out --yes
  -h, --help        This text
EOF
}

while (($#)); do
    case "$1" in
        --ledger)  LEDGER="${2:?--ledger needs a file}"; shift 2 ;;
        --keep-servers) KEEP_SERVERS=true; shift ;;
        --delete-tgw)   DELETE_TGW=true; shift ;;
        --yes)     YES=true; shift ;;
        --dry-run) YES=false; shift ;;
        -h|--help) usage; exit 0 ;;
        *)         usage >&2; err "Unknown option: $1" ;;
    esac
done

command -v jq >/dev/null || err "jq is required"
[[ -n "$LEDGER" ]]       || { usage >&2; err "--ledger is required"; }
[[ -f "$LEDGER" ]]       || err "Ledger not found: $LEDGER"
[[ "$DELETE_TGW" != true || "$KEEP_SERVERS" == true ]] \
    || err "--delete-tgw only makes sense with --keep-servers (without it the connection is deleted anyway)"

# The region the CLI targets now. Rows of this region are handled with the rows that name no region.
HOME_REGION=$(ibmcloud target --output json 2>/dev/null | jq -r '.region.name // empty' 2>/dev/null || true)
[[ -n "$HOME_REGION" ]] || echo "WARNING: cannot read the CLI's target region; resources in other regions are not told apart from this one" >&2
GROUP=""          # region of the rows being handled: "" is the starting region
SWITCHED=false

# Rows not yet deleted, as a JSON array in creation order, each with its region in "_region"
# ("" for the starting region). Rows with no id and resource-group rows are left out: teardown
# cannot act on them. Only the rows of the current GROUP are kept.
# shellcheck disable=SC2016  # jq program, not shell
LIVE_JQ='
    def zone_region: if .zone then (.zone | sub("-[0-9]+$"; "")) else "" end;
    (map(select(.type == "deleted") | .id)) as $d
    | (map(select(.type == "bare-metal-server") | {key: .name, value: (.region // zone_region)}) | from_entries) as $srv
    | map(select(.type != "deleted" and .type != "resource-group" and (.id // "") != "")
          | select(.id as $i | ($d | index($i)) | not)
          | . + {_region: (.region // (if .type == "bm-vlan-interface" then ($srv[.server] // "") else zone_region end))}
          | . + {_region: (if ._region == $home then "" else ._region end)})'
live_rows() {
    jq -sc --arg g "$GROUP" --arg home "$HOME_REGION" "$LIVE_JQ | map(select(._region == \$g))" "$LEDGER"
}
# group_names — the regions that still hold rows: the starting region first, then the others.
group_names() {
    jq -sr --arg home "$HOME_REGION" "$LIVE_JQ | map(._region) | unique | .[]" "$LEDGER"
}

# load_live — LIVE is the rows still to delete. ALL_LIVE is every live row. With
# --keep-servers (once KEEP_JSON is known) LIVE leaves out what must stay.
load_live() {
    LIVE=$(live_rows); ALL_LIVE="$LIVE"
    [[ -n "$KEEP_JSON" ]] || return 0
    LIVE=$(printf '%s' "$LIVE" | jq -c --argjson keep "$KEEP_JSON" --argjson tgw "$DELETE_TGW" '
        map(select(
            ((.type | IN("bare-metal-server", "reused-bare-metal-server", "key", "security-group")) | not)
            and (((.id as $i | $keep | index($i)) == null))
            and (((.type == "address-prefix") and ((.mgmt // "") != "true") and ((.vpc // "") as $v | ($keep | index($v)) != null)) | not)
            and (((.type | IN("tg-connection", "tgw-connection")) and ($tgw | not)) | not)))')
}

# compute_keep — read each live server and collect the ids it depends on.
compute_keep() {
    KEPT_SERVERS=$(printf '%s' "$ALL_LIVE" | jq -c \
        '[.[] | select(.type == "bare-metal-server" or .type == "reused-bare-metal-server")]')
    local ids=() row id json sub pgw pnic x
    while IFS= read -r row; do
        [[ -z "$row" ]] && continue
        id=$(field "$row" id)
        if ! json=$(ibmcloud is bare-metal-server "$id" --output json 2>/dev/null); then
            warn "Cannot read server $id: its subnet and VPC are NOT protected by this run"
            continue
        fi
        while IFS= read -r x; do [[ -n "$x" ]] && ids+=("$x"); done < <(printf '%s' "$json" | jq -r '
            .vpc.id, .primary_network_interface.subnet.id, .primary_network_interface.primary_ip.id
            | select(. != null)')
        # The server JSON has no security groups; read them from its primary interface.
        pnic=$(printf '%s' "$json" | jq -r '.primary_network_interface.id // empty')
        if [[ -n "$pnic" ]]; then
            while IFS= read -r x; do [[ -n "$x" ]] && ids+=("$x"); done < <(
                ibmcloud is bare-metal-server-network-interface "$id" "$pnic" --output json 2>/dev/null \
                    | jq -r '.security_groups[]?.id // empty')
        fi
        sub=$(printf '%s' "$json" | jq -r '.primary_network_interface.subnet.id // empty')
        if [[ -n "$sub" ]]; then
            pgw=$(ibmcloud is subnet "$sub" --output json 2>/dev/null | jq -r '.public_gateway.id // empty')
            [[ -n "$pgw" ]] && ids+=("$pgw")
        fi
    done < <(printf '%s' "$KEPT_SERVERS" | jq -c '.[]')
    KEEP_JSON=$(printf '%s\n' "${ids[@]+"${ids[@]}"}" | jq -R 'select(length > 0)' | jq -sc .)
}

# rows_of TYPE — live rows of one type, newest first, one JSON object per line.
rows_of() {
    printf '%s' "$LIVE" | jq -c --arg t "$1" '[.[] | select(.type == $t)] | reverse | .[]'
}

mark_deleted() {
    jq -cn --arg id "$1" --arg time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '{type:"deleted",id:$id,time:$time}' >> "$LEDGER"
}

# run_delete LABEL ID CMD... — run one delete; record failure instead of stopping.
# Marks the ledger only when waiting is not needed; callers that wait mark after.
run_delete() {
    local label="$1"; shift
    echo "  + ibmcloud $*"
    if ibmcloud "$@"; then return 0; fi
    warn "Delete failed: $label"
    FAILURES+=("$label")
    return 1
}

# wait_gone CMD... — poll until the get command fails (resource no longer found).
wait_gone() {
    local label="$1"; shift
    local start; start=$(date +%s)
    while ibmcloud "$@" >/dev/null 2>&1; do
        if (( $(date +%s) - start >= DELETE_TIMEOUT )); then
            warn "Timed out waiting for $label to be deleted"
            FAILURES+=("$label (timeout)")
            return 1
        fi
        info "Waiting for $label to be deleted..."
        sleep "$POLL_INTERVAL"
    done
}

server_status() { # TYPE ID — instance or bare-metal-server status, empty if unreadable
    ibmcloud is "$1" "$2" --output json 2>/dev/null | jq -r '.status // empty'
}

# wait_stopped TYPE ID — poll until the server is stopped (or failed, which can also be deleted).
wait_stopped() {
    local t="$1" id="$2" st start; start=$(date +%s)
    while :; do
        st=$(server_status "$t" "$id")
        [[ "$st" == stopped || "$st" == failed ]] && return 0
        if (( $(date +%s) - start >= DELETE_TIMEOUT )); then
            warn "Timed out waiting for $t $id to stop (status: ${st:-unknown})"
            FAILURES+=("$t $id (stop timeout)")
            return 1
        fi
        info "Waiting for $t $id to stop (status: ${st:-unknown})..."
        sleep "$POLL_INTERVAL"
    done
}

# vpc_rows — every live VPC row, kept ones too: their custom routes always go.
vpc_rows() {
    printf '%s' "$ALL_LIVE" | jq -c '[.[] | select(.type == "vpc")] | reverse | .[]'
}

field() { printf '%s' "$1" | jq -r --arg k "$2" '.[$k] // empty'; }

###############################################################################
TYPES="instance bare-metal-server bm-vlan-interface volume routing-table route reserved-ip tg-connection tgw-connection subnet public-gateway address-prefix security-group vpc key"

# enter_group — point the CLI at the region of GROUP. The starting region needs no change. In a
# plan-only run the target is changed only when --keep-servers must read servers there.
enter_group() {
    [[ -n "$GROUP" ]] || return 0
    if [[ "$YES" == true || "$KEEP_SERVERS" == true ]]; then
        log "Region $GROUP"
        ibmcloud target -r "$GROUP" >/dev/null || err "Cannot set the target region to $GROUP"
        SWITCHED=true
    fi
}

# plan_group — print what this region's pass will do.
plan_group() {
    log "Plan (from $LEDGER)${GROUP:+, region $GROUP}"
    for t in $TYPES; do
        if [[ "$t" == routing-table ]]; then
            while IFS= read -r row; do
                [[ -z "$row" ]] && continue
                info "delete custom routes of the default routing table in vpc $(field "$row" name) ($(field "$row" id))"
            done < <(vpc_rows)
        fi
        while IFS= read -r row; do
            [[ -z "$row" ]] && continue
            case "$t" in
                bm-vlan-interface)
                    if [[ "$KEEP_SERVERS" == true ]]; then
                        info "delete $t $(field "$row" name) ($(field "$row" id)) from server $(field "$row" server)"
                    else
                        info "mark deleted $t $(field "$row" name) ($(field "$row" id)), removed with its server"
                    fi ;;
                *)                 info "delete $t $(field "$row" name) ($(field "$row" id))" ;;
            esac
        done < <(rows_of "$t")
    done
    if [[ -z "$GROUP" ]]; then
        while IFS= read -r row; do
            info "keep resource-group $(field "$row" name) ($(field "$row" id)), teardown never deletes it"
        done < <(jq -c 'select(.type == "resource-group")' "$LEDGER" | sort -u)
    fi
    if [[ "$KEEP_SERVERS" == true ]]; then
        while IFS= read -r row; do
            [[ -z "$row" ]] && continue
            info "keep $(field "$row" type) $(field "$row" name) ($(field "$row" id)), --keep-servers"
        done < <(jq -nc --argjson all "$ALL_LIVE" --argjson l "$LIVE" '$all[] | select(. as $r | ($l | index([$r]) ) == null)')
    fi
}

delete_group() {
# 1. DC VSI, then bare metal servers. IBM Cloud deletes a server only when it is
#    stopped, so stop each one (hard: its data is being destroyed anyway), wait
#    for stopped, delete, then wait for all of them before touching subnets.
log "Stopping and deleting the DC and the bare metal servers"
STOPPED=()
for t in instance bare-metal-server; do
    while IFS= read -r row; do
        [[ -z "$row" ]] && continue
        id=$(field "$row" id)
        st=$(server_status "$t" "$id")
        if [[ "$st" != stopped && "$st" != failed ]]; then
            if [[ "$t" == bare-metal-server ]]; then
                stop_args=(is bare-metal-server-stop "$id" --type hard -f)
            else
                stop_args=(is instance-stop "$id" -f)
            fi
            echo "  + ibmcloud ${stop_args[*]}"
            if ! ibmcloud "${stop_args[@]}"; then
                warn "Stop failed: $t $id"; FAILURES+=("$t $id (stop)"); continue
            fi
        fi
        STOPPED+=("$t:$id")
    done < <(rows_of "$t")
done
PENDING=()
for p in ${STOPPED[@]+"${STOPPED[@]}"}; do
    t="${p%%:*}"; id="${p#*:}"
    wait_stopped "$t" "$id" || continue
    if run_delete "$t $id" is "${t}-delete" "$id" -f; then PENDING+=("$t:$id"); fi
done
for p in ${PENDING[@]+"${PENDING[@]}"}; do
    get="${p%%:*}"; id="${p#*:}"
    wait_gone "$get $id" is "$get" "$id" --output json && mark_deleted "$id"
done

# 2. VLAN interfaces go with their bare metal server. Mark a row deleted once no
#    live server of that name is left.
load_live
while IFS= read -r row; do
    [[ -z "$row" ]] && continue
    srv=$(field "$row" server)
    if [[ "$KEEP_SERVERS" == true ]]; then
        sid=$(printf '%s' "$KEPT_SERVERS" | jq -r --arg n "$srv" '[.[] | select(.name == $n)][0].id // empty')
        if [[ -z "$sid" ]]; then
            warn "bm-vlan-interface $(field "$row" id) kept: server $srv is not in the ledger"
            continue
        fi
        run_delete "bm-vlan-interface $(field "$row" id)" is bare-metal-server-network-interface-delete \
            "$sid" "$(field "$row" id)" -f && mark_deleted "$(field "$row" id)"
    elif [[ "$(printf '%s' "$LIVE" | jq --arg n "$srv" '[.[] | select(.type == "bare-metal-server" and .name == $n)] | length')" -eq 0 ]]; then
        mark_deleted "$(field "$row" id)"
    else
        warn "bm-vlan-interface $(field "$row" id) kept: server $srv is not deleted"
    fi
done < <(rows_of bm-vlan-interface)

# 3. Volumes, after the VSIs they were attached to
log "Deleting volumes"
while IFS= read -r row; do
    [[ -z "$row" ]] && continue
    id=$(field "$row" id)
    if ! ibmcloud is volume "$id" --output json >/dev/null 2>&1; then
        info "volume $id is already gone"
        mark_deleted "$id"
        continue
    fi
    if run_delete "volume $id" is volume-delete "$id" -f; then
        wait_gone "volume $id" is volume "$id" --output json && mark_deleted "$id"
    fi
done < <(rows_of volume)

# 4. Routing tables. Delete every user-made route of a table, then the table.
#    Routes made by the service (origin other than user) cannot be deleted and go
#    with the VPC. The default table is never deleted, only its user routes.
delete_user_routes() { # LABEL VPC TABLE
    local label="$1" vpc="$2" table="$3" routes rid rc=0
    if ! routes=$(ibmcloud is vpc-routing-table-routes "$vpc" "$table" --output json); then
        warn "Cannot list routes: $label"; FAILURES+=("$label (list routes)"); return 1
    fi
    while IFS= read -r rid; do
        [[ -z "$rid" ]] && continue
        run_delete "route $rid of $label" is vpc-routing-table-route-delete "$vpc" "$table" "$rid" -f || rc=1
    done < <(printf '%s' "$routes" | jq -r '.[] | select(.origin == "user") | .id')
    # A route row is done once its table has been cleared of user routes.
    if [[ "$rc" -eq 0 ]]; then
        while IFS= read -r rid; do
            [[ -n "$rid" ]] && mark_deleted "$rid"
        done < <(printf '%s' "$LIVE" | jq -r --arg t "$table" '.[] | select(.type == "route" and .table == $t) | .id')
    fi
    return "$rc"
}
log "Deleting routing tables"
while IFS= read -r row; do
    [[ -z "$row" ]] && continue
    vpc=$(field "$row" id)
    if ! tables=$(ibmcloud is vpc-routing-tables "$vpc" --output json); then
        warn "Cannot list routing tables of vpc $vpc"; FAILURES+=("vpc $vpc (list routing tables)"); continue
    fi
    dflt=$(printf '%s' "$tables" | jq -r '.[] | select(.is_default) | .id')
    [[ -n "$dflt" ]] && delete_user_routes "default routing table $dflt" "$vpc" "$dflt"
done < <(vpc_rows)
while IFS= read -r row; do
    [[ -z "$row" ]] && continue
    id=$(field "$row" id); vpc=$(field "$row" vpc)
    delete_user_routes "routing-table $id" "$vpc" "$id" || continue
    run_delete "routing-table $id" is vpc-routing-table-delete "$vpc" "$id" -f && mark_deleted "$id"
done < <(rows_of routing-table)

# 5. Reserved IPs, now that nothing holds them
log "Deleting reserved IPs"
while IFS= read -r row; do
    [[ -z "$row" ]] && continue
    id=$(field "$row" id)
    run_delete "reserved-ip $id" is subnet-reserved-ip-delete "$(field "$row" subnet)" "$id" -f \
        && mark_deleted "$id"
done < <(rows_of reserved-ip)

# 6. Transit gateway connection
while IFS= read -r row; do
    [[ -z "$row" ]] && continue
    id=$(field "$row" id); tgw=$(printf '%s' "$row" | jq -r '.tgw // .gateway // empty')
    log "Deleting transit gateway connection"
    if run_delete "tg-connection $id" tg connection-delete "$tgw" "$id" -f; then
        wait_gone "tg-connection $id" tg connection "$tgw" "$id" --output json && mark_deleted "$id"
    fi
done < <(rows_of tg-connection; rows_of tgw-connection)

# 7. Subnets: detach the public gateway first
while IFS= read -r row; do
    [[ -z "$row" ]] && continue
    id=$(field "$row" id)
    log "Deleting subnet $(field "$row" name)"
    echo "  + ibmcloud is subnet-public-gateway-detach $id -f"
    ibmcloud is subnet-public-gateway-detach "$id" -f || info "(no public gateway attached, or already detached)"
    if run_delete "subnet $id" is subnet-delete "$id" -f; then
        wait_gone "subnet $id" is subnet "$id" --output json && mark_deleted "$id"
    fi
done < <(rows_of subnet)

# 8-12. The rest, in order
delete_simple() { # TYPE DELETE-ARGS... (id inserted after args)
    local t="$1"; shift
    local row id
    while IFS= read -r row; do
        [[ -z "$row" ]] && continue
        id=$(field "$row" id)
        if run_delete "$t $id" "$@" "$id" -f; then mark_deleted "$id"; fi
    done < <(rows_of "$t")
}
log "Deleting public gateways"
delete_simple public-gateway is public-gateway-delete

log "Deleting address prefixes"
while IFS= read -r row; do
    [[ -z "$row" ]] && continue
    id=$(field "$row" id)
    if run_delete "address-prefix $id" is vpc-address-prefix-delete "$(field "$row" vpc)" "$id" -f; then
        mark_deleted "$id"
    fi
done < <(rows_of address-prefix)

log "Deleting security group"
delete_simple security-group is security-group-delete
log "Deleting VPC"
delete_simple vpc is vpc-delete
log "Deleting SSH key"
delete_simple key is key-delete

}

ANY=false
GROUPS_TO_RUN=()
while IFS= read -r g; do GROUPS_TO_RUN+=("$g"); done < <(group_names)
if ((${#GROUPS_TO_RUN[@]} == 0)); then
    echo "Nothing to delete: every resource in $LEDGER is already marked deleted."
    exit 0
fi
for GROUP in "${GROUPS_TO_RUN[@]}"; do
    enter_group
    KEEP_JSON=""
    load_live
    if [[ "$KEEP_SERVERS" == true ]]; then
        compute_keep
        load_live
    fi
    [[ "$(printf '%s' "$LIVE" | jq 'length')" -eq 0 ]] && continue
    ANY=true
    plan_group
    [[ "$YES" == true ]] && delete_group
done
if [[ "$SWITCHED" == true && -n "$HOME_REGION" ]]; then
    ibmcloud target -r "$HOME_REGION" >/dev/null || warn "Could not set the target region back to $HOME_REGION"
fi
if [[ "$ANY" != true ]]; then
    echo "Nothing to delete: every resource in $LEDGER is already marked deleted or kept."
    exit 0
fi
if [[ "$YES" != true ]]; then
    echo
    echo "Nothing deleted. Run again with --yes to delete these resources."
    exit 0
fi

if ((${#FAILURES[@]})); then
    printf '\n%sTeardown finished with failures:%s\n' "$C_RED" "$C_OFF" >&2
    printf '  %s\n' "${FAILURES[@]}" >&2
    echo "Fix the cause and run the same command again; it only repeats what is left." >&2
    exit 1
fi
log "Teardown complete"
