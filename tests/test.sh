#!/usr/bin/env bash
# Test bench of flop-validator, on fakes: no Docker, no node, no network, nothing signed, nothing installed.
# Every outside tool (docker, curl, apt-get, systemd-run, systemctl, ss, ip, gpg, date, sleep...) is a fake that
# comes first in a PATH holding only plain tools; flop-validator writes under a throwaway directory that stands for /
# (FLOP_VALIDATOR_TEST_ROOT). Fake time: sleep moves a clock that date reads, so waits cost nothing.
#   bash tests/test.sh <path of flop-validator>        exit 0 when every check passes
# Needs bash 4.3+, jq, and the usual text tools. Runs on Linux and macOS, as any user.
# Each check is passed to eval as text (single quotes on purpose); the helpers and arrays it names are used there.
# shellcheck disable=SC2016,SC2034,SC2329
set -uo pipefail

SCRIPT=$(cd "$(dirname "${1:?usage: test.sh <path of flop-validator>}")" && pwd)/$(basename "$1")
ROOT_DIR=$(dirname "$SCRIPT") # the repository: README.md, AGENTS.md, docs/
TESTS=$(cd "$(dirname "$0")" && pwd)
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT

# Pins as FLOP publishes them (four groups of 16), written again here on purpose: the bench does not trust the script
PIN_SPEC=$(tr -d ' ' <<< "485ecb44635609ab 261ea3002c3c9fdc 7a5dab38caf28a86 f654cadf443893be")
PIN_GENESIS=0x$(tr -d ' ' <<< "918abd58fb16306b 30ef3886514cfaeb ffecb4de43e82b6f 8ec4795c43cfd800")
PIN_DIGEST=$(tr -d ' ' <<< "811c84ccc5c49a56 08da8d5aaef16f6b 076b70b9b7bc26f7 a292445c391711ea")
IMAGE_REF=ghcr.io/flop-labs/flop-core/node-testnet:v0.1.486@sha256:$PIN_DIGEST
IP=45.90.12.34
export PIN_SPEC PIN_GENESIS PIN_DIGEST IMAGE_REF IP

# --- a PATH of plain tools only (no real docker, tailscale, ufw...) ------------------------------------------------
SYS=$W/sys FAKES=$W/fakes
mkdir -p "$SYS" "$FAKES"
for t in awk basename cat chmod cp cut dirname env grep head install jq ls mkdir mktemp mv printf readlink rm sed \
  sort tail tee touch tr wc xargs; do
  p=$(command -v "$t") || {
    echo "missing tool: $t"
    exit 2
  }
  ln -s "$p" "$SYS/$t"
done
ln -s "$BASH" "$SYS/bash"
REAL_DATE=$(command -v date)
REAL_SHA=$(command -v sha256sum || true)
[ -n "$REAL_SHA" ] || {
  printf '#!/bin/sh\nexec shasum -a 256 "$@"\n' > "$SYS/real-sha" && chmod 755 "$SYS/real-sha"
  REAL_SHA=$SYS/real-sha
}
export REAL_DATE REAL_SHA
hash64() { printf '%s' "$1" | "$REAL_SHA" | cut -d' ' -f1; }

fake() { cat > "$FAKES/$1" && chmod 755 "$FAKES/$1"; }

fake id << 'EOF'
#!/usr/bin/env bash
[ "$1" = -u ] && { cat "$FAKE_STATE/uid" 2> /dev/null || echo 0; } || echo "uid=0(root)"
EOF
fake uname << 'EOF'
#!/usr/bin/env bash
case $1 in -m) cat "$FAKE_STATE/arch" 2> /dev/null || echo x86_64 ;; *) echo Linux ;; esac
EOF
fake nproc << 'EOF'
#!/usr/bin/env bash
echo 16
EOF
fake df << 'EOF'
#!/usr/bin/env bash
echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
echo "/dev/fake $((600 * 1048576)) 1000 $(( $(cat "$FAKE_STATE/disk-gb" 2> /dev/null || echo 500) * 1048576 )) 1% /"
EOF
fake date << 'EOF'
#!/usr/bin/env bash
n=$(cat "$FAKE_STATE/now")
if [ "$*" = +%s ]; then echo "$n"; exit 0; fi
fmt=${!#}
"$REAL_DATE" -u -d "@$n" "$fmt" 2> /dev/null || "$REAL_DATE" -u -r "$n" "$fmt"
EOF
fake sleep << 'EOF'
#!/usr/bin/env bash
echo "sleep $*" >> "$FAKE_CALLS"
echo $(( $(cat "$FAKE_STATE/now") + ${1%.*} )) > "$FAKE_STATE/now"
EOF
fake flock << 'EOF'
#!/usr/bin/env bash
[ ! -f "$FAKE_STATE/locked" ]
EOF
fake sha256sum << 'EOF'
#!/usr/bin/env bash
# the fake chain spec "FAKE-SPEC-GOOD" has the pinned SHA-256; anything else its real one
if [ -f "${1:-}" ] && [ "$(head -n 1 "$1")" = FAKE-SPEC-GOOD ]; then echo "$PIN_SPEC  $1"; else "$REAL_SHA" "$@"; fi
EOF
fake gpg << 'EOF'
#!/usr/bin/env bash
echo "gpg $*" >> "$FAKE_CALLS"
fpr=9DC858229FC7DD38854AE2D88D81803C0EBFCD88
[ ! -f "$FAKE_STATE/gpg-bad" ] || fpr=1111222233334444555566667777888899990000
printf 'pub:-:4096:1:8D81803C0EBFCD88:1487788586:::-:::scESA::::::23::0:\nfpr:::::::::%s:\n' "$fpr"
EOF
fake dpkg << 'EOF'
#!/usr/bin/env bash
case $1 in
  --print-architecture) echo amd64 ;;
  -s) grep -qxF "$2" "$FAKE_STATE/installed" 2> /dev/null || ! grep -qxF "$2" "$FAKE_STATE/missing-pkgs" 2> /dev/null ;;
esac
EOF
fake apt-get << 'EOF'
#!/usr/bin/env bash
echo "apt-get $*" >> "$FAKE_CALLS"
if [ -f "$FAKE_STATE/apt-fail" ]; then echo "E: fake apt failure"; exit 100; fi
for a in "$@"; do
  case $a in
    -* | DPkg::* | install | update) ;;
    docker-ce) cp "$FAKE_DOCKER" "$FAKE_STATE/bin/docker"; echo docker-ce >> "$FAKE_STATE/installed" ;;
    *) echo "$a" >> "$FAKE_STATE/installed" ;;
  esac
done
EOF
fake systemd-run << 'EOF'
#!/usr/bin/env bash
unit=''
while [ $# -gt 0 ]; do
  case $1 in
    --unit=*) unit=${1#--unit=} ;;
    --*) ;;
    *) break ;;
  esac
  shift
done
echo "systemd-run $unit" >> "$FAKE_CALLS"
if [ -f "$FAKE_STATE/unit-hang" ]; then touch "$FAKE_STATE/active-$unit"; exit 0; fi
DEBIAN_FRONTEND=noninteractive "$@"
EOF
fake systemctl << 'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "$FAKE_CALLS"
case " $* " in
  *" is-active "*" docker "* | *" is-active "*" docker") exit 0 ;;
  *" is-active "*) u=${!#}; [ -f "$FAKE_STATE/active-$u" ] ;;
  *) exit 0 ;;
esac
EOF
fake ufw << 'EOF'
#!/usr/bin/env bash
echo "ufw $*" >> "$FAKE_CALLS"
[ "$1" != status ] || { if [ -f "$FAKE_STATE/ufw-active" ]; then echo "Status: active"; else echo "Status: inactive"; fi; }
EOF
fake ip << 'EOF'
#!/usr/bin/env bash
ip=$(cat "$FAKE_STATE/ip" 2> /dev/null || echo "$IP")
case " $* " in
  *" route get "*) echo "1.1.1.1 via 45.90.12.1 dev eth0 src $ip uid 0" ;;
  *" addr show "*) echo "2: eth0    inet $ip/24 brd 45.90.12.255 scope global eth0" ;;
  *" link show tailscale0"*) [ -f "$FAKE_STATE/tailscale" ] || exit 1; echo "5: tailscale0: <UP>" ;;
esac
EOF
fake ss << 'EOF'
#!/usr/bin/env bash
echo 'LISTEN 0 4096 0.0.0.0:22 0.0.0.0:* users:(("sshd",pid=900,fd=3))'
cat "$FAKE_STATE/ss-lines" 2> /dev/null || true
EOF

