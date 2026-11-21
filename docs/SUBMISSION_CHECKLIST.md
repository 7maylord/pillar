# Submission checklist

This checklist separates repository-complete evidence from actions that require
the submitter or an external event system.

| Requirement | Status | Evidence / required action |
| --- | --- | --- |
| Public repository and correct branch | external | Publish this working tree and confirm the event's required branch |
| New functional hook code | ready | `contracts/src/`, implementation status, 102 Solidity tests |
| Valid Uniswap v4 hook | ready | M0 compatibility, mined seven-flag address, real PoolManager demo |
| Human-narrated video ≤5 minutes | external | Record and publish `docs/VIDEO_SCRIPT.md` without a sign-in barrier |
| Tests and interacting frontend | ready | `docs/TEST_RESULTS.md`, `docs/dashboard.png`, Playwright checks |
| Immutable source provenance | ready | Manifest and demo evidence were regenerated from source commit `664e88c` |
| Actual integration inventory | ready | `docs/INTEGRATIONS.md`; explicitly no partner integrations |
| Cohort and project ID | external | Copy exact values from the submitter's registration |
| Required progress updates | external | Confirm current event schedule and submit through official forms |
| Original-work disclosure | ready | Upstream dependencies/revisions are credited; no workshop code is claimed |

Source commit `664e88c` passed the README validation commands. The local deployment
manifest and demo evidence were then regenerated from that commit and reconciled
against Anvil; the manifest was not manually edited to invent provenance.
