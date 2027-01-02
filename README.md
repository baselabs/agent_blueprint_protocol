# Agent Blueprint Protocol

<!-- SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
     SPDX-License-Identifier: Apache-2.0 -->

[![CI](https://github.com/baselabs/agent_blueprint_protocol/actions/workflows/ci.yml/badge.svg)](https://github.com/baselabs/agent_blueprint_protocol/actions/workflows/ci.yml)
[![Hex version](https://img.shields.io/hexpm/v/agent_blueprint_protocol.svg)](https://hex.pm/packages/agent_blueprint_protocol)
[![Documentation](https://img.shields.io/badge/docs-HexDocs-blue)](https://hexdocs.pm/agent_blueprint_protocol/1.6.0-rc.1/)
[![REUSE SPDX license](https://img.shields.io/badge/REUSE-SPDX-336633)](https://reuse.software/)
[![License](https://img.shields.io/hexpm/l/agent_blueprint_protocol.svg)](LICENSE)

Agent Blueprint Protocol gives developers a portable format for describing an
agent and checking a deployment against that description. A Blueprint declares
capabilities and bounds. A Deployment Manifest binds the Blueprint to an
environment, and a Federation TaskEnvelope carries task facts between supported
transports. Verification reports protocol facts. Authorization stays with the
host.

- Check a Blueprint's release identity and a Manifest's binding to it before import.
- Reconcile declared and host limits. Effect impact retains the strictest
  obligation. A Blueprint that declares `secret` and a host that declares
  `ordinary` yield `secret` without a clamp.
- Check independently observed tool descriptor digests against Manifest bindings.
  The producer and host agree on the bytes they hash. Freshness checks compare the
  binding's `attested_at` against the host clock and maximum age.
- Verify signatures with independently trusted keys. The host decides which
  publisher a key represents and requires positive evidence for each check it
  needs. Compare installed builds separately for ordinary imports. A critical
  procedure declaration requires its own attempt-scoped inputs.
- Exchange task records over A2A or MCP and verify signed terminal receipts.

## Install

For Elixir, add `{:agent_blueprint_protocol, "~> 1.6.0-rc.1"}` to a Mix project's
dependencies and run `mix deps.get`. The [Elixir quickstart](https://hexdocs.pm/agent_blueprint_protocol/1.6.0-rc.1/quickstart.html)
starts from a new project.

For TypeScript, install in your npm project and follow the
[TypeScript tutorial](https://hexdocs.pm/agent_blueprint_protocol/1.6.0-rc.1/typescript.html)
to decode an example with Node.js.

```sh
npm install @agent-blueprint-protocol/verifier@1.6.0-rc.1
```

## Decode an unsigned Blueprint in Elixir

Start `iex -S mix` in your Mix project.

```elixir
example_path = Application.app_dir(:agent_blueprint_protocol, "priv/examples/echo-blueprint.json")
bytes = File.read!(example_path)
{:ok, blueprint} = AgentBlueprintProtocol.decode_blueprint(bytes)
AgentBlueprintProtocol.canonical_bytes(blueprint) == {:ok, bytes} # => true
```

The example verifies the declared digest during decoding and re-encodes the
same canonical bytes. [Signing](https://hexdocs.pm/agent_blueprint_protocol/1.6.0-rc.1/compose-and-sign.html)
is a separate step.

## Documentation

- [Tutorials](https://hexdocs.pm/agent_blueprint_protocol/1.6.0-rc.1/quickstart.html) and the [TypeScript tutorial](https://hexdocs.pm/agent_blueprint_protocol/1.6.0-rc.1/typescript.html)
- [Topics](https://hexdocs.pm/agent_blueprint_protocol/1.6.0-rc.1/architecture.html)
- [How-to guides](https://hexdocs.pm/agent_blueprint_protocol/1.6.0-rc.1/host-integration.html)
- [API reference](https://hexdocs.pm/agent_blueprint_protocol/1.6.0-rc.1/api-reference.html) and [protocol specification](https://hexdocs.pm/agent_blueprint_protocol/1.6.0-rc.1/protocol.html)

See [compatibility](https://hexdocs.pm/agent_blueprint_protocol/1.6.0-rc.1/stability.html) for supported Elixir, OTP, Node.js, and TypeScript versions.

## License

Apache-2.0, maintained by BaseLabs Holdings LLC. See [LICENSE](LICENSE), [NOTICE](NOTICE), and [the specification's IPR policy](https://hexdocs.pm/agent_blueprint_protocol/1.6.0-rc.1/ipr.html).