# curl: FLOP's release files, GitHub's release list, Docker's key, and the two JSON-RPC endpoints
fake curl << 'EOF'
#!/usr/bin/env bash
out='' data='' url='' mt=none fmt=''
while [ $# -gt 0 ]; do
  case $1 in
    -o) out=$2; shift ;;
    -w) fmt=$2; shift ;;
    --data) data=$2; shift ;;
    --max-time) mt=$2; shift ;;
    -H) shift ;;
    http://* | https://*) url=$1 ;;
  esac
  shift
done
F=$FAKE_STATE
echo "maxtime $mt $url" >> "$FAKE_CALLS"
write() { if [ -n "$out" ]; then printf '%s\n' "$1" > "$out"; else printf '%s\n' "$1"; fi; }
h() { printf '0x%s' "$(printf '%s' "$1" | "$REAL_SHA" | cut -d' ' -f1)"; }
height() { # height local|ref
  local t=$(( $(cat "$F/now") - $(cat "$F/t0") )) l
  l=$((1000 + t / 2))
  [ ! -f "$F/stall" ] || l=1000
  [ ! -f "$F/behind" ] || [ "$1" != local ] || { echo 10; return; }
  [ ! -f "$F/local-stall-ahead" ] || [ "$1" != local ] || { echo 2000; return; } # local stuck above an advancing reference
  [ ! -f "$F/ref-stall" ] || [ "$1" != ref ] || { echo 1000; return; } # reference stuck: the common height stops
  [ "$1" = local ] && echo "$l" || echo $((l + 2))
}
best() { # best local|ref: $FAKE_STATE/best holds a stuck best block of the node
  if [ "$1" = local ] && [ -f "$F/best" ]; then cat "$F/best"; else echo $(($(height "$1") + 3)); fi
}
answer() { # answer local|ref
  local m p r
  m=$(jq -r .method <<< "$data")
  p=$(jq -c .params <<< "$data")
  echo "curl $1 $m $p" >> "$FAKE_CALLS"
  if [ "$1" = ref ] && [ -f "$F/ref-error" ]; then # FLOP's public RPC answers a JSON-RPC error
    printf '{"jsonrpc":"2.0","id":1,"error":{"code":-32000,"message":"upstream unavailable"}}\n'
    return
  fi
  case $m in
    chain_getBlockHash)
      if [ "$p" = '[0]' ]; then
        r=$(cat "$F/$1-genesis" 2> /dev/null || echo "$PIN_GENESIS")
      elif [ "$1" = local ] && [ -f "$F/hash-mismatch" ]; then
        r=$(h "bad-${p//[^0-9]/}")
      else
        r=$(h "blk-${p//[^0-9]/}")
      fi
      r="\"$r\"" ;;
    chain_getFinalizedHead) r="\"$(h "head-$1-$(height "$1")")\"" ;;
    chain_getHeader) # with no block hash: the best block; with one: the finalized block asked for
      if [ "$p" = '[]' ]; then r=$(best "$1"); else r=$(height "$1"); fi
      r=$(printf '{"number":"0x%x","parentHash":"0x00"}' "$r") ;;
    system_syncState)
      r=$(printf '{"startingBlock":0,"currentBlock":%s,"highestBlock":%s}' "$(best local)" \
        "$(cat "$F/target" 2> /dev/null || echo $(($(height ref) + 5)))") ;;
    system_health)
      s=false
      [ ! -f "$F/syncing" ] || s=true
      r=$(printf '{"peers":%s,"isSyncing":%s,"shouldHavePeers":true}' "$(cat "$F/peers" 2> /dev/null || echo 12)" "$s") ;;
    system_localPeerId) r="\"$(cat "$F/peer")\"" ;;
    *) printf '{"jsonrpc":"2.0","id":1,"error":{"code":-32601,"message":"Method not found"}}\n'; return ;;
  esac
  printf '{"jsonrpc":"2.0","id":1,"result":%s}\n' "$r"
}
case $url in
  https://api.github.com/repos/flop-labs/network/releases*)
    echo "curl github releases" >> "$FAKE_CALLS"
    if [ -f "$F/gh-down" ]; then [ -z "$fmt" ] || printf '\n000'; exit 7; fi
    if [ -f "$F/gh-403" ]; then printf '{"message":"API rate limit exceeded"}'; [ -z "$fmt" ] || printf '\n403'; exit 0; fi
    rel='{"tag_name":"testnet/v0.1.0-early.1","draft":false,"prerelease":true,"published_at":"2026-11-26T04:32:18Z"}'
    rel="$rel,{\"tag_name\":\"devnet/v9.9.9\",\"draft\":false,\"published_at\":\"2027-01-01T00:00:00Z\"}"
    [ ! -f "$F/gh-newer" ] || rel="$rel,{\"tag_name\":\"testnet/v0.1.1\",\"draft\":false,\"published_at\":\"2026-12-01T00:00:00Z\"}"
    write "[$rel]"
    [ -z "$fmt" ] || printf '\n200' ;;
  https://download.docker.com/linux/*/gpg) echo "curl docker key" >> "$FAKE_CALLS"; write "FAKE DOCKER KEY" ;;
  */releases/download/testnet/v0.1.0-early.1/flop_testnet-918abd58fb16306b.raw.json)
    echo "curl spec" >> "$FAKE_CALLS"
    if [ -f "$F/spec-cut" ]; then printf 'FAKE-SPEC-GO' > "$out"; exit 28; fi # cut by --max-time: a partial file
    if [ -f "$F/spec-bad" ]; then write FAKE-SPEC-TAMPERED; else write FAKE-SPEC-GOOD; fi ;;
  */releases/download/testnet/v0.1.0-early.1/flop_testnet-918abd58fb16306b.raw.json.sha256)
    s=$PIN_SPEC
    [ ! -f "$F/sha-file-bad" ] || s=$(printf 'other' | "$REAL_SHA" | cut -d' ' -f1)
    write "$s  flop_testnet-918abd58fb16306b.raw.json" ;;
  http://127.0.0.1:9944/) [ ! -f "$F/local-down" ] || exit 7; answer local ;;
  https://testnet.flop.network/)
    [ ! -f "$F/ref-down" ] || exit 7
    [ ! -f "$F/ref-502" ] || exit 22 # curl --fail on an HTTP 502
    answer ref ;;
  *) echo "curl UNEXPECTED $url" >> "$FAKE_CALLS"; exit 6 ;;
esac
EOF

