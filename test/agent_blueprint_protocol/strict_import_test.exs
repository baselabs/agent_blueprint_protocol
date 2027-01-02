# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.StrictImportTest do
  use ExUnit.Case, async: true

  alias AgentBlueprintProtocol.{
    Blueprint,
    Compatibility,
    Deployment,
    Digest,
    Error,
    Json,
    Reconcile,
    StrictImportFixture
  }

  alias AgentBlueprintProtocol.BoundsAlgebra.BoundSet

  alias AgentBlueprintProtocol.Reconcile.{
    Call,
    CallContext,
    CheckedImport,
    ModelCall,
    Projection,
    RunStep,
    RunUse,
    Skip,
    StrictInputs
  }

  test "shared checked decode and strict import vectors pin the first denial in both revisions" do
    expected = expected_vectors()
    vectors = Enum.filter(strict_vectors(), &is_nil(&1["entry"]))

    for revision <- [1, 2], vector <- vectors do
      {bp, dep, input} = StrictImportFixture.pair(revision)

      result =
        case vector["change"] do
          "blueprint_signature" ->
            {:ok, blueprint} = Blueprint.snapshot(bp)
            {:ok, deployment} = Deployment.snapshot(dep)
            signatures = Projection.plain(blueprint.value)["signatures"]
            document = Map.put(Projection.plain(deployment.value), "signatures", signatures)
            {:ok, bytes} = Projection.bytes(document)
            Deployment.decode_checked(bytes)

          "permissive_evidence" ->
            {:ok, checked} = Reconcile.strict_import(bp, dep, input)
            {:ok, scope} = Reconcile.scope(checked)
            {:ok, bytes} = Deployment.canonical_bytes(dep)
            {:ok, manifest} = Deployment.decode(bytes)

            {:ok, permissive} =
              Compatibility.verify(manifest, %Compatibility.Observed{
                identities: input.installed_builds.builds
              })

            Reconcile.evidence(permissive, scope)

          "checked_as_permissive" ->
            {:ok, checked} = Reconcile.strict_import(bp, dep, input)
            Blueprint.canonical_bytes(checked)

          "unsigned_pair" ->
            Reconcile.strict_import(unsigned(bp, Blueprint), unsigned(dep, Deployment), input)

          change ->
            Reconcile.strict_import(bp, dep, mutate(input, change))
        end

      if vector["change"] == "none" do
        assert {:ok, %CheckedImport{} = checked} = result
        assert {:ok, scope} = Reconcile.scope(checked)

        assert Projection.plain(Projection.tagged(scope)) ==
                 expected[Integer.to_string(revision)]["scope"]

        assert {:ok, evidence} = Reconcile.evidence(checked, scope)

        assert Enum.map(evidence.signatures, & &1.signer_scope) == [
                 "example.demo",
                 "example.deployment"
               ]

        assert Enum.all?(evidence.binding.operations, & &1.selected)
        assert evidence.binding.installed_builds == input.installed_builds.builds
      else
        assert {:error, error} = result, vector["name"]
        assert wire_code(error.code) == vector["code"], vector["name"]
        assert error.subject == vector["subject"], vector["name"]
      end
    end
  end

  test "build name prefix ordering pins the import identity in both revisions" do
    add_builds = fn deployment ->
      [_, package] = deployment["build_identities"]
      builds = Enum.map(["tool kit", "tool"], &Map.put(package, "name", &1))
      Map.update!(deployment, "build_identities", &(&1 ++ builds))
    end

    for revision <- [1, 2] do
      {bp, dep, input} = StrictImportFixture.pair(revision, deployment: add_builds)
      assert {:ok, checked} = Reconcile.strict_import(bp, dep, input)
      assert {:ok, scope} = Reconcile.scope(checked)

      assert Digest.to_tagged(scope.input_digest) ==
               expected_vectors()[Integer.to_string(revision)]["build_name_prefix_input_digest"]
    end
  end

  test "standalone compatibility returns checked identities and refuses outdated observations" do
    {_, deployment, input} = StrictImportFixture.pair(2)
    observation = input.installed_builds

    inputs = %Compatibility.Inputs{
      observation: observation,
      clock: input.clock,
      maximum_age: input.policy.time_limits.observation
    }

    assert {:ok, %Compatibility.Facts{} = facts} =
             Compatibility.verify_checked(deployment, inputs)

    assert facts.deployment_digest == observation.deployment_digest
    assert facts.identities == observation.builds

    stale = %{inputs | clock: observation.observed_at + inputs.maximum_age + 1}

    assert {:error,
            %Error{code: :binding_attestation_stale, subject: ["installed_builds", "observed_at"]}} =
             Compatibility.verify_checked(deployment, stale)
  end

  test "a changed or invalid recipe cannot impersonate a genuine independent scope" do
    {bp, dep, input} = StrictImportFixture.pair(2)
    assert {:ok, checked} = Reconcile.strict_import(bp, dep, input)
    assert {:ok, scope} = Reconcile.scope(checked)
    assert {:ok, expected} = Reconcile.evidence(checked, scope)
    restored = :erlang.binary_to_term(:erlang.term_to_binary(checked), [:safe])
    assert Reconcile.evidence(restored, scope) == {:ok, expected}

    alternate = put_in(input.policy.maximum_impact, :secret)
    forged = %CheckedImport{blueprint: bp, deployment: dep, inputs: alternate}
    assert {:ok, _} = Reconcile.scope(forged)
    assert {:error, %{code: :digest_mismatch}} = Reconcile.evidence(forged, scope)

    [removed | rest] = input.binding_observations

    permission =
      for check <- [:descriptor_observation, :schema_observation, :observation_freshness],
          do: {check, removed.operation}

    acks = Enum.map(permission, &%Skip{check: &1, reason: :missing_observation})

    alternate = %{
      input
      | binding_observations: rest,
        acknowledgments: acks,
        policy: %{input.policy | skippable: permission}
    }

    forged = %{forged | inputs: alternate}
    assert {:ok, _} = Reconcile.scope(forged)
    assert {:error, %{code: :digest_mismatch}} = Reconcile.evidence(forged, scope)
  end

  test "call checks use one bound operation, current state and the pre-send commitment" do
    for revision <- [1, 2] do
      {bp, dep, input} = StrictImportFixture.pair(revision)
      assert {:ok, checked} = Reconcile.strict_import(bp, dep, input)
      assert {:ok, scope} = Reconcile.scope(checked)
      assert {:ok, evidence} = Reconcile.evidence(checked, scope)
      [read, mutation] = evidence.binding.operations
      assert mutation.recovery.effect_owner_check == :matched
      assert mutation.recovery.build_check == :matched
      assert mutation.recovery.effect_owner_adapter == hd(input.recovery).effect_owner_adapter
      assert mutation.recovery.build == hd(input.recovery).build
      ctx = %CallContext{scope: scope, clock: input.clock, lifecycle: input.lifecycle}
      request = call(scope, read)
      assert {:ok, sent} = Reconcile.call_check(checked, ctx, request)

      expected = expected_vectors()[Integer.to_string(revision)]
      assert Digest.to_tagged(sent.commitment) == expected["commitment"]
      assert Digest.to_tagged(sent.argument_digest) == expected["argument_digest"]

      assert sent.limitations == expected["capability_call_limitations"]

      returned = %{
        request
        | phase: :returned,
          result_bytes: ~s({"ok":true}),
          expected_commitment: sent.commitment,
          result_classification: classification()
      }

      assert {:ok, %{result_digest: %Digest{}, argument_digest: argument_digest}} =
               Reconcile.call_check(checked, ctx, returned)

      assert argument_digest == sent.argument_digest

      data = String.duplicate("a", 79_989)
      large_bytes = ~s({"data":"#{data}"})
      assert byte_size(large_bytes) == 80_000

      assert {:ok, large} =
               Reconcile.call_check(checked, ctx, %{request | argument_bytes: large_bytes})

      assert Digest.to_tagged(large.argument_digest) ==
               expected["large_argument"]["argument_digest"]

      assert Digest.to_tagged(large.commitment) == expected["large_argument"]["commitment"]

      assert {:ok, large_returned} =
               Reconcile.call_check(checked, ctx, %{
                 returned
                 | argument_bytes: large_bytes,
                   expected_commitment: large.commitment
               })

      assert large_returned.argument_digest == large.argument_digest
      assert large_returned.commitment == large.commitment

      {:ok, preimage} = Projection.bytes(expected["commitment_preimage"])
      assert Digest.hash(:call_input, preimage) == sent.commitment

      assert {:ok, replayed_preimage} =
               Reconcile.call_check(checked, ctx, %{request | argument_bytes: preimage})

      assert Digest.to_tagged(replayed_preimage.argument_digest) ==
               expected["preimage_argument_digest"]

      refute replayed_preimage.argument_digest == sent.commitment

      for vector <- strict_vectors(),
          vector["entry"] == "call",
          Map.get(vector, "revision", revision) == revision do
        candidate =
          if vector["change"] == "call_effect_only",
            do: call(scope, mutation),
            else: mutate_call(request, returned, scope, vector["change"])

        assert {:error, error} = Reconcile.call_check(checked, ctx, candidate), vector["name"]
        assert wire_code(error.code) == vector["code"], vector["name"]
        assert error.subject == vector["subject"], vector["name"]
      end

      assert {:error, %{code: :digest_mismatch}} =
               Reconcile.call_check(checked, ctx, %{returned | argument_bytes: ~s({"other":true})})

      assert {:error, %{subject: ["arguments" | _]}} =
               Reconcile.call_check(checked, ctx, %{request | argument_bytes: "[]"})

      assert {:error, %{subject: ["result" | _]}} =
               Reconcile.call_check(checked, ctx, %{returned | result_bytes: "[]"})

      assert {:error, %{code: :lifecycle_state_invalid}} =
               Reconcile.call_check(checked, %{ctx | clock: input.clock - 1}, request)

      use = %RunUse{
        attempts: 2,
        concurrency: 1,
        children: 0,
        descendants: 0,
        depth: 0,
        elapsed_ms: 0
      }

      step = %RunStep{kind: :attempt, elapsed_ms: 1}

      assert {:ok, %{projected: %{attempts: 3, concurrency: 2}}} =
               Reconcile.check_run_limits(checked, ctx, use, step)

      model = %ModelCall{
        model_role: "reasoner",
        max_tokens: 50_000,
        max_cost: %{amount: 500, currency: "USD"}
      }

      for vector <- strict_vectors(),
          vector["entry"] == "model",
          vector["revision"] == revision do
        candidate =
          case vector["change"] do
            "unchanged" -> model
            "model_role" -> %{model | model_role: vector["value"]}
            "max_tokens" -> %{model | max_tokens: vector["value"]}
            "amount" -> put_in(model.max_cost.amount, vector["value"])
            "currency" -> put_in(model.max_cost.currency, vector["value"])
          end

        assert {:error, error} = Reconcile.check_model_call(checked, ctx, candidate),
               vector["name"]

        assert wire_code(error.code) == vector["code"], vector["name"]
        assert error.subject == vector["subject"], vector["name"]
      end

      if revision == 2 do
        assert {:ok, %{limitations: []}} =
                 Reconcile.call_check(checked, ctx, call(scope, mutation))

        assert {:ok, facts} = Reconcile.check_model_call(checked, ctx, model)
        assert {:ok, ^facts} = Reconcile.check_model_call(checked, ctx, model)

        minimum = %{model | max_tokens: 1, max_cost: %{model.max_cost | amount: 0}}
        assert {:ok, %{declared: ^minimum}} = Reconcile.check_model_call(checked, ctx, minimum)
      end
    end
  end

  test "all structural dimensions pass at their limits and refuse the next value" do
    {bp, dep, input} = StrictImportFixture.pair(2)
    assert {:ok, checked} = Reconcile.strict_import(bp, dep, input)
    assert {:ok, scope} = Reconcile.scope(checked)
    ctx = %CallContext{scope: scope, clock: input.clock, lifecycle: input.lifecycle}

    use =
      %RunUse{attempts: 2, concurrency: 1, children: 3, descendants: 63, depth: 7, elapsed_ms: 0}

    step = %RunStep{kind: :child_attempt, elapsed_ms: 60_000}
    assert {:ok, facts} = Reconcile.check_run_limits(checked, ctx, use, step)
    assert facts.projected == facts.limits

    for vector <- strict_vectors(), vector["entry"] == "run" do
      {observed, next_step} =
        case vector["change"] do
          "step_elapsed_ms" ->
            {use, %{step | elapsed_ms: vector["value"]}}

          field ->
            {struct!(use, [{String.to_existing_atom(field), vector["value"]}]), step}
        end

      assert {:error, error} = Reconcile.check_run_limits(checked, ctx, observed, next_step),
             vector["name"]

      assert wire_code(error.code) == vector["code"], vector["name"]
      assert error.subject == vector["subject"], vector["name"]
    end
  end

  test "call checks require fresh measurements even when the current snapshot is valid" do
    {bp, dep, input} = StrictImportFixture.pair(2)
    assert {:ok, checked} = Reconcile.strict_import(bp, dep, input)
    assert {:ok, scope} = Reconcile.scope(checked)
    assert {:ok, evidence} = Reconcile.evidence(checked, scope)
    [read | _] = evidence.binding.operations
    later = input.clock + 1_001
    lifecycle = %{input.lifecycle | observed_at: later, valid_until: later + 1_000}
    ctx = %CallContext{scope: scope, clock: later, lifecycle: lifecycle}

    assert {:error,
            %{code: :binding_attestation_stale, subject: ["observations", _, "observed_at"]}} =
             Reconcile.call_check(checked, ctx, call(scope, read))
  end

  test "an acknowledged byte omission remains distinct from received-byte verification" do
    {bp, dep, input} = StrictImportFixture.pair(2)
    assert {:ok, snapshot} = Blueprint.snapshot(bp)
    assert {:ok, draft} = Blueprint.draft(snapshot.value)
    assert {:ok, checked_draft} = Blueprint.check(draft)

    assert {:error, %{code: :invalid_constraint, subject: ["blueprint", "received_bytes"]}} =
             Reconcile.strict_import(checked_draft, dep, input)

    check = {:received_bytes, :blueprint}
    ack = %Skip{check: check, reason: :encoded_draft}
    approved = %{input | policy: %{input.policy | skippable: [check]}, acknowledgments: [ack]}
    assert {:ok, checked} = Reconcile.strict_import(checked_draft, dep, approved)
    assert {:ok, scope} = Reconcile.scope(checked)
    assert scope.blueprint.source == :encoded_draft
    assert {:ok, %{acknowledgments: [^ack]}} = Reconcile.evidence(checked, scope)
    assert {:error, %{code: :invalid_constraint}} = Reconcile.strict_import(bp, dep, approved)
  end

  test "host-supplied shapes and contradictions do not grant an omission" do
    {bp, dep, input} = StrictImportFixture.pair(2)
    policy = input.policy
    [read, mutation] = input.binding_observations
    [key | _] = input.lifecycle.keys
    [artifact | _] = input.lifecycle.artifacts

    for bad <- [
          nil,
          %{input | policy: %{policy | maximum_impact: :unknown}},
          %{input | policy: %{policy | protected_clamp: :unknown}},
          %{input | policy: %{policy | name: String.duplicate("x", 513)}},
          put_in(input.policy.blueprint_signers.required, []),
          put_in(input.policy.blueprint_support.revisions, [2, 2]),
          put_in(input.policy.skippable, [{:descriptor_observation, "*"}]),
          put_in(input.policy.release.content_digest, nil),
          put_in(input.policy.recovery_profiles, %{read.operation => "invalid"}),
          %{input | clock: -1},
          %{input | recovery: [nil]},
          %{input | binding_observations: [read, read, mutation]},
          %{input | binding_observations: [%{read | argument_schema: nil}, mutation]},
          %{
            input
            | installed_builds: %{
                input.installed_builds
                | builds: input.installed_builds.builds ++ input.installed_builds.builds
              }
          },
          put_in(input.lifecycle.keys, [key, key]),
          put_in(input.lifecycle.artifacts, [artifact, artifact]),
          put_in(input.lifecycle.valid_until, input.clock - 1),
          put_in(input.lifecycle.observed_at, input.clock + 1_001)
        ] do
      assert {:error, %Error{}} = Reconcile.strict_import(bp, dep, bad)
    end
  end

  test "a revision 2 effect keeps the Deployment's exact schema pin" do
    {bp, dep, input} = StrictImportFixture.pair(2)
    [read, mutation] = input.binding_observations
    other_schema = Projection.tagged(%{"type" => "array"})
    mismatch = %{input | binding_observations: [read, %{mutation | result_schema: other_schema}]}

    assert {:error,
            %{
              code: :digest_mismatch,
              subject: ["observations", "record_summary", "schema_digest"]
            }} =
             Reconcile.strict_import(bp, dep, mismatch)
  end

  test "maximum impact governs one operation independently of the inherited obligation" do
    {bp, dep, inputs} =
      StrictImportFixture.pair(2,
        blueprint: fn blueprint ->
          update_in(blueprint["capability_requirements"], fn [capability] ->
            [%{capability | "impact_class" => "money"}]
          end)
        end
      )

    subject = ["policy", "maximum_impact", "example.demo.read_shape"]

    assert {:error, %{code: :invalid_constraint, subject: ^subject}} =
             Reconcile.strict_import(bp, dep, inputs)

    inputs = put_in(inputs.policy.maximum_impact, :money)
    assert {:ok, checked} = Reconcile.strict_import(bp, dep, inputs)
    assert {:ok, scope} = Reconcile.scope(checked)
    assert {:ok, evidence} = Reconcile.evidence(checked, scope)
    [read | _] = evidence.binding.operations
    context = %CallContext{scope: scope, clock: inputs.clock, lifecycle: inputs.lifecycle}
    request = call(scope, read)

    assert {:error, %{code: :invalid_constraint, subject: ["call", "impact"]}} =
             Reconcile.call_check(checked, context, %{request | impact: :money})

    request = %{request | impact: :money, maximum_impact: :money}
    assert {:ok, facts} = Reconcile.call_check(checked, context, request)
    assert facts.maximum_impact == :money

    assert {:ok, %{effect_impact_ceiling: :money}} =
             BoundSet.to_map(facts.bounds)

    confidential = %{ordinal: :confidential, markers: MapSet.new([:phi])}

    assert {:error, %{code: :invalid_constraint, subject: ["arguments", "classification"]}} =
             Reconcile.call_check(checked, context, %{request | classification: confidential})
  end

  defp wire_code({:ceiling, limit}), do: "ceiling:" <> Atom.to_string(limit)
  defp wire_code(code), do: Atom.to_string(code)

  defp unsigned(checked, artifact) do
    {:ok, snapshot} = artifact.snapshot(checked)
    value = snapshot.value |> Projection.plain() |> Map.delete("signatures")
    {:ok, bytes} = Projection.bytes(value)
    {:ok, unsigned} = artifact.decode_checked(bytes)
    unsigned
  end

  defp strict_vectors do
    {:ok, document} = "test/support/strict_import_cases.json" |> File.read!() |> Json.decode()
    Projection.plain(document)
  end

  defp mutate_call(request, _, _, "call_operation"), do: %{request | operation: "example.missing"}

  defp mutate_call(request, _, _, "call_kind"), do: %{request | kind: "mutation"}

  defp mutate_call(request, _, scope, "call_blueprint_digest"),
    do: %{request | blueprint_digest: scope.deployment.content_digest}

  defp mutate_call(request, _, scope, "call_deployment_digest"),
    do: %{request | deployment_digest: scope.blueprint.content_digest}

  defp mutate_call(request, _, scope, "call_schema_digest"),
    do: %{request | schema_digest: scope.input_digest}

  defp mutate_call(request, _, scope, "call_descriptor_digest"),
    do: %{request | descriptor_digest: scope.input_digest}

  defp mutate_call(request, _, _, "call_adapter"), do: %{request | adapter: "example.other"}

  defp mutate_call(request, _, _, "call_read_recovery"),
    do: %{request | effect_owner_adapter: "example.other"}

  defp mutate_call(request, _, scope, "call_attempt"),
    do: %{request | attempt: scope.input_digest}

  defp mutate_call(_, returned, _, "call_returned_id"), do: %{returned | id: "example.other"}

  defp mutate_call(_, returned, scope, "call_returned_commitment"),
    do: %{returned | expected_commitment: scope.input_digest}

  defp mutate_call(request, _, _, "call_oversize_unknown"),
    do: %{request | operation: "example.missing", argument_bytes: oversized_call_bytes()}

  defp mutate_call(request, _, _, "call_oversize_argument"),
    do: %{request | argument_bytes: oversized_call_bytes()}

  defp mutate_call(_, returned, scope, "call_oversize_wrong_commitment"),
    do: %{
      returned
      | result_bytes: oversized_call_bytes(),
        expected_commitment: scope.input_digest
    }

  defp mutate_call(_, returned, _, "call_oversize_result"),
    do: %{returned | result_bytes: oversized_call_bytes()}

  defp oversized_call_bytes, do: :binary.copy(" ", 5_000_001)

  defp expected_vectors do
    {:ok, value} = "test/support/strict_import_expected.json" |> File.read!() |> Json.decode()
    Projection.plain(value)
  end

  defp mutate(input, "none"), do: input

  defp mutate(input, "release_floor"),
    do:
      put_in(input.policy.release, %{
        input.policy.release
        | kind: :minimum,
          release_number: 2,
          content_digest: nil
      })

  defp mutate(input, "release_digest"),
    do: put_in(input.policy.release.content_digest, input.installed_builds.deployment_digest)

  defp mutate(%StrictInputs{binding_observations: [_ | rest]} = input, "omit_observation"),
    do: %{input | binding_observations: rest}

  defp mutate(input, "observation_adapter"),
    do: change_observation(input, &%{&1 | adapter: "example.other"})

  defp mutate(input, "observation_future"),
    do: change_observation(input, &%{&1 | observed_at: input.clock + 1})

  defp mutate(input, "observation_digest"),
    do: change_observation(input, &%{&1 | deployment_digest: input.policy.release.content_digest})

  defp mutate(input, "required_binding"),
    do: put_in(input.policy.required_operations, ["example.missing"])

  defp mutate(input, "recovery"), do: %{input | recovery: []}

  defp mutate(input, "recovery_wrong_build") do
    [row] = input.recovery
    [_, other] = input.installed_builds.builds
    %{input | recovery: [%{row | build: other}]}
  end

  defp mutate(input, "recovery_unpinned_build") do
    [row] = input.recovery
    %{input | recovery: [%{row | build: %{row.build | version: "1.0.1"}}]}
  end

  defp mutate(input, "recovery_wrong_adapter") do
    [row] = input.recovery
    %{input | recovery: [%{row | effect_owner_adapter: "example.other"}]}
  end

  defp mutate(input, "artifact_state") do
    [bp, dep] = input.lifecycle.artifacts
    put_in(input.lifecycle.artifacts, [bp, %{dep | state: :retired}])
  end

  defp mutate(input, "key_state") do
    [bp, dep] = input.lifecycle.keys
    put_in(input.lifecycle.keys, [bp, %{dep | state: :revoked}])
  end

  defp mutate(input, "core_support"), do: put_in(input.policy.blueprint_support.core_fields, [])
  defp mutate(input, "eligibility"), do: put_in(input.policy.deployment_support.eligibility, %{})

  defp mutate(input, "build_observation_digest"),
    do: put_in(input.installed_builds.deployment_digest, input.policy.release.content_digest)

  defp mutate(input, "descriptor_first") do
    input =
      change_observation(input, &%{&1 | descriptor_digest: input.policy.release.content_digest})

    %{input | installed_builds: nil}
  end

  defp mutate(input, "unused_ack") do
    key = {:installed_builds, :deployment}

    %{
      input
      | policy: %{input.policy | skippable: [key]},
        acknowledgments: [%Skip{check: key, reason: :missing_observation}]
    }
  end

  defp mutate(input, "release_publisher"),
    do: put_in(input.policy.release.publisher, "example.other")

  defp mutate(input, "release_blueprint"),
    do: put_in(input.policy.release.blueprint_id, "example.other/unrelated")

  defp mutate(input, "release_exact_number"), do: put_in(input.policy.release.release_number, 2)

  defp mutate(input, "no_required_signer"),
    do: put_in(input.policy.blueprint_signers.required, [])

  defp mutate(input, "wrong_key_scope") do
    [key] = input.policy.deployment_signers.keys
    put_in(input.policy.deployment_signers.keys, [%{key | signer_scope: "example.other"}])
  end

  defp mutate(input, "wrong_key_fingerprint"),
    do: put_in(input.policy.deployment_signers.required, input.policy.blueprint_signers.required)

  defp mutate(input, "duplicate_artifact_state") do
    [artifact | _] = input.lifecycle.artifacts
    update_in(input.lifecycle.artifacts, &[artifact | &1])
  end

  defp mutate(input, "missing_artifact_state") do
    [_ | artifacts] = input.lifecycle.artifacts
    put_in(input.lifecycle.artifacts, artifacts)
  end

  defp mutate(input, "stale_signature"),
    do: put_in(input.policy.time_limits.signature, 0)

  defp mutate(input, "stale_lifecycle_snapshot"),
    do: put_in(input.lifecycle.observed_at, input.clock - input.policy.time_limits.lifecycle - 1)

  defp mutate(input, "duplicate_key_state") do
    [key | _] = input.lifecycle.keys
    update_in(input.lifecycle.keys, &[key | &1])
  end

  defp mutate(input, "missing_key_state") do
    [blueprint, _] = input.lifecycle.keys
    put_in(input.lifecycle.keys, [blueprint])
  end

  defp mutate(input, "expired_key_state") do
    [blueprint, deployment] = input.lifecycle.keys
    put_in(input.lifecycle.keys, [blueprint, %{deployment | not_after: input.clock - 1}])
  end

  defp mutate(input, "observation_stale"),
    do: change_observation(input, &%{&1 | observed_at: stale_observation_time(input)})

  defp mutate(input, "duplicate_observation") do
    [row | _] = input.binding_observations
    update_in(input.binding_observations, &[row | &1])
  end

  defp mutate(input, "missing_installed_builds"), do: %{input | installed_builds: nil}

  defp mutate(input, "stale_installed_builds"),
    do: put_in(input.installed_builds.observed_at, stale_observation_time(input))

  defp mutate(input, "duplicate_installed_build") do
    [build | _] = input.installed_builds.builds
    update_in(input.installed_builds.builds, &[build | &1])
  end

  defp mutate(input, "indeterminate_recovery") do
    [row] = input.recovery
    %{input | recovery: [%{row | status_lookup: :indeterminate}]}
  end

  defp mutate(input, "stale_recovery") do
    [row] = input.recovery
    %{input | recovery: [%{row | observed_at: stale_observation_time(input)}]}
  end

  defp mutate(input, "extra_installed_build") do
    [build | _] = input.installed_builds.builds
    update_in(input.installed_builds.builds, &[%{build | name: "example.extra"} | &1])
  end

  defp mutate(input, "missing_installed_build") do
    [_ | builds] = input.installed_builds.builds
    put_in(input.installed_builds.builds, builds)
  end

  defp mutate(input, "wrong_installed_build_digest") do
    [build | builds] = input.installed_builds.builds
    digest = Digest.to_tagged(input.policy.release.content_digest)
    put_in(input.installed_builds.builds, [%{build | digest: digest} | builds])
  end

  defp mutate(input, "missing_descriptor"),
    do: change_observation(input, &%{&1 | descriptor_digest: nil})

  defp mutate(input, "missing_schema"),
    do: change_observation(input, &%{&1 | argument_schema: nil, result_schema: nil})

  defp mutate(input, "observed_schema_mismatch") do
    other = Projection.tagged(%{"type" => "array"})
    change_observation(input, &%{&1 | result_schema: other})
  end

  defp mutate(input, "missing_ack") do
    input = mutate(input, "unused_ack")
    %{input | installed_builds: nil, acknowledgments: []}
  end

  defp mutate(input, "wrong_ack_subject") do
    input = mutate(input, "missing_ack")
    check = {:descriptor_observation, "example.demo.read_shape"}
    %{input | acknowledgments: [%Skip{check: check, reason: :missing_observation}]}
  end

  defp mutate(input, "duplicate_ack") do
    input = mutate(input, "unused_ack")
    [ack] = input.acknowledgments
    %{input | acknowledgments: [ack, ack]}
  end

  defp mutate(input, "wildcard_skip"),
    do: put_in(input.policy.skippable, [{:descriptor_observation, "example.*"}])

  defp mutate(input, "lifecycle_before_release"),
    do: input |> mutate("release_digest") |> mutate("artifact_state")

  defp mutate(input, "release_before_core"),
    do: input |> mutate("core_support") |> mutate("release_digest")

  defp mutate(input, "duplicate_signer_key") do
    [key] = input.policy.blueprint_signers.keys
    put_in(input.policy.blueprint_signers.keys, [key, key])
  end

  defp mutate(input, "malformed_signer_key") do
    [key] = input.policy.blueprint_signers.keys
    put_in(input.policy.blueprint_signers.keys, [%{key | key: <<0>>}])
  end

  defp mutate(input, "policy_before_signer_key") do
    input = mutate(input, "duplicate_signer_key")
    put_in(input.policy.name, "")
  end

  defp mutate(input, "large_inputs_valid_shape") do
    [row | _] = input.binding_observations
    schema = Projection.tagged(%{"const" => String.duplicate("a", 95_000)})

    readings =
      for index <- 1..54 do
        %{row | operation: "example.operation#{index}", argument_schema: schema}
      end

    %{input | binding_observations: readings}
  end

  defp mutate(input, "large_inputs_bad_ack") do
    input = mutate(input, "large_inputs_valid_shape")
    ack = %Skip{check: {:installed_builds, :deployment}, reason: :encoded_draft}
    %{input | acknowledgments: [ack]}
  end

  defp stale_observation_time(input), do: input.clock - input.policy.time_limits.observation - 1

  defp change_observation(input, fun) do
    [read | rest] = input.binding_observations
    %{input | binding_observations: [fun.(read) | rest]}
  end

  defp classification, do: %{ordinal: :internal, markers: MapSet.new()}

  defp call(scope, operation) do
    recovery = operation.recovery

    %Call{
      phase: :before_send,
      id: "example.call",
      blueprint_digest: scope.blueprint.content_digest,
      deployment_digest: scope.deployment.content_digest,
      operation: operation.operation,
      kind: operation.kind,
      adapter: operation.adapter,
      descriptor_digest: operation.descriptor_digest,
      schema_digest: operation.schema_digest,
      impact: :ordinary,
      maximum_impact: :ordinary,
      classification: classification(),
      classification_ceiling: classification(),
      disclosure_ceiling: :summary,
      argument_bytes: "{}",
      effect_owner_adapter: recovery && recovery.effect_owner_adapter,
      recovery_interface_digest: recovery && recovery.interface_digest
    }
  end
end
