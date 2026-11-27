#!/usr/bin/env bash
# Online check of the pins of flop-validator against FLOP's live sources. Read-only: HTTP GET to GitHub and to FLOP's
# docs, and one read-only JSON-RPC call (chain_getBlockHash [0]) to FLOP's public Testnet RPC. Nothing is run or
# downloaded besides small text files.
#   bash tests/pins_online.sh <path of flop-validator>     exit 0 when every pin still matches, 1 otherwise
# A source that does not answer is not a pin drift: FLOP's public RPC (no readable answer after 3 tries, 10 s apart)
# and the prep kit page (5xx or no answer after 3 tries) give a WARN: line, not a failure. A page that answers with a
# changed section 3, or a genesis that is read and differs, fails. GitHub's API must answer.
# Checks: FLOP's latest testnet/* release is the pinned one; its chain spec asset and .sha256 file carry the pinned
# SHA-256; its notes name the pinned image digest and genesis; section 3 of the prep kit is unchanged
# (tests/kit-section3.txt) with the pinned digest and spec SHA-256; the public RPC returns the pinned genesis.
set -uo pipefail
SCRIPT=${1:?usage: pins_online.sh <path of flop-validator>}
TESTS=$(cd "$(dirname "$0")" && pwd)
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
FAILS=0 WARNS=0
ok() { printf 'OK: %s\n' "$*"; }
warn() {
  printf 'WARN: %s\n' "$*"
  WARNS=$((WARNS + 1))
}
bad() {
  printf 'FAIL: %s\n' "$*"
  FAILS=$((FAILS + 1))
}
short() { printf '%s...' "${1:0:18}"; } # never print a full hash
pin() { sed -n "s/^readonly $1=\"\{0,1\}\([^\"]*\)\"\{0,1\}$/\1/p" "$SCRIPT" | head -n 1; }

TAG=$(pin RELEASE_TAG)
SPEC_NAME=$(pin SPEC_NAME)
SPEC=$(pin SPEC_SHA256_GROUPS | tr -d ' ')
GENESIS=0x$(pin GENESIS_GROUPS | tr -d ' ')
IMAGE=$(pin IMAGE)
DIGEST=$(pin IMAGE_DIGEST_GROUPS | tr -d ' ')
[ ${#SPEC} = 64 ] && [ ${#GENESIS} = 66 ] && [ ${#DIGEST} = 64 ] && [ -n "$TAG" ] && [ -n "$IMAGE" ] || {
  echo "FAIL: cannot read the pins from $SCRIPT"
  exit 1
}
get() { curl -fsSL --max-time 30 -H 'User-Agent: flop-validator-pins' "$@"; }

# 1. FLOP's releases on GitHub
if get -H 'Accept: application/vnd.github+json' 'https://api.github.com/repos/flop-labs/network/releases?per_page=30' -o "$W/releases.json"; then
  latest=$(jq -r '[.[] | select(.draft | not) | select(.tag_name | startswith("testnet/"))] | sort_by(.published_at) | last | .tag_name // empty' "$W/releases.json")
  if [ "$latest" = "$TAG" ]; then ok "latest testnet/* release is $TAG"; else bad "latest testnet/* release is '$latest', pinned $TAG"; fi
  jq --arg t "$TAG" '.[] | select(.tag_name == $t)' "$W/releases.json" > "$W/release.json"
  if [ -s "$W/release.json" ]; then
    d=$(jq -r --arg n "$SPEC_NAME" '.assets[] | select(.name == $n) | .digest // empty' "$W/release.json")
    if [ "$d" = "sha256:$SPEC" ]; then ok "release asset $SPEC_NAME has the pinned SHA-256 $(short "$SPEC")"; else bad "release asset $SPEC_NAME digest is not the pin"; fi
    body=$(jq -r .body "$W/release.json")
    if grep -qF "$IMAGE@sha256:$DIGEST" <<< "$body"; then ok "release notes name $IMAGE with the pinned digest"; else bad "release notes do not name $IMAGE@sha256:$(short "$DIGEST")"; fi
    if grep -qF "$GENESIS" <<< "$body"; then ok "release notes name the pinned genesis $(short "$GENESIS")"; else bad "release notes do not name the pinned genesis"; fi
    if grep -qF "$SPEC" <<< "$body"; then ok "release notes name the pinned spec SHA-256"; else bad "release notes do not name the pinned spec SHA-256"; fi
  else
    bad "release $TAG not found"
  fi
else
  bad "cannot read FLOP's releases on GitHub"
fi

# 2. The .sha256 file of the chain spec
if get "https://github.com/flop-labs/network/releases/download/$TAG/$SPEC_NAME.sha256" -o "$W/spec.sha256"; then
  if [ "$(awk 'NR == 1 {print $1}' "$W/spec.sha256")" = "$SPEC" ]; then ok "$SPEC_NAME.sha256 matches the pin"; else bad "$SPEC_NAME.sha256 does not match the pin"; fi
else
  bad "cannot download $SPEC_NAME.sha256"
fi

# 3. Section 3 of FLOP's prep kit: up to 3 tries, 10 s apart, while it answers 5xx or nothing
kit_code=000
for try in 1 2 3; do
  kit_code=$(curl -sSL --max-time 30 -H 'User-Agent: flop-validator-pins' -o "$W/prep.html" -w '%{http_code}' \
    https://docs.flop.network/testnet-validator-prep/ 2> /dev/null) || true
  case $kit_code in 000 | 5??) ;; *) break ;; esac
  [ "$try" = 3 ] || sleep 10
