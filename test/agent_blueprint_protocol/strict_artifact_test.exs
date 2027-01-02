# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.StrictArtifactTest do
  use ExUnit.Case, async: true

  alias AgentBlueprintProtocol.{
    Blueprint,
    Deployment,
    Digest,
    Json,
    Negotiation,
    Procedure,
    Signature,
    StrictImportFixture
  }

  alias AgentBlueprintProtocol.Reconcile.{Projection, Strict}

  test "revision 2 exposes the same core members as revision 1" do
    for artifact <- [Blueprint, Deployment] do
      assert {:ok, names} = artifact.members(1)
      assert {:ok, ^names} = artifact.members(2)
    end
  end

  test "checked artifact snapshots distinguish received bytes and local draft encoding" do
    for {kind, codec} <- [blueprint: Blueprint, deployment: Deployment] do
      bytes = File.read!("priv/examples/echo-#{kind}.json")
      assert {:ok, checked} = codec.decode_checked(bytes)
      assert {:ok, snapshot} = codec.snapshot(checked)
      assert snapshot.source == :received_bytes
      assert snapshot.bytes == bytes
      assert {:ok, ^bytes} = codec.canonical_bytes(checked)
      assert {:ok, ^bytes} = AgentBlueprintProtocol.canonical_bytes(checked)
      assert Digest.equal?(snapshot.snapshot_digest, Digest.hash(:artifact_snapshot, bytes))
      assert {:ok, draft} = codec.draft(snapshot.value)
      assert {:ok, ^bytes} = codec.canonical_bytes(draft, snapshot.bounds)
      assert {:ok, checked_draft} = codec.check(draft)
      assert {:ok, encoded} = codec.snapshot(checked_draft)
      assert encoded.source == :encoded_draft
      assert encoded.snapshot_digest == snapshot.snapshot_digest

      assert {:error, _} = codec.draft(nil)
      assert {:error, _} = codec.check(nil)
      assert {:error, _} = codec.snapshot(draft)
      assert {:error, _} = codec.decode_checked(bytes, %{bytes: 4})

      member = if kind == :blueprint, do: "content_digest", else: "deployment_digest"

      changed =
        snapshot.value
        |> Projection.plain()
        |> Map.put(member, Digest.to_tagged(encoded.snapshot_digest))

      assert {:ok, stale} = codec.draft(Projection.tagged(changed))
      assert {:error, %{code: :digest_mismatch}} = codec.check(stale)
    end
  end

  test "a detached signature verifies only for its artifact, expected purpose and exact signer scope" do
    {bp, dep, input} = StrictImportFixture.pair(2)
    blueprint_pins = input.policy.blueprint_signers
    deployment_pins = input.policy.deployment_signers

    blueprint_target = %Signature.Target{
      purpose: :blueprint,
      signer_scope: blueprint_pins.signer_scope
    }

    deployment_target = %Signature.Target{
      purpose: :deployment,
      signer_scope: deployment_pins.signer_scope
    }

    assert {:ok, [bp_fact]} = Signature.verify(bp, blueprint_target, blueprint_pins.keys)
    assert {:ok, [dep_fact]} = Signature.verify(dep, deployment_target, deployment_pins.keys)
    refute Digest.equal?(bp_fact.key_fingerprint, dep_fact.key_fingerprint)
    assert bp_fact.attributes.key_id == dep_fact.attributes.key_id
    assert bp_fact.key_fingerprint == hd(blueprint_pins.required)
    [other] = deployment_pins.keys
    same_key_id = %{other | purpose: :blueprint, signer_scope: blueprint_pins.signer_scope}

    assert {:ok, [^bp_fact]} =
             Signature.verify(bp, blueprint_target, [same_key_id | blueprint_pins.keys])

    assert {:error, %{code: :signature_key_unsupported}} =
             Signature.verify(dep, deployment_target, blueprint_pins.keys)

    assert {:error, %{code: :invalid_type}} =
             Signature.verify(bp, deployment_target, deployment_pins.keys)

    assert {:error, %{code: :signature_not_verified}} =
             Signature.verify(
               bp,
               %{blueprint_target | signer_scope: "elsewhere"},
               blueprint_pins.keys
             )

    assert {:error, %{code: :duplicate_member}} =
             Signature.verify(bp, blueprint_target, blueprint_pins.keys ++ blueprint_pins.keys)

    assert {:error, %{code: :invalid_type}} = Signature.verify(bp, blueprint_target, [nil])

    {:ok, snapshot} = Deployment.snapshot(dep)
    plain = Projection.plain(snapshot.value)
    {:ok, unsigned} = Projection.bytes(Map.delete(plain, "signatures"))
    assert {:ok, unsigned} = Deployment.decode_checked(unsigned)
    assert {:ok, unsigned_snapshot} = Deployment.snapshot(unsigned)
    assert snapshot.content_digest == unsigned_snapshot.content_digest
    refute snapshot.snapshot_digest == unsigned_snapshot.snapshot_digest

    assert {:error, %{code: :signature_not_verified}} =
             Signature.verify(unsigned, deployment_target, deployment_pins.keys)

    assert {:ok, bp_snapshot} = Blueprint.snapshot(bp)
    attrs = bp_snapshot.value |> Projection.plain() |> Map.fetch!("signatures") |> hd()

    assert {:ok, %Signature.Attributes{purpose: :blueprint}} =
             Signature.attributes(Projection.tagged(attrs))
  end

  test "standalone checked binding and negotiation share strict import's comparisons" do
    {bp, dep, input} = StrictImportFixture.pair(2)
    policy = input.policy
    assert {:ok, facts} = Negotiation.negotiate_checked(bp, policy.blueprint_support, nil)
    assert facts.revision == 2
    assert {:ok, facts} = Negotiation.negotiate_checked(dep, policy.deployment_support, nil)
    assert length(facts.eligibility) == 3

    assert {:error, %{code: :protocol_revision_unsupported}} =
             Negotiation.negotiate_checked(bp, %{policy.blueprint_support | revisions: [1]}, nil)

    binding = %Deployment.BindingInputs{
      required_operations: policy.required_operations,
      clock: input.clock,
      time_limits: policy.time_limits,
      recovery_profiles: policy.recovery_profiles,
      observations: input.binding_observations,
      installed_builds: input.installed_builds,
      recovery: input.recovery
    }

    assert Deployment.references_content_digest?(dep, bp)
    assert {:ok, bytes} = Blueprint.canonical_bytes(bp)
    assert {:ok, permissive} = Blueprint.decode(bytes)
    refute Deployment.references_content_digest?(dep, permissive)
    assert {:ok, result} = Deployment.verify_checked_binding(dep, bp, binding)
    assert result.release.content_digest == policy.release.content_digest
    assert Enum.all?(result.operations, &(&1.schema_linkage == :verified))

    assert {:error, %{code: :digest_mismatch}} =
             Strict.replay(nil, %AgentBlueprintProtocol.Reconcile.Scope{
               blueprint: nil,
               deployment: nil,
               policy_digest: nil,
               input_digest: nil
             })
  end

  test "critical extensions require semantics and evidence names the selected rule" do
    namespace = "example.demo/check"

    {bp, dep, inputs} =
      StrictImportFixture.pair(2,
        blueprint: fn value ->
          put_in(value, ["extensions", "critical", namespace], %{"ready" => true})
        end
      )

    subject = ["blueprint", "extensions", "critical", namespace]

    assert {:error, %{code: :extension_unknown_critical, subject: ^subject}} =
             AgentBlueprintProtocol.Reconcile.strict_import(bp, dep, inputs)

    schema = Projection.tagged(%{"type" => "object"})
    {:ok, digest} = Projection.digest(:extension_schema, schema)

    registration = %AgentBlueprintProtocol.ExtensionRegistry{
      namespace: namespace,
      owner: "example.demo",
      criticality: :critical,
      state: :deprecated,
      schema_digest: Digest.to_tagged(digest),
      a2a_uri: nil,
      promoted_at_revision: nil
    }

    rule = %Negotiation.ExtensionRule{registration: registration, schema: schema, predicate: nil}
    inputs = put_in(inputs.policy.blueprint_support.extensions, %{namespace => rule})

    assert {:error, %{code: :extension_unknown_critical, subject: ^subject}} =
             AgentBlueprintProtocol.Reconcile.strict_import(bp, dep, inputs)

    wrong = Projection.tagged(%{"op" => "eq", "path" => ["body", "ready"], "value" => false})

    inputs =
      put_in(inputs.policy.blueprint_support.extensions[namespace], %{rule | predicate: wrong})

    assert {:error, %{code: :invalid_constraint, subject: failed}} =
             AgentBlueprintProtocol.Reconcile.strict_import(bp, dep, inputs)

    assert failed == subject ++ ["semantic_rule"]

    right = Projection.tagged(%{"op" => "eq", "path" => ["body", "ready"], "value" => true})

    inputs =
      put_in(inputs.policy.blueprint_support.extensions[namespace], %{rule | predicate: right})

    assert {:ok, checked} = AgentBlueprintProtocol.Reconcile.strict_import(bp, dep, inputs)
    assert {:ok, scope} = AgentBlueprintProtocol.Reconcile.scope(checked)
    assert {:ok, evidence} = AgentBlueprintProtocol.Reconcile.evidence(checked, scope)
    [posture | _] = evidence.negotiation

    assert [
             %{
               side: :blueprint,
               namespace: ^namespace,
               disposition: :checked,
               lifecycle: :deprecated,
               notices: [:extension_deprecated],
               semantic_rule: %Digest{}
             }
           ] = posture.extensions
  end

  test "Procedure inventory commitment binds the context it actually checks" do
    {:ok, vectors} = File.read!("priv/conformance/cases/procedure-verify.json") |> Json.decode()

    vector =
      vectors
      |> Projection.plain()
      |> Map.fetch!("cases")
      |> Enum.find(&(&1["id"] == "procedure-valid"))

    {:ok, checked} = Deployment.decode_checked(vector["input"]["text"])
    old = vector["input"]["inputs"]

    builds =
      Enum.map(old["inventory"]["builds"], fn row ->
        %{kind: row["kind"], name: row["name"], version: row["version"], digest: row["digest"]}
      end)

    inventory = %Procedure.Inventory{
      manifest_digest: old["inventory"]["manifest_digest"],
      attempt: old["attempt"],
      execution_boundary: old["execution_boundary"],
      phase: :before_send,
      builds: builds,
      instances: Enum.map(old["inventory"]["instances"], &Projection.tagged/1)
    }

    inputs = %Procedure.InventoryInputs{
      inventory: inventory,
      attempt: inventory.attempt,
      execution_boundary: inventory.execution_boundary,
      phase: :before_send,
      accepted_profiles: old["accepted_profiles"]
    }

    assert {:ok, commitment} = Procedure.inventory_commitment(inventory)
    assert {:ok, %{commitment: ^commitment}} = Procedure.verify_checked(checked, inputs)

    assert {:error, %{code: :binding_incomplete, subject: ["inventory", "phase"]}} =
             Procedure.verify_checked(checked, %{inputs | phase: :returned})

    assert {:error, %{code: :binding_incomplete, subject: ["inventory", "execution_boundary"]}} =
             Procedure.verify_checked(checked, %{inputs | execution_boundary: inventory.attempt})

    returned_inventory = %{inventory | phase: :returned}
    assert {:ok, changed} = Procedure.inventory_commitment(returned_inventory)
    refute Digest.equal?(commitment, changed)

    assert {:ok, %{commitment: ^changed, phase: :returned}} =
             Procedure.verify_checked(checked, %{
               inputs
               | phase: :returned,
                 inventory: returned_inventory
             })
  end
end
