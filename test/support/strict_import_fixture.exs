# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.StrictImportFixture do
  @moduledoc false

  alias AgentBlueprintProtocol.{
    Base64Url,
    Blueprint,
    BoundsAlgebra,
    Deployment,
    Digest,
    ExtensionRegistry,
    Json,
    Negotiation,
    Procedure,
    Signature
  }

  alias AgentBlueprintProtocol.Reconcile.{
    InstalledBuilds,
    Lifecycle,
    Observation,
    Policy,
    Projection,
    RecoveryObservation,
    ReleaseRule,
    SignerRequirement,
    StrictInputs,
    TimeLimits
  }

  @created "2026-08-20T00:00:00Z"
  @clock 1_787_184_001_000

  def pair(revision, changes \\ []) do
    blueprint = transform(source("blueprint", revision), changes[:blueprint])

    deployment =
      transform(with_recovery_build(source("deployment", revision)), changes[:deployment])

    {bp, bp_pin} =
      sign(
        blueprint,
        :blueprint,
        blueprint["producer"]["identity"],
        5,
        changes[:created] || @created
      )

    release =
      Map.put(
        deployment["blueprint_release"],
        "content_digest",
        Digest.to_tagged(bp.content_digest)
      )

    deployment = %{deployment | "blueprint_release" => release}
    deployment = if revision == 2, do: bind_schema(deployment, blueprint), else: deployment
    {dep, dep_pin} = sign(deployment, :deployment, "example.deployment", 6, @created)
    {:ok, bp_fields} = Blueprint.members(1)
    {:ok, dep_fields} = Deployment.members(1)
    {:ok, bounds} = BoundsAlgebra.from_deployment(%Deployment{value: dep.value})
    interface = Digest.hash(:extension_schema, "{}")

    posture = %Negotiation.StrictSupport{
      revisions: [revision],
      core_fields: bp_fields,
      required_core_fields: [],
      required_extensions: []
    }

    operations = Enum.map(deployment["tool_bindings"], & &1["logical_operation"])

    policy = %Policy{
      name: "strict-checks",
      blueprint_signers: bp_pin,
      deployment_signers: dep_pin,
      release: %ReleaseRule{
        kind: :exact,
        publisher: bp_pin.signer_scope,
        blueprint_id: blueprint["blueprint_id"],
        release_number: release["release_number"],
        content_digest: bp.content_digest
      },
      blueprint_support: posture,
      deployment_support: %{
        posture
        | core_fields: dep_fields,
          eligibility: eligibility(deployment)
      },
      required_operations: operations,
      skippable: [],
      host_bounds: bounds,
      protected_clamp: :acknowledge,
      maximum_impact: :ordinary,
      time_limits: %TimeLimits{
        lifecycle: 1_000,
        signature: 10_000,
        attestation: 10_000,
        observation: 1_000
      },
      recovery_profiles: %{"record_summary" => interface}
    }

    inputs = inputs(policy, bp, dep, deployment, interface)
    {bp.checked, dep.checked, inputs}
  end

  def procedure_pair do
    {:ok, corpus} = Json.decode(File.read!("priv/conformance/cases/procedure-verify.json"))

    original =
      corpus
      |> Projection.plain()
      |> Map.fetch!("cases")
      |> Enum.find(&(&1["id"] == "procedure-valid"))
      |> Map.fetch!("input")

    {:ok, document} = Json.decode(original["text"])
    namespace = Procedure.namespace()
    body = Projection.plain(document)["extensions"]["critical"][namespace]

    {blueprint, deployment, inputs} =
      pair(2, deployment: &put_in(&1["extensions"]["critical"][namespace], body))

    source = original["inputs"]
    inventory = source["inventory"]

    checked = %Procedure.Inventory{
      manifest_digest: Digest.to_tagged(inputs.installed_builds.deployment_digest),
      attempt: inventory["attempt"],
      execution_boundary: source["execution_boundary"],
      phase: :before_send,
      builds: inputs.installed_builds.builds,
      instances: Enum.map(inventory["instances"], &Projection.tagged/1)
    }

    procedure = %Procedure.InventoryInputs{
      inventory: checked,
      attempt: checked.attempt,
      execution_boundary: checked.execution_boundary,
      phase: checked.phase,
      accepted_profiles: source["accepted_profiles"],
      children: source["children"],
      documents: %{}
    }

    {:ok, registration} = ExtensionRegistry.entry(namespace)

    rule = %Negotiation.ExtensionRule{
      registration: registration,
      schema: Procedure.schema(),
      predicate: nil
    }

    posture = put_in(inputs.policy.deployment_support.extensions[namespace], rule)
    {blueprint, deployment, %{posture | procedure: procedure}}
  end

  defp transform(value, nil), do: value
  defp transform(value, fun), do: fun.(value)

  defp with_recovery_build(deployment) do
    digest = Digest.to_tagged(Digest.hash(:extension_schema, "fixture adapter build"))

    adapter = %{
      "kind" => "adapter",
      "name" => "recovery-client",
      "version" => "1.0.0",
      "digest" => digest
    }

    update_in(deployment["build_identities"], &[adapter | &1])
  end

  defp source(side, revision) do
    {:ok, value} = File.read!("priv/examples/echo-#{side}.json") |> Json.decode()
    Map.put(Projection.plain(value), "protocol_revision", revision)
  end

  defp sign(plain, side, scope, test_byte, created) do
    module = if side == :blueprint, do: Blueprint, else: Deployment
    field = if side == :blueprint, do: "content_digest", else: "deployment_digest"
    {:ok, draft} = module.from_value(Projection.tagged(plain))
    digest = module.content_digest(draft)
    protected = %{"alg" => "EdDSA", "b64" => false, "crit" => ["b64"], "kid" => "test-key"}

    attrs = %{
      "algorithm" => "Ed25519",
      "content_digest" => Digest.to_tagged(digest),
      "created_at" => created,
      "key_id" => "test-key",
      "purpose" => Atom.to_string(side)
    }

    {:ok, header} = Projection.bytes(protected)
    {:ok, payload} = Projection.bytes(attrs)
    {raw, private} = :crypto.generate_key(:eddsa, :ed25519, :binary.copy(<<test_byte>>, 32))
    bytes = Base64Url.encode(header) <> "." <> payload
    signature = :crypto.sign(:eddsa, :none, bytes, [private, :ed25519])

    entry = %{
      "protected" => protected,
      "signed_attributes" => attrs,
      "signature" => Base64Url.encode(signature)
    }

    value = Map.merge(plain, %{field => Digest.to_tagged(digest), "signatures" => [entry]})
    {:ok, bytes} = Projection.bytes(value)
    {:ok, checked} = module.decode_checked(bytes)

    key = %Signature.ScopedKey{
      purpose: side,
      signer_scope: scope,
      algorithm: :ed25519,
      key_id: "test-key",
      key: raw
    }

    {:ok, fingerprint} = Signature.fingerprint(key)

    pin = %SignerRequirement{
      signer_scope: scope,
      keys: [key],
      required: [fingerprint],
      additional: []
    }

    {%{content_digest: digest, value: Projection.tagged(value), checked: checked}, pin}
  end

  defp bind_schema(deployment, blueprint) do
    pair =
      Map.take(hd(blueprint["capability_requirements"]), ["argument_schema", "result_schema"])

    {:ok, digest} = Projection.digest(:binding_schema, pair)

    update_in(
      deployment["tool_bindings"],
      &Enum.map(&1, fn row -> %{row | "schema_digest" => Digest.to_tagged(digest)} end)
    )
  end

  defp eligibility(deployment) do
    Map.new([:beneficiary, :owner, :runtime_principal], fn field ->
      kind = deployment["eligibility"][Atom.to_string(field)]["kind"]

      {field,
       [
         %Negotiation.SemanticRule{
           kind: kind,
           schema: object_schema(),
           predicate:
             Projection.tagged(%{"op" => "eq", "path" => ["body", "kind"], "value" => kind})
         }
       ]}
    end)
  end

  defp inputs(policy, bp, dep, deployment, interface) do
    readings =
      Enum.map(deployment["tool_bindings"], fn binding ->
        {:ok, descriptor} = Digest.from_tagged(binding["descriptor_digest"])

        %Observation{
          deployment_digest: dep.content_digest,
          operation: binding["logical_operation"],
          adapter: binding["adapter_identity"],
          observed_at: @clock,
          descriptor_digest: descriptor,
          argument_schema: object_schema(),
          result_schema: object_schema()
        }
      end)

    builds =
      Enum.map(deployment["build_identities"], fn row ->
        %{kind: row["kind"], name: row["name"], version: row["version"], digest: row["digest"]}
      end)

    [_, mutation] = readings

    recovery = %RecoveryObservation{
      deployment_digest: dep.content_digest,
      operation: mutation.operation,
      adapter: mutation.adapter,
      effect_owner_adapter: deployment["effect_owner"]["adapter_identity"],
      observed_at: @clock,
      build: hd(builds),
      interface_digest: interface,
      status_lookup: :observed
    }

    %StrictInputs{
      policy: policy,
      clock: @clock,
      lifecycle: lifecycle(bp, dep, policy),
      binding_observations: readings,
      recovery: [recovery],
      installed_builds: %InstalledBuilds{
        deployment_digest: dep.content_digest,
        observed_at: @clock,
        builds: builds
      }
    }
  end

  defp lifecycle(bp, dep, policy) do
    subjects = [
      {:blueprint, bp, policy.blueprint_signers},
      {:deployment, dep, policy.deployment_signers}
    ]

    artifacts =
      for {side, snapshot, pin} <- subjects do
        %Lifecycle.Artifact{
          side: side,
          signer_scope: pin.signer_scope,
          digest: snapshot.content_digest,
          state: :active
        }
      end

    keys =
      for {side, _, pin} <- subjects do
        %Lifecycle.Key{
          purpose: side,
          signer_scope: pin.signer_scope,
          fingerprint: hd(pin.required),
          state: :active,
          not_before: @clock - 2_000,
          not_after: @clock + 10_000
        }
      end

    %Lifecycle{observed_at: @clock, valid_until: @clock + 1_000, artifacts: artifacts, keys: keys}
  end

  defp object_schema, do: {:object, [{"type", {:string, "object"}}]}
end
