# QuantData Hermes Update Policy

QuantData does not run upstream `hermes update` directly against the live
checkout.

The active Hermes command is a wrapper:

```text
/home/ubuntu/.local/bin/hermes
```

That wrapper enters the QuantData fork:

```text
/opt/quantdata/hermes-agent
```

and uses isolated runtime data:

```text
/opt/quantdata/run/quantdata-hermes-home
```

## Safe Update Rule

`hermes update` is intercepted by:

```text
/opt/quantdata/hermes-agent/scripts/quantdata-hermes-safe-update.sh
```

The updater:

1. Fetches upstream without changing the live tree.
2. Creates a backup branch from the current live commit.
3. Creates a temporary candidate worktree.
4. Merges upstream into the candidate only.
5. Runs Python syntax checks.
6. Builds the TUI bundle.
7. Builds the dashboard bundle.
8. Fast-forwards the live `quantdata/stable` branch only if all checks pass.
9. Syncs live dependencies and rebuilds live assets.
10. Restarts Hermes gateway/dashboard and checks health.

If merge/build verification fails, the live Hermes service keeps running from
the old code.

## Commands

Check whether upstream has new commits:

```bash
hermes update --check
```

Run a full candidate merge/build without changing live code:

```bash
hermes update --dry-run
```

Apply a verified update:

```bash
hermes update
```

Apply without restarting services:

```bash
hermes update --no-restart
```

## Branches

Live branch:

```text
quantdata/stable
```

Backup branches are named:

```text
backup/quantdata-hermes-YYYYMMDD-HHMMSS
```

Candidate branches are temporary:

```text
quantdata/update-candidate-YYYYMMDD-HHMMSS
```

## Important

User data is not stored inside the source checkout. Config, memory, auth,
skills, Telegram settings, and Codex login live outside the code tree, mostly
under:

```text
/opt/quantdata/run/quantdata-hermes-home
/home/ubuntu/.codex
```

So upstream code updates must not delete personal Hermes memory/config. The
risk is only source-code overwrite, and this policy protects QuantData patches
from that risk.
