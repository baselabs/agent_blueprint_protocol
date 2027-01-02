# Compose and sign artifacts

<!-- SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
     SPDX-License-Identifier: Apache-2.0 -->

This guide produces a signed Blueprint and matching Deployment Manifest, verifies each signature and saves canonical files for CI. Use `iex -S mix` in a project with the [Hex dependency installed](../tutorials/quickstart.md), or run the [complete producer Livebook](../tutorials/livebooks/producing-artifacts.livemd). No checkout is required. Paste each parenthesized block as one IEx expression, in order. IEx displays only that block's final summary; generated keys stay in memory.

## Before composing

| JSON | Elixir tagged value |
|---|---|
| `null` | `:null` |
| `true` | `{:boolean, true}` |
| `3` / `1.5` | `{:integer, 3}` / `{:float, 1.5}` |
| `"hello"` | `{:string, "hello"}` |
| `[3]` | `{:array, [{:integer, 3}]}` |
| `{"ready": true}` | `{:object, [{"ready", {:boolean, true}}]}` |

Objects use ordered member lists so the decoder can retain order and reject duplicates before canonical encoding; an Elixir map is not a tagged JSON object. `Json.decode/1` converts ordinary JSON to this representation.

`from_value/2` constructs a structurally valid, portable draft, even while its declared digest still belongs to an earlier value. Compute the new digest, insert it, encode canonical bytes, and decode those bytes to check the completed artifact. Then sign its digest. Signatures are excluded from the content digest, so attaching one does not change it.

The template supplies every required member. Producers edit their identity, release number, ports, schemas, capabilities, effects, assertions, ceilings, and extensions to describe their own contract. The Manifest must identify that exact Blueprint release; its adapters, bindings, build identities, policies, timestamps, and host bounds describe the intended environment. This lesson changes only release number and model tokens, keeping the other fixture values coherent.

Formatted JSON is for reading. Artifact decoding requires canonical bytes, including no added trailing newline. Decode ordinary JSON with `Json.decode/1` and encode the tagged value with `Canonicalization.encode/1`; content changes also require recomputing the artifact digest and recreating affected signatures.

## 1. Construct a Blueprint draft and finish its digest

Load the installed template, change the release number, and compute/insert the digest before canonical encoding. The original declared digest is only a draft value after editing; `from_value/2` does not verify it. In a new artifact, a well-formed placeholder serves the same purpose until replaced.

```elixir
(
  alias AgentBlueprintProtocol.{Blueprint, Canonicalization, Digest, Json}

  put_member = fn {:object, members}, name, value ->
    {:object, List.keystore(members, name, 0, {name, value})}
  end

  replace_path = fn replace_path, {:object, members}, [name | rest], value ->
    if rest == [] do
      put_member.({:object, members}, name, value)
    else
      {^name, nested} = List.keyfind(members, name, 0)
      updated = replace_path.(replace_path, nested, rest, value)
      put_member.({:object, members}, name, updated)
    end
  end

  blueprint_path = Application.app_dir(:agent_blueprint_protocol, "priv/examples/echo-blueprint.json")
  {:ok, blueprint_value} = File.read!(blueprint_path) |> Json.decode()
  {:ok, original_blueprint} = Blueprint.from_value(blueprint_value)
  original_digest = original_blueprint |> Blueprint.content_digest() |> Digest.to_tagged()

  blueprint_value = put_member.(blueprint_value, "release_number", {:integer, 2})
  {:ok, blueprint_draft} = Blueprint.from_value(blueprint_value)
  blueprint_digest = blueprint_draft |> Blueprint.content_digest() |> Digest.to_tagged()

  blueprint_value =
    put_member.(blueprint_value, "content_digest", {:string, blueprint_digest})

  {:ok, blueprint_bytes} = Canonicalization.encode(blueprint_value)
  {:ok, blueprint} = Blueprint.decode_checked(blueprint_bytes)
  {:ok, ^blueprint_bytes} = Blueprint.canonical_bytes(blueprint)

  %{
    release_number: 2,
    digest_changed: original_digest != blueprint_digest,
    digest: blueprint_digest,
    canonical_byte_size: byte_size(blueprint_bytes)
  }
)
```

## 2. Produce the matching Manifest

Bind it to the new release and digest, change the model token limit, then compute and insert `deployment_digest`. Keep the variables from stage 1.

