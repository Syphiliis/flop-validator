# Changelog

## 0.1.3 (2026-11-27)

From the second real run by an AI on a VPS (27 November 2026).

- Reachability: tested once `setup` exits 0, when the observer listens (the check restarts it before, and a test made
  during the restart is refused). A refused connection is tried again twice, one minute apart, before `failed`;
  refused means the node does not listen, a time-out points to a firewall. A result recorded before the observer's
  last (re)start no longer counts: the receipt says `pending` and the last `NEXT:` of `check` and `setup` asks for the
  test again.
- After a restart (the check's, or the automatic one after a stuck sync), a silent node RPC gives
  `WAIT: ... not answering yet: the node is restarting, its database takes about 2 minutes to reopen`; a run that ends
  out of time keeps the reason found before instead of "not enough time left".
- AGENTS.md: run `setup` directly; `preflight` alone is optional (it records nothing, so `setup` runs it again).
  `--reachability-detail`: at most 120 characters, letters, digits, spaces and `. , : / ( ) + -`, no apostrophe; it
  goes into FLOP's public issue.
- `status`: `synced` instead of `? blocks/s` once the node no longer syncs.

## 0.1.2 (2026-11-27)

From the first real run by an AI on a VPS (27 November 2026).

- FLOP's public RPC silent, in HTTP error (a 502 was seen) or unreadable: exit 3 ("run again"), never 1. Only a value
  read and different (genesis, block hash at the common height) fails.
- Stuck sync: the node's best block, and since when, are kept; the same best block for 15 minutes while syncing makes
  the tool restart the observer once (`docker restart flop-testnet-observer`, the prep kit's command: same container,
  same volume) and exit 3. Stuck again 15 minutes after that restart: exit 1 with the best and finalized blocks, the
  time and the image digest, and `FIX: tell the user; report it to FLOP`; no second restart. (On 27 November, a sync
  stuck at block 189 760 started again after one restart.)
- Progress: each `WAIT:` of the sync gives the best block, the network head, the percentage, the finalized block, the
  peers and the speed; `status` gives the step of the check and the same progress.
- Cheaper re-runs: `setup` skips a preflight it passed less than an hour ago, an install already in place and a start
  already running with the pinned image; FLOP's latest release is read from GitHub at most once an hour; GitHub's rate
  limit (403, 429) is a `WARN`.
- AGENTS.md: SSH by key checked first (`ssh -o BatchMode=yes`), never a password; no wait between calls; the git line
  waits for the package lock; reachability tested right after `start`, with a command that fits in `ssh`; a
  resource `WARN:` does not stop the run; plan an hour or more for the sync (FLOP's kit says "a few minutes"; the run of
  27 November 2026 took about 70 minutes of sync on a 4-vCPU, 8 GB VPS). README: SSH key prerequisite.

## 0.1.1 (2026-11-27)

- Asks for FLOP CLI 0.10.3 or later (docs/after-seat-confirmation.md, README.md): from 0.10.3, `flop validator join`
  reaches `ready_for_promotion` once its `session.setKeys` finalizes; before, every run after the call landed stopped
  in `retry_pending` and recreated the node (FLOP's `releases/cli/v0.10.3.md`). FLOP's Testnet release notes still say
  "0.10.2 or later".

- CI only: ShellCheck 0.11.0 installed from its official release and checked by SHA-256 (the 0.9.0 of Ubuntu 24.04
  reported false positives on functions called indirectly); the test bench now runs even when the lint step fails.
  `flop-validator` itself changes only by its version number.

## 0.1.0 (2026-11-27)

First version. Follows FLOP's release `testnet/v0.1.0-early.1` and section 3 of FLOP's validator prep kit, read on
26 November 2026.

- One script, `flop-validator`: `preflight` (read-only), `install`, `start`, `check`, `status`, `receipt`, `stop`, and
  `setup` (all of them in order).
- FLOP's keyless observer started with the exact `docker run` of the prep kit: image
  `ghcr.io/flop-labs/flop-core/node-testnet:v0.1.486` pulled by its digest, chain spec checked against its pinned
  SHA-256 and the release's `.sha256` file, RPC on `127.0.0.1:9944` only (checked with `docker port`).
- Check after FLOP's RPC replica guide: genesis, finalized block hashes against FLOP's public RPC at the common height,
  60 s between the first two observations, restart with the same volume, increasing heights, unchanged Peer ID.
- Receipt in the lines of FLOP's application form, public values only, each block named after the form field it goes
  into (Team ID to fill, the three "Before submitting" boxes listed); reachability of TCP 30333 recorded from another
  network. Free-text options refuse mentions (`@`) and links (`://`).
- Made for AI agents: every command returns within `--max-wait` seconds (default 90), network calls included, with
  exit code 3 when it must be run again (a cut download leaves no file); long steps run in a systemd unit that survives a cut session; one run at a time (lock).
- Freshness: a newer FLOP Testnet release, or another genesis on FLOP's public RPC, stops the tool as out of date.
- A `FIX:` line never asks to stop or remove other software: it says what blocks and asks for a clean machine.
- Test bench on fakes (`tests/test.sh`), online pin check (`tests/pins_online.sh`, daily in CI), CI: shellcheck, bench, `install`
  in Ubuntu 22.04, Ubuntu 24.04 and Debian 12 containers. No complete run on a real VPS reported yet.
