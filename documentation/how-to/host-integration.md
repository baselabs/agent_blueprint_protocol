# Host integration

<!-- SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
     SPDX-License-Identifier: Apache-2.0 -->

Use this guide to configure strict import and to check a call against the
imported Blueprint and Deployment. The [Elixir notebook](../tutorials/livebooks/host-import.livemd)
and [TypeScript tutorial](../tutorials/typescript.md) have complete worked
paths.

## Decode received artifacts

Pass the exact canonical bytes to `Blueprint.decode_checked/2` and
`Deployment.decode_checked/2`, or to `decodeCheckedBlueprint` and
`decodeCheckedDeployment`. A checked snapshot records the content digest,
full snapshot digest and byte source. A local draft can be encoded and
checked for authoring. Its source is `encoded_draft`; use received bytes for
an import from a producer.

## Configure a policy and gather observations

Create the stable policy in `Reconcile.Policy` or `ImportPolicy`. The host
holds the publisher and deployer requirements independently. Each requirement
has a signer scope, scoped keys, required fingerprints and any additional
allowed fingerprints. The verifier matches purpose and content digest to
each artifact and requires every pinned required signer.

| Stable policy | What the host supplies |
|---|---|
| Release | Pin a publisher and Blueprint ID. Choose an exact positive release number and digest, or a minimum positive number with no digest pin. The Manifest's link must match the actual Blueprint ID, release number and digest. |
| Supported semantics | Declare supported revisions and core fields separately by artifact side, plus required fields and extensions. Supply schema and predicate rules for eligibility kinds and supported extensions. |
| Binding and limits | Select required operations, configure all thirteen host bounds, choose a protected-clamp posture and maximum impact, and list authoritative recovery interface digests for mutations. |
| Time and omissions | Set separate maximum ages for lifecycle, signature, binding attestation and observation, in milliseconds. Allow omissions by exact check key. |

Strict import refuses an artifact when your support omits a core field the
verifier relies on, including the Blueprint's ports and output contract.
`Blueprint.members/1` and `Deployment.members/1`, or `blueprintMembers` and
`deploymentMembers`, return every core field for a protocol revision.

Supply the following per import in `Reconcile.StrictInputs` or `ImportInputs`:

| Input | Source |
|---|---|
| Clock and lifecycle | Current host time in integer milliseconds and a timestamped snapshot with an expiry. Record the state of each artifact digest and each scoped signer fingerprint, including its key validity interval. |
| Installed builds | Timestamped inventory tied to the Deployment digest. Observe exact kind, name, version and digest of every installed build in scope. The verifier compares the complete set. |
| Adapter observations | For each binding, observe the Deployment digest, logical operation, adapter identity, observation time, descriptor digest and argument and result schemas. The producer and host agree on the descriptor bytes to hash. The host observes the actual adapter and hashes those bytes. The signed `attested_at` and independently observed time have distinct checks. |
| Recovery | For mutations, observe the bound adapter, effect-owner adapter, installed recovery build, interface digest and an authoritative status lookup. |
| Procedure | For a critical Procedure extension, include the declared schema and semantic support and supply the [attempt-scoped inventory and expected context](../topics/protocol/procedure-identity.md). |
| Acknowledgments | Supply exactly the omissions permitted by policy and encountered for this import. |

`Reconcile.strict_import/3` or `strictImport` applies the policy to both
snapshots and returns a checked import. Immediately retain its scope in
host-owned state via `Reconcile.scope/1` or `importScope`. Use that retained
scope with `Reconcile.evidence/2` or `importEvidence`, and keep the separate
host decision. Authorization stays separate.

## Acknowledge only an allowed omission

The stable policy names each allowed check in `skippable`. A per-import
acknowledgment names that same check and the actual reason. For example, the
policy can allow `{:installed_builds, :deployment}`; an import without that
observation supplies a `Reconcile.Skip` with that check and
`:missing_observation`. TypeScript uses
`["installed_builds", "deployment"]` and `"missing_observation"`.

The same rule applies to a local encoded draft, an absent per-operation
observation comparison, or an optional extension retained or quarantined
without semantic verification. Select the exact artifact, operation or
namespace in the check key. Missing, extra, duplicate, and wrong-reason
acknowledgments deny. Failed comparisons, stale readings and signer failures
remain denials.

## Check an operation

Before sending, submit the selected operation's adapter, descriptor and schema
digests and exact arguments to `Reconcile.call_check/3` or `checkCall`.
Supply the retained scope, current clock and lifecycle, and the call's
impact, classification and disclosure inputs. A call with a stricter impact
than its operation declares returns the obligations for the stricter impact.
Act on the returned bounds in the host. Keep the pre-send commitment under the host's call identity.

On return, use the current clock and lifecycle again. Supply the original
request fields and saved commitment, then supply the actual result bytes
and classification. Both checks enforce the applicable binding and freshness
comparisons. Revision 1 leaves adapter schema linkage undefined. Revision 2
links the canonical argument and result schema pair to the signed binding.

Use `check_run_limits/4` or `checkRunLimits` on each proposed structural
step. Supply and store usage in the host. Use `check_model_call/3` or
`checkModelCall` with revision 2 to compare the role and declared token and
cost maxima for one model call. The host meters usage and makes budget
decisions.

## Next steps

- [Read evidence](reading-evidence.md)
- [Check a pair in CI](verifying-in-ci.md)
- [Upgrade older imports](upgrading.md)
