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
    ExtensionRegistry,
    Json,
    Negotiation,
    Procedure,
    Reconcile,
    Signature,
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

  @standalone_entries ~w(artifact binding call_context call_outcome compatibility inventory lifecycle negotiation omission parity procedure replay report schema signature)
  @vectors_path "test/support/strict_import_cases.json"
  @external_resource @vectors_path
  {:ok, vectors} = @vectors_path |> File.read!() |> Json.decode()

  for vector <- Projection.plain(vectors),
      vector["entry"] in @standalone_entries,
      vector["only"] != "typescript" do
    test vector["name"] do
      vector = unquote(Macro.escape(vector))
      check_vector(standalone(vector), vector)
    end
  end

  defp check_vector(result, %{"code" => expected_code, "subject" => expected_subject}) do
    actual =
      case result do
        {:error, error} -> {wire_code(error.code), error.subject}
        {:ok, _} -> :accepted
      end

    subject =
      Enum.map(expected_subject, fn
        "@procedure" -> Procedure.namespace()
        part -> part
      end)

    assert actual == {expected_code, subject}
  end

  defp check_vector(result, _vector), do: assert(match?({:ok, _}, result))

  defp standalone(%{"entry" => "report", "change" => change}) do
    alias AgentBlueprintProtocol.Conformance.{Corpus, Report}

    path = "cases/example.json"
    corpus = struct(Corpus, cases: [{path, [%{"id" => "example"}]}])
    rows = if change == "report_groups", do: [nil], else: [{path, [nil]}]
    Report.build(corpus, rows)
  end

  defp standalone(%{"entry" => "schema", "value" => fragment}) do
    schema =
      Projection.tagged(%{
        "$defs" => %{"target" => %{"type" => "string"}},
        "$ref" => fragment
      })

    with :ok <-
           AgentBlueprintProtocol.Schema.validate_instance(
             schema,
             {:string, "matched"},
             AgentBlueprintProtocol.Schema.dialect()
           ),
         do: {:ok, :matched}
  end

  defp standalone(%{"entry" => "parity", "replace" => [before, after_text]}) do
    {bp, _, _} = StrictImportFixture.pair(2)
    {:ok, snapshot} = Blueprint.snapshot(bp)
    assert String.contains?(snapshot.bytes, before)
    Blueprint.decode_checked(String.replace(snapshot.bytes, before, after_text, global: false))
  end

  defp standalone(%{"entry" => "artifact", "change" => "stale_draft_digest"} = vector) do
    {bp, _, _} = StrictImportFixture.pair(2)
    {:ok, snapshot} = Blueprint.snapshot(bp)

    with {:ok, draft} <-
           Blueprint.draft(
             snapshot.value
             |> Projection.plain()
             |> patch(vector)
             |> Projection.tagged()
           ) do
      Blueprint.check(draft)
    end
  end

  defp standalone(%{"entry" => "artifact", "side" => side, "bounds" => bounds}) do
    {bp, dep, _inputs} = StrictImportFixture.pair(2)
    {module, artifact} = if side == "blueprint", do: {Blueprint, bp}, else: {Deployment, dep}
    {:ok, snapshot} = module.snapshot(artifact)
    {:ok, bytes} = Projection.bytes(snapshot.value)
    limits = if bounds, do: %{bytes: bounds["bytes"]}
    module.decode_checked(bytes, limits)
  end

  defp standalone(%{"entry" => "signature", "change" => "unsigned_deployment"}) do
    {bp, dep, inputs} = StrictImportFixture.pair(2)
    Reconcile.strict_import(bp, unsigned(dep, Deployment), inputs)
  end

  defp standalone(%{"entry" => "signature", "change" => change}) do
    {bp, _, input} = StrictImportFixture.pair(2)
    pins = input.policy.blueprint_signers
    [key] = pins.keys
    target = %Signature.Target{signer_scope: pins.signer_scope, purpose: :blueprint}

    case change do
      "duplicate_key" ->
        Signature.verify(bp, target, [key, key])

      "malformed_key" ->
        Signature.verify(bp, target, [%{key | key: <<0>>}])

      "mismatched_verification_key" ->
        [other] = input.policy.deployment_signers.keys
        Signature.verify(bp, target, [%{key | key: other.key}])

      "wrong_purpose" ->
        Signature.verify(bp, %{target | purpose: :deployment}, [key])

      "wrong_producer_scope" ->
        Signature.verify(bp, %{target | signer_scope: "example.other"}, [key])

      "invalid_scoped_key_fingerprint" ->
        Signature.fingerprint(%{key | signer_scope: ""})

      "public_key_fingerprint" ->
        public = struct!(Signature.PublicKey, Map.take(key, [:algorithm, :key_id, :key]))
        assert {:ok, fingerprint} = Signature.fingerprint(public)
        assert [fingerprint] == pins.required
        {:ok, fingerprint}

      "scoped_key_fingerprint" ->
        assert {:ok, fingerprint} = Signature.fingerprint(key)
        assert [fingerprint] == pins.required
        {:ok, fingerprint}
    end
  end

  defp standalone(%{"entry" => "negotiation", "change" => "procedure_" <> change} = vector) do
    {bp, dep, input} = StrictImportFixture.procedure_pair()
    namespace = Procedure.namespace()
    support = input.policy.deployment_support
    rule = support.extensions[namespace]

    case change do
      "missing_schema" ->
        support = put_in(support.extensions[namespace].schema, nil)
        Negotiation.negotiate_checked(dep, support, input.procedure)

      "mismatched_schema" ->
        support =
          put_in(
            support.extensions[namespace].registration.schema_digest,
            Digest.to_tagged(input.policy.release.content_digest)
          )

        Negotiation.negotiate_checked(dep, support, input.procedure)

      "predicate_false" ->
        predicate = procedure_predicate("example.profiles/other")
        input = put_in(input.policy.deployment_support.extensions[namespace].predicate, predicate)
        Reconcile.strict_import(bp, dep, input)

      _ ->
        predicate = if change == "predicate_true", do: procedure_predicate("example.profiles/one")
        rule = %{rule | predicate: predicate}
        support = put_in(support.extensions[namespace], rule)

        assert {:ok, %{extensions: [extension], procedure: %Procedure.InventoryFacts{}} = outcome} =
                 Negotiation.negotiate_checked(dep, support, input.procedure)

        assert extension.disposition == :checked

        assert {:string, vector["semantic_rule"]} == Projection.tagged(extension.semantic_rule)
        {:ok, outcome}
    end
  end

  defp standalone(%{
         "entry" => "negotiation",
         "change" => "unknown_critical_extension",
         "namespace" => namespace
       }) do
    {bp, _, inputs} =
      StrictImportFixture.pair(2,
        blueprint: &put_in(&1["extensions"]["critical"][namespace], %{})
      )

    Negotiation.negotiate_checked(bp, inputs.policy.blueprint_support, nil)
  end

  defp standalone(%{"entry" => "negotiation", "namespace" => namespace} = vector) do
    {bp, dep, input} =
      StrictImportFixture.pair(2,
        blueprint: &put_in(&1["extensions"]["optional"][namespace], %{"enabled" => true})
      )

    support = input.policy.blueprint_support
    schema = Projection.tagged(%{"type" => "object"})
    {:ok, digest} = Projection.digest(:extension_schema, schema)

    registration = %ExtensionRegistry{
      namespace: namespace,
      owner: "example.demo",
      criticality: if(vector["critical"], do: :critical, else: :optional),
      state: if(vector["retired"], do: :retired, else: :active),
      schema_digest: Digest.to_tagged(digest),
      promoted_at_revision: vector["promotion"]
    }

    rule = %Negotiation.ExtensionRule{
      registration: registration,
      schema: if(vector["schema"], do: schema),
      predicate: if(vector["predicate"], do: Projection.tagged(vector["predicate"]))
    }

    support =
      if vector["registered"], do: put_in(support.extensions[namespace], rule), else: support

    support =
      if vector["required"], do: %{support | required_extensions: [namespace]}, else: support

    result =
      if vector["change"] == "unacknowledged_extension" do
        Reconcile.strict_import(bp, dep, input)
      else
        Negotiation.negotiate_checked(bp, support, nil)
      end

    check_optional_extension(result, vector, rule)
  end

  defp standalone(%{"entry" => "negotiation", "change" => change} = vector) do
    {bp, dep, input} = StrictImportFixture.pair(2)

    {artifact, support} =
      if vector["side"] == "deployment",
        do: {dep, input.policy.deployment_support},
        else: {bp, input.policy.blueprint_support}

    support =
      case change do
        "unsupported_revision" ->
          %{support | revisions: [1]}

        "required_evidence_field" ->
          %{support | required_core_fields: ["signatures"]}

        "required_extension_absent" ->
          %{support | required_extensions: [Procedure.namespace()]}

        "extensions_array" ->
          %{support | extensions: []}

        "eligibility_array" ->
          %{support | eligibility: []}

        _ ->
          negotiation_support(support, vector)
      end

    Negotiation.negotiate_checked(artifact, support, nil)
  end

  defp standalone(%{"entry" => "inventory"}) do
    {_, _, input} = StrictImportFixture.procedure_pair()
    Procedure.inventory_commitment(Map.put(input.procedure.inventory, :extra, true))
  end

  defp standalone(%{"entry" => "procedure", "change" => "scalar_document", "value" => value}) do
    {_, dep, input} = StrictImportFixture.procedure_pair()

    procedure = %{
      input.procedure
      | documents: %{input.procedure.attempt => Projection.tagged(value)}
    }

    Procedure.verify_checked(dep, procedure)
  end

  defp standalone(%{"entry" => "procedure"} = vector) do
    {bp, dep, input} = StrictImportFixture.procedure_pair()
    inputs = procedure_vector_inputs(input.procedure, vector)

    if vector["standalone"],
      do: Procedure.verify_checked(dep, inputs),
      else: Reconcile.strict_import(bp, dep, %{input | procedure: inputs})
  end

  defp standalone(%{"entry" => "binding", "change" => change} = vector) do
    {bp, dep, input} =
      StrictImportFixture.pair(2,
        blueprint: &patch(&1, vector["blueprintPatch"]),
        deployment: &patch(&1, vector["deploymentPatch"])
      )

    [read, mutation] = input.binding_observations
    options = binding_inputs(input)

    {bp, options} =
      case change do
        "duplicate_observation_malformed_recovery" ->
          {bp,
           %{
             options
             | observations: [read, read],
               recovery: [%{hd(input.recovery) | adapter: ""}]
           }}

        "recovery_profiles_array" ->
          {bp, %{options | recovery_profiles: []}}

        "duplicate_recovery" ->
          {bp, %{options | recovery: options.recovery ++ options.recovery}}

        "unknown_observation" ->
          {bp, %{options | observations: [%{read | operation: "example.missing"}, mutation]}}

        "effect_schema_mismatch" ->
          {bp,
           %{
             options
             | observations: [
                 read,
                 %{mutation | result_schema: Projection.tagged(%{"type" => "array"})}
               ]
           }}

        "mixed_revisions" ->
          {other, _, _} = StrictImportFixture.pair(1)
          {other, options}

        _ ->
          {bp, binding_input_shape(options, change)}
      end

    Deployment.verify_checked_binding(dep, bp, options)
  end

  defp standalone(%{"entry" => "compatibility", "change" => "missing_compatibility_observation"}) do
    {_, dep, input} = StrictImportFixture.pair(2)

    AgentBlueprintProtocol.verify_checked_compatibility(dep, %Compatibility.Inputs{
      observation: nil,
      clock: input.clock,
      maximum_age: input.policy.time_limits.observation
    })
  end

  defp standalone(%{"entry" => "compatibility"}) do
    {_, dep, input} = StrictImportFixture.pair(2)

    Compatibility.verify_checked(dep, %Compatibility.Inputs{
      observation: input.installed_builds,
      clock: input.clock + input.policy.time_limits.observation + 1,
      maximum_age: input.policy.time_limits.observation
    })
  end

  defp standalone(%{"entry" => "lifecycle", "change" => change} = vector) do
    {bp, dep, input} =
      StrictImportFixture.pair(2,
        created: vector["created"],
        deployment: &patch(&1, vector["patch"])
      )

    input =
      case change do
        "future_lifecycle_observation" ->
          put_in(input.lifecycle.observed_at, input.clock + vector["value"])

        "expired_snapshot" ->
          %{
            input
            | lifecycle: %{
                input.lifecycle
                | observed_at: input.clock - 2,
                  valid_until: input.clock + vector["value"]
              }
          }

        "key_not_valid_at_creation" ->
          [key, other] = input.lifecycle.keys
          put_in(input.lifecycle.keys, [%{key | not_before: input.clock}, other])

        _ ->
          import_input_shape(input, change)
      end

    AgentBlueprintProtocol.strict_import(bp, dep, input)
  end

  defp standalone(%{"entry" => "omission", "change" => change})
       when change in ["unacknowledged_draft", "allowed_unacknowledged_draft"] do
    {bp, dep, input} = StrictImportFixture.pair(2)

    input =
      if change == "allowed_unacknowledged_draft",
        do: put_in(input.policy.skippable, [{:received_bytes, :blueprint}]),
        else: input

    Reconcile.strict_import(encoded_blueprint(bp), dep, input)
  end

  defp standalone(%{"entry" => "omission"} = vector) do
    namespace = vector["namespace"]

    {bp, dep, input} =
      StrictImportFixture.pair(2,
        blueprint: &put_in(&1["extensions"]["optional"][namespace], %{})
      )

    check = {:optional_extension, :blueprint, namespace}

    input = %{
      input
      | policy: %{input.policy | skippable: [check]},
        acknowledgments: [%Skip{check: check, reason: String.to_existing_atom(vector["reason"])}]
    }

    input =
      if vector["state"] == "reserved" do
        registration = %ExtensionRegistry{
          namespace: namespace,
          owner: "example.demo",
          criticality: :optional,
          state: :reserved
        }

        rule = %Negotiation.ExtensionRule{registration: registration, schema: nil, predicate: nil}
        put_in(input.policy.blueprint_support.extensions[namespace], rule)
      else
        input
      end

    case Reconcile.strict_import(bp, dep, input) do
      {:ok, checked} ->
        assert {:ok, scope} = Reconcile.scope(checked)
        assert {:ok, evidence} = Reconcile.evidence(checked, scope)
        [blueprint, _] = evidence.negotiation
        assert [fact] = blueprint.extensions

        assert {fact.disposition, vector["reason"]} in [
                 {:retained, "payload_retained"},
                 {:quarantined, "payload_quarantined"}
               ]

        {:ok, evidence}

      failure ->
        failure
    end
  end

  defp standalone(%{"entry" => "replay", "change" => change}) do
    {bp, dep, input} = StrictImportFixture.pair(2)
    assert {:ok, original} = Reconcile.strict_import(bp, dep, input)
    assert {:ok, scope} = Reconcile.scope(original)

    case change do
      "changed_byte_source" ->
        Reconcile.evidence(original, put_in(scope.blueprint.source, :encoded_draft))

      _ ->
        changed =
          case change do
            "changed_policy" ->
              put_in(input.policy.maximum_impact, :money)

            "changed_observations" ->
              change_observation(input, &%{&1 | observed_at: &1.observed_at - 1})
          end

        assert {:ok, alternate} = Reconcile.strict_import(bp, dep, changed)
        Reconcile.evidence(alternate, scope)
    end
  end

  defp standalone(%{"entry" => "call_context", "change" => change}) do
    {bp, dep, input} =
      if change == "procedure_call",
        do: StrictImportFixture.procedure_pair(),
        else: StrictImportFixture.pair(2)

    input = call_vector_inputs(input, change)
    result = Reconcile.strict_import(bp, dep, input)

    if change == "invalid_result_schema" do
      result
    else
      assert {:ok, checked} = result
      assert {:ok, scope} = Reconcile.scope(checked)
      assert {:ok, evidence} = Reconcile.evidence(checked, scope)
      context = %CallContext{scope: scope, clock: input.clock, lifecycle: input.lifecycle}
      {context, operation} = call_vector_context(context, evidence.binding.operations, change)
      request = call(scope, operation)

      case change do
        "stale_run_operation" ->
          Reconcile.check_run_limits(
            checked,
            context,
            %RunUse{
              attempts: 0,
              concurrency: 0,
              children: 0,
              descendants: 0,
              depth: 0,
              elapsed_ms: 0
            },
            %RunStep{kind: :attempt, elapsed_ms: 1}
          )

        "malformed_model_cost" ->
          Reconcile.check_model_call(checked, context, %ModelCall{
            model_role: "reasoner",
            max_tokens: 1,
            max_cost: nil
          })

        "procedure_call" ->
          check_procedure_call(checked, context, request, input.procedure)

        "omitted_builds_call" ->
          assert evidence.binding.installed_builds == nil

          assert {:ok,
                  %{phase: :before_send, operation: "example.demo.read_shape", result_digest: nil}} =
                   result = Reconcile.call_check(checked, context, request)

          result

        _ ->
          {context, request} = call_request_shape(context, request, change)
          Reconcile.call_check(checked, context, request)
      end
    end
  end

  defp standalone(%{"entry" => "call_outcome"}) do
    {bp, dep, input} = StrictImportFixture.pair(2)
    input = put_in(input.policy.maximum_impact, :money)
    assert {:ok, checked} = Reconcile.strict_import(bp, dep, input)
    assert {:ok, scope} = Reconcile.scope(checked)
    assert {:ok, evidence} = Reconcile.evidence(checked, scope)
    [operation | _] = evidence.binding.operations
    assert operation.impact == :ordinary
    context = %CallContext{scope: scope, clock: input.clock, lifecycle: input.lifecycle}
    request = %{call(scope, operation) | impact: :money, maximum_impact: :money}
    assert {:ok, sent} = Reconcile.call_check(checked, context, request)
    assert {:ok, %{effect_impact_ceiling: :money}} = BoundSet.to_map(sent.bounds)

    returned = %{
      request
      | phase: :returned,
        result_bytes: "{}",
        expected_commitment: sent.commitment,
        result_classification: classification()
    }

    assert {:ok, received} = Reconcile.call_check(checked, context, returned)
    assert sent.commitment == received.commitment
    assert sent.bounds == received.bounds

    assert {:error, %Error{code: :digest_mismatch, subject: ["call", "expected_commitment"]}} =
             Reconcile.call_check(checked, context, %{returned | impact: :ordinary})

    {:ok, received}
  end

  defp check_optional_extension({:ok, outcome} = result, vector, rule) do
    assert [fact] = outcome.extensions
    assert fact.namespace == vector["namespace"]
    assert fact.side == :blueprint
    assert Atom.to_string(fact.lifecycle) == vector["lifecycle"]
    assert Enum.map(fact.notices, &Atom.to_string/1) == vector["notices"]
    assert Atom.to_string(fact.disposition) == vector["disposition"]

    if vector["disposition"] == "checked" do
      assert fact.schema_digest == rule.registration.schema_digest
      assert {:ok, fact.semantic_rule} == Projection.digest(:import_policy, rule)
    else
      assert fact.schema_digest == nil
      assert fact.semantic_rule == nil
    end

    result
  end

  defp check_optional_extension({:error, _} = failure, _vector, _rule), do: failure

  defp negotiation_support(support, vector) do
    case vector["change"] do
      "malformed_core_names" ->
        %{support | core_fields: vector["value"]}

      "malformed_extension_row" ->
        %{support | extensions: %{"example.demo.extra" => nil}}

      "bad_extension_promotion" ->
        namespace = Procedure.namespace()
        {:ok, registration} = ExtensionRegistry.entry(namespace)

        rule = %Negotiation.ExtensionRule{
          registration: %{registration | promoted_at_revision: vector["value"]},
          schema: nil,
          predicate: nil
        }

        %{support | extensions: %{namespace => rule}}

      "compiled_criticality_conflict" ->
        namespace = Procedure.namespace()
        {:ok, registration} = ExtensionRegistry.entry(namespace)

        rule = %Negotiation.ExtensionRule{
          registration: %{registration | criticality: :optional},
          schema: nil,
          predicate: nil
        }

        %{support | extensions: %{namespace => rule}}

      "malformed_eligibility_list" ->
        put_in(support.eligibility[:beneficiary], vector["value"])

      "malformed_eligibility_row" ->
        put_in(support.eligibility[:beneficiary], [vector["value"]])

      "eligibility_predicate" ->
        update_in(support.eligibility[:beneficiary], fn [rule] ->
          [%{rule | predicate: Projection.tagged(vector["predicate"])}]
        end)

      _ ->
        %{support | core_fields: List.delete(support.core_fields, vector["field"])}
    end
  end

  defp binding_input_shape(options, "wrong_installed_inventory_fields") do
    malformed =
      options.installed_builds
      |> Map.delete(:observed_at)
      |> Map.put(:extra, true)

    %{options | installed_builds: malformed}
  end

  defp binding_input_shape(options, change) do
    case change do
      "bad_binding_inputs" ->
        nil

      "bad_time_limits" ->
        %{options | time_limits: nil}

      "malformed_required_operations" ->
        %{options | required_operations: nil}

      "malformed_observation_list" ->
        %{options | observations: nil}

      "malformed_observation_row" ->
        %{options | observations: [nil]}

      "malformed_installed_inventory" ->
        %{options | installed_builds: []}

      "malformed_build_row" ->
        put_in(options.installed_builds.builds, [nil])

      _ ->
        options
    end
  end

  defp import_input_shape(input, "malformed_procedure_inputs"), do: %{input | procedure: []}

  defp import_input_shape(input, change) do
    case change do
      "malformed_artifact_state" ->
        put_in(input.lifecycle.artifacts, [nil])

      "malformed_key_state" ->
        put_in(input.lifecycle.keys, [nil])

      "malformed_signer_pins" ->
        put_in(input.policy.blueprint_signers, nil)

      "malformed_release_rule" ->
        put_in(input.policy.release, nil)

      "malformed_ack_list" ->
        %{input | acknowledgments: nil}

      "malformed_ack_row" ->
        %{input | acknowledgments: [nil]}

      "malformed_skip_key" ->
        put_in(input.policy.skippable, [nil])

      _ ->
        input
    end
  end

  defp call_request_shape(context, request, change) do
    case change do
      "bad_call_context" ->
        {nil, request}

      "bad_context_lifecycle" ->
        {%{context | lifecycle: nil}, request}

      "extra_call_field" ->
        {context, Map.put(request, :extra, true)}

      "malformed_call_digest" ->
        {context, %{request | schema_digest: nil}}

      "malformed_call_phase" ->
        {context, %{request | phase: :other}}

      "malformed_call_classification" ->
        {context, %{request | classification: nil}}

      _ ->
        {context, request}
    end
  end

  defp check_procedure_call(checked, context, request, procedure) do
    matching = %{
      request
      | attempt: procedure.attempt,
        execution_boundary: procedure.execution_boundary
    }

    assert {:ok, %{phase: :before_send, operation: "example.demo.read_shape", result_digest: nil}} =
             Reconcile.call_check(checked, context, matching)

    Reconcile.call_check(checked, context, %{matching | attempt: procedure.execution_boundary})
  end

  defp procedure_vector_inputs(inputs, %{"field" => "manifest_digest"}),
    do: put_in(inputs.inventory.manifest_digest, inputs.attempt)

  defp procedure_vector_inputs(inputs, %{"field" => "attempt"}),
    do: %{inputs | attempt: inputs.execution_boundary}

  defp procedure_vector_inputs(inputs, %{"field" => "execution_boundary"}),
    do: %{inputs | execution_boundary: inputs.attempt}

  defp procedure_vector_inputs(inputs, %{"field" => "phase"}),
    do: %{inputs | phase: :returned}

  defp procedure_vector_inputs(inputs, %{"change" => "malformed_profiles"}),
    do: %{inputs | accepted_profiles: ["bad"]}

  defp procedure_vector_inputs(inputs, %{"change" => "duplicate_profiles"}),
    do: %{inputs | accepted_profiles: inputs.accepted_profiles ++ inputs.accepted_profiles}

  defp procedure_vector_inputs(inputs, %{"change" => "procedure_documents_array"}),
    do: %{inputs | documents: []}

  defp procedure_vector_inputs(inputs, %{"change" => "bad_document_key"}),
    do: %{inputs | documents: %{"bad" => Projection.tagged(procedure_document())}}

  defp procedure_vector_inputs(inputs, %{"change" => "document_missing_nonce"}) do
    document = procedure_document() |> Map.delete("nonce") |> Projection.tagged()
    %{inputs | documents: %{inputs.attempt => document}}
  end

  defp procedure_vector_inputs(inputs, %{"change" => "procedure_aggregate_bytes"}) do
    child = String.duplicate("a", 4_590_000)
    data = String.duplicate("x", 99_000)
    children = for index <- 0..5, do: child <> Integer.to_string(index)

    documents =
      Map.new(0..45, fn index ->
        document =
          procedure_document()
          |> Map.put("data", data <> Integer.to_string(index))
          |> Projection.tagged()

        {:ok, digest} = Procedure.document_commitment(document)
        {digest, document}
      end)

    %{inputs | children: children, documents: documents}
  end

  test "procedure document values with native floating point or non-JSON data refuse" do
    {_, dep, input} = StrictImportFixture.procedure_pair()

    for {value, subject} <- [{1.5, ["document"]}, {make_ref(), []}] do
      procedure = %{input.procedure | documents: %{input.procedure.attempt => value}}

      assert {:error, %Error{code: :invalid_type, subject: ^subject}} =
               Procedure.verify_checked(dep, procedure)
    end
  end

  defp procedure_document do
    %{
      "type" => "agent-blueprint-protocol/procedure-configuration",
      "nonce" => String.duplicate("a", 64)
    }
  end

  defp call_vector_inputs(input, "invalid_result_schema") do
    schema = Projection.tagged(%{"type" => "nonesuch"})
    change_observation(input, &%{&1 | result_schema: schema})
  end

  defp call_vector_inputs(input, "stale_recovery") do
    [row] = input.recovery
    %{input | recovery: [%{row | observed_at: input.clock - 1}]}
  end

  defp call_vector_inputs(input, "stale_builds"),
    do: put_in(input.installed_builds.observed_at, input.clock - 1)

  defp call_vector_inputs(input, "selected_operation_missing_observation") do
    [read, mutation] = input.binding_observations

    skips =
      for kind <- [:descriptor_observation, :schema_observation, :observation_freshness],
          do: {kind, read.operation}

    %{
      input
      | binding_observations: [mutation],
        policy: %{input.policy | skippable: skips},
        acknowledgments: Enum.map(skips, &%Skip{check: &1, reason: :missing_observation})
    }
  end

  defp call_vector_inputs(input, "omitted_builds_call") do
    check = {:installed_builds, :deployment}

    %{
      input
      | installed_builds: nil,
        policy: %{input.policy | skippable: [check]},
        acknowledgments: [%Skip{check: check, reason: :missing_observation}]
    }
  end

  defp call_vector_inputs(input, _change), do: input

  defp call_vector_context(context, [read, _], "clock_regression"),
    do: {%{context | clock: context.clock - 1}, read}

  defp call_vector_context(context, [read, _], "snapshot_regression"),
    do: {put_in(context.lifecycle.observed_at, context.clock - 1), read}

  defp call_vector_context(context, [read, _], change)
       when change in ["stale_operation", "stale_run_operation"] do
    clock = context.clock + 1_001
    lifecycle = %{context.lifecycle | observed_at: clock, valid_until: clock}
    {%{context | clock: clock, lifecycle: lifecycle}, read}
  end

  defp call_vector_context(context, [_, mutation], "stale_recovery"),
    do: {%{context | clock: context.clock + 1_000}, mutation}

  defp call_vector_context(context, [read, _], "stale_builds"),
    do: {%{context | clock: context.clock + 1_000}, read}

  defp call_vector_context(context, [read, _], _change), do: {context, read}

  defp patch(value, nil), do: value

  defp patch(value, %{"path" => path, "value" => replacement}) do
    accessors =
      Enum.map(path, fn key -> if is_integer(key), do: Access.at!(key), else: Access.key!(key) end)

    put_in(value, accessors, replacement)
  end

  defp encoded_blueprint(bp) do
    {:ok, snapshot} = Blueprint.snapshot(bp)
    {:ok, draft} = Blueprint.draft(snapshot.value)
    {:ok, checked} = Blueprint.check(draft)
    checked
  end

  defp binding_inputs(input) do
    %Deployment.BindingInputs{
      required_operations: input.policy.required_operations,
      clock: input.clock,
      time_limits: input.policy.time_limits,
      recovery_profiles: input.policy.recovery_profiles,
      observations: input.binding_observations,
      installed_builds: input.installed_builds,
      recovery: input.recovery
    }
  end

  defp procedure_predicate(profile_id) do
    Projection.tagged(%{
      "op" => "eq",
      "path" => ["body", "profile", "profile_id"],
      "value" => profile_id
    })
  end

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
          case vector["change"] do
            "call_effect_only" ->
              call(scope, mutation)

            "call_wrong_mutation_recovery" ->
              %{call(scope, mutation) | effect_owner_adapter: "example.other"}

            change ->
              mutate_call(request, returned, scope, change)
          end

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

  defp mutate_call(_, returned, _, "call_changed_argument"),
    do: %{returned | argument_bytes: " {}"}

  defp mutate_call(request, _, _, "call_invalid_argument_instance"),
    do: %{request | argument_bytes: "[]"}

  defp mutate_call(_, returned, _, "call_invalid_result_instance"),
    do: %{returned | result_bytes: "[]"}

  defp mutate_call(request, _, _, "call_excessive_impact"), do: %{request | impact: :money}

  defp mutate_call(request, _, _, "call_classification_above_ceiling"),
    do: %{request | classification: %{ordinal: :confidential, markers: MapSet.new()}}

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
