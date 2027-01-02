# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.Reconcile.Calls do
  @moduledoc false

  alias AgentBlueprintProtocol.{Blueprint, BoundsAlgebra, Deployment, Digest, Error, Json, Schema}
  alias AgentBlueprintProtocol.BoundsAlgebra.{BoundSet, Sources}

  alias AgentBlueprintProtocol.Reconcile.{
    Binding,
    Call,
    CallContext,
    CallFacts,
    CheckedImport,
    ModelCall,
    ModelCallFacts,
    Projection,
    RunFacts,
    RunStep,
    RunUse,
    Strict
  }

  import Binding, only: [expect: 3, error: 2, digest?: 1, name?: 1, clock?: 1, impact_rank: 1]

  @classification [:public, :internal, :confidential, :restricted]
  @disclosure [:none, :summary, :detail, :full]
  @approval [:none, :human_required, :separated_human_required]
  @authority [:none, :local_policy, :external_authority_required]
  @marker_set MapSet.new([:pci, :phi])
  @run_fields [
    attempts: :max_attempts,
    concurrency: :max_concurrency,
    children: :max_fan_out,
    descendants: :max_descendants,
    depth: :max_depth,
    elapsed_ms: :max_elapsed_ms
  ]

  @spec call_check(CheckedImport.t(), CallContext.t(), Call.t()) ::
          {:ok, CallFacts.t()} | {:error, Error.t()}
  def call_check(checked, context, %Call{} = call) do
    with {:ok, state} <- open(checked, context),
         :ok <- call_shape(call),
         {:ok, operation} <- selected(state, call),
         :ok <- Binding.freshness(operation, context.clock, state.inputs.policy.time_limits),
         :ok <- fresh_builds(state, context.clock),
         {:ok, declarations} <- Binding.declarations(state.blueprint.value),
         capability = Map.fetch!(declarations, call.operation).capability,
         {:ok, argument_schema, result_schema, limitations} <-
           call_schemas(operation, capability, state),
         :ok <- compare_call_identities(state, operation, call),
         :ok <- procedure_context(state.evidence.procedure, call),
         {:ok, bounds, maximum_impact} <- call_bounds(state, operation, capability, call),
         :ok <- instance(call.argument_bytes, argument_schema, ["arguments"]),
         argument_digest = Digest.hash(:call_argument, call.argument_bytes),
         {:ok, commitment} <- call_commitment(state, call, argument_digest),
         {:ok, result_digest} <- call_result(call, result_schema, commitment) do
      {:ok,
       %CallFacts{
         phase: call.phase,
         operation: call.operation,
         maximum_impact: maximum_impact,
         bounds: bounds,
         argument_digest: argument_digest,
         commitment: commitment,
         result_digest: result_digest,
         limitations: limitations,
         recovery: operation.recovery
       }}
    end
  end

  def call_check(_, _, _), do: error(:invalid_type, ["call"])

  @spec check_run_limits(CheckedImport.t(), CallContext.t(), RunUse.t(), RunStep.t()) ::
          {:ok, RunFacts.t()} | {:error, Error.t()}
  def check_run_limits(checked, context, %RunUse{} = observed, %RunStep{} = step) do
    with {:ok, state} <- open(checked, context),
         :ok <- all_fresh(state, context.clock),
         :ok <- run_shape(observed, step),
         {:ok, bounds} <- BoundSet.to_map(state.evidence.bounds.effective),
         limits =
           struct!(RunUse, Map.new(@run_fields, fn {field, bound} -> {field, bounds[bound]} end)),
         projected = project_run(observed, step),
         :ok <- run_limits(projected, limits) do
      {:ok, %RunFacts{observed: observed, projected: projected, limits: limits}}
    end
  end

  def check_run_limits(_, _, _, _), do: error(:invalid_type, ["run"])

  @spec check_model_call(CheckedImport.t(), CallContext.t(), ModelCall.t()) ::
          {:ok, ModelCallFacts.t()} | {:error, Error.t()}
  def check_model_call(checked, context, %ModelCall{} = call) do
    with {:ok, state} <- open(checked, context),
         :ok <- all_fresh(state, context.clock),
         :ok <-
           expect(state.deployment.revision == 2, :protocol_revision_unsupported, ["model_policy"]),
         :ok <- model_shape(call),
         policy =
           state.deployment.value |> Projection.member("model_policy") |> Projection.plain(),
         :ok <-
           expect(call.model_role in policy["allowed_model_roles"], :invalid_constraint, [
             "model_policy",
             "model_role"
           ]),
         costs = policy["max_cost"],
         :ok <-
           expect(call.max_cost.currency == costs["currency"], :bound_unit_mismatch, [
             "model_policy",
             "max_cost",
             "currency"
           ]),
         :ok <-
           expect(call.max_tokens <= policy["max_tokens"], :invalid_constraint, [
             "model_policy",
             "max_tokens"
           ]),
         :ok <-
           expect(call.max_cost.amount <= costs["amount"], :invalid_constraint, [
             "model_policy",
             "max_cost"
           ]) do
      {:ok,
       %ModelCallFacts{
         deployment_digest: state.deployment.content_digest,
         declared: call,
         limits: %ModelCall{
           model_role: call.model_role,
           max_tokens: policy["max_tokens"],
           max_cost: %{amount: costs["amount"], currency: costs["currency"]}
         }
       }}
    end
  end

  def check_model_call(_, _, _), do: error(:invalid_type, ["model_policy"])

  defp open(checked, %CallContext{} = context) do
    with :ok <- expect(Projection.closed?(context, CallContext), :invalid_type, ["context"]),
         {:ok, state} <- Strict.replay(checked, context.scope),
         :ok <- Strict.current(state, context.scope, context.clock, context.lifecycle) do
      {:ok, state}
    end
  end

  defp open(_, _), do: error(:invalid_type, ["context"])

  defp call_shape(call) do
    valid =
      Projection.closed?(call, Call) and
        Enum.all?([call.id, call.operation, call.kind, call.adapter], &name?/1) and
        Enum.all?(
          [
            call.blueprint_digest,
            call.deployment_digest,
            call.descriptor_digest,
            call.schema_digest
          ],
          &digest?/1
        ) and
        Enum.all?([call.classification, call.classification_ceiling], &classification?/1) and
        Enum.all?([call.impact, call.maximum_impact], &(impact_rank(&1) != nil)) and
        call.disclosure_ceiling in @disclosure and is_binary(call.argument_bytes) and
        phase_shape?(call)

    expect(valid, :invalid_type, ["call"])
  end

  defp phase_shape?(%Call{phase: :before_send} = call),
    do:
      is_nil(call.result_bytes) and is_nil(call.result_classification) and
        is_nil(call.expected_commitment)

  defp phase_shape?(%Call{phase: :returned} = call),
    do:
      is_binary(call.result_bytes) and classification?(call.result_classification) and
        digest?(call.expected_commitment)

  defp phase_shape?(_), do: false

  defp classification?(%{ordinal: ordinal, markers: %MapSet{} = markers} = classification)
       when map_size(classification) == 2 and ordinal in @classification,
       do: MapSet.subset?(markers, @marker_set)

  defp classification?(_), do: false

  defp selected(state, call) do
    case Enum.find(
           state.evidence.binding.operations,
           &(&1.selected and &1.operation == call.operation)
         ) do
      nil -> error(:binding_incomplete, ["call", "operation"])
      operation -> {:ok, operation}
    end
  end

  defp call_schemas(operation, capability, state) do
    cond do
      state.deployment.revision == 1 and is_nil(capability) ->
        error(:binding_incomplete, [
          "call",
          "operation",
          "adapter_schema_linkage_undefined_revision_1"
        ])

      is_nil(operation.observation) or is_nil(operation.observation.descriptor_digest) or
          operation.schema_linkage == :skipped ->
        error(:binding_incomplete, ["call", "observations", operation.operation])

      state.deployment.revision == 1 ->
        {:ok, Projection.member(capability, "argument_schema"),
         Projection.member(capability, "result_schema"),
         ["adapter schema linkage undefined under revision 1"]}

      true ->
        {:ok, operation.observation.argument_schema, operation.observation.result_schema, []}
    end
  end

  defp compare_call_identities(state, operation, call) do
    result =
      [
        {call.blueprint_digest, state.blueprint.content_digest, "blueprint_digest"},
        {call.deployment_digest, state.deployment.content_digest, "deployment_digest"},
        {call.schema_digest, operation.schema_digest, "schema_digest"}
      ]
      |> Enum.find_value(:ok, fn {expected, actual, field} ->
        if not Digest.equal?(expected, actual), do: error(:digest_mismatch, ["call", field])
      end)

    with :ok <- result,
         :ok <- expect(call.kind == operation.kind, :binding_incomplete, ["call", "kind"]),
         :ok <-
           expect(call.adapter == operation.adapter, :binding_descriptor_mismatch, [
             "call",
             "adapter"
           ]),
         :ok <-
           expect(
             Digest.equal?(call.descriptor_digest, operation.descriptor_digest),
             :binding_descriptor_mismatch,
             ["call", "descriptor_digest"]
           ) do
      recovery_identities(operation.recovery, call)
    end
  end

  defp recovery_identities(nil, call) do
    expect(
      is_nil(call.effect_owner_adapter) and is_nil(call.recovery_interface_digest),
      :invalid_type,
      ["call", "recovery"]
    )
  end

  defp recovery_identities(observed, call) do
    expect(
      call.effect_owner_adapter == observed.effect_owner_adapter and
        Digest.equal?(call.recovery_interface_digest, observed.interface_digest),
      :no_authoritative_recovery,
      ["call", "recovery"]
    )
  end

  defp procedure_context(nil, call) do
    expect(is_nil(call.attempt) and is_nil(call.execution_boundary), :binding_incomplete, [
      "call",
      "procedure"
    ])
  end

  defp procedure_context(procedure, call) do
    expect(
      call.attempt == procedure.attempt and
        call.execution_boundary == procedure.execution_boundary and
        call.phase == procedure.phase,
      :binding_incomplete,
      ["call", "procedure"]
    )
  end

  defp call_bounds(state, operation, capability, call) do
    policy = state.inputs.policy
    capability = if capability, do: Projection.plain(capability), else: %{}
    maximum_impact = Enum.min_by([policy.maximum_impact, call.maximum_impact], &impact_rank/1)

    with :ok <-
           expect(
             impact_rank(operation.impact) <= impact_rank(call.impact) and
               impact_rank(call.impact) <= impact_rank(maximum_impact),
             :invalid_constraint,
             ["call", "impact"]
           ),
         {:ok, blueprint} <- operation_bounds(state.blueprint, operation.impact, capability),
         {:ok, deployment} <-
           BoundsAlgebra.from_deployment(%Deployment{value: state.deployment.value}),
         {:ok, result} <-
           BoundsAlgebra.intersect(%Sources{
             blueprint: blueprint,
             deployment: deployment,
             host: policy.host_bounds,
             protected_clamp: policy.protected_clamp
           }),
         {:ok, values} <- BoundSet.to_map(result.effective),
         values = call_ceilings(values, call),
         :ok <-
           classification_within(call.classification, values.classification_ceiling, [
             "arguments",
             "classification"
           ]),
         :ok <- result_classification(call, values.classification_ceiling),
         {:ok, result} <- BoundSet.new(values) do
      {:ok, result, maximum_impact}
    end
  end

  defp operation_bounds(snapshot, impact, capability) do
    {:string, root} = Projection.member(snapshot.value, "classification_ceiling")

    classification =
      narrowest(@classification, [
        ordinal(@classification, root),
        ordinal(@classification, Map.get(capability, "classification_ceiling", root))
      ])

    with {:ok, blueprint} <- BoundsAlgebra.from_blueprint(%Blueprint{value: snapshot.value}),
         {:ok, values} <- BoundSet.to_map(blueprint) do
      BoundSet.new(%{
        values
        | classification_ceiling: %{ordinal: classification, markers: MapSet.new()},
          effect_impact_ceiling: impact,
          approval_trait: ordinal(@approval, capability["approval_trait"] || "none"),
          authority_trait: ordinal(@authority, capability["authority_trait"] || "none")
      })
    end
  end

  defp call_ceilings(bounds, call) do
    imported = bounds.classification_ceiling
    declared = call.classification_ceiling
    ordinal = narrowest(@classification, [imported.ordinal, declared.ordinal])
    disclosure = narrowest(@disclosure, [bounds.disclosure_ceiling, call.disclosure_ceiling])
    markers = MapSet.union(imported.markers, declared.markers)
    markers = MapSet.union(markers, call.classification.markers)

    markers =
      if call.result_classification,
        do: MapSet.union(markers, call.result_classification.markers),
        else: markers

    %{
      bounds
      | classification_ceiling: %{ordinal: ordinal, markers: markers},
        disclosure_ceiling: disclosure
    }
  end

  defp ordinal(ordered, wire), do: Enum.find(ordered, &(Atom.to_string(&1) == wire))
  defp narrowest(ordered, values), do: Enum.find(ordered, &(&1 in values))

  defp classification_within(actual, ceiling, subject) do
    expect(
      narrowest(@classification, [actual.ordinal, ceiling.ordinal]) == actual.ordinal,
      :invalid_constraint,
      subject
    )
  end

  defp result_classification(%Call{phase: :before_send}, _), do: :ok

  defp result_classification(%Call{result_classification: actual}, ceiling),
    do: classification_within(actual, ceiling, ["result", "classification"])

  defp call_commitment(state, call, argument_digest) do
    input =
      call
      |> Map.from_struct()
      |> Map.drop([
        :phase,
        :argument_bytes,
        :result_bytes,
        :result_classification,
        :expected_commitment
      ])
      |> Map.put(:argument_digest, argument_digest)

    scope = state.evidence.scope

    Projection.digest(:call_input, %{
      blueprint_snapshot_digest: scope.blueprint.snapshot_digest,
      deployment_snapshot_digest: scope.deployment.snapshot_digest,
      policy_digest: scope.policy_digest,
      call: input
    })
  end

  defp call_result(%Call{phase: :before_send}, _schema, _commitment), do: {:ok, nil}

  defp call_result(%Call{phase: :returned} = call, schema, commitment) do
    with :ok <-
           expect(Digest.equal?(call.expected_commitment, commitment), :digest_mismatch, [
             "call",
             "expected_commitment"
           ]),
         :ok <- instance(call.result_bytes, schema, ["result"]) do
      {:ok, Digest.hash(:call_result, call.result_bytes)}
    end
  end

  defp instance(bytes, schema, subject) do
    with {:ok, value} <- Json.decode(bytes),
         :ok <- Schema.validate_instance(schema, value, Schema.dialect()) do
      :ok
    else
      {:error, detail} -> {:error, %{detail | subject: subject ++ detail.subject}}
    end
  end

  defp fresh_builds(%{inputs: %{installed_builds: nil}}, _now), do: :ok

  defp fresh_builds(state, now) do
    expect(
      Binding.fresh?(
        state.inputs.installed_builds.observed_at,
        now,
        state.inputs.policy.time_limits.observation
      ),
      :binding_attestation_stale,
      ["installed_builds", "observed_at"]
    )
  end

  defp all_fresh(state, now) do
    result =
      Enum.reduce_while(state.evidence.binding.operations, :ok, fn row, :ok ->
        case Binding.freshness(row, now, state.inputs.policy.time_limits) do
          :ok -> {:cont, :ok}
          error -> {:halt, error}
        end
      end)

    with :ok <- result, do: fresh_builds(state, now)
  end

  defp run_shape(observed, step) do
    with :ok <-
           expect(
             Projection.closed?(observed, RunUse) and Projection.closed?(step, RunStep) and
               step.kind in [:attempt, :child, :child_attempt] and clock?(step.elapsed_ms) and
               Enum.all?(@run_fields, fn {key, _} -> clock?(Map.get(observed, key)) end),
             :bound_value_invalid,
             ["run"]
           ),
         :ok <-
           expect(observed.children <= observed.descendants, :invalid_constraint, [
             "run",
             "children"
           ]) do
      expect(step.elapsed_ms >= observed.elapsed_ms, :invalid_constraint, ["run", "elapsed_ms"])
    end
  end

  defp project_run(observed, step) do
    child = if step.kind == :attempt, do: 0, else: 1
    attempt = if step.kind == :child, do: 0, else: 1

    %{
      observed
      | attempts: observed.attempts + attempt,
        concurrency: observed.concurrency + 1,
        children: observed.children + child,
        descendants: observed.descendants + child,
        depth: observed.depth + child,
        elapsed_ms: step.elapsed_ms
    }
  end

  defp run_limits(projected, limits) do
    case Enum.find(@run_fields, fn {field, _} ->
           Map.fetch!(projected, field) > Map.fetch!(limits, field)
         end) do
      nil -> :ok
      {field, _} -> error(:invalid_constraint, ["run", Atom.to_string(field)])
    end
  end

  defp model_shape(%ModelCall{max_cost: %{amount: amount, currency: currency} = cost} = call)
       when map_size(call) == 4 and map_size(cost) == 2 do
    expect(
      Projection.closed?(call, ModelCall) and name?(call.model_role) and clock?(call.max_tokens) and
        call.max_tokens > 0 and
        clock?(amount) and is_binary(currency) and Regex.match?(~r/\A[A-Z]{3}\z/, currency),
      :bound_value_invalid,
      ["model_policy"]
    )
  end

  defp model_shape(_), do: error(:bound_value_invalid, ["model_policy"])
end
