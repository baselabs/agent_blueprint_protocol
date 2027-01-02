# Agent Blueprint Protocol: specification directory

Use this directory to implement the Agent Blueprint Protocol or compare
a release with its specification. Start with the [normative protocol](protocol.md)
and keep the conformance corpus with this tree when distributing it.
The license terms ship beside the specification in [LICENSE](LICENSE)
and [NOTICE](NOTICE).

## Release identity chain

Every release pins the specification and its evidence together:

| Field | Meaning |
|---|---|
| specification digest | SHA-256 over the framed, path-sorted files of this directory |
| package version | the reference-implementation release this specification certifies |
| corpus digest · registry digest | the conformance corpus and compiled registry this release ships |
| corpus index hash | SHA-256 of the corpus index bytes |
| manifest version | the SHAPE version of the release-identity manifest (additive-only within a version) |
| verification semantics version | the release's computational meaning for previously-certified inputs, the semantics/census split's axis (the specification's Evolution clause) |
| digest identity | the closed digest scheme (canonical bytes, hash, domain separation, wire form), stable across every release |
| compatibility matrix | the certified verdict per prior census digest, replay-certified by the reference implementation's gate |
| verifier kit identity | the npm kit's name and version, bound to the Hex line |

The release metadata records these values. The companion release history
has one append-only row per release from the first release with a manifest.
