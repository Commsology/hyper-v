#!/usr/bin/env bash
#
# provision.sh — IBM Cloud VPC Hyper-V + S2D PoC provisioning (bare metal)
#
# Builds a two-node Hyper-V + Storage Spaces Direct cluster on IBM Cloud VPC
# bare metal, using IBM's stock Windows Server 2025 Datacenter image (no custom
# image). A small domain controller VSI (stock Standard image) goes in node 1's
# subnet.
#
# Bare metal capacity failure is asynchronous: the create call succeeds and the
# server later moves to status "failed" with reason "cannot_start_capacity".
# The script then deletes that server and tries the next zone. The two nodes
# may end up in different zones; that is supported. With --profiles, node 1
# tries every zone with the first profile, then every zone with the next one;
# node 2 then uses node 1's profile only, so both nodes have the same hardware.
#
# Every resource created is appended to a ledger (ledger.jsonl) so that
# teardown.sh can remove exactly what this run made.
#
# Usage:
#   ./provision.sh --rg <rg> --win-password <pw> --ssh-pubkey ~/.ssh/id_rsa.pub
#   ./provision.sh --rg <rg> --win-password <pw> --ssh-pubkey <file> --tgw <tgw-id>
#   ./provision.sh --dry-run --rg <rg> --win-password <pw> --ssh-pubkey <file>
#
# The platform the reference architecture asks for is built here too, so the
# tutorials do not create it by hand later:
#   - two security groups: <prefix>-sg for the hosts, <prefix>-vm-sg for VM VLAN
#     interfaces (HV-SEC-REQD-001);
#   - the VLAN allow list (--allowed-vlans) and IP spoofing on both nodes' PCI
#     interfaces;
#   - one /32 route per cluster IP to the node that holds it, in every zone of the
#     default routing table and, with --tgw, in a transit gateway ingress table
#     (HV-NET-REQD-004);
#   - with --mgmt-zone, a management subnet in a zone that holds no node, with the
#     domain controller in it (HV-MGT-REQD-007); with --witness-vsi, a file share
#     witness VSI in that subnet (HV-AVL-REQD-005).
#
# Rebuild on servers you already have (bare metal capacity is scarce):
#   ./teardown.sh --ledger <old ledger> --keep-servers --yes
#   ./provision.sh --reuse-servers "<node1> <node2>" --rg <rg> --win-password <pw> \
#       --ssh-pubkey <file>
# This stops each named server, re-initialises it with the stock image and fresh
# user data (IBM Cloud keeps the server, its interface and its zone), starts it,
# and reuses the VPC, subnets and security group the servers sit in. It creates
# only what is missing: the DC VSI, the cluster IPs and, if absent, the SSH key.
# The ledger rows for the servers have type reused-bare-metal-server, which
# teardown.sh never deletes.
#
set -euo pipefail

###############################################################################
# Defaults & constants
###############################################################################
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

PREFIX="poc-s2d-bm"
REGION="eu-de"
ZONES="eu-de-1 eu-de-2 eu-de-3"
RG="poc-s2d-bm-rg"
WIN_PASSWORD="${WIN_ADMIN_PASSWORD:-}"
SSH_PUBKEY=""
TGW_ID=""
DRY_RUN=false
RESULTS_DIR=""
REUSE_SERVERS=""
RU_JSON=()
NODE1_NAME="" ; NODE2_NAME=""

ALLOWED_VLANS="100,201,202"
MGMT_ZONE=""                # "", "auto" or a zone name
MGMT_CIDR="10.10.20.0/24"
WITNESS_VSI=false
WITNESS_PROFILE="bx2-2x8"

NODE_PROFILE="bx3d-metal-48x256"
NODE_PROFILES=""
DC_PROFILE="bx2-4x16"
NODE_IMAGE_PREFIX="ibm-windows-server-2025-full-datacenter-amd64-"
DC_IMAGE_PREFIX="ibm-windows-server-2025-full-standard-amd64-"
USERDATA_TEMPLATE="$SCRIPT_DIR/userdata.ps1.tmpl"

BM_TIMEOUT=3600             # a bare metal server takes 15-35 minutes to start
VSI_TIMEOUT=900
DELETE_TIMEOUT=900
POLL_INTERVAL="${POLL_INTERVAL:-60}"   # seconds

# Populated during the run
VPC_ID=""
VPC_CRN=""
SG_ID=""
VM_SG_ID=""
MGMT_SUBNET_ID=""
KEY_ID=""
NODE_IMAGE_ID=""
DC_IMAGE_ID=""
USERDATA_FILE=""
LEDGER=""
IC_OUT=""

NODE_ZONE=""
NODE_IP=""
NODE_ID=""
NODE1_ZONE="" ; NODE1_IP="" ; NODE1_ID="" ; NODE_PROFILE_USED=""
NODE2_ZONE="" ; NODE2_IP="" ; NODE2_ID=""
DC_IP="" ; DC_ZONE=""
WITNESS_ID="" ; WITNESS_IP=""
NODE_ZONES_USED=()

CLEANUP_FILES=()

###############################################################################
# Helpers
###############################################################################
if [[ -t 1 ]]; then
    C_BLUE=$'\033[1;34m'; C_YEL=$'\033[1;33m'; C_RED=$'\033[1;31m'; C_OFF=$'\033[0m'
else
    C_BLUE=""; C_YEL=""; C_RED=""; C_OFF=""
fi
log()  { printf '\n%s==>%s %s\n' "$C_BLUE" "$C_OFF" "$*"; }
info() { printf '  %s\n' "$*"; }
warn() { printf '  %sWARNING:%s %s\n' "$C_YEL" "$C_OFF" "$*" >&2; }
err()  { printf '%sERROR:%s %s\n' "$C_RED" "$C_OFF" "$*" >&2; exit 1; }