# docker: installed on demand (copied into $FAKE_STATE/bin), with one container, flop-testnet-observer
cat > "$W/docker-fake" << 'EOF'
#!/usr/bin/env bash
F=$FAKE_STATE C=$FAKE_STATE/container
echo "docker $*" >> "$FAKE_CALLS"
ours_ports='127.0.0.1:9944->9944/tcp, 0.0.0.0:30333->30333/tcp'
case $1 in
  --version) echo "Docker version $(cat "$F/docker-version" 2> /dev/null || echo 28.5.1), build fake" ;;
  version) [ ! -f "$F/daemon-down" ] || exit 1; cat "$F/docker-version" 2> /dev/null || echo 28.5.1 ;;
  ps)
    fmt=${!#}
    { cat "$F/others" 2> /dev/null; [ ! -d "$C" ] || echo "flop-testnet-observer|$(cat "$C/image")|$ours_ports"; } |
      while IFS='|' read -r n i p; do
        case $fmt in *Ports*) echo "$n|$p" ;; *) echo "$n|$i" ;; esac
      done ;;
  image)
    [ -f "$F/image-present" ] || exit 1
    echo "[\"ghcr.io/flop-labs/flop-core/node-testnet@sha256:$PIN_DIGEST\"]" ;;
  pull) [ ! -f "$F/pull-fail" ] || exit 1; touch "$F/image-present" ;;
  inspect)
    [ -d "$C" ] || { echo "Error: No such object: ${!#}" >&2; exit 1; }
    echo "$(cat "$C/status")|$(cat "$C/image")|$(cat "$C/args")" ;;
  run)
    [ ! -d "$C" ] || { echo "docker: Error response from daemon: Conflict. The container name is already in use" >&2; exit 125; }
    shift
    printf '%s\n' "$@" > "$F/run-args"
    mkdir -p "$C"
    i=0
    for a in "$@"; do i=$((i + 1)); case $a in ghcr.io/*) break ;; esac; done
    echo "$a" > "$C/image"
    printf '%s\n' "${@:i+1}" | jq -R . | jq -sc . > "$C/args"
    echo running > "$C/status"
    echo fakecontainerid ;;
  start) echo running > "$C/status" ;;
  restart)
    echo x >> "$F/restarts"
    [ ! -f "$F/peer-change" ] || echo 12D3KooWChangedPeerBBBBBBBBBBBBBBBBBBBBBBBBBBBB > "$F/peer"
    [ ! -f "$F/restart-unsticks" ] || rm -f "$F/best" "$F/syncing"
    [ ! -f "$F/restart-silent" ] || touch "$F/local-down" ;; # the node's RPC silent while its database reopens
  rm) rm -rf "$C" ;;
  port) cat "$F/port-9944" 2> /dev/null || echo 127.0.0.1:9944 ;;
  logs) echo "fake node log line" ;;
  *) echo "fake docker: unexpected $*" >&2; exit 1 ;;
esac
EOF
chmod 755 "$W/docker-fake"
export FAKE_DOCKER=$W/docker-fake

# --- harness -------------------------------------------------------------------------------------------------------
PASS=0 FAILS=0
ok() {
  PASS=$((PASS + 1))
  echo "ok $((PASS + FAILS)) - $1"
}
not_ok() {
  FAILS=$((FAILS + 1))
  echo "not ok $((PASS + FAILS)) - $1"
  echo "  # last command: rc=$RC; output:"
  sed -E 's/[0-9a-f]{64}/<64hex>/g; s/^/  # /' "$W/out" | tail -n 25
}
check() { # check NAME COMMAND...
  local name=$1
  shift
  if "$@"; then ok "$name"; else not_ok "$name"; fi
}
has() { grep -qF -- "$1" "$W/out"; }
lacks() { ! grep -qF -- "$1" "$W/out"; }
called() { grep -qF -- "$1" "$FAKE_CALLS"; }
count() { grep -cF -- "$1" "$FAKE_CALLS" || true; }
rc_is() { [ "$RC" = "$1" ]; }
# max_times_within LIMIT REGEX: at least one network call whose URL matches REGEX, and none with --max-time above LIMIT
max_times_within() {
  local lines
  lines=$(grep -E "^maxtime [0-9]+ ($2)$" "$FAKE_CALLS") || return 1
  [ -z "$(awk -v l="$1" '$2 > l' <<< "$lines")" ]
}

ROOT=$W/root
export FAKE_STATE=$W/fs FAKE_CALLS=$W/calls
fresh() { # a new machine: Ubuntu 24.04, systemd, Docker 28 installed, everything free
  rm -rf "$ROOT" "$FAKE_STATE"
  mkdir -p "$ROOT/etc/apt/sources.list.d" "$ROOT/proc/1" "$ROOT/var/lib/docker" "$FAKE_STATE/bin"
  printf 'PRETTY_NAME="Ubuntu 24.04.3 LTS"\nID=ubuntu\nVERSION_ID="24.04"\nVERSION_CODENAME=noble\nUBUNTU_CODENAME=noble\n' > "$ROOT/etc/os-release"
  echo systemd > "$ROOT/proc/1/comm"
  printf 'MemTotal:       65843200 kB\n' > "$ROOT/proc/meminfo"
  printf 'model name\t: Fake EPYC 9354P\n' > "$ROOT/proc/cpuinfo"
  echo 1795000000 > "$FAKE_STATE/now"
  echo 1795000000 > "$FAKE_STATE/t0"
  echo 12D3KooWFakePeerAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA > "$FAKE_STATE/peer"
  cp "$FAKE_DOCKER" "$FAKE_STATE/bin/docker"
  : > "$FAKE_CALLS"
}
run() { # run ARGS...: flop-validator as the fake root user
  env -i HOME="$W" PATH="$FAKES:$FAKE_STATE/bin:$SYS" FLOP_VALIDATOR_TEST_ROOT="$ROOT" FAKE_STATE="$FAKE_STATE" \
    FAKE_CALLS="$FAKE_CALLS" FAKE_DOCKER="$FAKE_DOCKER" REAL_DATE="$REAL_DATE" REAL_SHA="$REAL_SHA" \
    PIN_SPEC="$PIN_SPEC" PIN_GENESIS="$PIN_GENESIS" PIN_DIGEST="$PIN_DIGEST" IP="$IP" \
    "$BASH" "$SCRIPT" "$@" > "$W/out" 2>&1
  RC=$?
}
advance() { echo $(($(cat "$FAKE_STATE/now") + $1)) > "$FAKE_STATE/now"; }
STATE=$ROOT/var/lib/flop-validator

# =================================================================================================================
echo "# usage"
fresh
run version
check "version exits 0" rc_is 0
for bad in 10.0.0.5 192.168.1.10 172.20.0.1 100.64.0.1 127.0.0.1 169.254.1.1 203.0.113.5 198.51.100.7 0.0.0.0 224.0.0.1; do
  run preflight --public-ip "$bad"
  check "--public-ip $bad (private or reserved) exits 2" rc_is 2
done
run preflight --public-ip 1.2.3
check "--public-ip that is not an IPv4 exits 2" rc_is 2
run preflight --public-ip 300.1.1.1
check "--public-ip 300.1.1.1 exits 2" rc_is 2
run frobnicate
check "an unknown command exits 2" rc_is 2
run check --colour
check "an unknown option exits 2" rc_is 2
run receipt --reachability maybe
check "--reachability outside ok|failed|pending exits 2" rc_is 2
run receipt --provider 'Bad`$(x)`'
check "--provider with shell characters exits 2" rc_is 2
run receipt --provider 'Contabo @someone'
check "--provider with a mention (@) exits 2" rc_is 2
run receipt --region 'https://example.org'
check "--region with a link (://) exits 2" rc_is 2
run receipt --reachability-detail 'see ftp://host'
check "--reachability-detail with a link (://) exits 2" rc_is 2
run receipt --provider 'user@example.org'
check "--provider with an e-mail address (@) exits 2" rc_is 2
fresh
run receipt --public-ip "$IP" --region 'EU/Nuremberg (DE)' --reachability-detail 'nc -vz from a laptop, 08:10Z, succeeded'
check "times (:) and regions (/) are still accepted" eval 'rc_is 0 && grep -qx "region=EU/Nuremberg (DE)" "$STATE/options"'
run check --max-wait abc
check "--max-wait that is not a number exits 2" rc_is 2
echo 1000 > "$FAKE_STATE/uid"
run preflight
check "not root: exits 1 with a FIX to use sudo" eval 'rc_is 1 && has "FIX: run it with sudo"'

# =================================================================================================================
echo "# preflight"
fresh
run preflight --public-ip "$IP"
check "preflight passes on a clean Ubuntu 24.04 amd64 host" eval 'rc_is 0 && has "OK: preflight passed"'
check "preflight reads FLOP's releases and the public RPC genesis" eval 'called "curl github releases" && called "curl ref chain_getBlockHash [0]"'
check "preflight writes nothing (no state directory)" eval '[ ! -e "$STATE" ]'
check "preflight ends with a RESULT line" eval '[ "$(tail -n 1 "$W/out")" = "RESULT: preflight 0 ok" ]'

fresh
echo aarch64 > "$FAKE_STATE/arch"
run preflight --public-ip "$IP"
check "arm64 (aarch64) is refused" eval 'rc_is 1 && has "FAIL: architecture: aarch64"'

fresh
printf 'PRETTY_NAME="Ubuntu 20.04.6 LTS"\nID=ubuntu\nVERSION_ID="20.04"\n' > "$ROOT/etc/os-release"
run preflight --public-ip "$IP"
check "Ubuntu 20.04 is refused" eval 'rc_is 1 && has "not supported"'
printf 'PRETTY_NAME="Debian GNU/Linux 12 (bookworm)"\nID=debian\nVERSION_ID="12"\nVERSION_CODENAME=bookworm\n' > "$ROOT/etc/os-release"
run preflight --public-ip "$IP"
check "Debian 12 is accepted" rc_is 0

fresh
echo 'some-node|parity/polkadot:v1|0.0.0.0:30333->30333/tcp' > "$FAKE_STATE/others"
run preflight --public-ip "$IP"
check "30333 published by another container is refused" eval 'rc_is 1 && has "port 30333 is published by the container some-node"'
check "no add-on named without its trace" lacks "add-on of an EasyNode VPS"

fresh
echo 27.5.1 > "$FAKE_STATE/docker-version"
run preflight --public-ip "$IP"
check "Docker 27 is refused with a FIX line" eval 'rc_is 1 && has "FAIL: Docker 27.5.1 is installed" && has "FIX: upgrade Docker"'

fresh
touch "$FAKE_STATE/tailscale"
run preflight --public-ip "$IP"
check "Tailscale is reported (WARN), not fatal" eval 'rc_is 0 && has "WARN: Tailscale is on this host"'

fresh
echo 'LISTEN 0 4096 127.0.0.1:9944 0.0.0.0:* users:(("zkv-relay",pid=4242,fd=9))' > "$FAKE_STATE/ss-lines"
mkdir -p "$ROOT/opt/flop"
run preflight --public-ip "$IP"
check "9944 held by another program is refused" eval 'rc_is 1 && has "port 9944 is already in use by zkv-relay"'
check "the FLOP add-on is named when its trace is there" eval 'has "Flop Validator" && has "/opt/flop"'

fresh
echo 'flop-validator-node|ghcr.io/flop-labs/flop-core/node-devnet:sha-1|127.0.0.1:9615->9615/tcp' > "$FAKE_STATE/others"
run preflight --public-ip "$IP"
check "9615 published by a FLOP add-on container is refused, add-on named" eval 'rc_is 1 && has "port 9615 is published" && has "container flop-validator-node"'

fresh
echo 'LISTEN 0 4096 0.0.0.0:30333 0.0.0.0:* users:(("docker-proxy",pid=77,fd=4))' > "$FAKE_STATE/ss-lines"
mkdir -p "$FAKE_STATE/container"
echo running > "$FAKE_STATE/container/status"
echo "$IMAGE_REF" > "$FAKE_STATE/container/image"
echo '[]' > "$FAKE_STATE/container/args"
run preflight --public-ip "$IP"
check "ports held by flop-testnet-observer itself are fine" rc_is 0

fresh
touch "$FAKE_STATE/gh-newer"
run preflight --public-ip "$IP"
check "a newer testnet/* release makes preflight fail: repository out of date" eval 'rc_is 1 && has "testnet/v0.1.1" && has "out of date"'
check "a newer devnet/* release alone does not count" eval '! has "devnet/v9.9.9"'

fresh
touch "$FAKE_STATE/gh-down"
run preflight --public-ip "$IP"
check "GitHub API unreachable: WARN and go on" eval 'rc_is 0 && has "WARN: cannot read FLOP'"'"'s releases"'

fresh
echo "0x$(hash64 another-genesis)" > "$FAKE_STATE/ref-genesis"
run preflight --public-ip "$IP"
check "public RPC with another genesis: preflight fails, out of date" eval 'rc_is 1 && has "network identity changed"'

fresh
echo 10.1.2.3 > "$FAKE_STATE/ip"
run preflight
check "no --public-ip and only a private address on the machine: FAIL with FIX" eval 'rc_is 1 && has "FIX: pass it"'
fresh
run preflight
check "no --public-ip: the public address on the interface is detected" eval 'rc_is 0 && has "public IPv4 detected: $IP"'

fresh
echo 'LISTEN 0 4096 0.0.0.0:8080 0.0.0.0:* users:(("python3",pid=5,fd=3))' > "$FAKE_STATE/ss-lines"
run preflight --public-ip "$IP"
check "public ports other than 22 and 30333 are listed and warned" eval 'rc_is 0 && has "INFO: TCP ports listening on public interfaces: 22 8080" && has "WARN: ports other than 22"'

fresh
echo 40 > "$FAKE_STATE/disk-gb"
run preflight --public-ip "$IP"
check "under 100 GB free: WARN" eval 'rc_is 0 && has "WARN: only 40 GB free"'

# =================================================================================================================
echo "# install"
fresh
rm -f "$FAKE_STATE/bin/docker"
printf 'jq\nnetcat-openbsd\n' > "$FAKE_STATE/missing-pkgs"
run install
check "install: exits 0 on a host without Docker" rc_is 0
check "install: missing packages installed in a transient unit" eval 'called "systemd-run flop-validator-packages.service" && called "apt-get -o DPkg::Lock::Timeout=600 install -y -q jq netcat-openbsd"'
check "install: Docker's key fingerprint checked with gpg" called "gpg --show-keys --with-colons"
check "install: Docker's apt repository for noble" grep -qF "https://download.docker.com/linux/ubuntu noble stable" "$ROOT/etc/apt/sources.list.d/docker.list"
check "install: Docker Engine from Docker's repository, in a transient unit" eval 'called "systemd-run flop-validator-docker-engine.service" && called "install -y -q docker-ce docker-ce-cli containerd.io docker-compose-plugin"'
check "install: state directory is 0700" eval '[ "$(ls -ld "$STATE" | cut -c1-10)" = drwx------ ]'
run install
check "install again: nothing to do, no new unit" eval 'rc_is 0 && [ "$(count "systemd-run")" = 2 ]'

fresh
rm -f "$FAKE_STATE/bin/docker"
touch "$FAKE_STATE/gpg-bad"
run install
check "install: a Docker key with another fingerprint is refused, Docker not installed" eval 'rc_is 1 && has "expected fingerprint" && ! called "docker-ce" && [ ! -e "$ROOT/etc/apt/keyrings/docker.asc" ]'

fresh
echo 27.5.1 > "$FAKE_STATE/docker-version"
run install
check "install: Docker 27 already there: FAIL with FIX, nothing removed" eval 'rc_is 1 && has "FIX: upgrade Docker" && ! called "remove"'

fresh
rm -f "$FAKE_STATE/bin/docker"
touch "$FAKE_STATE/unit-hang"
printf 'jq\n' > "$FAKE_STATE/missing-pkgs"
run install --max-wait 10
check "long step still running: exit 3 (run again)" eval 'rc_is 3 && has "WAIT: packages is still running"'
run install --max-wait 10
check "run again: finds the running unit, starts no second one" eval 'rc_is 3 && [ "$(count "systemd-run flop-validator-packages.service")" = 1 ]'
rm -f "$FAKE_STATE/unit-hang" "$FAKE_STATE/active-flop-validator-packages.service"
echo jq >> "$FAKE_STATE/installed"
echo 0 > "$STATE/run/packages.rc"
run install --max-wait 20
check "run again after the unit ended: its result is used, then install goes on" eval 'rc_is 0 && [ "$(count "systemd-run flop-validator-packages.service")" = 1 ] && called "systemd-run flop-validator-docker-engine.service"'

fresh
rm -f "$FAKE_STATE/bin/docker"
printf 'jq\n' > "$FAKE_STATE/missing-pkgs"
touch "$FAKE_STATE/apt-fail"
run install
check "a failed unit: exit 1 with the end of its log" eval 'rc_is 1 && has "packages failed (code 100)" && has "| E: fake apt failure"'
rm -f "$FAKE_STATE/apt-fail"
run install
check "after a failure, the next run starts the step again" eval 'rc_is 0 && [ "$(count "systemd-run flop-validator-packages.service")" = 2 ]'

fresh
rm -f "$FAKE_STATE/bin/docker"
echo bash > "$ROOT/proc/1/comm"
run install
check "no systemd as PID 1: long steps in the foreground, no unit" eval 'rc_is 0 && ! called "systemd-run" && has "running in the foreground"'

fresh
touch "$FAKE_STATE/ufw-active"
run install
check "ufw active: 30333/tcp allowed; no other firewall change" eval 'rc_is 0 && called "ufw allow 30333/tcp" && [ "$(count "ufw allow")" = 1 ]'
fresh
run install
check "ufw inactive: no firewall touched" eval 'rc_is 0 && ! called "ufw allow" && ! called "ufw enable"'

# =================================================================================================================
echo "# start"
fresh
run start --public-ip "$IP"
check "start: exits 0" rc_is 0
# The command of FLOP's prep kit, section 3 (tests/kit-section3.txt, kept equal to the live kit by pins_online.sh)
kit=$(sed -n '/^docker run/,$p' "$TESTS/kit-section3.txt" | sed -e 's/\\$//' | tr '\n' ' ')
kit=${kit//\"\$PWD\/chain.raw.json:\/spec\/chain.raw.json:ro\"/$STATE/chain.raw.json:/spec/chain.raw.json:ro}
kit=${kit//\"\$IMAGE\"/$IMAGE_REF}
kit=${kit//<YOUR_PUBLIC_IPV4>/$IP}
read -ra want <<< "$kit"
want=("${want[@]:2}") # after "docker run"
mapfile -t got < "$FAKE_STATE/run-args"
check "start: docker run arguments equal FLOP's kit command, token for token (${#want[@]} tokens)" \
  eval '[ "${#want[@]}" -gt 30 ] && [ "$(printf "%s\n" "${want[@]}")" = "$(printf "%s\n" "${got[@]}")" ]'
check "start: image pulled by its pinned digest" called "docker pull $IMAGE_REF"
check "start: the chain spec and its .sha256 were downloaded" eval 'called "curl spec" && [ -f "$STATE/chain.raw.json" ]'
check "start: RPC on loopback proved with docker port" called "docker port flop-testnet-observer 9944/tcp"
check "start: the IPv4 is saved for later runs" grep -qx "public_ip=$IP" "$STATE/options"
run start
check "start again: the container is there with the same image: nothing done" eval 'rc_is 0 && [ "$(count "docker run")" = 1 ] && has "nothing to do"'
run start --public-ip 45.90.12.99
check "start with another IPv4 while the container runs: FAIL, FIX stop first" eval 'rc_is 1 && has "FIX: sudo ./flop-validator stop" && [ "$(count "docker run")" = 1 ]'

fresh
touch "$FAKE_STATE/spec-bad"
run start --public-ip "$IP"
check "start: a chain spec with another SHA-256 stops before any docker run" eval 'rc_is 1 && ! called "docker run" && [ ! -e "$STATE/chain.raw.json" ] && has "nothing started"'

fresh
touch "$FAKE_STATE/sha-file-bad"
run start --public-ip "$IP"
check "start: the release's .sha256 file differs from the pin: stop before any docker run" eval 'rc_is 1 && ! called "docker run" && has ".sha256 file does not match"'

fresh
touch "$FAKE_STATE/gh-newer"
run start --public-ip "$IP"
check "start: a newer testnet release stops before anything" eval 'rc_is 1 && ! called "docker run" && ! called "docker pull"'

fresh
echo "0x$(hash64 another-genesis)" > "$FAKE_STATE/ref-genesis"
run start --public-ip "$IP"
check "start: public RPC with another genesis stops before anything" eval 'rc_is 1 && ! called "docker run"'

fresh
echo 0.0.0.0:9944 > "$FAKE_STATE/port-9944"
run start --public-ip "$IP"
check "start: docker port shows 9944 outside 127.0.0.1: FAIL and the container is removed" eval 'rc_is 1 && called "docker rm -f flop-testnet-observer" && [ ! -d "$FAKE_STATE/container" ]'

fresh
echo 'other|nginx|0.0.0.0:9944->80/tcp' > "$FAKE_STATE/others"
run start --public-ip "$IP"
check "start: 9944 taken: FAIL before any docker run" eval 'rc_is 1 && ! called "docker run"'

fresh
touch "$FAKE_STATE/unit-hang"
run start --public-ip "$IP" --max-wait 40
check "start: image pull still running: exit 3, no docker run yet" eval 'rc_is 3 && called "systemd-run flop-validator-image-pull.service" && ! called "docker run"'

# --max-wait bounds the network calls too
fresh
run start --public-ip "$IP" --max-wait 20
check "start: too little time left for the spec download: exit 3 before it starts, no file" \
  eval 'rc_is 3 && has "not enough time left" && ! called "curl spec" && [ ! -e "$STATE/chain.raw.json" ] && [ ! -e "$STATE/run/spec.download" ]'
fresh
run start --public-ip "$IP" --max-wait 60
check "start: every network call's --max-time fits in --max-wait (spec download capped at 58 s, not 300)" \
  eval 'rc_is 0 && max_times_within 58 "https://.*" && grep -q "^maxtime 58 .*raw.json$" "$FAKE_CALLS"'
fresh
touch "$FAKE_STATE/spec-cut"
run start --public-ip "$IP" --max-wait 90
check "start: a spec download cut by the time limit: exit 3, no partial file, no docker run" \
  eval 'rc_is 3 && has "cut by this run" && [ ! -e "$STATE/run/spec.download" ] && [ ! -e "$STATE/chain.raw.json" ] && ! called "docker run"'
fresh
rm -f "$FAKE_STATE/bin/docker"
run install --max-wait 11
check "install: too little time left for Docker's key download: exit 3 before it starts" eval 'rc_is 3 && ! called "curl docker key"'

# =================================================================================================================
echo "# check"
start_node() {
  fresh
  run start --public-ip "$IP"
  : > "$FAKE_CALLS"
}
start_node
run check --max-wait 4
check "check: too little time left for an RPC call: exit 3 before any call" eval 'rc_is 3 && has "not enough time left" && ! called "curl local" && ! called "curl ref"'
run check --max-wait 30
check "check: every RPC call's --max-time fits in --max-wait (28 s at most)" max_times_within 28 'http://127.0.0.1:9944/|https://testnet.flop.network/'
start_node
touch "$FAKE_STATE/syncing"
run check --max-wait 30
check "check while syncing: exit 3 with a WAIT line" eval 'rc_is 3 && has "WAIT: the node is syncing" && [ ! -f "$STATE/check/obs1.json" ]'
rm -f "$FAKE_STATE/syncing"
touch "$FAKE_STATE/local-down"
run check --max-wait 30
check "check while the node RPC does not answer yet: exit 3" eval 'rc_is 3 && has "not answering yet"'
rm -f "$FAKE_STATE/local-down"
touch "$FAKE_STATE/behind"
run check --max-wait 30
check "check while far behind FLOP's public RPC: exit 3" eval 'rc_is 3 && has "catching up"'

start_node
run check --max-wait 300
check "check: three observations, restart, exit 0" eval 'rc_is 0 && [ -f "$STATE/check/obs3.json" ] && has "host check complete"'
check "check: one docker restart of the observer" eval '[ "$(count "docker restart flop-testnet-observer")" = 1 ]'
check "check: at least 60 s between observation 1 and observation 2" \
  eval '[ $(( $(date -u -j -f %Y-%m-%dT%H:%M:%SZ "$(jq -r .utc "$STATE/check/obs2.json")" +%s 2> /dev/null || date -u -d "$(jq -r .utc "$STATE/check/obs2.json")" +%s) - $(date -u -j -f %Y-%m-%dT%H:%M:%SZ "$(jq -r .utc "$STATE/check/obs1.json")" +%s 2> /dev/null || date -u -d "$(jq -r .utc "$STATE/check/obs1.json")" +%s) )) -ge 60 ]'
check "check: heights strictly increase over the three observations" \
  eval '[ "$(jq -s "[.[].common_height] | (.[0] < .[1] and .[1] < .[2])" "$STATE"/check/obs{1,2,3}.json)" = true ]'
check "check: hashes compared at the common height, with FLOP's public RPC" eval 'called "curl ref chain_getBlockHash [$(jq .common_height "$STATE/check/obs1.json")]"'
check "check: only read-only RPC methods called" \
  eval '! grep "^curl \(local\|ref\) " "$FAKE_CALLS" | grep -vE " (chain_getBlockHash|chain_getFinalizedHead|chain_getHeader|system_health|system_localPeerId) "'
check "check: the receipt is written" eval '[ -f "$STATE/receipt.md" ] && [ -f "$STATE/receipt.json" ]'
run check
check "check again once complete: exit 0, no second restart" eval 'rc_is 0 && [ "$(count "docker restart")" = 1 ]'

start_node
touch "$FAKE_STATE/hash-mismatch"
run check --max-wait 300
check "check: a block hash that differs from FLOP's public RPC: exit 1" eval 'rc_is 1 && has "on another chain"'

start_node
touch "$FAKE_STATE/peer-change"
run check --max-wait 300
check "check: Peer ID changed after the restart: exit 1" eval 'rc_is 1 && has "FAIL: the Peer ID changed"'

start_node
touch "$FAKE_STATE/stall"
run check --max-wait 300
check "check: finality that does not advance in 60 s: exit 1" eval 'rc_is 1 && has "finality is not advancing"'

start_node
touch "$FAKE_STATE/local-stall-ahead"
run check --max-wait 300
check "check: local finality stuck while the common height advances: exit 1" eval 'rc_is 1 && has "finality is not advancing"'

start_node
touch "$FAKE_STATE/ref-stall"
run check --max-wait 300
check "check: common height stuck (reference finality stalled) while local advances: exit 1" eval 'rc_is 1 && has "finality is not advancing"'

start_node
echo "0x$(hash64 another-genesis)" > "$FAKE_STATE/ref-genesis"
run check --max-wait 300
check "check: FLOP's public RPC genesis differs from the pin: exit 1, out of date" eval 'rc_is 1 && has "out of date"'

start_node
echo "0x$(hash64 devnet-genesis)" > "$FAKE_STATE/local-genesis"
run check --max-wait 300
check "check: the node's genesis differs from the pin: exit 1" eval 'rc_is 1 && has "genesis is not the pinned one"'

start_node
run check --max-wait 30
check "60 s wait: observation 1, then exit 3 when 60 s do not fit in --max-wait" eval 'rc_is 3 && [ -f "$STATE/check/obs1.json" ] && [ ! -f "$STATE/check/obs2.json" ] && has "WAIT: observation 2 is due"'
advance 20
run check --max-wait 30
check "60 s wait: a run 20 s later still waits, no observation 2" eval 'rc_is 3 && [ ! -f "$STATE/check/obs2.json" ]'
advance 41
run check --max-wait 30
check "60 s wait: a run 61 s after observation 1 takes observation 2" eval '[ -f "$STATE/check/obs2.json" ]'

start_node
run check --max-wait 300
run stop
check "stop: docker rm -f of the observer, the volume is kept" eval 'rc_is 0 && called "docker rm -f flop-testnet-observer" && ! called "volume rm"'

start_node
touch "$FAKE_STATE/locked"
run check
check "another flop-validator running (lock held): exit 3" eval 'rc_is 3 && has "another flop-validator"'

fresh
run check
check "check before start: exit 1, FIX start" eval 'rc_is 1 && has "FIX: sudo ./flop-validator start"'

# =================================================================================================================
echo "# receipt"
start_node
run check --max-wait 300
R=$STATE/receipt.md
for label in 'Guide revision / exact node image digest:' 'Chain spec SHA-256 / expected genesis:' \
  'Advertised public P2P multiaddress / Peer ID:' 'No Tailscale on this keyless host:' \
  'Observation 1: UTC, local/reference finalized heights, common height/hash, readiness:' \
  'Observation 2: UTC, local/reference finalized heights, common height/hash, readiness:' \
  'After restart: same observations, advancing finality, unchanged Peer ID:' \
  'Same Compose project and volume retained:' \
  'Public SS58 address (if already prepared; not needed for keyless sync):' \
  'Requested validator seats / existing FLOP seats:' 'RPC nodes offered (active / standby):' 'Provider / region:' \
  'CPU / RAM / SSD capacity / OS:' 'Public host label or P2P address (if prepared):'; do
  check "receipt line of FLOP's form: $label" grep -qF -- "$label " "$R"
done
check "receipt: the Compose line says the kit's docker run and the kept container and volume" \
  grep -qxF 'Same Compose project and volume retained: Compose not used (FLOP prep kit § 3 docker run); same container flop-testnet-observer and volume flop-testnet-data retained' "$R"
check "receipt: IPv4 and Peer ID present" eval 'grep -qF "/ip4/$IP/tcp/30333/p2p/$(cat "$FAKE_STATE/peer")" "$R"'
check "receipt: image digest, spec SHA-256 and genesis in full" eval 'grep -qF "$IMAGE_REF" "$R" && grep -qF "$PIN_SPEC / $PIN_GENESIS" "$R"'
check "receipt: Peer ID unchanged across the restart" grep -qF "(unchanged)" "$R"
allowed=$(printf '%s\n' "$PIN_SPEC" "${PIN_GENESIS#0x}" "$PIN_DIGEST"; jq -r '.hash' "$STATE"/check/obs*.json | sed 's/^0x//')
check "receipt: every 64-hex value is a public pin or a block hash (no key)" \
  eval '[ -z "$(grep -oE "[0-9a-f]{64}" "$R" "$STATE/receipt.json" | cut -d: -f2 | sort -u | grep -vxF "$allowed")" ]'
check "receipt: no secret words" eval '! grep -qiE "secret|seed|mnemonic|keystore|account\.json|\.env|private" "$R"'
check "receipt without --provider: no link or name of this repository, EasyNode or BreizhNode" \
  eval '! grep -qiE "github\.com/Syphiliis|easynode|breizhnode|flop-validator " "$R" "$STATE/receipt.json"'
check "receipt: provider and region TO FILL, reachability pending" eval 'grep -qF "Provider / region: TO FILL / TO FILL" "$R" && grep -qF ": pending (not yet tested" "$R"'
check "receipt: preparation stage for the form" grep -qF "Preparation stage: sync and restart evidence ready" "$R"
check "receipt: Team ID to fill (required by FLOP's form)" grep -qxF "Team ID: TO FILL" "$R"
for field in '"Sync and restart evidence"' '"Planned capacity and host"' '"Network", "Requested role" and "Preparation stage"' '"Team ID"' '"Before submitting"'; do
  check "receipt: a heading names the form field $field" grep -qE "^## Form .*$field" "$R"
done
check "receipt: the three checkboxes of the form are listed" eval '[ "$(grep -c "^- \[ \] " "$R")" = 3 ]'
check "receipt.json is valid JSON with the peer ID" eval '[ "$(jq -r .peer_id "$STATE/receipt.json")" = "$(cat "$FAKE_STATE/peer")" ]'
run receipt --provider "Contabo" --region "EU (Nuremberg)" --reachability ok --reachability-detail "nc -vz from a laptop on another network, succeeded"
check "receipt --provider --region --reachability: lines filled, exit 0" \
  eval 'rc_is 0 && grep -qF "Provider / region: Contabo / EU (Nuremberg)" "$R" && grep -qF "30333 from another network): ok (nc -vz from a laptop" "$R"'
check "receipt: the options are kept for later runs" grep -qx "provider=Contabo" "$STATE/options"

start_node
run receipt
check "receipt before the check: written with pending lines, stage syncing" eval 'rc_is 0 && grep -qF "Observation 1: UTC, local/reference finalized heights, common height/hash, readiness: pending" "$R" && grep -qF "Preparation stage: syncing a keyless node" "$R"'

# =================================================================================================================
echo "# setup"
fresh
rm -f "$FAKE_STATE/bin/docker"
n=0
while :; do
  n=$((n + 1))
  run setup --public-ip "$IP" --max-wait 90
  [ "$RC" = 3 ] && [ "$n" -lt 20 ] || break
  advance 10
done
check "setup on a bare host: exits 0 after $n run(s) of the same command" eval 'rc_is 0 && [ -f "$STATE/receipt.md" ]'
fresh
echo aarch64 > "$FAKE_STATE/arch"
run setup --public-ip "$IP"
check "setup stops at the first failure (preflight), nothing installed" eval 'rc_is 1 && ! called "apt-get" && ! called "docker run"'

# =================================================================================================================
echo "# v0.1.2: FLOP's public RPC down is not a failure"
start_node
touch "$FAKE_STATE/ref-502"
run check --max-wait 30
check "check: FLOP's public RPC answers HTTP 502: exit 3 (run again), not 1" eval 'rc_is 3 && has "is not answering or answered an error" && lacks "FAIL:"'
rm -f "$FAKE_STATE/ref-502"
touch "$FAKE_STATE/ref-error"
run check --max-wait 30
check "check: FLOP's public RPC answers a JSON-RPC error: exit 3" eval 'rc_is 3 && lacks "FAIL:"'
rm -f "$FAKE_STATE/ref-error"
run check --max-wait 300
check "check: once FLOP's public RPC answers again, the check completes" eval 'rc_is 0 && [ -f "$STATE/check/obs3.json" ]'
start_node
run check --max-wait 30
touch "$FAKE_STATE/ref-down"
advance 61
run check --max-wait 30
check "check: FLOP's public RPC silent at observation 2: exit 3, observation 1 kept" eval 'rc_is 3 && [ -f "$STATE/check/obs1.json" ] && [ ! -f "$STATE/check/obs2.json" ] && lacks "FAIL:"'
fresh
touch "$FAKE_STATE/ref-502"
run preflight --public-ip "$IP"
check "preflight: FLOP's public RPC answers 502: WARN, preflight passes" eval 'rc_is 0 && has "WARN: FLOP'"'"'s public RPC"'
run start --public-ip "$IP"
check "start: FLOP's public RPC answers 502: WARN, the observer starts" eval 'rc_is 0 && called "docker run"'

# =================================================================================================================
echo "# v0.1.2: stuck sync, one automatic restart"
start_node
touch "$FAKE_STATE/syncing"
echo 5000 > "$FAKE_STATE/best"
echo 10000 > "$FAKE_STATE/target"
run check --max-wait 30
check "stuck sync: under 15 min at the same best block, exit 3 and no restart" eval 'rc_is 3 && [ "$(count "docker restart")" = 0 ]'
advance 901
run check --max-wait 30
check "stuck sync: 15 min at the same best block: one docker restart of the observer, exit 3" \
  eval 'rc_is 3 && [ "$(count "docker restart flop-testnet-observer")" = 1 ] && has "restarting the observer once" && [ -f "$STATE/check/auto-restart" ]'
touch "$FAKE_STATE/local-down"
advance 60
run check --max-wait 30
check "stuck sync: the node's RPC silent while its database reopens: exit 3" eval 'rc_is 3 && has "not answering yet" && lacks "FAIL:"'
rm -f "$FAKE_STATE/local-down"
advance 300
run check --max-wait 30
check "stuck sync: still stuck less than 15 min after the restart: exit 3, no second restart" eval 'rc_is 3 && [ "$(count "docker restart")" = 1 ]'
advance 601
run check --max-wait 30
check "stuck sync: stuck again 15 min after the restart: exit 1, no second restart" \
  eval 'rc_is 1 && [ "$(count "docker restart")" = 1 ] && has "FAIL: sync stuck again at best block #5000" && has "after one automatic restart"'
check "stuck sync: the failure gives best, finalized, UTC time and image digest, and FIX: tell the user; report it to FLOP" \
  eval 'has "(finalized #" && has "since 20" && has "$IMAGE_REF" && has "FIX: tell the user; report it to FLOP"'
advance 901
run check --max-wait 30
check "stuck sync: a re-run after the failure fails again, still no second restart" eval 'rc_is 1 && [ "$(count "docker restart")" = 1 ]'
start_node
touch "$FAKE_STATE/syncing" "$FAKE_STATE/restart-unsticks"
echo 5000 > "$FAKE_STATE/best"
run check --max-wait 30
advance 901
run check --max-wait 30
advance 10
run check --max-wait 300
check "stuck sync: the restart frees the sync, the check then completes" eval 'rc_is 0 && [ -f "$STATE/check/obs3.json" ] && [ -f "$STATE/check/auto-restart" ] && lacks "FAIL:"'
start_node
touch "$FAKE_STATE/syncing"
run check --max-wait 30
advance 901
run check --max-wait 30
advance 901
run check --max-wait 30
check "syncing with a best block that advances for 30 min: no restart" eval 'rc_is 3 && [ "$(count "docker restart")" = 0 ]'

# =================================================================================================================
echo "# v0.1.2: progress"
start_node
touch "$FAKE_STATE/syncing"
echo 5000 > "$FAKE_STATE/best"
echo 10000 > "$FAKE_STATE/target"
run check --max-wait 30
check "WAIT while syncing: best block, network head, percentage, finalized, peers" \
  eval 'rc_is 3 && has "WAIT: the node is syncing: best #5000 of #10000 (50.0 %), finalized #" && has ", 12 peers, "'
echo 5100 > "$FAKE_STATE/best"
advance 100
run check --max-wait 30
check "WAIT while syncing: speed in blocks per second" has "best #5100 of #10000 (51.0 %)"
check "WAIT while syncing: speed measured over a minute or more (100 blocks in about 2 min: 0.5 to 1.0 blocks/s)" \
  grep -qE "best #5100 .*, (0\.[5-9]|1\.0) blocks/s" "$W/out"
run status
check "status while syncing: the step of the check and the progress" \
  eval 'rc_is 0 && has "host check: step 1 of 4: waiting for the node to sync" && has "sync: isSyncing true, best #5100 of #10000"'
start_node
run check --max-wait 30
run status
check "status after observation 1: step 2 of 4" has "host check: step 2 of 4: observation 1 done at"
fresh
run status
check "status before start: not running" has "host check: not running"

# =================================================================================================================
echo "# v0.1.2: cheap re-runs"
fresh
rm -f "$FAKE_STATE/bin/docker"
run setup --public-ip "$IP" --max-wait 300
gh1=$(count "curl github releases")
check "setup on a bare host: exit 0, GitHub's API read once (the read is kept for start)" eval 'rc_is 0 && [ "$gh1" = 1 ]'
advance 600
run setup --max-wait 300
check "setup again within the hour: preflight, install and start skipped, no GitHub call, no second docker run" \
  eval 'rc_is 0 && has "preflight passed at" && has "install skipped" && has "start skipped" && [ "$(count "curl github releases")" = "$gh1" ] && [ "$(count "docker run")" = 1 ]'
advance 3000
run setup --max-wait 300
check "setup again after an hour: preflight runs again, one more GitHub call" \
  eval 'rc_is 0 && ! has "preflight passed at" && [ "$(count "curl github releases")" = $((gh1 + 1)) ]'
fresh
run start --public-ip "$IP"
run start
check "start twice within the hour: the second start reads the kept release" eval 'rc_is 0 && [ "$(count "curl github releases")" = 1 ] && has "kept for an hour"'
fresh
touch "$FAKE_STATE/gh-403"
run preflight --public-ip "$IP"
check "GitHub's rate limit (HTTP 403): WARN, preflight passes" eval 'rc_is 0 && has "WARN: cannot read FLOP'"'"'s releases on GitHub (HTTP 403, GitHub'"'"'s rate limit)"'
run start --public-ip "$IP"
check "GitHub's rate limit (HTTP 403): WARN, start goes on" eval 'rc_is 0 && called "docker run"'
fresh
run preflight --public-ip "$IP"
check "preflight alone still writes nothing" eval 'rc_is 0 && [ ! -e "$STATE" ]'

# =================================================================================================================
echo "# v0.1.3: reachability once the node listens; stale after a restart"
fresh
run start --public-ip "$IP"
check "start: no reachability test asked before the check (the check restarts the observer)" \
  eval 'rc_is 0 && lacks "from another network now:" && has "NEXT: sudo ./flop-validator check (run it again while it exits 3); test TCP 30333 once it exits 0"'
start_node
run receipt --reachability ok --reachability-detail 'nc -vz from a laptop, succeeded'
run check --max-wait 300
check "reachability recorded before the check's restart: the receipt says pending, with no detail" \
  eval 'rc_is 0 && grep -qF "30333 from another network): pending (not yet tested from another network since the last restart of the observer)" "$STATE/receipt.md" && [ "$(jq -r .reachability "$STATE/receipt.json")" = pending ] && [ -z "$(jq -r .reachability_detail "$STATE/receipt.json")" ]'
check "reachability recorded before the restart: the last NEXT of check asks for the test" \
  eval 'grep "^NEXT:" "$W/out" | tail -n 1 | grep -qF "NEXT: test TCP 30333 from another network now that the node listens: nc -vz -w 10 $IP 30333"'
run status
check "status: a reachability recorded before the restart is pending" has "reachability: pending (the last result predates"
run receipt --reachability ok --reachability-detail 'nc -vz from a laptop, succeeded'
check "reachability recorded after the restart: ok in the receipt" \
  eval 'rc_is 0 && grep -qF "30333 from another network): ok (nc -vz from a laptop, succeeded)" "$R" && [ "$(jq -r .reachability "$STATE/receipt.json")" = ok ]'
run check
check "check once the reachability is fresh: the last NEXT says post the receipt" \
  eval 'rc_is 0 && grep "^NEXT:" "$W/out" | tail -n 1 | grep -qF "NEXT: post the receipt"'
start_node
run check --max-wait 300
printf 'public_ip=%s\nreachability=ok\n' "$IP" > "$STATE/options" # written by v0.1.2: no time of the test
run receipt
check "a reachability kept from an earlier version (no time recorded): pending, asked again" \
  eval 'rc_is 0 && grep -qF "since the last restart of the observer" "$R" && has "WARN: reachability pending: the result ok was recorded before"'
fresh
rm -f "$FAKE_STATE/bin/docker"
run setup --public-ip "$IP" --max-wait 300
check "setup: its last NEXT asks for the reachability test while it is pending" \
  eval 'rc_is 0 && grep "^NEXT:" "$W/out" | tail -n 1 | grep -qF "NEXT: test TCP 30333 from another network now that the node listens"'
run receipt --reachability failed --reachability-detail 'nc -vz from a laptop, timed out'
run setup
check "setup after a fresh failed result: the last NEXT says post the receipt" \
  eval 'rc_is 0 && grep "^NEXT:" "$W/out" | tail -n 1 | grep -qF "NEXT: post the receipt"'

echo "# v0.1.3: WAIT after a restart"
bad=''
for mw in 120 121 122 123 124; do
  start_node
  touch "$FAKE_STATE/restart-silent"
  run check --max-wait "$mw"
  { rc_is 3 && [ -f "$STATE/check/obs2.json" ] && [ ! -f "$STATE/check/obs3.json" ] &&
    grep "^WAIT:" "$W/out" | tail -n 1 | grep -qF "not answering yet: the node is restarting, its database takes about 2 minutes to reopen" &&
    lacks "not enough time left"; } || bad="$bad $mw"
done
check "after the check's restart, a silent node RPC: the WAIT says the node is restarting, never 'not enough time left' (--max-wait 120 to 124)" eval '[ -z "$bad" ]'
rm -f "$FAKE_STATE/local-down"
run check --max-wait 300
check "after the check's restart, once the node's RPC answers: the check completes" eval 'rc_is 0 && [ -f "$STATE/check/obs3.json" ]'
start_node
touch "$FAKE_STATE/syncing"
echo 5000 > "$FAKE_STATE/best"
run check --max-wait 30
advance 901
run check --max-wait 30
touch "$FAKE_STATE/local-down"
advance 60
run check --max-wait 30
check "after the automatic restart, a silent node RPC: the WAIT says the node is restarting" \
  eval 'rc_is 3 && has "WAIT: the node'"'"'s RPC on 127.0.0.1:9944 is not answering yet: the node is restarting, its database takes about 2 minutes to reopen"'
advance 600
run check --max-wait 30
check "10 min after the restart, a silent node RPC is no longer called restarting" \
  eval 'rc_is 3 && has "not answering yet" && lacks "the node is restarting"'

echo "# v0.1.3: status of a synced node"
start_node
run status
check "status of a synced node: synced, not '? blocks/s'" eval 'rc_is 0 && has "sync: isSyncing false, best #" && has " peers, synced" && lacks "blocks/s"'

# =================================================================================================================
echo "# FIX lines"
fixes=$(grep -E '^[[:space:]]*fix "' "$SCRIPT")
check "the script has FIX lines to check (more than 20)" eval '[ "$(wc -l <<< "$fixes")" -gt 20 ]'
check "no FIX line proposes to remove, kill, stop or disable other software, or to turn on a firewall" \
  eval '! grep -qiE "snap remove|(^|[^a-z])kill([^a-z]|$)|pkill|systemctl (stop|disable|mask)|apt(-get)? (remove|purge)|docker (rm|stop|kill)|ufw (enable|deny)" <<< "$fixes"'
check "the FIX lines for ports and snap say this tool never stops or removes other software" \
  eval '[ "$(grep -c "never stops or removes other software" <<< "$fixes")" -ge 3 ]'
fresh
echo 'LISTEN 0 4096 0.0.0.0:30333 0.0.0.0:* users:(("polkadot",pid=31,fd=9))' > "$FAKE_STATE/ss-lines"
run preflight --public-ip "$IP"
check "port held by a program: FIX says which program and never stops it" eval 'rc_is 1 && has "port 30333 is already in use by polkadot" && has "FIX: tell the user which program holds the port (sudo ss -ltnp shows it)"'

# =================================================================================================================
echo "# docs"
run help
for f in "$ROOT_DIR/README.md" "$ROOT_DIR/AGENTS.md" "$ROOT_DIR"/docs/*.md; do
  [ -f "$f" ] || continue
  while read -r sub; do
    check "$(basename "$f"): 'flop-validator $sub' exists in help" grep -qE "flop-validator $sub( |$)" "$W/out"
  done < <(grep -oE '\./flop-validator [a-z][a-z-]*' "$f" | sed 's/.*flop-validator //' | sort -u)
done
check "docs/after-seat-confirmation.md installs no @flop-labs/cli 0.9" \
  eval '[ -f "$ROOT_DIR/docs/after-seat-confirmation.md" ] && ! grep -qE "@flop-labs/cli@0\.9" "$ROOT_DIR/docs/after-seat-confirmation.md"'
check "docs/after-seat-confirmation.md asks for CLI 0.10.3 or later" grep -qF "v=0.10.3" "$ROOT_DIR/docs/after-seat-confirmation.md"
check "AGENTS.md: post only the receipt, no promotion in FLOP's issues" grep -qiF "no promotion" "$ROOT_DIR/AGENTS.md"
check "CLAUDE.md imports AGENTS.md" grep -qxF "@AGENTS.md" "$ROOT_DIR/CLAUDE.md"
# v0.1.2
check "AGENTS.md step 0: SSH by key checked with BatchMode, the user adds the key, never a password" \
  eval 'grep -qF "ssh -o BatchMode=yes root@<IPv4> true" "$ROOT_DIR/AGENTS.md" && grep -qF "ssh-copy-id" "$ROOT_DIR/AGENTS.md" && grep -qiF "never ask for, type or store a password" "$ROOT_DIR/AGENTS.md"'
check "README: SSH key prerequisite" eval 'grep -qF "ssh -o BatchMode=yes root@<VPS_IPV4> true" "$ROOT_DIR/README.md" && grep -qF "ssh-copy-id" "$ROOT_DIR/README.md"'
check "AGENTS.md: the git line waits for the package lock" eval 'grep -F "install -y -q git" "$ROOT_DIR/AGENTS.md" | grep -qF "DPkg::Lock::Timeout=600"'
check "AGENTS.md and README.md: no wait between calls" eval '! grep -qiE "wait about [0-9]+ seconds" "$ROOT_DIR/AGENTS.md" "$ROOT_DIR/README.md"'
check "AGENTS.md: the reachability record fits in ssh, no nested single quotes" \
  eval 'grep -qE "^ssh root@<IPv4> \"cd ~/flop-validator && sudo \./flop-validator receipt --reachability ok --reachability-detail '"'"'[^'"'"'\"]*'"'"'\"$" "$ROOT_DIR/AGENTS.md"'
check "AGENTS.md: reachability tested once setup exits 0, not as soon as start is done" \
  eval 'grep -qF "Test the reachability once \`setup\` exits 0" "$ROOT_DIR/AGENTS.md" && ! grep -qiF "as soon as \`start\`" "$ROOT_DIR/AGENTS.md"'
check "AGENTS.md: a resource WARN does not stop the run" grep -qF "does not stop you" "$ROOT_DIR/AGENTS.md"
check "AGENTS.md and README.md: plan an hour or more for the sync" eval 'grep -qF "an hour or more" "$ROOT_DIR/AGENTS.md" && grep -qF "an hour or more" "$ROOT_DIR/README.md"'
check "AGENTS.md: a stuck-sync failure means stop and report to FLOP, no restart by the agent" \
  eval 'grep -qF "Never restart the" "$ROOT_DIR/AGENTS.md" && grep -qF "tool fails on a stuck sync" "$ROOT_DIR/AGENTS.md"'
ver=$(sed -n 's/^readonly FLOP_VALIDATOR_VERSION=//p' "$SCRIPT")
check "version $ver: the clone tag of README.md and AGENTS.md, and CHANGELOG.md" \
  eval '[ "$ver" = 0.1.3 ] && grep -qF "(tag v$ver)" "$ROOT_DIR/README.md" && grep -qF "checkout v$ver; else git clone --branch v$ver " "$ROOT_DIR/AGENTS.md" && grep -qF "## $ver " "$ROOT_DIR/CHANGELOG.md"'
check "AGENTS.md and README.md wrap no command in a shell loop (one tool call per command)" \
  eval '! grep -qE "(until|while|for) .*flop-validator" "$ROOT_DIR/AGENTS.md" "$ROOT_DIR/README.md"'
check "AGENTS.md: every SSH command enters the repository first" \
  eval '! grep -E "ssh root@.*\./flop-validator" "$ROOT_DIR/AGENTS.md" | grep -vqF "cd ~/flop-validator && "'
check "AGENTS.md: the clone is idempotent (fetch and checkout when the folder exists)" \
  eval 'grep -qF "git -C ~/flop-validator fetch --tags && git -C ~/flop-validator checkout v" "$ROOT_DIR/AGENTS.md"'
check "docs/after-seat-confirmation.md installs the CLI at one exact version" \
  eval 'grep -qF "\"@flop-labs/cli@\$v\"" "$ROOT_DIR/docs/after-seat-confirmation.md" && grep -qE "^ *v=0\.10\.3" "$ROOT_DIR/docs/after-seat-confirmation.md"'
check "docs/after-seat-confirmation.md gives the bundle URL and checks SHA256SUMS" \
  eval 'grep -qF "releases/download/testnet/v0.1.0-early.1/validator-public-testnet-0.5.0-testnet.2.tar.gz" "$ROOT_DIR/docs/after-seat-confirmation.md" && grep -qF "sha256sum -c SHA256SUMS" "$ROOT_DIR/docs/after-seat-confirmation.md"'
check "README promises no sync duration of its own" eval '! grep -qiE "sync takes a few minutes\)" "$ROOT_DIR/README.md" && grep -qF "it can take longer" "$ROOT_DIR/README.md"'
# v0.1.3
check "AGENTS.md: setup is run directly; preflight alone is optional" \
  eval '! grep -qE "^ssh root@<IPv4> .*flop-validator preflight" "$ROOT_DIR/AGENTS.md" && grep -qF "flop-validator setup --public-ip <IPv4>" "$ROOT_DIR/AGENTS.md" && grep -qF "preflight\` alone first is optional" "$ROOT_DIR/AGENTS.md"'
check "AGENTS.md: a refused test is tried again twice, one minute apart; a time-out points to a firewall" \
  eval 'grep -qF "Connection refused" "$ROOT_DIR/AGENTS.md" && grep -qF "twice at" "$ROOT_DIR/AGENTS.md" && grep -qF "one minute apart" "$ROOT_DIR/AGENTS.md" && grep -qF "a firewall probably drops TCP 30333" "$ROOT_DIR/AGENTS.md"'
check "AGENTS.md: the rules of --reachability-detail (120 characters, the characters allowed, no apostrophe, public issue)" \
  eval 'grep -qF "at most 120 characters" "$ROOT_DIR/AGENTS.md" && grep -qF "\`. , : / ( ) + -\` only: no apostrophe" "$ROOT_DIR/AGENTS.md" && grep -qF "goes into FLOP'"'"'s public issue" "$ROOT_DIR/AGENTS.md"'
check "README: reachability tested once setup exits 0" \
  eval 'grep -qF "Once \`setup\` exits 0, your AI checks" "$ROOT_DIR/README.md" && ! grep -qF "As soon as the observer has started" "$ROOT_DIR/README.md"'
check "pins.yml runs every day" grep -qF 'cron: "17 6 * * *"' "$ROOT_DIR/.github/workflows/pins.yml"

echo "1..$((PASS + FAILS))"
if [ "$FAILS" = 0 ]; then
  echo "# $PASS/$PASS passed"
  exit 0
fi
echo "# $FAILS failed, $PASS passed"
exit 1