```elixir
(
  alias AgentBlueprintProtocol.Deployment

  deployment_path = Application.app_dir(:agent_blueprint_protocol, "priv/examples/echo-deployment.json")
  {:ok, deployment_value} = File.read!(deployment_path) |> Json.decode()

  deployment_value =
    replace_path.(
      replace_path,
      deployment_value,
      ["blueprint_release", "release_number"],
      {:integer, 2}
    )
    |> then(
      &replace_path.(
        replace_path,
        &1,
        ["blueprint_release", "content_digest"],
        {:string, blueprint_digest}
      )
    )
    |> then(&replace_path.(replace_path, &1, ["model_policy", "max_tokens"], {:integer, 40_000}))

  {:ok, deployment_draft} = Deployment.from_value(deployment_value)
  deployment_digest = deployment_draft |> Deployment.content_digest() |> Digest.to_tagged()

  deployment_value =
    put_member.(deployment_value, "deployment_digest", {:string, deployment_digest})

  {:ok, deployment_bytes} = Canonicalization.encode(deployment_value)
  {:ok, deployment} = Deployment.decode_checked(deployment_bytes)

  %{
    digest: deployment_digest,
    binds_changed_digest: Deployment.references_content_digest?(deployment, blueprint),
    canonical_byte_size: byte_size(deployment_bytes)
  }
)
```

## 3. Sign both artifacts

`Signature.signing_input/1` supplies the exact bytes to sign. Use the
purpose `blueprint` for a Blueprint and `deployment` for a Manifest.
Give each artifact a separate signer scope and key. These throwaway keys
stay in memory. The host independently establishes which public keys
belong to each scope.

```elixir
(
  alias AgentBlueprintProtocol.{Base64Url, Signature}
  alias AgentBlueprintProtocol.Signature.{ScopedKey, Target}

  {public_key, private_key} = :crypto.generate_key(:eddsa, :ed25519)

  protected =
    {:object,
     [
       {"alg", {:string, "Ed25519"}},
       {"b64", {:boolean, false}},
       {"crit", {:array, [{:string, "b64"}]}},
       {"kid", {:string, "example-producer-key"}}
     ]}

  signed_attributes =
    {:object,
     [
       {"algorithm", {:string, "Ed25519"}},
       {"content_digest", {:string, blueprint_digest}},
       {"created_at", {:string, "2026-08-20T00:00:00Z"}},
       {"key_id", {:string, "example-producer-key"}},
       {"purpose", {:string, "blueprint"}}
     ]}

  entry_with = fn header, signature_bytes ->
    {:object,
     [
       {"protected", header},
       {"signed_attributes", signed_attributes},
       {"signature", {:string, Base64Url.encode(signature_bytes)}}
     ]}
  end

  unsigned_entry = entry_with.(protected, <<0::512>>)
  {:ok, signing_input} = Signature.signing_input(unsigned_entry)
  signature_bytes = :crypto.sign(:eddsa, :none, signing_input, [private_key, :ed25519])
  entry = entry_with.(protected, signature_bytes)

  public_key_record = %ScopedKey{
    purpose: :blueprint,
    signer_scope: "example.demo",
    key_id: "example-producer-key",
    algorithm: :ed25519,
    key: public_key
  }

  {:ok, signed_bytes} =
    blueprint_value
    |> put_member.("signatures", {:array, [entry]})
    |> Canonicalization.encode()

  {:ok, signed_blueprint} = Blueprint.decode_checked(signed_bytes)
  {:ok, ^signed_bytes} = Blueprint.canonical_bytes(signed_blueprint)

  blueprint_target = %Target{purpose: :blueprint, signer_scope: "example.demo"}
  {:ok, [verified_blueprint]} = Signature.verify(signed_blueprint, blueprint_target, [public_key_record])
  {:ok, signed_snapshot} = Blueprint.snapshot(signed_blueprint)
  true = verified_blueprint.attributes.purpose == :blueprint

  %{
    signature_verifies: verified_blueprint.snapshot_digest == signed_snapshot.snapshot_digest,
    digest_unchanged: Digest.to_tagged(signed_snapshot.content_digest) == blueprint_digest,
    canonical_round_trip: true
  }
)
```

