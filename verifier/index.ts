// SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
// SPDX-License-Identifier: Apache-2.0

/** The supported package-root API. Importing it runs no command and performs no I/O. */
export * from './facade.ts';
export type { ErrorCode } from './errors.ts';
export {
  draftBlueprint, draftDeployment, canonicalDraftBytes, decodeCheckedBlueprint,
  decodeCheckedDeployment, checkBlueprint, checkDeployment, blueprintSnapshot, deploymentSnapshot,
  signatureAttributes, signerFingerprint, verifyArtifactSignatures,
} from './checked_artifact.ts';
export type {
  BlueprintDraft, DeploymentDraft, CheckedBlueprint, CheckedDeployment, ArtifactSnapshot,
  SignatureTarget, ScopedKey, ParsedSignature, VerifiedSignature,
} from './checked_artifact.ts';
export * from './strict_import.ts';
