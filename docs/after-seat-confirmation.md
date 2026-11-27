# After FLOP confirms your seat

This page is for later. Read it only when FLOP has confirmed your Testnet validator seat on your application.

The join **creates your validator account and session keys and signs transactions**. It is your gesture, or your AI's
on your explicit request. Nothing in this repository runs it. FLOP's procedure is the authority; this page only lists
where it is and the traps, as read on 2026-11-26.

## FLOP's sources, in order

When they differ, the first one wins:

1. the notes of FLOP's release
   [FLOP Testnet v0.1.0-early.1](https://github.com/flop-labs/network/releases) (or a newer Testnet release);
2. section 6, "Join after seat confirmation", of FLOP's
   [validator prep kit](https://docs.flop.network/testnet-validator-prep/);
3. `JOIN.md` inside the joining bundle.

`JOIN.md` in bundle `0.5.0-testnet.2` still installs an older FLOP CLI (0.9.1). The release notes and the prep kit say
to use **FLOP CLI 0.10.2 or later**: "earlier versions can stop a sponsored join before its session keys are set".
This repository asks for **0.10.3 or later**, because of FLOP's CLI release notes (`releases/cli/v0.10.3.md` in
`flop-labs/network`): `flop validator join` reaches `ready_for_promotion` once its `session.setKeys` finalizes; before,
every run after the call landed stopped in `retry_pending` and recreated the node.

## Steps

1. **Stop the observer** of the host check (FLOP's join runs its own node on the same ports, with its own volume):

   ```bash
   sudo ./flop-validator stop
   ```

   This is `docker rm -f flop-testnet-observer`. Keep the volume `flop-testnet-data` for now.

2. **Prepare the host** as `JOIN.md` says: Node.js 24+, Docker Engine 28+ with Compose, `flock`, one OS user for
   Docker, the account files and the service, and user-service persistence once:

   ```bash
   loginctl enable-linger "$(id -un)"
   ```

   Open TCP **30333** (P2P) and **7001** (filtered DA) to the internet. Keep 9944 (RPC), 9615 (metrics) and 7000 (raw DA)
   private.

3. **FLOP CLI 0.10.3 or later**, installed at one exact version, in its own directory owned by the service user (the
   join keeps using that path):

   ```bash
   v=0.10.3   # or the newer version that FLOP's release notes name
   npm install --prefix "$HOME/.local/share/flop-cli/$v" "@flop-labs/cli@$v"
   export PATH="$HOME/.local/share/flop-cli/$v/node_modules/.bin:$PATH"
   flop --version   # must print 0.10.3 or later
   ```

4. **Download and check the joining bundle** from FLOP's release `testnet/v0.1.0-early.1`:
   `https://github.com/flop-labs/network/releases/download/testnet/v0.1.0-early.1/validator-public-testnet-0.5.0-testnet.2.tar.gz`
   and its `.sha256` file. Its SHA-256, in FLOP's release notes, is (four groups of 16)
   `0ac7c12748c50ef8 0cf39a8209a2f3f0 4ee1a36c20ebe533 ea1e0f0fc4ebe103`. Check both before you extract anything:

   ```bash
   base=https://github.com/flop-labs/network/releases/download/testnet/v0.1.0-early.1
   bundle=validator-public-testnet-0.5.0-testnet.2.tar.gz
   curl -fLO "$base/$bundle" && curl -fLO "$base/$bundle.sha256"
   sha256sum -c "$bundle.sha256"                                   # the release's .sha256 file
   pin=$(printf '%s' '0ac7c12748c50ef8 0cf39a8209a2f3f0 4ee1a36c20ebe533 ea1e0f0fc4ebe103' | tr -d ' ')
   echo "$pin  $bundle" | sha256sum -c -                           # the pin of FLOP's release notes
   ```

   Both must print `OK`. Then extract it into a directory that other users cannot write, and check every file of the
   bundle:

   ```bash
   install -d -m 0700 "$HOME/flop"
   tar -xzf "$bundle" -C "$HOME/flop"                # creates $HOME/flop/validator-public-testnet
   (cd "$HOME/flop/validator-public-testnet" && sha256sum -c SHA256SUMS)
   ```

   `<extracted-bundle-dir>` below is then `$HOME/flop/validator-public-testnet`.

5. **Join**, with the command of FLOP's release notes:

   ```bash
   flop validator join --network testnet --bundle <extracted-bundle-dir> --public-ip <IPv4> \
     --application flop-labs/network#<issue-number> --background
   ```

   Use `--foreground` instead when another supervisor runs the command. Add the public receipt it prints to your
   application once.

6. **Stake is sponsored. Never run `validators.register` yourself**: a self-funded registration locks the account out
   of sponsorship. Once FLOP approves your account, send its sponsor request with the bundled `sponsor-request.mjs`,
   exactly as the bundle's `JOIN.md` shows, **with `DRY_RUN=1` first**; check that it names your address and FLOP's
   validator sponsor URL, then run it without `DRY_RUN`. A refusal registered nothing: do not retry, send the output
   to FLOP.

7. **If an older CLI stopped your join as `blocked`**: stop the unit, move `.join-status.json` aside (keep
   `.validator-join.json`), install CLI 0.10.3 or later, and rerun the same join command.

8. **Delete the observer volume only once the join has synced**:

   ```bash
   docker volume rm flop-testnet-data
   ```

9. **Back up privately** `account.json`, `.env`, `.join-request.json`, `.validator-join.json`, the node keystore and
   both persistent volumes. They hold signing material or recovery state. Never post or share them, and never copy a
   live validator's keys to another running host.

Registration is not activation. FLOP checks the public routes, registration and session keys before it promotes an
account; a seat is active only when the account is in the finalized session with matching BABE and Aleph keys.
