# AuditSig

A Stacks smart contract that scores smart-contract developer output across three dimensions: code quality, vulnerability surface, and post-deploy incident rates. Auditors registered by the contract owner submit assessments that produce a weighted composite score for any developer principal on-chain.

---

## Table of Contents

- [Overview](#overview)
- [Scoring Model](#scoring-model)
- [Roles](#roles)
- [Contract Functions](#contract-functions)
  - [Owner Functions](#owner-functions)
  - [Auditor Functions](#auditor-functions)
  - [Read-Only Functions](#read-only-functions)
- [Error Codes](#error-codes)
- [Data Structures](#data-structures)
- [Installation](#installation)
- [Deployment](#deployment)
- [Usage Examples](#usage-examples)

---

## Overview

AuditSig provides an on-chain reputation layer for smart-contract developers on the Stacks blockchain. A permissioned set of auditors evaluates developer output and records scores against three quality dimensions. Those scores are combined into a single composite value using configurable weights. Post-deploy incidents can be reported and resolved, and they automatically influence a developer's incident score.

---

## Scoring Model

### Dimensions

Each dimension is scored on a scale of 0 to 100, where a higher number always represents a better outcome.

| Dimension | Description |
|---|---|
| `code-quality` | Style, documentation, and test-coverage signal |
| `vuln-surface` | Attack surface and known vulnerability categories |
| `incident-score` | Post-deploy incidents logged against the developer |

### Composite Formula

```
composite = (code-quality * wq + vuln-surface * wv + incident-score * wi) / 100
```

### Default Weights

| Weight Variable | Default | Description |
|---|---|---|
| `weight-code-quality` | 40 | Weight applied to code quality score |
| `weight-vuln-surface` | 40 | Weight applied to vulnerability surface score |
| `weight-incident-rate` | 20 | Weight applied to incident score |

The three weights must always sum to exactly 100.

### Automatic Incident Score Derivation

When an auditor does not supply a manual `incident-score-override`, the contract derives the incident score from the developer's logged incident history:

```
penalty = (open_incidents * 15) + (total_incidents * 3)
incident-score = max(0, 100 - penalty)
```

Each unresolved incident penalises 15 points; each historical incident (regardless of resolution) penalises 3 points. The score is clamped to the range `[0, 100]`.

---

## Roles

| Role | Principal | Capabilities |
|---|---|---|
| `contract-owner` | The deploying principal (`tx-sender` at deploy time) | Register, deactivate, and reactivate auditors; update scoring weights |
| `auditor` | Any principal registered and marked active by the owner | Submit assessments, report incidents, resolve incidents they reported |
| `developer` | Any principal that has received at least one assessment | Query their audit record and incident history |

---

## Contract Functions

### Owner Functions

These functions require the caller to be the `CONTRACT-OWNER`.

---

#### `register-auditor`

Registers a new auditor principal. The auditor is set to active immediately.

| Parameter | Type | Description |
|---|---|---|
| `auditor` | `principal` | The principal to register as an auditor |
| `name` | `(string-ascii 64)` | A human-readable name for the auditor |

Returns `(ok true)` on success.

Errors: `ERR-NOT-OWNER`, `ERR-ALREADY-AUDITOR`

---

#### `deactivate-auditor`

Marks a registered auditor as inactive. The auditor's historical records are preserved but they can no longer submit assessments or report incidents.

| Parameter | Type | Description |
|---|---|---|
| `auditor` | `principal` | The principal to deactivate |

Returns `(ok true)` on success.

Errors: `ERR-NOT-OWNER`, `ERR-AUDITOR-NOT-FOUND`

---

#### `reactivate-auditor`

Restores a previously deactivated auditor to active status.

| Parameter | Type | Description |
|---|---|---|
| `auditor` | `principal` | The principal to reactivate |

Returns `(ok true)` on success.

Errors: `ERR-NOT-OWNER`, `ERR-AUDITOR-NOT-FOUND`

---

#### `update-weights`

Updates the three scoring weights. The values `wq`, `wv`, and `wi` must sum to exactly 100.

| Parameter | Type | Description |
|---|---|---|
| `wq` | `uint` | New weight for code quality |
| `wv` | `uint` | New weight for vulnerability surface |
| `wi` | `uint` | New weight for incident rate |

Returns `(ok true)` on success.

Errors: `ERR-NOT-OWNER`, `ERR-INVALID-WEIGHT`

---

### Auditor Functions

These functions require the caller to be a registered, active auditor.

---

#### `submit-assessment`

Submits or updates an assessment for a developer. If an assessment from the same auditor for the same developer already exists it is overwritten. The canonical `audit-records` entry for the developer is also updated with the latest values, and the global `total-audits` counter is incremented.

| Parameter | Type | Description |
|---|---|---|
| `developer` | `principal` | The developer being assessed |
| `code-quality` | `uint` | Code quality score (0-100) |
| `vuln-surface` | `uint` | Vulnerability surface score (0-100) |
| `incident-score-override` | `(optional uint)` | Pass `(some <n>)` to supply a manual incident score; pass `none` to auto-derive from logged incidents |
| `notes` | `(string-ascii 256)` | Free-text assessment notes |

Returns `(ok <composite>)` — the calculated composite score — on success.

Errors: `ERR-NOT-AUDITOR`, `ERR-INVALID-SCORE`

---

#### `report-incident`

Logs a post-deploy incident against a developer. Increments that developer's open and total incident counters.

| Parameter | Type | Description |
|---|---|---|
| `developer` | `principal` | The developer the incident is attributed to |
| `severity` | `uint` | Severity level: 1 (low), 2 (medium), 3 (high), 4 (critical), 5 (catastrophic) |
| `description` | `(string-ascii 256)` | Description of the incident |

Returns `(ok <incident-id>)` — the assigned incident ID — on success.

Errors: `ERR-NOT-AUDITOR`, `ERR-INVALID-SCORE`

---

#### `resolve-incident`

Marks an open incident as resolved. Only the auditor who originally reported the incident or the contract owner may call this. Decrements the developer's open counter and increments the resolved counter.

| Parameter | Type | Description |
|---|---|---|
| `incident-id` | `uint` | The ID of the incident to resolve |

Returns `(ok true)` on success.

Errors: `ERR-INCIDENT-NOT-FOUND`, `ERR-ALREADY-RESOLVED`, `ERR-UNAUTHORIZED`

---

### Read-Only Functions

These functions do not modify state and can be called by any principal at no cost.

---

#### `get-audit-record`

Returns the full canonical audit record for a developer, or `none` if the developer has never been assessed.

| Parameter | Type | Description |
|---|---|---|
| `developer` | `principal` | The developer to look up |

Returns `(optional { code-quality, vuln-surface, incident-score, composite, auditor, audit-count, last-updated })`

---

#### `get-auditor-assessment`

Returns the most recent assessment submitted by a specific auditor for a specific developer.

| Parameter | Type | Description |
|---|---|---|
| `developer` | `principal` | The developer |
| `auditor` | `principal` | The auditor |

Returns `(optional { code-quality, vuln-surface, incident-score, composite, submitted-at, notes })`

---

#### `get-composite-score`

Returns only the composite score for a developer.

| Parameter | Type | Description |
|---|---|---|
| `developer` | `principal` | The developer to look up |

Returns `(some uint)` or `none` if the developer has no audit record.

---

#### `get-incident`

Returns the full record for a specific incident.

| Parameter | Type | Description |
|---|---|---|
| `incident-id` | `uint` | The incident ID |

Returns `(optional { developer, reporter, severity, description, reported-at, resolved, resolved-at })`

---

#### `get-developer-incident-counts`

Returns the open, resolved, and total incident counts for a developer. Returns all zeros if no incidents have been reported.

| Parameter | Type | Description |
|---|---|---|
| `developer` | `principal` | The developer to look up |

Returns `{ open: uint, resolved: uint, total: uint }`

---

#### `get-auditor-info`

Returns registration information for an auditor principal.

| Parameter | Type | Description |
|---|---|---|
| `auditor` | `principal` | The auditor to look up |

Returns `(optional { active: bool, registered-at: uint, name: string-ascii })`

---

#### `get-current-weights`

Returns the current scoring weights.

Returns `{ code-quality: uint, vuln-surface: uint, incident-rate: uint }`

---

#### `get-total-audits`

Returns the total number of assessments ever submitted across all auditors and developers.

Returns `uint`

---

#### `get-next-incident-id`

Returns the next incident ID that will be assigned, which also equals the total number of incidents ever reported plus one.

Returns `uint`

---

#### `preview-composite`

Calculates and returns a composite score for arbitrary input values without writing any state. Useful for clients that want to preview a score before submission.

| Parameter | Type | Description |
|---|---|---|
| `cq` | `uint` | Hypothetical code quality score (0-100) |
| `vs` | `uint` | Hypothetical vulnerability surface score (0-100) |
| `ir` | `uint` | Hypothetical incident score (0-100) |

Returns `(ok uint)` on success, or `ERR-INVALID-SCORE` if any input exceeds 100.

---

#### `get-derived-incident-score`

Returns the on-chain derived incident score for a developer based on their current logged incident counts, using the same penalty formula applied automatically during assessment.

| Parameter | Type | Description |
|---|---|---|
| `developer` | `principal` | The developer to look up |

Returns `uint`

---

## Error Codes

| Constant | Code | Cause |
|---|---|---|
| `ERR-NOT-OWNER` | `u100` | Caller is not the contract owner |
| `ERR-NOT-AUDITOR` | `u101` | Caller is not a registered, active auditor |
| `ERR-ALREADY-AUDITOR` | `u102` | Principal is already registered as an auditor |
| `ERR-AUDITOR-NOT-FOUND` | `u103` | No auditor record found for the given principal |
| `ERR-INVALID-SCORE` | `u104` | A score value exceeds 100 or a severity value is outside 1-5 |
| `ERR-RECORD-NOT-FOUND` | `u105` | No audit record found for the given developer |
| `ERR-INVALID-WEIGHT` | `u106` | The three weights do not sum to exactly 100 |
| `ERR-INCIDENT-NOT-FOUND` | `u107` | No incident found for the given ID |
| `ERR-ALREADY-RESOLVED` | `u108` | Incident has already been resolved |
| `ERR-UNAUTHORIZED` | `u109` | Caller is not the incident reporter or contract owner |

---

## Data Structures

### `auditors` map

Key: `{ auditor: principal }`

| Field | Type | Description |
|---|---|---|
| `active` | `bool` | Whether the auditor may currently submit assessments |
| `registered-at` | `uint` | Block height at registration |
| `name` | `(string-ascii 64)` | Human-readable auditor name |

### `audit-records` map

Key: `{ developer: principal }`

| Field | Type | Description |
|---|---|---|
| `code-quality` | `uint` | Most recent code quality score |
| `vuln-surface` | `uint` | Most recent vulnerability surface score |
| `incident-score` | `uint` | Most recent incident score |
| `composite` | `uint` | Most recent composite score |
| `auditor` | `principal` | Auditor who submitted the most recent assessment |
| `audit-count` | `uint` | Total number of assessments ever submitted for this developer |
| `last-updated` | `uint` | Block height of most recent assessment |

### `auditor-assessments` map

Key: `{ developer: principal, auditor: principal }`

| Field | Type | Description |
|---|---|---|
| `code-quality` | `uint` | Code quality score from this auditor |
| `vuln-surface` | `uint` | Vulnerability surface score from this auditor |
| `incident-score` | `uint` | Incident score from this auditor |
| `composite` | `uint` | Composite score from this auditor |
| `submitted-at` | `uint` | Block height of submission |
| `notes` | `(string-ascii 256)` | Assessment notes |

### `incidents` map

Key: `{ incident-id: uint }`

| Field | Type | Description |
|---|---|---|
| `developer` | `principal` | Developer the incident is attributed to |
| `reporter` | `principal` | Auditor who reported the incident |
| `severity` | `uint` | Severity level 1-5 |
| `description` | `(string-ascii 256)` | Incident description |
| `reported-at` | `uint` | Block height of report |
| `resolved` | `bool` | Whether the incident has been resolved |
| `resolved-at` | `uint` | Block height of resolution (0 if unresolved) |

### `developer-incident-counts` map

Key: `{ developer: principal }`

| Field | Type | Description |
|---|---|---|
| `open` | `uint` | Number of currently open (unresolved) incidents |
| `resolved` | `uint` | Number of resolved incidents |
| `total` | `uint` | Cumulative total of all incidents ever reported |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.0 or later
- [Node.js](https://nodejs.org/) v18 or later (for client-side scripts)
- [Stacks CLI](https://github.com/hirosystems/stacks.js) (optional, for manual deployment)

### Clone and Set Up the Project

```bash
git clone <repository-url>
cd auditsig
clarinet check
```

### Create a New Clarinet Project (from scratch)

```bash
clarinet new auditsig
cd auditsig
```

Place the contract source in `contracts/auditsig.clar`, then verify:

```bash
clarinet check
```

A passing check confirms the contract parses and type-checks correctly.

### Run Tests

```bash
clarinet test
```

Integration tests written with Vitest live in the `tests/` directory and run against a local Clarinet simnet.

### Start a Local Console Session

```bash
clarinet console
```

This drops you into an interactive REPL with the contract deployed on a simnet instance. The `tx-sender` defaults to the deployer address defined in `settings/Devnet.toml`.

---

## Deployment

### Devnet (local)

1. Ensure Docker is running (required for the Clarinet devnet).
2. Start the devnet:

```bash
clarinet devnet start
```

3. The contract is deployed automatically according to `settings/Devnet.toml`. Confirm deployment in the Clarinet devnet explorer at `http://localhost:8000`.

### Testnet

1. Create or import a Stacks wallet and fund it with testnet STX from the [Stacks Testnet Faucet](https://explorer.hiro.so/sandbox/faucet?chain=testnet).

2. Add the deployer account to `settings/Testnet.toml`:

```toml
[accounts.deployer]
mnemonic = "your twenty four word mnemonic phrase goes here"
```

3. Deploy using Clarinet:

```bash
clarinet deployments apply --testnet
```

4. Confirm the contract on the [Stacks Testnet Explorer](https://explorer.hiro.so/?chain=testnet).

### Mainnet

1. Audit the contract thoroughly before mainnet deployment.
2. Fund the deployer address with sufficient STX to cover transaction fees.
3. Update `settings/Mainnet.toml` with the deployer account.
4. Deploy:

```bash
clarinet deployments apply --mainnet
```

5. Verify on the [Stacks Explorer](https://explorer.hiro.so/).

> The `CONTRACT-OWNER` is permanently set to the `tx-sender` at the time of deployment. Ensure the deployer address is a principal you control long-term, as owner privileges cannot be transferred.

---

## Usage Examples

The following examples use the Clarinet console (`clarinet console`). Replace principal literals with real addresses on testnet or mainnet.

### Register an auditor

```clarity
(contract-call? .auditsig register-auditor 'ST2CY5V39NHDPWSXMW9QDT3HC3GD6Q6XX4CFRK9AG "Trail of Bits")
```

### Submit an assessment with auto-derived incident score

```clarity
(contract-call? .auditsig submit-assessment
  'ST3PF13W7Z0RRM42A8VZRVFQ75SV1K26RXEP8YGKJ
  u85
  u78
  none
  "Comprehensive review of v1.2 contracts. No critical issues found.")
```

### Submit an assessment with a manual incident score override

```clarity
(contract-call? .auditsig submit-assessment
  'ST3PF13W7Z0RRM42A8VZRVFQ75SV1K26RXEP8YGKJ
  u90
  u82
  (some u95)
  "Clean codebase. One minor incident already resolved prior to this review.")
```

### Report an incident

```clarity
(contract-call? .auditsig report-incident
  'ST3PF13W7Z0RRM42A8VZRVFQ75SV1K26RXEP8YGKJ
  u3
  "Reentrancy vulnerability exploited in withdraw function. Patched in v1.3.")
```

### Resolve an incident

```clarity
(contract-call? .auditsig resolve-incident u1)
```

### Query a developer's composite score

```clarity
(contract-call? .auditsig get-composite-score 'ST3PF13W7Z0RRM42A8VZRVFQ75SV1K26RXEP8YGKJ)
```

### Preview a composite score without writing state

```clarity
(contract-call? .auditsig preview-composite u85 u78 u90)
```

### Update scoring weights

```clarity
(contract-call? .auditsig update-weights u50 u30 u20)
```

### Deactivate an auditor

```clarity
(contract-call? .auditsig deactivate-auditor 'ST2CY5V39NHDPWSXMW9QDT3HC3GD6Q6XX4CFRK9AG)
```