done
if [ "$kit_code" = 200 ]; then
  unescape() { sed -e 's/&lt;/</g; s/&gt;/>/g; s/&quot;/"/g; s/&#39;/'"'"'/g; s/&amp;/\&/g'; }
  awk '/<pre><code>IMAGE=/,/<\/code><\/pre>/' "$W/prep.html" | sed -e 's/<pre><code>//; s/<\/code><\/pre>//' | unescape > "$W/block.txt"
  if [ "$(head -n 1 "$W/block.txt")" = "IMAGE=$IMAGE@sha256:$DIGEST" ]; then ok "prep kit section 3 pins $IMAGE with the pinned digest"; else bad "prep kit section 3 IMAGE line differs from the pin"; fi
  sed "1s/@sha256:[0-9a-f]\{64\}\$/@sha256:<IMAGE_DIGEST>/" "$W/block.txt" > "$W/block.masked"
  if diff -u "$TESTS/kit-section3.txt" "$W/block.masked" > "$W/kit.diff"; then
    ok "prep kit section 3 docker pull and docker run unchanged (tests/kit-section3.txt)"
  else
    bad "prep kit section 3 command changed:"
    sed -E 's/[0-9a-f]{64}/<64hex>/g; s/^/  /' "$W/kit.diff"
  fi
  if grep -qF "echo \"$SPEC  chain.raw.json\" | sha256sum -c -" "$W/prep.html"; then ok "prep kit checks the spec against the pinned SHA-256"; else bad "prep kit spec SHA-256 line differs from the pin"; fi
  if grep -qF "$GENESIS" "$W/prep.html"; then ok "prep kit names the pinned genesis"; else bad "prep kit does not name the pinned genesis"; fi
elif [ "$kit_code" = 000 ] || [[ $kit_code == 5?? ]]; then
  warn "cannot read FLOP's prep kit (HTTP $kit_code after 3 tries): section 3 not compared this time"
else
  bad "FLOP's prep kit answers HTTP $kit_code: the page moved or is gone"
fi

# 4. FLOP's public Testnet RPC: up to 3 tries, 10 s apart, until it gives a readable genesis
g=''
for try in 1 2 3; do
  g=$(curl -fsS --max-time 15 -H 'Content-Type: application/json' \
    --data '{"jsonrpc":"2.0","id":1,"method":"chain_getBlockHash","params":[0]}' https://testnet.flop.network/ 2> /dev/null |
    jq -r '.result // empty' 2> /dev/null) || g=''
  [[ $g =~ ^0x[0-9a-f]{64}$ ]] && break
  g=''
  [ "$try" = 3 ] || sleep 10
done
if [ -z "$g" ]; then
  warn "cannot read FLOP's public RPC (no readable genesis after 3 tries): genesis not compared this time"
elif [ "$g" = "$GENESIS" ]; then
  ok "public RPC genesis is the pin $(short "$GENESIS")"
else
  bad "public RPC genesis is $(short "$g"), not the pin: network identity changed"
fi

printf 'checked at %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
if [ "$FAILS" = 0 ]; then
  if [ "$WARNS" = 0 ]; then echo "== all pins match"; else echo "== no pin drift found; $WARNS source(s) not read (WARN)"; fi
  exit 0
fi
echo "== $FAILS pin check(s) failed"
exit 1
