// SPDX-FileCopyrightText: BaseLabs Holdings LLC
// SPDX-License-Identifier: Apache-2.0

import { encode } from './canonical.ts';
import { tagged } from './plain.ts';
import { projectWithAgreement } from './runner.ts';
import { memberString,type LoadedCorpus } from './corpus.ts';
export function canonical(value:unknown):string {
  const result=encode(tagged(value));if(!result.ok)throw new TypeError(result.e);return result.v;
}
export function resultsDocument(corpus: LoadedCorpus): Record<string, unknown> {
  return resultsWithStatus(corpus).document;
}

export function resultsWithStatus(corpus: LoadedCorpus): { document: Record<string, unknown>; exitStatus: 0 | 1 } {
  const cases = corpus.cases.flatMap(file => file.cases)
    .sort((a, b) => Buffer.compare(Buffer.from(a.id), Buffer.from(b.id)));
  let agreement = cases.length > 0;
  const results = cases.map(row => {
    const { projection, agree } = projectWithAgreement(row, corpus.data, corpus.raws);
    agreement = agreement && agree;
    return { id: row.id, surface: row.surface, result: projection };
  });

  return {
    document: {
      format: "agent-blueprint-protocol-conformance-results",
      corpus_digest: corpus.identity,
      registry_digest: memberString(corpus.index, "registry_digest"),
      results,
    },
    exitStatus: agreement ? 0 : 1,
  };
}