cleanup() {
    local f
    for f in "${CLEANUP_FILES[@]+"${CLEANUP_FILES[@]}"}"; do
        rm -f "$f"
    done
}
trap cleanup EXIT

usage() {
    cat <<EOF
Usage: provision.sh [OPTIONS]

Required:
  --win-password <pw>   Windows Administrator password (or env WIN_ADMIN_PASSWORD)
  --ssh-pubkey <file>   Public key file registered as <prefix>-key

Options:
  --rg <name>           Existing resource group               (default: $RG)
  --region <name>       IBM Cloud region                      (default: $REGION)
  --zones "<list>"      Zones to try, in order                (default: "$ZONES")
  --prefix <name>       Name prefix for every resource        (default: $PREFIX)
  --profile <name>      Bare metal profile                    (default: $NODE_PROFILE)
  --profiles "<list>"   Profiles to try in order for node 1; node 2 uses the
                        profile node 1 got (overrides --profile)
  --allowed-vlans <list>
                        VLAN IDs allowed on both nodes' PCI interfaces, comma
                        separated: 100 for VM VLAN interfaces, 201 and 202 for
                        the SDN provider network      (default: $ALLOWED_VLANS)
  --mgmt-zone <zone|auto>
                        Put a management subnet in this zone, with the domain
                        controller in it. auto picks the first zone that holds no
                        node. Without this option the domain controller sits in
                        node 1's subnet.
  --mgmt-cidr <cidr>    CIDR of the management subnet         (default: $MGMT_CIDR)
  --witness-vsi         Create the file share witness VSI (<prefix>-witness-01) in
                        the management subnet (implies --mgmt-zone auto)
  --tgw <id>            Transit gateway to connect the VPC to (optional); also
                        creates a transit gateway ingress routing table with the
                        cluster IP routes
  --results-dir <dir>   Where ledger.jsonl is written
                        (default: results/<today> next to this script)
  --reuse-servers "<a> <b>"
                        Rebuild on two existing bare metal servers (names or
                        ids): re-initialise them instead of ordering new ones,
                        and reuse their VPC, subnets and security group
  --dry-run             Print create commands; create nothing
  -h, --help            This text
EOF
}

# Run an ibmcloud command that changes something. Output goes to IC_OUT.
# In dry-run mode it prints the command and sets IC_OUT to "{}".
# IC_STDIN, if set, is fed to the command (for confirmation prompts).
ic() {
    if [[ "$DRY_RUN" == true ]]; then
        echo "  [dry-run] ibmcloud $*"
        IC_OUT="{}"
        return 0
    fi
    echo "  + ibmcloud $*"
    if ! IC_OUT=$(ibmcloud "$@" <<<"${IC_STDIN:-}"); then
        echo "FAILED: ibmcloud $*" >&2
        exit 1
    fi
}

jq_out() {
    if [[ "$DRY_RUN" == true ]]; then echo "<dry-run>"; return 0; fi
    printf '%s' "$IC_OUT" | jq -r "$1"
}

# ledger_add TYPE NAME ID ZONE [KEY VALUE]...  — one JSON line per resource.
ledger_add() {
    [[ "$DRY_RUN" == true ]] && return 0
    local type="$1" name="$2" id="$3" zone="$4"; shift 4
    local args=(--arg type "$type" --arg name "$name" --arg id "$id" --arg zone "$zone"
                --arg time "$(date -u +%Y-%m-%dT%H:%M:%SZ)")
    # shellcheck disable=SC2016  # $-names are jq variables, not shell ones
    local filter='{type:$type,name:$name,id:$id,zone:$zone,time:$time}'
    while (($# >= 2)); do
        args+=(--arg "x_$1" "$2")
        filter+=" + {\"$1\":\$x_$1}"
        shift 2
    done
    jq -cn "${args[@]}" "$filter" >> "$LEDGER"
}

ledger_deleted() { # ID
    [[ "$DRY_RUN" == true ]] && return 0
    jq -cn --arg id "$1" --arg time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '{type:"deleted",id:$id,time:$time}' >> "$LEDGER"
}

# wait_gone TYPE ID LABEL TIMEOUT — poll until "ibmcloud is TYPE ID" fails.
wait_gone() {
    [[ "$DRY_RUN" == true ]] && return 0
    local type="$1" id="$2" label="$3" timeout="$4" start
    start=$(date +%s)
    while ibmcloud is "$type" "$id" --output json >/dev/null 2>&1; do
        (( $(date +%s) - start >= timeout )) && err "Timed out waiting for $label to be deleted"
        info "Waiting for $label to be deleted..."
        sleep "$POLL_INTERVAL"
    done
}

# wait_instance_running ID LABEL TIMEOUT — sets IC_OUT to the final JSON.
wait_instance_running() {
    if [[ "$DRY_RUN" == true ]]; then info "[dry-run] would wait for $2 to run"; return 0; fi
    local id="$1" label="$2" timeout="$3" start status
    start=$(date +%s)
    while true; do
        IC_OUT=$(ibmcloud is instance "$id" --output json 2>/dev/null) || IC_OUT="{}"
        status=$(printf '%s' "$IC_OUT" | jq -r '.status // "unknown"')
        if [[ "$status" == running ]]; then info "$label is running"; return 0; fi
        [[ "$status" == failed ]] && err "$label went to status failed"
        (( $(date +%s) - start >= timeout )) && err "Timed out waiting for $label (last status: $status)"
        info "Waiting for $label... (status: $status)"
        sleep "$POLL_INTERVAL"
    done
}

# zone_number ZONE — eu-de-1 -> 0, eu-de-2 -> 1, eu-de-3 -> 2
zone_number() { echo $(( ${1##*-} - 1 )); }

###############################################################################
# Argument parsing and checks
###############################################################################
while (($#)); do
    case "$1" in
        --rg)           RG="${2:?--rg needs a value}"; shift 2 ;;
        --region)       REGION="${2:?}"; shift 2 ;;
        --zones)        ZONES="${2:?}"; shift 2 ;;
        --prefix)       PREFIX="${2:?}"; shift 2 ;;
        --profile)      NODE_PROFILE="${2:?}"; shift 2 ;;
        --profiles)     NODE_PROFILES="${2:?}"; shift 2 ;;
        --win-password) WIN_PASSWORD="${2-}"; shift 2 ;;
        --ssh-pubkey)   SSH_PUBKEY="${2:?}"; shift 2 ;;
        --tgw)          TGW_ID="${2:?}"; shift 2 ;;
        --allowed-vlans) ALLOWED_VLANS="${2:?}"; shift 2 ;;
        --mgmt-zone)    MGMT_ZONE="${2:?}"; shift 2 ;;
        --mgmt-cidr)    MGMT_CIDR="${2:?}"; shift 2 ;;
        --witness-vsi)  WITNESS_VSI=true; shift ;;
        --results-dir)  RESULTS_DIR="${2:?}"; shift 2 ;;
        --reuse-servers) REUSE_SERVERS="${2:?--reuse-servers needs \"<node1> <node2>\"}"; shift 2 ;;
        --dry-run)      DRY_RUN=true; shift ;;
        -h|--help)      usage; exit 0 ;;
        *)              usage >&2; err "Unknown option: $1" ;;
    esac