```elixir
(
  {deployment_public_key, deployment_private_key} = :crypto.generate_key(:eddsa, :ed25519)
  deployment_key_id = "example-deployment-key"
  deployment_header = put_member.(protected, "kid", {:string, deployment_key_id})

  deployment_attributes =
    signed_attributes
    |> put_member.("content_digest", {:string, deployment_digest})
    |> put_member.("purpose", {:string, "deployment"})
    |> put_member.("key_id", {:string, deployment_key_id})

  deployment_entry =
    entry
    |> put_member.("protected", deployment_header)
    |> put_member.("signed_attributes", deployment_attributes)
    |> put_member.("signature", {:string, Base64Url.encode(<<0::512>>)})

  {:ok, deployment_input} = Signature.signing_input(deployment_entry)
  deployment_signature = :crypto.sign(:eddsa, :none, deployment_input, [deployment_private_key, :ed25519])

  deployment_entry =
    put_member.(deployment_entry, "signature", {:string, Base64Url.encode(deployment_signature)})

  {:ok, signed_deployment_bytes} =
    deployment_value
    |> put_member.("signatures", {:array, [deployment_entry]})
    |> Canonicalization.encode()

  {:ok, signed_deployment} = Deployment.decode_checked(signed_deployment_bytes)
  deployment_target = %Target{purpose: :deployment, signer_scope: "example.deployment"}
  deployment_public_record = %ScopedKey{
    purpose: :deployment, signer_scope: "example.deployment", key_id: deployment_key_id,
    algorithm: :ed25519, key: deployment_public_key
  }

  {:ok, [verified_deployment]} =
    Signature.verify(signed_deployment, deployment_target, [deployment_public_record])
  true = verified_deployment.attributes.purpose == :deployment
  true = Digest.to_tagged(verified_deployment.attributes.content_digest) == deployment_digest

  {:error, %AgentBlueprintProtocol.Error{code: :signature_not_verified}} =
    Signature.verify(deployment, deployment_target, [deployment_public_record])

  %{signed_deployment: true, unsigned_deployment: :signature_not_verified}
)
```

The signature facts identify the exact artifact and signer scope for each
subject. To compare both signatures alongside release, lifecycle and binding
policy, follow [host integration](host-integration.md).

## 4. Save, reload, and check in CI

The export creates a fresh directory in the Elixir runtime's working directory.
It keeps both artifacts and their public verification records after exit.
For a remote runtime, download the files to the machine running CI.
Give the records to the host operator through an authenticated channel.
The host validates purpose, scope and key before pinning each signer.

```elixir
(
  suffix = Base.encode16(:crypto.strong_rand_bytes(12), case: :lower)
  output_dir = Path.expand("abp-artifacts-#{suffix}")
  File.mkdir!(output_dir)
  blueprint_output = Path.join(output_dir, "blueprint.json")
  deployment_output = Path.join(output_dir, "deployment.json")
  public_key_output = Path.join(output_dir, "public-keys.json")
  File.write!(blueprint_output, signed_bytes, [:exclusive])
  File.write!(deployment_output, signed_deployment_bytes, [:exclusive])

  records =
    Enum.map([public_key_record, deployment_public_record], fn key ->
      %{
        "purpose" => Atom.to_string(key.purpose),
        "signerScope" => key.signer_scope,
        "keyId" => key.key_id,
        "keyBase64url" => Base.url_encode64(key.key, padding: false)
      }
    end)

  File.write!(public_key_output, :json.encode(records), [:exclusive])
  {:ok, reloaded_blueprint} = Blueprint.decode_checked(File.read!(blueprint_output))
  {:ok, reloaded_deployment} = Deployment.decode_checked(File.read!(deployment_output))

  {:ok, ^signed_bytes} = Blueprint.canonical_bytes(reloaded_blueprint)
  {:ok, ^signed_deployment_bytes} = Deployment.canonical_bytes(reloaded_deployment)
  {:ok, [_]} = Signature.verify(reloaded_blueprint, blueprint_target, [public_key_record])
  {:ok, [_]} = Signature.verify(reloaded_deployment, deployment_target, [deployment_public_record])

  %{output_dir: output_dir, reloaded_pair: true}
)
```

With Node.js 24 or newer, change to the directory printed as `output_dir`
and check the two artifact files.

```sh
npx @agent-blueprint-protocol/verifier@1.7.0-rc.1 --artifact blueprint.json
npx @agent-blueprint-protocol/verifier@1.7.0-rc.1 --artifact deployment.json
```

Both commands print a valid artifact report and exit `0`. Use the
[CI guide](verifying-in-ci.md) to verify the signatures and the pair with host inputs.

## Next steps

- [Supply independent host observations](host-integration.md)
- [Read both evidence subjects](reading-evidence.md)
- [Handle typed denials](handling-errors.md)
