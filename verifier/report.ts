// SPDX-FileCopyrightText: BaseLabs Holdings LLC
// SPDX-License-Identifier: Apache-2.0

// The report builder, the mirror of AgentBlueprintProtocol.Conformance.Report:
// refuses vacuous green (agreement requires total > 0 AND zero disagreements)
// and emits deterministic JCS report bytes identity-bound to the corpus.

import type { LoadedCorpus } from "./corpus.ts";
import { encode } from "./canonical.ts";
import { bool, int, obj, str } from "./value.ts";

const FORMAT = "agent-blueprint-protocol-conformance-report";

export interface CaseResult {
  caseId: string;
  agree: boolean;
}

export interface Report {
  agreement: boolean;
  exitStatus: 0 | 1;
  total: number;
  agreed: number;
  disagreed: number;
}

export function build(corpus: LoadedCorpus, results: unknown): Report | { ok: false; e: string } {
  const invalid = { ok: false, e: "invalid_type" } as const;
  if (!Array.isArray(corpus?.cases) || corpus.cases.some(file => !Array.isArray(file?.cases))) return invalid;
  if (!Array.isArray(results) || results.length !== corpus.cases.length) return invalid;

  let total = 0;
  let agreed = 0;
  for (const [index, file] of corpus.cases.entries()) {
    const rows = results[index];
    if (!Array.isArray(rows) || rows.length !== file.cases.length) return invalid;

    const remaining = new Set(file.cases.map(row => row.id));
    for (const row of rows) {
      if (!row) return invalid;
      const { caseId, agree } = row as Partial<CaseResult>;
      if (typeof caseId !== "string" || typeof agree !== "boolean" || !remaining.delete(caseId)) {
        return invalid;
      }
      total++;
      if (agree) agreed++;
    }
    if (remaining.size !== 0) return invalid;
  }

  const disagreed = total - agreed;
  const agreement = total > 0 && disagreed === 0;
  return { agreement, exitStatus: agreement ? 0 : 1, total, agreed, disagreed };
}

export function toBytes(corpus: LoadedCorpus, results: unknown): string | { ok: false; e: string } {
  const report = build(corpus, results);
  if ("ok" in report) return report;
  const encoded = encode(
    obj([
      ["format", str(FORMAT)],
      ["agreement", bool(report.agreement)],
      ["exit_status", int(report.exitStatus)],
      ["total", int(report.total)],
      ["agreed", int(report.agreed)],
      ["disagreed", int(report.disagreed)],
      ["corpus_digest", str(corpus.identity)],
    ]),
  );
  if (!encoded.ok) return encoded;
  return encoded.v;
}