done

command -v jq >/dev/null        || err "jq is required"
command -v ibmcloud >/dev/null  || err "ibmcloud CLI is required"
[[ -n "$WIN_PASSWORD" ]]        || err "--win-password (or env WIN_ADMIN_PASSWORD) is required"
[[ -n "$SSH_PUBKEY" ]]          || err "--ssh-pubkey is required"
[[ -f "$SSH_PUBKEY" ]]          || err "SSH public key file not found: $SSH_PUBKEY"
[[ -f "$USERDATA_TEMPLATE" ]]   || err "User-data template not found: $USERDATA_TEMPLATE"
read -r -a ZONE_LIST <<<"$ZONES"
((${#ZONE_LIST[@]})) || err "--zones is empty"
for z in "${ZONE_LIST[@]}"; do
    [[ "$z" =~ ^${REGION}-[1-3]$ ]] || err "Zone '$z' does not look like a zone of region $REGION"
done

[[ "$ALLOWED_VLANS" =~ ^[0-9]+(,[0-9]+)*$ ]] \
    || err "--allowed-vlans must be VLAN IDs separated by commas, for example 100,201,202 (got '$ALLOWED_VLANS')"
[[ "$WITNESS_VSI" != true || -n "$MGMT_ZONE" ]] || MGMT_ZONE=auto
[[ -z "$MGMT_ZONE" || "$MGMT_ZONE" == auto || "$MGMT_ZONE" =~ ^${REGION}-[1-3]$ ]] \
    || err "--mgmt-zone '$MGMT_ZONE' is not auto and does not look like a zone of region $REGION"
[[ "$MGMT_CIDR" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+$ ]] || err "--mgmt-cidr '$MGMT_CIDR' is not a CIDR block"

if [[ -n "$REUSE_SERVERS" ]]; then
    read -r -a _reuse <<<"$REUSE_SERVERS"
    ((${#_reuse[@]} == 2)) || err "--reuse-servers needs exactly two servers, got ${#_reuse[@]}"
fi

[[ -n "$RESULTS_DIR" ]] || RESULTS_DIR="$SCRIPT_DIR/results/$(date +%F)"
LEDGER="$RESULTS_DIR/ledger.jsonl"

###############################################################################
# Steps
###############################################################################
check_resource_group() {
    log "Checking resource group: $RG"
    ibmcloud resource group "$RG" --id >/dev/null 2>&1 \
        || err "Resource group '$RG' does not exist (create it first)"
    info "Found"
}

# latest_image PREFIX — newest available image whose name starts with PREFIX
latest_image() {
    local images
    images=$(ibmcloud is images --output json) || err "Failed to list images"
    printf '%s' "$images" | jq -r --arg p "$1" '
        [ .[] | select(.status == "available") | select(.name | startswith($p)) ]
        | sort_by(.created_at) | last | .id // empty'
}

resolve_images() {
    log "Resolving stock images"
    NODE_IMAGE_ID=$(latest_image "$NODE_IMAGE_PREFIX")
    [[ -n "$NODE_IMAGE_ID" ]] || err "No available image named ${NODE_IMAGE_PREFIX}*"
    DC_IMAGE_ID=$(latest_image "$DC_IMAGE_PREFIX")
    [[ -n "$DC_IMAGE_ID" ]] || err "No available image named ${DC_IMAGE_PREFIX}*"
    info "Nodes: $NODE_IMAGE_ID"
    info "DC:    $DC_IMAGE_ID"
}

# Render the user-data template into a private temp file (CRLF line endings).
# The password is only ever in this file, never on a command line or in the ledger.
render_user_data() {
    USERDATA_FILE=$(mktemp "${TMPDIR:-/tmp}/${PREFIX}-userdata.XXXXXX")
    CLEANUP_FILES+=("$USERDATA_FILE")
    local pw="${WIN_PASSWORD//\'/\'\'}"        # PowerShell single-quote escape
    local key
    key=$(tr -d '\r\n' < "$SSH_PUBKEY")
    PW="$pw" KEY="$key" awk '
        function subst(s, tok, rep,    out, i) {
            out = ""
            while ((i = index(s, tok)) > 0) {
                out = out substr(s, 1, i - 1) rep
                s = substr(s, i + length(tok))
            }
            return out s
        }
        { sub(/\r$/, "")
          $0 = subst($0, "__WIN_PASSWORD__", ENVIRON["PW"])
          $0 = subst($0, "__SSH_PUBLIC_KEY__", ENVIRON["KEY"])
          printf "%s\r\n", $0 }
    ' "$USERDATA_TEMPLATE" > "$USERDATA_FILE"
}

create_vpc() {
    log "Creating VPC: ${PREFIX}-vpc"
    ic is vpc-create "${PREFIX}-vpc" --address-prefix-management manual \
        --resource-group-name "$RG" --output json
    VPC_ID=$(jq_out '.id'); VPC_CRN=$(jq_out '.crn')
    ledger_add vpc "${PREFIX}-vpc" "$VPC_ID" ""
    info "VPC ID: $VPC_ID"
}

# create_sg NAME — a security group that allows the private range in and
# everything out; sets NEW_SG_ID.
create_sg() {
    log "Creating security group: $1"
    ic is security-group-create "$1" "$VPC_ID" --resource-group-name "$RG" --output json
    NEW_SG_ID=$(jq_out '.id')
    ledger_add security-group "$1" "$NEW_SG_ID" ""
    ic is security-group-rule-add "$NEW_SG_ID" inbound all --remote "10.0.0.0/8" --output json
    ic is security-group-rule-add "$NEW_SG_ID" outbound all --remote "0.0.0.0/0" --output json
}

# The host group goes on the nodes and VSIs; the VM group on the VLAN interfaces
# of VMs, which keep their own rules (HV-SEC-REQD-001).
create_security_groups() {
    create_sg "${PREFIX}-sg"; SG_ID="$NEW_SG_ID"
    create_sg "${PREFIX}-vm-sg"; VM_SG_ID="$NEW_SG_ID"
}

# find_vm_sg — in a reused VPC the VM group is found by name. teardown.sh
# --keep-servers keeps it. If it is missing (servers built before this group
# existed), the run goes on without it; create it as in chapter 16.
find_vm_sg() {
    local groups
    groups=$(ibmcloud is security-groups --output json) || err "Failed to list security groups"
    VM_SG_ID=$(printf '%s' "$groups" | jq -r --arg n "${PREFIX}-vm-sg" --arg v "$VPC_ID" \
        '[.[] | select(.name == $n and .vpc.id == $v)][0].id // empty')
    if [[ -n "$VM_SG_ID" ]]; then
        info "Reusing security group ${PREFIX}-vm-sg ($VM_SG_ID)"
    else
        warn "No security group ${PREFIX}-vm-sg in the VPC. VM VLAN interfaces need it: create it as in chapter 16."
    fi
}

create_ssh_key() {
    log "Registering SSH key: ${PREFIX}-key"
    ic is key-create "${PREFIX}-key" "@$SSH_PUBKEY" --resource-group-name "$RG" --output json
    KEY_ID=$(jq_out '.id')
    ledger_add key "${PREFIX}-key" "$KEY_ID" ""
}

# ensure_zone_network ZONE — address prefix, public gateway and subnet for the
# zone, created the first time a server is placed there.
ensure_zone_network() {
    local zone="$1" n sub_var
    n=$(zone_number "$zone")
    sub_var="SUBNET_ID_$n"
    [[ -n "${!sub_var:-}" ]] && return 0

    local cidr="10.10.$n.0/24" pfx_id pgw_id sub_id
    log "Creating network for $zone ($cidr)"
    ic is vpc-address-prefix-create "${PREFIX}-prefix-$zone" "$VPC_ID" "$zone" "$cidr" --output json
    pfx_id=$(jq_out '.id')
    ledger_add address-prefix "${PREFIX}-prefix-$zone" "$pfx_id" "$zone" vpc "$VPC_ID"

    ic is public-gateway-create "${PREFIX}-pgw-$zone" "$VPC_ID" "$zone" \
        --resource-group-name "$RG" --output json
    pgw_id=$(jq_out '.id')
    ledger_add public-gateway "${PREFIX}-pgw-$zone" "$pgw_id" "$zone"

    ic is subnet-create "${PREFIX}-subnet-$zone" "$VPC_ID" --zone "$zone" \
        --ipv4-cidr-block "$cidr" --pgw "$pgw_id" --resource-group-name "$RG" --output json
    sub_id=$(jq_out '.id')
    ledger_add subnet "${PREFIX}-subnet-$zone" "$sub_id" "$zone"
    printf -v "$sub_var" '%s' "$sub_id"
}

zone_subnet() { local v; v="SUBNET_ID_$(zone_number "$1")"; echo "${!v}"; }

# create_node NAME "PROFILE..." ZONE...
# Tries each profile in order, and each zone in order for every profile. A
# capacity failure (server ends in status failed with reason
# cannot_start_capacity) deletes that server and moves to the next zone, then
# the next profile. Any other failure reason stops the run.
# Sets NODE_ZONE, NODE_IP, NODE_PROFILE_USED.
create_node() {
    local name="$1" profiles="$2"; shift 2
    local profile zone subnet id start status codes
    local tried=()
    for profile in $profiles; do
    for zone in "$@"; do
        tried+=("$zone/$profile")
        ensure_zone_network "$zone"
        subnet=$(zone_subnet "$zone")
        log "Creating bare metal server $name in $zone ($profile)"
        ic is bare-metal-server-create --name "$name" --zone "$zone" --profile "$profile" \
            --image "$NODE_IMAGE_ID" --keys "$KEY_ID" --pnic-subnet "$subnet" --pnic-sgs "$SG_ID" \
            --user-data "@$USERDATA_FILE" --metadata-service true \
            --resource-group-name "$RG" --output json
        id=$(jq_out '.id')
        ledger_add bare-metal-server "$name" "$id" "$zone"

        if [[ "$DRY_RUN" == true ]]; then
            NODE_ZONE="$zone"; NODE_IP="<dry-run>"; NODE_PROFILE_USED="$profile"; NODE_ID="<dry-run>"
            return 0
        fi

        start=$(date +%s)
        while true; do
            IC_OUT=$(ibmcloud is bare-metal-server "$id" --output json 2>/dev/null) || IC_OUT="{}"
            status=$(printf '%s' "$IC_OUT" | jq -r '.status // "unknown"')
            if [[ "$status" == running ]]; then
                NODE_ZONE="$zone"; NODE_PROFILE_USED="$profile"; NODE_ID="$id"
                NODE_IP=$(printf '%s' "$IC_OUT" | jq -r '.primary_network_interface.primary_ip.address // "unknown"')
                info "$name is running at $NODE_IP in $zone ($profile)"
                return 0
            fi
            if [[ "$status" == failed ]]; then
                codes=$(printf '%s' "$IC_OUT" | jq -r '[.status_reasons[]?.code] | join(",")')
                if [[ ",$codes," == *,cannot_start_capacity,* ]]; then
                    warn "$name: no capacity for $profile in $zone. Deleting $id and trying the next zone or profile."
                    ic is bare-metal-server-delete "$id" -f
                    ledger_deleted "$id"
                    wait_gone bare-metal-server "$id" "$name ($id)" "$DELETE_TIMEOUT"
                    break
                fi
                err "$name ($id) failed in $zone with reason: ${codes:-unknown}. The server is left in place for inspection. Ledger: $LEDGER (clean up with ./teardown.sh --ledger $LEDGER --yes)."
            fi
            (( $(date +%s) - start >= BM_TIMEOUT )) \
                && err "Timed out after ${BM_TIMEOUT}s waiting for $name ($id) (last status: $status). Ledger: $LEDGER"
            info "Waiting for $name... ($(( $(date +%s) - start ))s elapsed, status: $status)"
            sleep "$POLL_INTERVAL"
        done
    done
    done
    err "No capacity for $name in any zone and profile (tried: ${tried[*]}). Resources created so far are in $LEDGER. Remove them with: ./teardown.sh --ledger $LEDGER --yes"
}

# wait_bm_status ID LABEL WANT TIMEOUT — poll a bare metal server until its
# status is WANT. Sets IC_OUT to the final JSON.
wait_bm_status() {
    if [[ "$DRY_RUN" == true ]]; then info "[dry-run] would wait for $2 to be $3"; return 0; fi
    local id="$1" label="$2" want="$3" timeout="$4" start status
    start=$(date +%s)
    while true; do
        IC_OUT=$(ibmcloud is bare-metal-server "$id" --output json 2>/dev/null) || IC_OUT="{}"
        status=$(printf '%s' "$IC_OUT" | jq -r '.status // "unknown"')
        [[ "$status" == "$want" ]] && { info "$label is $want"; return 0; }
        [[ "$status" == failed ]] && err "$label ($id) went to status failed. Ledger: $LEDGER"
        (( $(date +%s) - start >= timeout )) \
            && err "Timed out after ${timeout}s waiting for $label ($id) to be $want (last status: $status). Ledger: $LEDGER"
        info "Waiting for $label to be $want... ($(( $(date +%s) - start ))s elapsed, status: $status)"
        sleep "$POLL_INTERVAL"
    done
}

# discover_reused_servers — read both servers before changing anything, check
# they are in the resource group and share one VPC, and take the VPC, subnets
# and security group from them.
discover_reused_servers() {
    log "Reading the existing bare metal servers"
    local ref i=0 json rg vpc n sub zone
    for ref in $REUSE_SERVERS; do
        json=$(ibmcloud is bare-metal-server "$ref" --output json 2>/dev/null) \
            || err "Bare metal server '$ref' not found. Nothing was changed."
        rg=$(printf '%s' "$json" | jq -r '.resource_group.name // empty')
        [[ -z "$rg" || "$rg" == "$RG" ]] \
            || err "Bare metal server '$ref' is in resource group '$rg', not '$RG'. Nothing was changed."
        RU_JSON[i]="$json"; i=$((i + 1))
    done
    VPC_ID=$(printf '%s' "${RU_JSON[0]}" | jq -r '.vpc.id // empty')
    VPC_CRN=$(printf '%s' "${RU_JSON[0]}" | jq -r '.vpc.crn // empty')
    [[ -n "$VPC_ID" ]] || err "Cannot read the VPC of '${REUSE_SERVERS%% *}'"
    vpc=$(printf '%s' "${RU_JSON[1]}" | jq -r '.vpc.id // empty')
    [[ "$vpc" == "$VPC_ID" ]] || err "The two servers are in different VPCs ($VPC_ID and $vpc). Nothing was changed."
    # The server JSON has no security groups; read them from its primary interface.
    local pnic
    pnic=$(printf '%s' "${RU_JSON[0]}" | jq -r '.primary_network_interface.id // empty')
    [[ -n "$pnic" ]] && SG_ID=$(ibmcloud is bare-metal-server-network-interface "${REUSE_SERVERS%% *}" "$pnic" --output json 2>/dev/null \
        | jq -r '.security_groups[0].id // empty')
    [[ -n "$SG_ID" ]] || err "Cannot read the security group of '${REUSE_SERVERS%% *}'"
    for i in 0 1; do
        zone=$(printf '%s' "${RU_JSON[$i]}" | jq -r '.zone.name // empty')
        sub=$(printf '%s' "${RU_JSON[$i]}" | jq -r '.primary_network_interface.subnet.id // empty')
        [[ -n "$zone" && -n "$sub" ]] || err "Cannot read the zone or subnet of server $i"
        n=$(zone_number "$zone")
        printf -v "SUBNET_ID_$n" '%s' "$sub"
    done
    info "VPC $VPC_ID, security group $SG_ID"
    [[ "$(printf '%s' "${RU_JSON[0]}" | jq -r '.vpc.name // empty')" == "${PREFIX}-vpc" ]] \
        || warn "The VPC is not named ${PREFIX}-vpc. Check --prefix if that is unexpected."
}

# reuse_or_create_key — the key is reused by name; created only if missing.
reuse_or_create_key() {
    local keys
    keys=$(ibmcloud is keys --resource-group-name "$RG" --output json) || err "Failed to list keys"
    KEY_ID=$(printf '%s' "$keys" | jq -r --arg n "${PREFIX}-key" '[.[] | select(.name == $n)][0].id // empty')
    if [[ -n "$KEY_ID" ]]; then
        info "Reusing SSH key ${PREFIX}-key ($KEY_ID)"
    else
        create_ssh_key
    fi
}

# reinit_node INDEX — stop (hard) if running, re-initialise with the stock image
# and the rendered user data, start, wait for running.
# Sets NODE_ZONE, NODE_IP, NODE_NAME.
reinit_node() {
    local json="${RU_JSON[$1]}" id name zone status
    id=$(printf '%s' "$json" | jq -r '.id')
    name=$(printf '%s' "$json" | jq -r '.name')
    zone=$(printf '%s' "$json" | jq -r '.zone.name')
    NODE_PROFILE_USED=$(printf '%s' "$json" | jq -r '.profile.name // empty')
    log "Re-initialising bare metal server $name ($id) in $zone"
    ledger_add reused-bare-metal-server "$name" "$id" "$zone"
    status=$(printf '%s' "$json" | jq -r '.status // "unknown"')
    if [[ "$status" != stopped ]]; then
        ic is bare-metal-server-stop "$id" --type hard -f
        wait_bm_status "$id" "$name" stopped "$DELETE_TIMEOUT"
    fi
    ic is bare-metal-server-initialization-replace "$id" --image "$NODE_IMAGE_ID" --keys "$KEY_ID" \
        --user-data "@$USERDATA_FILE" --output json
    if [[ "$DRY_RUN" == true ]]; then
        ic is bare-metal-server-start "$id"
        NODE_NAME="$name"; NODE_ZONE="$zone"; NODE_IP="<dry-run>"; NODE_ID="$id"
        return 0
    fi
    status=$(ibmcloud is bare-metal-server "$id" --output json | jq -r '.status // "unknown"')
    if [[ "$status" == stopped ]]; then
        ic is bare-metal-server-start "$id"
    else
        info "$name is already $status after re-initialisation; not starting it"
    fi
    wait_bm_status "$id" "$name" running "$BM_TIMEOUT"
    NODE_NAME="$name"; NODE_ZONE="$zone"; NODE_ID="$id"
    NODE_IP=$(printf '%s' "$IC_OUT" | jq -r '.primary_network_interface.primary_ip.address // "unknown"')
    info "$name is running at $NODE_IP in $zone"
}

# choose_mgmt_zone — resolve --mgmt-zone auto: the first zone in --zones that
# holds no node. When every listed zone holds a node, the management subnet goes
# in node 1's zone and the witness is not in a third zone.
choose_mgmt_zone() {
    [[ "$MGMT_ZONE" == auto ]] || return 0
    local z n found
    for z in "${ZONE_LIST[@]}"; do
        found=false
        for n in "${NODE_ZONES_USED[@]}"; do [[ "$n" == "$z" ]] && found=true; done
        if [[ "$found" == false ]]; then MGMT_ZONE="$z"; return 0; fi
    done
    MGMT_ZONE="$NODE1_ZONE"
    warn "Every zone in --zones holds a node. The management subnet is in $MGMT_ZONE with a node, so a witness there is not in a third zone."
}

# create_mgmt_network — address prefix, public gateway and subnet of the
# management subnet. It holds no cluster IP and no Network Controller address.
create_mgmt_network() {
    [[ -n "$MGMT_ZONE" ]] || return 0
    choose_mgmt_zone
    local pfx_id pgw_id
    log "Creating management subnet in $MGMT_ZONE ($MGMT_CIDR)"
    ic is vpc-address-prefix-create "${PREFIX}-prefix-mgmt" "$VPC_ID" "$MGMT_ZONE" "$MGMT_CIDR" --output json
    pfx_id=$(jq_out '.id')
    ledger_add address-prefix "${PREFIX}-prefix-mgmt" "$pfx_id" "$MGMT_ZONE" vpc "$VPC_ID" mgmt true
    ic is public-gateway-create "${PREFIX}-pgw-mgmt-$MGMT_ZONE" "$VPC_ID" "$MGMT_ZONE" \
        --resource-group-name "$RG" --output json
    pgw_id=$(jq_out '.id')
    ledger_add public-gateway "${PREFIX}-pgw-mgmt-$MGMT_ZONE" "$pgw_id" "$MGMT_ZONE"
    ic is subnet-create "${PREFIX}-subnet-mgmt" "$VPC_ID" --zone "$MGMT_ZONE" \
        --ipv4-cidr-block "$MGMT_CIDR" --pgw "$pgw_id" --resource-group-name "$RG" --output json
    MGMT_SUBNET_ID=$(jq_out '.id')
    ledger_add subnet "${PREFIX}-subnet-mgmt" "$MGMT_SUBNET_ID" "$MGMT_ZONE"
}

# create_mgmt_vsi NAME PROFILE IMAGE — a VSI in the management subnet when there
# is one, otherwise in node 1's subnet. Sets VSI_ID, VSI_IP, VSI_ZONE.
create_mgmt_vsi() {
    local name="$1" profile="$2" image="$3" subnet zone
    if [[ -n "$MGMT_SUBNET_ID" ]]; then subnet="$MGMT_SUBNET_ID"; zone="$MGMT_ZONE"
    else subnet=$(zone_subnet "$NODE1_ZONE"); zone="$NODE1_ZONE"; fi
    log "Creating VSI: $name in $zone"
    ic is instance-create "$name" "$VPC_ID" "$zone" "$profile" "$subnet" \
        --image "$image" --keys "$KEY_ID" --sgs "$SG_ID" \
        --user-data "@$USERDATA_FILE" --metadata-service true \
        --resource-group-name "$RG" --output json
    VSI_ID=$(jq_out '.id')
    ledger_add instance "$name" "$VSI_ID" "$zone"
    wait_instance_running "$VSI_ID" "$name" "$VSI_TIMEOUT"
    VSI_IP=$(jq_out '.primary_network_interface.primary_ip.address // "unknown"')
    VSI_ZONE="$zone"
}

create_dc() {
    create_mgmt_vsi "${PREFIX}-dc-01" "$DC_PROFILE" "$DC_IMAGE_ID"
    DC_IP="$VSI_IP"; DC_ZONE="$VSI_ZONE"
}

create_witness() {
    [[ "$WITNESS_VSI" == true ]] || return 0
    create_mgmt_vsi "${PREFIX}-witness-01" "$WITNESS_PROFILE" "$DC_IMAGE_ID"
    WITNESS_ID="$VSI_ID"; WITNESS_IP="$VSI_IP"
}

# configure_node_interfaces SERVER_ID LABEL — allow the VLANs and turn on IP
# spoofing on the server's PCI interface. The update replaces the whole VLAN
# list. Spoofing lets the node answer for the cluster IPs; only a user with the
# IP Spoofing Operator role can set it.
configure_node_interface() {
    local sid="$1" label="$2" nic nic_id nic_name
    log "Configuring the PCI interface of $label"
    if [[ "$DRY_RUN" == true ]]; then
        nic_id="<pci-interface-id>"; nic_name="<pci-interface-name>"
    else
        nic=$(ibmcloud is bare-metal-server-network-interfaces "$sid" --output json) \
            || err "Cannot list the network interfaces of $label ($sid)"
        nic_id=$(printf '%s' "$nic" | jq -r '[.[] | select(.interface_type == "pci")][0].id // empty')
        nic_name=$(printf '%s' "$nic" | jq -r '[.[] | select(.interface_type == "pci")][0].name // empty')
        [[ -n "$nic_id" && -n "$nic_name" ]] || err "$label ($sid) has no PCI interface"
    fi
    ic is bare-metal-server-network-interface-update "$sid" "$nic_id" --name "$nic_name" \
        --allowed-vlans "$ALLOWED_VLANS" --output json
    ic is bare-metal-server-network-interface-update "$sid" "$nic_id" --name "$nic_name" \
        --allow-ip-spoofing true --output json
}

configure_node_interfaces() {
    configure_node_interface "$NODE1_ID" node-1
    configure_node_interface "$NODE2_ID" node-2
}

# One reserved cluster IP per subnet that holds a node.
reserve_cluster_ips() {
    log "Reserving cluster IPs"
    local zone n sub rip_id
    for zone in "${NODE_ZONES_USED[@]}"; do
        n=$(zone_number "$zone"); sub=$(zone_subnet "$zone")
        ic is subnet-reserved-ip-create "$sub" --address "10.10.$n.50" \
            --name "${PREFIX}-cluster-ip-$n" --output json
        rip_id=$(jq_out '.id')
        ledger_add reserved-ip "${PREFIX}-cluster-ip-$n" "$rip_id" "$zone" subnet "$sub"
    done
}

# create_cluster_routes — a VPC route does not apply inside a subnet, and the VPC
# does not know that a node answers for a cluster IP. So every cluster IP gets a
# /32 route to the node in its subnet: in each zone's view of the default table,
# and, with a transit gateway, in an ingress table for traffic that arrives from
# it, in the zone of the destination (HV-NET-REQD-004).
create_cluster_routes() {
    log "Routing the cluster IPs to their nodes"
    local def="" ingress="" zone n hop z rid
    if [[ "$DRY_RUN" == true ]]; then def="<default-table-id>"
    else
        def=$(ibmcloud is vpc-routing-tables "$VPC_ID" --output json | jq -r '[.[] | select(.is_default)][0].id // empty')
        [[ -n "$def" ]] || err "Cannot find the default routing table of $VPC_ID"
    fi
    if [[ -n "$TGW_ID" ]]; then
        ic is vpc-routing-table-create "$VPC_ID" --name "${PREFIX}-tgw-ingress" --transit-gateway-ingress true --output json
        ingress=$(jq_out '.id')
        ledger_add routing-table "${PREFIX}-tgw-ingress" "$ingress" "" vpc "$VPC_ID"
    fi
    for zone in "${NODE_ZONES_USED[@]}"; do
        n=$(zone_number "$zone")
        if [[ "$zone" == "$NODE1_ZONE" ]]; then hop="$NODE1_IP"; else hop="$NODE2_IP"; fi
        for z in "${ZONE_LIST[@]}"; do
            ic is vpc-routing-table-route-create "$VPC_ID" "$def" --zone "$z" --destination "10.10.$n.50/32" \
                --action deliver --next-hop "$hop" --name "${PREFIX}-cip-$n-$z" --output json
            rid=$(jq_out '.id')
            ledger_add route "${PREFIX}-cip-$n-$z" "$rid" "$z" vpc "$VPC_ID" table "$def"
        done
        if [[ -n "$ingress" ]]; then
            ic is vpc-routing-table-route-create "$VPC_ID" "$ingress" --zone "$zone" --destination "10.10.$n.50/32" \
                --action deliver --next-hop "$hop" --name "${PREFIX}-cip-$n" --output json
            rid=$(jq_out '.id')
            ledger_add route "${PREFIX}-cip-$n" "$rid" "$zone" vpc "$VPC_ID" table "$ingress"
        fi
    done
}

connect_tgw() {
    [[ -n "$TGW_ID" ]] || return 0
    if [[ -n "$REUSE_SERVERS" ]]; then
        info "Reuse mode: the VPC is the existing one, so its transit gateway connection is not created again"
        return 0
    fi
    log "Connecting VPC to transit gateway $TGW_ID"
    IC_STDIN="y" ic tg connection-create "$TGW_ID" --name "${PREFIX}-vpc" \
        --network-type vpc --network-id "$VPC_CRN" --output json
    ledger_add tg-connection "${PREFIX}-vpc" "$(jq_out '.id')" "" tgw "$TGW_ID"
}

print_summary() {
    local cluster_ips="" zone n info_reuse=""
    for zone in "${NODE_ZONES_USED[@]}"; do
        n=$(zone_number "$zone")
        cluster_ips+="${cluster_ips:+,}10.10.$n.50"
    done
    local prefix_arg="" witness_arg=""
    [[ -z "$WITNESS_IP" ]] || witness_arg=" -WitnessIP $WITNESS_IP"
    [[ "$PREFIX" != "poc-s2d-bm" ]] && prefix_arg=" -Prefix $PREFIX"
    [[ -n "$REUSE_SERVERS" ]] && info_reuse="Servers were re-initialised, not re-ordered. Teardown keeps them: ./teardown.sh --ledger $LEDGER --keep-servers --yes"

    log "Provisioning complete"
    info "Node 1: ${NODE1_NAME:-${PREFIX}-node-01}  $NODE1_IP  ($NODE1_ZONE)"
    info "Node 2: ${NODE2_NAME:-${PREFIX}-node-02}  $NODE2_IP  ($NODE2_ZONE)"
    info "Profile: $NODE_PROFILE"
    info "DC:     ${PREFIX}-dc-01  $DC_IP  ($DC_ZONE)"
    [[ -z "$MGMT_SUBNET_ID" ]] || info "Management subnet: ${PREFIX}-subnet-mgmt  $MGMT_CIDR  ($MGMT_ZONE)"
    [[ -z "$WITNESS_ID" ]] || info "Witness: ${PREFIX}-witness-01  $WITNESS_IP  ($MGMT_ZONE)"
    info "Security groups: ${PREFIX}-sg (hosts), ${PREFIX}-vm-sg (VM VLAN interfaces)"
    info "VLANs allowed on the PCI interfaces: $ALLOWED_VLANS; IP spoofing on"
    info "Ledger: $LEDGER"
    [[ -z "$info_reuse" ]] || info "$info_reuse"
    cat <<EOF

Next: connect to the DC (VPN or transit gateway), copy configure-and-test.ps1,
S2DDriveGate.ps1, PlatformSettings.ps1 and ClusterCredSsp.ps1 to it, and run on the DC:

  powershell -ExecutionPolicy Bypass -File configure-and-test.ps1 \\
      -Node1IP $NODE1_IP -Node2IP $NODE2_IP \\
      -AdminPassword '<the --win-password value>' \\
      -ClusterIP $cluster_ips$witness_arg$prefix_arg

Tear down with:  ./teardown.sh --ledger $LEDGER --yes
EOF
}

###############################################################################
# Main
###############################################################################
main() {
    [[ "$DRY_RUN" == true ]] && log "DRY RUN: no resources will be created"
    check_resource_group
    resolve_images
    render_user_data
    [[ "$DRY_RUN" == true ]] || mkdir -p "$RESULTS_DIR"

    if [[ -n "$REUSE_SERVERS" ]]; then
        discover_reused_servers
        reuse_or_create_key
        find_vm_sg
        reinit_node 0
        NODE1_ZONE="$NODE_ZONE"; NODE1_IP="$NODE_IP"; NODE1_NAME="$NODE_NAME"; NODE1_ID="$NODE_ID"
        NODE_PROFILE="${NODE_PROFILE_USED:-$NODE_PROFILE}"
        NODE_ZONES_USED=("$NODE1_ZONE")
        reinit_node 1
        NODE2_ZONE="$NODE_ZONE"; NODE2_IP="$NODE_IP"; NODE2_NAME="$NODE_NAME"; NODE2_ID="$NODE_ID"
        [[ "$NODE2_ZONE" == "$NODE1_ZONE" ]] || NODE_ZONES_USED+=("$NODE2_ZONE")
        configure_node_interfaces
        create_mgmt_network
        create_dc
        create_witness
        reserve_cluster_ips
        connect_tgw
        create_cluster_routes
        print_summary
        return 0
    fi

    create_vpc
    create_security_groups
    create_ssh_key

    # Node 1: zones in the order given.
    create_node "${PREFIX}-node-01" "${NODE_PROFILES:-$NODE_PROFILE}" "${ZONE_LIST[@]}"
    NODE_PROFILE="$NODE_PROFILE_USED"
    NODE1_ZONE="$NODE_ZONE"; NODE1_IP="$NODE_IP"; NODE1_ID="$NODE_ID"
    NODE_ZONES_USED=("$NODE1_ZONE")

    # Node 2: the same zone first, then the rest in the order given.
    local order=("$NODE1_ZONE") z
    for z in "${ZONE_LIST[@]}"; do
        [[ "$z" == "$NODE1_ZONE" ]] || order+=("$z")
    done
    create_node "${PREFIX}-node-02" "$NODE_PROFILE" "${order[@]}"
    NODE2_ZONE="$NODE_ZONE"; NODE2_IP="$NODE_IP"; NODE2_ID="$NODE_ID"
    [[ "$NODE2_ZONE" == "$NODE1_ZONE" ]] || NODE_ZONES_USED+=("$NODE2_ZONE")

    configure_node_interfaces
    create_mgmt_network
    create_dc
    create_witness
    reserve_cluster_ips
    connect_tgw
    create_cluster_routes
    print_summary
}

main
