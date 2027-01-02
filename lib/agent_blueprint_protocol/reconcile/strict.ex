# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.Reconcile.Strict do
  @moduledoc false

  alias AgentBlueprintProtocol.{
    ArtifactSnapshot,
    Blueprint,
    BoundsAlgebra,
    Deployment,
    Digest,
    Error,
    Negotiation,
    Procedure,
    Signature
  }

  alias AgentBlueprintProtocol.BoundsAlgebra.{BoundSet, Sources}
  alias AgentBlueprintProtocol.Deployment.BindingInputs

  alias AgentBlueprintProtocol.Reconcile.{
    ArtifactIdentity,
    Binding,
    CheckedImport,
    ImportEvidence,
    Lifecycle,
    LifecycleFacts,
    Policy,
    Projection,
    ReleaseRule,
    Scope,
    SignerRequirement,
    Skip,
    StrictInputs
  }

  alias AgentBlueprintProtocol.Signature.{ScopedKey, Target}

  import Binding, only: [expect: 3, error: 2, digest?: 1, name?: 1, clock?: 1, timestamp?: 1]

  @host_owned ~w(tenancy live_policy authority effect_ownership execution billing evaluation_truth signature_created_at)a
  @sides [:blueprint, :deployment]
  @maximum_import_bytes 32_000_000

  @type state :: %{
          evidence: ImportEvidence.t(),
          blueprint: ArtifactSnapshot.t(),
          deployment: ArtifactSnapshot.t(),
          inputs: StrictInputs.t()
        }

  @spec run(Blueprint.Checked.t(), Deployment.Checked.t(), StrictInputs.t()) ::
          {:ok, state()} | {:error, Error.t()}
  def run(
        %Blueprint.Checked{} = blueprint,
        %Deployment.Checked{} = deployment,
        %StrictInputs{policy: %Policy{} = policy, lifecycle: %Lifecycle{} = lifecycle} = inputs
      ) do
    with :ok <- expect(Projection.closed?(inputs, StrictInputs), :invalid_type, ["inputs"]),
         :ok <- policy_shape(policy),
         binding_inputs = binding_inputs(inputs),
         :ok <- Binding.inputs_shape(binding_inputs),
         :ok <- lifecycle_shape(lifecycle),
         :ok <- acknowledgments_shape(inputs.acknowledgments),
         {:ok, bp} <- side(Blueprint.snapshot(blueprint), :blueprint),
         {:ok, dep} <- side(Deployment.snapshot(deployment), :deployment),
         {:ok, scope} <- identity(bp, dep, inputs, binding_inputs),
         {:ok, signatures} <- signatures(bp, dep, policy),
         {:ok, lifecycle_facts} <- lifecycle(bp, dep, policy, signatures, lifecycle, inputs.clock),
         {:ok, release} <- release(bp, policy.release, policy.blueprint_signers.signer_scope),
         {:ok, bp_posture} <-
           side(Negotiation.negotiate_snapshot(bp, policy.blueprint_support, nil), :blueprint),
         {:ok, dep_posture} <-
           side(
             Negotiation.negotiate_snapshot(dep, policy.deployment_support, inputs.procedure),
             :deployment
           ),
         {:ok, binding} <- Binding.verify(dep, bp, binding_inputs),
         {:ok, bounds} <- bounds(bp, dep, policy),
         :ok <- maximum_impact(bp, policy.maximum_impact),
         :ok <- skips(bp, dep, [bp_posture, dep_posture], binding.skips, inputs) do
      evidence = %ImportEvidence{
        scope: scope,
        signatures: signatures,
        negotiation: [bp_posture, dep_posture],
        release: release,
        binding: binding,
        procedure: dep_posture.procedure,
        bounds: bounds,
        lifecycle: lifecycle_facts,
        acknowledgments: Enum.sort_by(inputs.acknowledgments, &Projection.sort_key(&1.check)),
        not_verified: @host_owned
      }

      {:ok, %{evidence: evidence, blueprint: bp, deployment: dep, inputs: inputs}}
    end
  end

  def run(_, _, _), do: error(:invalid_type, ["inputs"])

  @spec replay(CheckedImport.t()) :: {:ok, state()} | {:error, Error.t()}
  def replay(%CheckedImport{blueprint: bp, deployment: dep, inputs: inputs} = checked)
      when map_size(checked) == 4, do: run(bp, dep, inputs)

  def replay(_), do: error(:digest_mismatch, ["scope"])

  @spec replay(CheckedImport.t(), Scope.t()) :: {:ok, state()} | {:error, Error.t()}
  def replay(checked, %Scope{} = scope) do
    case replay(checked) do
      {:ok, %{evidence: %{scope: ^scope}} = state} -> {:ok, state}
      _ -> error(:digest_mismatch, ["scope"])
    end
  end

  def replay(_, _), do: error(:digest_mismatch, ["scope"])

  @spec current(state(), Scope.t(), integer(), Lifecycle.t()) :: :ok | {:error, Error.t()}
  def current(state, scope, clock, lifecycle) do
    policy = state.inputs.policy

    with :ok <- expect(state.evidence.scope == scope, :digest_mismatch, ["scope"]),
         :ok <-
           expect(timestamp?(clock) and clock >= state.inputs.clock, :lifecycle_state_invalid, [
             "clock"
           ]),
         :ok <- lifecycle_shape(lifecycle),
         :ok <-
           expect(
             lifecycle.observed_at >= state.inputs.lifecycle.observed_at,
             :lifecycle_state_invalid,
             ["lifecycle", "observed_at"]
           ),
         {:ok, _} <-
           lifecycle(
             state.blueprint,
             state.deployment,
             policy,
             state.evidence.signatures,
             lifecycle,
             clock
           ) do
      :ok
    end
  end

  defp policy_shape(policy) do
    with :ok <-
           expect(
             Projection.closed?(policy, Policy) and name?(policy.name) and
               policy.maximum_impact in [:ordinary, :money, :authority, :secret] and
               policy.protected_clamp in [:deny, :acknowledge],
             :invalid_type,
             ["policy"]
           ),
         :ok <- requirement_shape(policy.blueprint_signers, :blueprint),
         :ok <- requirement_shape(policy.deployment_signers, :deployment),
         :ok <- release_shape(policy.release),
         :ok <- Negotiation.strict_support_shape(policy.blueprint_support),
         :ok <- Negotiation.strict_support_shape(policy.deployment_support),
         :ok <- expect(skip_keys?(policy.skippable), :invalid_type, ["policy", "skippable"]),
         {:ok, bounds} <- BoundSet.to_map(policy.host_bounds) do
      expect(Enum.sort(Map.keys(bounds)) == Enum.sort(BoundSet.names()), :invalid_type, [
        "policy",
        "host_bounds"
      ])
    end
  end

  defp requirement_shape(%SignerRequirement{} = pins, side) when map_size(pins) == 5 do
    valid =
      Projection.closed?(pins, SignerRequirement) and name?(pins.signer_scope) and
        bounded_signer_lists?(pins) and
        Enum.all?(pins.required ++ pins.additional, &digest?/1) and
        unique?(pins.required ++ pins.additional) and unique?(pins.keys) and
        Enum.all?(pins.keys, &scoped_to?(&1, side, pins.signer_scope))

    with :ok <- expect(valid, :invalid_type, ["policy", Atom.to_string(side), "signers"]) do
      fingerprints = Enum.map(pins.keys, fn key -> elem(Signature.fingerprint(key), 1) end)

      expect(
        MapSet.new(fingerprints) == MapSet.new(pins.required ++ pins.additional),
        :signature_not_verified,
        ["policy", Atom.to_string(side), "signers"]
      )
    end
  end

  defp requirement_shape(_, side),
    do: error(:invalid_type, ["policy", Atom.to_string(side), "signers"])

  defp bounded_signer_lists?(pins) do
    pins.required != [] and Projection.list_within?(pins.required, 16) and
      Projection.list_within?(pins.additional, 64) and
      pins.keys != [] and Projection.list_within?(pins.keys, 64)
  end

  defp scoped_to?(
         %ScopedKey{purpose: side, signer_scope: scope, algorithm: :ed25519, key: <<_::256>>} =
           key,
         side,
         scope
       ),
       do: map_size(key) == 6 and name?(key.key_id)

  defp scoped_to?(_, _, _), do: false

  defp release_shape(%ReleaseRule{} = rule) when map_size(rule) == 6 do
    valid =
      Projection.closed?(rule, ReleaseRule) and name?(rule.publisher) and name?(rule.blueprint_id) and
        clock?(rule.release_number) and
        rule.release_number > 0 and
        ((rule.kind == :minimum and is_nil(rule.content_digest)) or
           (rule.kind == :exact and digest?(rule.content_digest)))

    expect(valid, :invalid_type, ["policy", "release"])
  end

  defp release_shape(_), do: error(:invalid_type, ["policy", "release"])

  defp signatures(bp, dep, policy) do
    with {:ok, bp_sigs} <- side(verify_pins(bp, policy.blueprint_signers), :blueprint),
         {:ok, dep_sigs} <- side(verify_pins(dep, policy.deployment_signers), :deployment) do
      {:ok, bp_sigs ++ dep_sigs}
    end
  end

  defp verify_pins(snapshot, pins) do
    target = %Target{purpose: snapshot.kind, signer_scope: pins.signer_scope}

    with {:ok, signatures} <- Signature.verify_snapshot(snapshot, target, pins.keys),
         found = MapSet.new(signatures, & &1.key_fingerprint),
         :ok <-
           expect(Enum.all?(pins.required, &MapSet.member?(found, &1)), :signature_not_verified, [
             "signatures"
           ]) do
      {:ok, signatures}
    end
  end

  defp lifecycle_shape(%Lifecycle{} = state) when map_size(state) == 5 do
    with :ok <- expect(Projection.closed?(state, Lifecycle), :invalid_type, ["lifecycle"]),
         :ok <-
           expect(
             timestamp?(state.observed_at) and timestamp?(state.valid_until) and
               state.observed_at <= state.valid_until,
             :lifecycle_state_invalid,
             ["lifecycle"]
           ),
         :ok <-
           expect(
             Projection.list_within?(state.artifacts, 128) and
               Enum.all?(state.artifacts, &artifact_state?/1),
             :invalid_type,
             ["lifecycle", "artifacts"]
           ),
         :ok <-
           expect(
             Projection.list_within?(state.keys, 128) and
               Enum.all?(state.keys, &key_state?/1),
             :invalid_type,
             ["lifecycle", "keys"]
           ),
         :ok <-
           expect(unique?(Enum.map(state.artifacts, &artifact_state_key/1)), :duplicate_member, [
             "lifecycle",
             "artifacts"
           ]) do
      expect(unique?(Enum.map(state.keys, &key_state_key/1)), :duplicate_member, [
        "lifecycle",
        "keys"
      ])
    end
  end

  defp lifecycle_shape(_), do: error(:invalid_type, ["lifecycle"])

  defp artifact_state?(%Lifecycle.Artifact{} = row),
    do:
      Projection.closed?(row, Lifecycle.Artifact) and row.side in @sides and
        name?(row.signer_scope) and
        digest?(row.digest) and row.state in [:active, :draft, :retired, :revoked]

  defp artifact_state?(_), do: false

  defp key_state?(%Lifecycle.Key{} = row),
    do:
      Projection.closed?(row, Lifecycle.Key) and row.purpose in @sides and name?(row.signer_scope) and
        digest?(row.fingerprint) and row.state in [:active, :retired, :revoked] and
        timestamp?(row.not_before) and timestamp?(row.not_after) and
        row.not_before <= row.not_after

  defp key_state?(_), do: false

  defp artifact_state_key(row), do: {row.side, row.signer_scope, row.digest}
  defp key_state_key(row), do: {row.purpose, row.signer_scope, row.fingerprint}

  defp lifecycle(bp, dep, policy, signatures, state, now) do
    rows = Map.new(state.artifacts, &{artifact_state_key(&1), &1})
    keys = Map.new(state.keys, &{key_state_key(&1), &1})

    with :ok <-
           expect(
             Binding.fresh?(state.observed_at, now, policy.time_limits.lifecycle) and
               now <= state.valid_until,
             :lifecycle_state_invalid,
             ["lifecycle"]
           ),
         {:ok, blueprint} <- active(rows, bp, policy.blueprint_signers.signer_scope),
         {:ok, deployment} <- active(rows, dep, policy.deployment_signers.signer_scope),
         :ok <- active_deployment(dep, now),
         {:ok, verified_keys} <-
           verify_lifetimes(signatures, keys, now, policy.time_limits.signature) do
      {:ok,
       %LifecycleFacts{
         clock: now,
         observed_at: state.observed_at,
         valid_until: state.valid_until,
         artifacts: [blueprint, deployment],
         keys: verified_keys
       }}
    end
  end

  defp active(rows, snapshot, scope) do
    case Map.get(rows, {snapshot.kind, scope, snapshot.content_digest}) do
      %Lifecycle.Artifact{state: :active} = row -> {:ok, row}
      _ -> error(:lifecycle_state_invalid, [Atom.to_string(snapshot.kind), "lifecycle"])
    end
  end

  defp active_deployment(dep, now) do
    subject = ["deployment", "lifecycle"]
    lifecycle = Projection.member(dep.value, "lifecycle")

    with {:string, "active"} <- Projection.member(lifecycle, "state"),
         {:string, time} <- Projection.member(lifecycle, "activated_at"),
         {:ok, at} <- Binding.wire_time(time, subject) do
      expect(at <= now, :lifecycle_state_invalid, subject)
    else
      _ -> error(:lifecycle_state_invalid, subject)
    end
  end

  defp verify_lifetimes(signatures, keys, now, age) do
    Enum.reduce_while(signatures, {:ok, []}, fn signature, {:ok, compared} ->
      attrs = signature.attributes
      key = Map.get(keys, {attrs.purpose, signature.signer_scope, signature.key_fingerprint})
      subject = [Atom.to_string(attrs.purpose), "signatures", "created_at"]

      with %Lifecycle.Key{state: :active} <- key,
           {:ok, created} <- Binding.wire_time(attrs.created_at, subject),
           true <-
             key.not_before <= created and now <= key.not_after and
               Binding.fresh?(created, now, age) do
        {:cont, {:ok, [key | compared]}}
      else
        _ -> {:halt, error(:signature_not_verified, subject)}
      end
    end)
    |> case do
      {:ok, compared} -> {:ok, compared |> Enum.reverse() |> Enum.uniq()}
      failure -> failure
    end
  end

  defp release(bp, rule, publisher) do
    {:string, blueprint_id} = Projection.member(bp.value, "blueprint_id")
    {:integer, release_number} = Projection.member(bp.value, "release_number")

    with :ok <- expect(rule.publisher == publisher, :invalid_constraint, ["release", "publisher"]),
         :ok <-
           expect(rule.blueprint_id == blueprint_id, :invalid_constraint, [
             "release",
             "blueprint_id"
           ]),
         :ok <- release_number(rule, release_number, bp.content_digest) do
      {:ok,
       %ReleaseRule{
         kind: :exact,
         publisher: publisher,
         blueprint_id: blueprint_id,
         release_number: release_number,
         content_digest: bp.content_digest
       }}
    end
  end

  defp release_number(%ReleaseRule{kind: :minimum} = rule, number, _),
    do: expect(number >= rule.release_number, :invalid_constraint, ["release", "release_number"])

  defp release_number(%ReleaseRule{kind: :exact} = rule, number, digest) do
    with :ok <-
           expect(number == rule.release_number, :invalid_constraint, [
             "release",
             "release_number"
           ]) do
      expect(Digest.equal?(rule.content_digest, digest), :digest_mismatch, [
        "release",
        "content_digest"
      ])
    end
  end

  defp bounds(bp, dep, policy) do
    with {:ok, blueprint} <- BoundsAlgebra.from_blueprint(%Blueprint{value: bp.value}),
         {:ok, deployment} <- BoundsAlgebra.from_deployment(%Deployment{value: dep.value}) do
      BoundsAlgebra.intersect(%Sources{
        blueprint: blueprint,
        deployment: deployment,
        host: policy.host_bounds,
        protected_clamp: policy.protected_clamp
      })
    end
  end

  defp maximum_impact(snapshot, threshold) do
    max = Binding.impact_rank(threshold)

    with {:ok, declarations} <- Binding.declarations(snapshot.value),
         nil <-
           Enum.find(Enum.sort(declarations), fn {_name, row} ->
             Binding.impact_rank(row.impact) > max
           end) do
      :ok
    else
      {:error, _} = failure -> failure
      {operation, _} -> error(:invalid_constraint, ["policy", "maximum_impact", operation])
    end
  end

  defp acknowledgments_shape(acks) when is_list(acks) and length(acks) <= 768 do
    expect(
      Enum.all?(acks, &acknowledgment?/1) and unique?(Enum.map(acks, & &1.check)),
      :invalid_type,
      ["acknowledgments"]
    )
  end

  defp acknowledgments_shape(_), do: error(:invalid_type, ["acknowledgments"])

  defp acknowledgment?(%Skip{check: check, reason: reason} = ack) when map_size(ack) == 3 do
    case check do
      {:received_bytes, _} ->
        reason == :encoded_draft and skip_key?(check)

      {:optional_extension, _, _} ->
        reason in [:payload_retained, :payload_quarantined] and skip_key?(check)

      _ ->
        reason == :missing_observation and skip_key?(check)
    end
  end

  defp acknowledgment?(_), do: false

  defp skip_keys?(keys),
    do: Projection.list_within?(keys, 768) and Enum.all?(keys, &skip_key?/1) and unique?(keys)

  defp skip_key?({:received_bytes, side}), do: side in @sides
  defp skip_key?({:installed_builds, :deployment}), do: true
  defp skip_key?({:optional_extension, side, ns}), do: side in @sides and exact_subject?(ns)

  defp skip_key?({kind, operation})
       when kind in [:descriptor_observation, :schema_observation, :observation_freshness],
       do: exact_subject?(operation)

  defp skip_key?(_), do: false

  defp exact_subject?(name), do: name?(name) and not String.contains?(name, "*")

  defp skips(bp, dep, postures, binding_skips, inputs) do
    byte_skips =
      for snapshot <- [bp, dep],
          snapshot.source == :encoded_draft,
          do: %Skip{check: {:received_bytes, snapshot.kind}, reason: :encoded_draft}

    extension_skips =
      for posture <- postures, fact <- posture.extensions, fact.disposition != :checked do
        reason =
          if fact.disposition == :retained, do: :payload_retained, else: :payload_quarantined

        %Skip{check: {:optional_extension, fact.side, fact.namespace}, reason: reason}
      end

    actual = byte_skips ++ extension_skips ++ binding_skips
    optional = MapSet.new(inputs.policy.skippable)

    case Enum.find(actual, &(not MapSet.member?(optional, &1.check))) do
      nil ->
        expect(MapSet.new(actual) == MapSet.new(inputs.acknowledgments), :invalid_constraint, [
          "acknowledgments"
        ])

      %Skip{check: {:installed_builds, _}} ->
        error(:compatibility_entry_missing, ["installed_builds"])

      %Skip{check: {kind, operation}}
      when kind in [:descriptor_observation, :observation_freshness, :schema_observation] ->
        error(:binding_incomplete, ["observations", operation, Atom.to_string(kind)])

      %Skip{check: {:optional_extension, side, ns}} ->
        error(:extension_schema_unavailable, [Atom.to_string(side), "extensions", "optional", ns])

      %Skip{check: {:received_bytes, side}} ->
        error(:invalid_constraint, [Atom.to_string(side), "received_bytes"])
    end
  end

  defp identity(bp, dep, inputs, binding_inputs) do
    policy = inputs.policy

    artifact_size = byte_size(bp.bytes) + byte_size(dep.bytes)

    with {:ok, procedure, procedure_size} <-
           procedure_identity(inputs.procedure, @maximum_import_bytes - artifact_size),
         {:ok, host_bounds} <- BoundSet.to_map(policy.host_bounds),
         {:ok, policy_bytes} <- Projection.bytes(normalized_policy(policy, host_bounds)),
         bp_identity = artifact_identity(bp),
         dep_identity = artifact_identity(dep),
         policy_digest = Digest.hash(:import_policy, policy_bytes),
         {:ok, inputs_bytes} <-
           Projection.bytes(%{
             blueprint: %{identity: bp_identity, bounds: bp.bounds},
             deployment: %{identity: dep_identity, bounds: dep.bounds},
             policy_digest: policy_digest,
             clock: inputs.clock,
             lifecycle: normalized_lifecycle(inputs.lifecycle),
             binding_observations: Enum.sort_by(binding_inputs.observations, & &1.operation),
             recovery: Enum.sort_by(binding_inputs.recovery, & &1.operation),
             installed_builds: normalize_builds(binding_inputs.installed_builds),
             procedure: procedure,
             acknowledgments: Enum.sort_by(inputs.acknowledgments, &Projection.sort_key(&1.check))
           }),
         size = artifact_size + byte_size(policy_bytes) + byte_size(inputs_bytes) + procedure_size,
         :ok <- expect(size <= @maximum_import_bytes, {:ceiling, :bytes}, ["inputs"]) do
      {:ok,
       %Scope{
         blueprint: bp_identity,
         deployment: dep_identity,
         policy_digest: policy_digest,
         input_digest: Digest.hash(:import_input, inputs_bytes)
       }}
    end
  end

  defp normalized_policy(policy, bounds) do
    policy
    |> Map.from_struct()
    |> Map.put(:host_bounds, bounds)
    |> Map.update!(:required_operations, &Enum.sort/1)
    |> Map.update!(:skippable, &Enum.sort_by(&1, fn key -> Projection.sort_key(key) end))
    |> Map.update!(:blueprint_signers, &normalized_signers/1)
    |> Map.update!(:deployment_signers, &normalized_signers/1)
    |> Map.update!(:blueprint_support, &normalized_support/1)
    |> Map.update!(:deployment_support, &normalized_support/1)
  end

  defp normalized_signers(signers) do
    %{
      signers
      | keys: Enum.sort_by(signers.keys, &{&1.key_id, &1.key}),
        required: Enum.sort_by(signers.required, &Digest.to_tagged/1),
        additional: Enum.sort_by(signers.additional, &Digest.to_tagged/1)
    }
  end

  defp normalized_support(posture) do
    fields = [:revisions, :core_fields, :required_core_fields, :required_extensions]

    posture =
      Enum.reduce(fields, posture, &Map.update!(&2, &1, fn entries -> Enum.sort(entries) end))

    %{
      posture
      | eligibility:
          Map.new(posture.eligibility, fn {field, rules} ->
            {field, Enum.sort_by(rules, & &1.kind)}
          end)
    }
  end

  defp normalized_lifecycle(snapshot) do
    %{
      snapshot
      | artifacts: Enum.sort_by(snapshot.artifacts, &Projection.sort_key(artifact_state_key(&1))),
        keys: Enum.sort_by(snapshot.keys, &Projection.sort_key(key_state_key(&1)))
    }
  end

  defp normalize_builds(nil), do: nil

  defp normalize_builds(observed),
    do: %{observed | builds: Enum.sort_by(observed.builds, &{&1.kind, &1.name})}

  defp procedure_identity(nil, _remaining), do: {:ok, nil, 0}

  defp procedure_identity(%Procedure.InventoryInputs{} = inputs, limit) do
    with {:ok, commitment} <- Procedure.inventory_commitment(inputs.inventory),
         :ok <- Procedure.check_inventory_inputs(inputs),
         size = Enum.reduce(inputs.children, 0, &(byte_size(&1) + &2)),
         :ok <- expect(size <= limit, {:ceiling, :bytes}, ["inputs"]),
         {:ok, documents, document_size} <-
           procedure_document_identities(inputs.documents, limit - size) do
      {:ok,
       %{
         inventory_commitment: commitment,
         attempt: inputs.attempt,
         execution_boundary: inputs.execution_boundary,
         phase: inputs.phase,
         accepted_profiles: Enum.sort(inputs.accepted_profiles),
         children:
           inputs.children
           |> Enum.map(&Digest.hash(:artifact_snapshot, &1))
           |> Enum.sort_by(&Digest.to_tagged/1),
         documents: documents
       }, size + document_size}
    end
  end

  defp procedure_identity(_, _), do: error(:invalid_type, ["procedure"])

  defp procedure_document_identities(documents, limit) do
    Enum.reduce_while(Enum.sort(documents), {:ok, %{}, 0}, fn {key, document}, {:ok, acc, size} ->
      with {:ok, bytes} <- Projection.bytes(document),
           proposed = size + byte_size(bytes),
           :ok <- expect(proposed <= limit, {:ceiling, :bytes}, ["inputs"]),
           {:ok, ^key} <- Procedure.document_commitment(document) do
        {:cont, {:ok, Map.put(acc, key, key), proposed}}
      else
        {:error, _} = failure -> {:halt, failure}
        _ -> {:halt, error(:digest_mismatch, ["procedure", "documents"])}
      end
    end)
  end

  defp artifact_identity(snapshot) do
    %ArtifactIdentity{
      content_digest: snapshot.content_digest,
      snapshot_digest: snapshot.snapshot_digest,
      source: snapshot.source
    }
  end

  defp binding_inputs(inputs) do
    %BindingInputs{
      clock: inputs.clock,
      required_operations: inputs.policy.required_operations,
      time_limits: inputs.policy.time_limits,
      recovery_profiles: inputs.policy.recovery_profiles,
      observations: inputs.binding_observations,
      installed_builds: inputs.installed_builds,
      recovery: inputs.recovery
    }
  end

  defp side({:error, %Error{} = error}, side),
    do: {:error, %{error | subject: [Atom.to_string(side) | error.subject]}}

  defp side(success, _), do: success
  defp unique?(entries), do: MapSet.size(MapSet.new(entries)) == length(entries)
end
