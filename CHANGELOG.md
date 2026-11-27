# Changelog

## Unreleased

- CI only: ShellCheck 0.11.0 installed from its official release and checked by SHA-256 (the 0.9.0 of Ubuntu 24.04
  reported false positives on functions called indirectly); the test bench now runs even when the lint step fails.
  `flop-validator` is unchanged.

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
