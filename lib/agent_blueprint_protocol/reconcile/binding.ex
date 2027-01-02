# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.Reconcile.Binding do
  @moduledoc false

  alias AgentBlueprintProtocol.{
    ArtifactSnapshot,
    Blueprint,
    Canonicalization,
    Compatibility,
    Deployment,
    Digest,
    Error,
    Json,
    Schema
  }

  alias AgentBlueprintProtocol.Deployment.{BindingFacts, BindingInputs, OperationBinding}

  alias AgentBlueprintProtocol.Reconcile.{
    InstalledBuilds,
    Observation,
    Projection,
    RecoveryFacts,
    RecoveryObservation,
    Skip,
    TimeLimits
  }

  @impacts %{
    "ordinary" => :ordinary,
    "money" => :money,
    "authority" => :authority,
    "secret" => :secret
  }
  @impact_order [:ordinary, :money, :authority, :secret]
  @safe_max 9_007_199_254_740_991

  @spec verify(ArtifactSnapshot.t(), ArtifactSnapshot.t(), BindingInputs.t()) ::
          {:ok, BindingFacts.t()} | {:error, Error.t()}
  def verify(dep, bp, %BindingInputs{} = inputs) when map_size(inputs) == 8 do
    deployment = %Deployment{value: dep.value}
    blueprint = %Blueprint{value: bp.value}
    value = Projection.plain(dep.value)

    with :ok <- inputs_shape(inputs),
         :ok <-
           expect(dep.revision == bp.revision, :protocol_revision_unsupported, [
             "protocol_revision"
           ]),
         {:ok, release} <- Deployment.checked_release_pair(deployment, blueprint),
         {:ok, operations} <- declarations(bp.value),
         {:ok, bindings} <-
           join_bindings(value["tool_bindings"], operations, inputs.required_operations),
         :ok <- known_observations(inputs.observations, bindings, "observations"),
         :ok <-
           known_observations(
             inputs.recovery,
             Enum.filter(bindings, &(&1.kind == "mutation")),
             "recovery"
           ),
         {:ok, checked, skips} <- check_bindings(dep, value, bindings, inputs),
         {:ok, builds, build_skips} <- installed_builds(deployment, dep.content_digest, inputs) do
      {:ok,
       %BindingFacts{
         release: release,
         operations: checked,
         installed_builds: builds,
         skips: skips ++ build_skips
       }}
    end
  end

  def verify(_, _, _), do: error(:invalid_type, ["binding_inputs"])

  @spec inputs_shape(term()) :: :ok | {:error, Error.t()}
  def inputs_shape(inputs) do
    with :ok <-
           expect(Projection.closed?(inputs, BindingInputs), :invalid_type, ["binding_inputs"]),
         :ok <-
           expect(timestamp?(inputs.clock) and time_limits?(inputs.time_limits), :invalid_type, [
             "clock"
           ]),
         :ok <- expect(names?(inputs.required_operations), :invalid_type, ["required_operations"]),
         :ok <- expect(map_pins?(inputs.recovery_profiles), :invalid_type, ["recovery_profiles"]),
         :ok <- observations_shape(inputs.observations),
         :ok <- recovery_shape(inputs.recovery) do
      installed_shape(inputs.installed_builds)
    end
  end

  @spec freshness(OperationBinding.t(), integer(), TimeLimits.t()) :: :ok | {:error, Error.t()}
  def freshness(%OperationBinding{} = operation, clock, %TimeLimits{} = limits) do
    with :ok <-
           expect(
             fresh?(operation.attested_at, clock, limits.attestation),
             :binding_attestation_stale,
             ["tool_bindings", operation.operation, "attested_at"]
           ),
         :ok <-
           observation_freshness(
             operation.observation,
             operation.attested_at,
             clock,
             limits.observation
           ) do
      case operation.recovery do
        nil ->
          :ok

        recovery ->
          expect(
            fresh?(recovery.observed_at, clock, limits.observation),
            :no_authoritative_recovery,
            ["recovery", operation.operation]
          )
      end
    end
  end

  @spec declarations(Json.value()) :: {:ok, map()} | {:error, Error.t()}
  def declarations(value) do
    capability_rows = rows(value, "capability_requirements", "operation_family")
    effect_rows = rows(value, "effect_intents", "logical_operation")
    grouped = Enum.group_by(capability_rows ++ effect_rows, &elem(&1, 0), &elem(&1, 1))

    Enum.reduce_while(Enum.sort(grouped), {:ok, %{}}, fn {name, rows}, {:ok, acc} ->
      kinds = Enum.uniq(Enum.map(rows, &Projection.member(&1, "operation_kind")))

      case kinds do
        [{:string, kind}] ->
          impact = rows |> Enum.map(&impact(&1)) |> Enum.max_by(&impact_rank/1)
          capability = Enum.find(rows, &(Projection.member(&1, "operation_family") != nil))

          {:cont,
           {:ok, Map.put(acc, name, %{kind: kind, impact: impact, capability: capability})}}

        _ ->
          {:halt, error(:binding_incomplete, ["tool_bindings", name, "operation_kind"])}
      end
    end)
  end

  @spec impact_rank(atom()) :: non_neg_integer() | nil
  def impact_rank(impact), do: Enum.find_index(@impact_order, &(&1 == impact))

  defp impact(row) do
    {:string, value} = Projection.member(row, "impact_class")
    Map.fetch!(@impacts, value)
  end

  defp rows(value, field, name) do
    {:array, values} = Projection.member(value, field)

    Enum.map(values, fn row ->
      {:string, operation} = Projection.member(row, name)
      {operation, row}
    end)
  end

  defp join_bindings(bindings, operations, required) do
    result =
      Enum.reduce_while(bindings, {:ok, []}, fn row, {:ok, joined} ->
        name = row["logical_operation"]

        case Map.fetch(operations, name) do
          {:ok, operation} ->
            {:cont, {:ok, [Map.merge(operation, %{name: name, row: row}) | joined]}}

          :error ->
            {:halt, error(:binding_incomplete, ["tool_bindings", name])}
        end
      end)

    with {:ok, joined} <- result do
      found = Enum.map(joined, & &1.name)

      case Enum.find(Enum.sort(required), &(&1 not in found)) do
        nil -> {:ok, Enum.reverse(joined)}
        missing -> error(:binding_incomplete, ["tool_bindings", missing])
      end
    end
  end

  defp known_observations(observations, bindings, field) do
    bound = Enum.map(bindings, & &1.name)

    invalid =
      observations |> Enum.map(& &1.operation) |> Enum.sort() |> Enum.find(&(&1 not in bound))

    if invalid, do: error(:binding_incomplete, [field, invalid]), else: :ok
  end

  defp check_bindings(dep, value, bindings, inputs) do
    observations = Map.new(inputs.observations, &{&1.operation, &1})
    recovery = Map.new(inputs.recovery, &{&1.operation, &1})

    bindings
    |> Enum.reduce_while({:ok, [], []}, fn binding, {:ok, facts, skips} ->
      observation = Map.get(observations, binding.name)
      recovery_observation = Map.get(recovery, binding.name)

      case check_binding(dep, value, binding, observation, recovery_observation, inputs) do
        {:ok, fact, omitted} -> {:cont, {:ok, [fact | facts], Enum.reverse(omitted, skips)}}
        failure -> {:halt, failure}
      end
    end)
    |> case do
      {:ok, facts, skips} -> {:ok, Enum.reverse(facts), Enum.reverse(skips)}
      failure -> failure
    end
  end

  defp check_binding(dep, value, binding, observation, recovery, inputs) do
    row = binding.row
    {:ok, descriptor} = Digest.from_tagged(row["descriptor_digest"])
    {:ok, schema_digest} = Digest.from_tagged(row["schema_digest"])
    subject = ["tool_bindings", binding.name]

    with {:ok, attested} <- wire_time(row["attested_at"], subject ++ ["attested_at"]),
         :ok <-
           expect(
             fresh?(attested, inputs.clock, inputs.time_limits.attestation),
             :binding_attestation_stale,
             subject ++ ["attested_at"]
           ),
         :ok <-
           observation_identities(
             observation,
             dep.content_digest,
             row["adapter_identity"],
             descriptor
           ),
         :ok <-
           observation_freshness(
             observation,
             attested,
             inputs.clock,
             inputs.time_limits.observation
           ),
         {:ok, linkage} <- compare_schema_pair(observation, dep.revision, schema_digest, binding),
         {:ok, recovery_facts} <-
           compare_recovery(recovery, binding, dep.content_digest, value, inputs) do
      {:ok,
       %OperationBinding{
         operation: binding.name,
         kind: binding.kind,
         impact: binding.impact,
         adapter: row["adapter_identity"],
         descriptor_digest: descriptor,
         schema_digest: schema_digest,
         attested_at: attested,
         selected: binding.name in inputs.required_operations,
         observation: observation,
         schema_linkage: linkage,
         recovery: recovery_facts
       }, observation_skips(binding.name, observation, linkage)}
    end
  end

  defp observation_identities(nil, _deployment, _adapter, _descriptor), do: :ok

  defp observation_identities(observation, deployment, adapter, descriptor) do
    subject = ["observations", observation.operation]

    with :ok <-
           expect(
             Digest.equal?(observation.deployment_digest, deployment),
             :digest_mismatch,
             subject ++ ["deployment_digest"]
           ),
         :ok <-
           expect(
             observation.adapter == adapter,
             :binding_descriptor_mismatch,
             subject ++ ["adapter"]
           ) do
      expect(
        is_nil(observation.descriptor_digest) or
          Digest.equal?(observation.descriptor_digest, descriptor),
        :binding_descriptor_mismatch,
        subject ++ ["descriptor_digest"]
      )
    end
  end

  defp observation_freshness(nil, _attested, _now, _age), do: :ok

  defp observation_freshness(observation, attested, now, age) do
    expect(
      observation.observed_at >= attested and fresh?(observation.observed_at, now, age),
      :binding_attestation_stale,
      ["observations", observation.operation, "observed_at"]
    )
  end

  defp compare_schema_pair(nil, _revision, _digest, _binding), do: {:ok, :skipped}
  defp compare_schema_pair(%Observation{argument_schema: nil}, _, _, _), do: {:ok, :skipped}

  defp compare_schema_pair(observation, revision, digest, binding) do
    subject = ["observations", binding.name, "schema_digest"]

    with :ok <- compare_capability(binding.capability, observation, subject),
         do: compare_schema_digest(revision, observation, digest, subject)
  end

  defp compare_schema_digest(1, _observation, _digest, _subject), do: {:ok, :undefined_revision_1}

  defp compare_schema_digest(2, observation, digest, subject) do
    pair = %{
      argument_schema: observation.argument_schema,
      result_schema: observation.result_schema
    }

    with {:ok, actual} <- Projection.digest(:binding_schema, pair),
         :ok <- expect(Digest.equal?(actual, digest), :digest_mismatch, subject) do
      {:ok, :verified}
    end
  end

  defp compare_capability(nil, _observation, _subject), do: :ok

  defp compare_capability(capability, observation, subject) do
    expect(
      Schema.equal?(Projection.member(capability, "argument_schema"), observation.argument_schema) and
        Schema.equal?(Projection.member(capability, "result_schema"), observation.result_schema),
      :digest_mismatch,
      subject
    )
  end

  defp compare_recovery(_observation, %{kind: kind}, _digest, _deployment, _inputs)
       when kind != "mutation",
       do: {:ok, nil}

  defp compare_recovery(observation, binding, digest, deployment, inputs) do
    owner = deployment["effect_owner"]
    expected = Map.get(inputs.recovery_profiles, binding.name)

    valid =
      match?(%RecoveryObservation{status_lookup: :observed}, observation) and
        get_in(owner, ["idempotency", "recovery"]) == "authoritative" and
        observation.adapter == binding.row["adapter_identity"] and
        observation.effect_owner_adapter == owner["adapter_identity"] and
        Digest.equal?(observation.deployment_digest, digest) and
        Digest.equal?(observation.interface_digest, expected) and
        fresh?(observation.observed_at, inputs.clock, inputs.time_limits.observation) and
        observation.build.kind == "adapter" and
        Projection.plain(Projection.tagged(observation.build)) in deployment["build_identities"]

    with :ok <- expect(valid, :no_authoritative_recovery, ["recovery", binding.name]) do
      {:ok,
       %RecoveryFacts{
         operation: binding.name,
         observed_at: observation.observed_at,
         effect_owner_adapter: observation.effect_owner_adapter,
         build: observation.build,
         interface_digest: observation.interface_digest,
         effect_owner_check: :matched,
         build_check: :matched
       }}
    end
  end

  defp installed_builds(_deployment, _digest, %BindingInputs{installed_builds: nil}),
    do: {:ok, nil, [%Skip{check: {:installed_builds, :deployment}, reason: :missing_observation}]}

  defp installed_builds(deployment, digest, inputs) do
    with {:ok, builds} <-
           verify_installed(
             deployment,
             digest,
             inputs.installed_builds,
             inputs.clock,
             inputs.time_limits.observation
           ) do
      {:ok, builds, []}
    end
  end

  @doc false
  @spec verify_installed(
          Deployment.t(),
          Digest.t(),
          InstalledBuilds.t(),
          integer(),
          non_neg_integer()
        ) ::
          {:ok, [Compatibility.build_identity()]} | {:error, Error.t()}
  def verify_installed(deployment, digest, %InstalledBuilds{} = observation, clock, maximum_age) do
    with :ok <- installed_shape(observation),
         :ok <- expect(timestamp?(clock) and clock?(maximum_age), :invalid_type, ["clock"]),
         :ok <-
           expect(Digest.equal?(observation.deployment_digest, digest), :digest_mismatch, [
             "installed_builds",
             "deployment_digest"
           ]),
         :ok <-
           expect(
             fresh?(observation.observed_at, clock, maximum_age),
             :binding_attestation_stale,
             [
               "installed_builds",
               "observed_at"
             ]
           ),
         {:ok, %{checks: checks}} <-
           Compatibility.verify(deployment, %Compatibility.Observed{
             identities: observation.builds
           }),
         :ok <-
           expect(length(observation.builds) == length(checks), :invalid_constraint, [
             "installed_builds",
             "builds"
           ]) do
      {:ok, Enum.sort_by(observation.builds, &{&1.kind, &1.name})}
    end
  end

  def verify_installed(_, _, _, _, _), do: error(:invalid_type, ["installed_builds"])

  defp observation_skips(operation, observation, linkage) do
    checks = [
      {:descriptor_observation, is_nil(observation) or is_nil(observation.descriptor_digest)},
      {:schema_observation, linkage == :skipped},
      {:observation_freshness, is_nil(observation)}
    ]

    for {kind, true} <- checks,
        do: %Skip{check: {kind, operation}, reason: :missing_observation}
  end

  defp observations_shape(rows) do
    check_rows(rows, "observations", fn
      %Observation{} = row ->
        Projection.closed?(row, Observation) and digest?(row.deployment_digest) and
          names?([row.operation]) and
          name?(row.adapter) and timestamp?(row.observed_at) and
          observed_digests_and_schemas?(row)

      _ ->
        false
    end)
  end

  defp observed_digests_and_schemas?(row) do
    (is_nil(row.descriptor_digest) or digest?(row.descriptor_digest)) and
      schema_pair?(row.argument_schema, row.result_schema) and
      (not is_nil(row.argument_schema) or not is_nil(row.descriptor_digest))
  end

  defp recovery_shape(rows) do
    check_rows(rows, "recovery", fn
      %RecoveryObservation{} = row ->
        Projection.closed?(row, RecoveryObservation) and digest?(row.deployment_digest) and
          digest?(row.interface_digest) and
          name?(row.operation) and name?(row.adapter) and name?(row.effect_owner_adapter) and
          timestamp?(row.observed_at) and build?(row.build) and
          row.status_lookup in [:observed, :unsupported, :indeterminate]

      _ ->
        false
    end)
  end

  defp check_rows(rows, field, compare) when is_list(rows) and length(rows) <= 128 do
    with :ok <- expect(Enum.all?(rows, compare), :invalid_type, [field]) do
      expect(unique?(Enum.map(rows, & &1.operation)), :duplicate_member, [field])
    end
  end

  defp check_rows(_, field, _), do: error(:invalid_type, [field])

  defp installed_shape(nil), do: :ok

  defp installed_shape(%InstalledBuilds{} = row) when map_size(row) == 4 do
    with :ok <-
           expect(
             Projection.closed?(row, InstalledBuilds) and
               digest?(row.deployment_digest) and timestamp?(row.observed_at) and
               Projection.list_within?(row.builds, 128) and Enum.all?(row.builds, &build?/1),
             :invalid_type,
             ["installed_builds"]
           ) do
      expect(unique?(Enum.map(row.builds, &{&1.kind, &1.name})), :duplicate_member, [
        "installed_builds",
        "builds"
      ])
    end
  end

  defp installed_shape(_), do: error(:invalid_type, ["installed_builds"])

  @spec build?(term()) :: boolean()
  def build?(%{kind: kind, name: name, version: version, digest: digest} = build)
      when map_size(build) == 4 do
    name?(kind) and name?(name) and name?(version) and
      match?({:ok, _}, Digest.from_tagged(digest)) and Compatibility.exact?(build)
  end

  def build?(_), do: false

  defp schema_pair?(nil, nil), do: true

  defp schema_pair?(argument, result) do
    Enum.all?([argument, result], fn schema ->
      match?({:ok, _}, Canonicalization.encode(schema)) and
        match?({:ok, _}, Schema.parse(schema, Schema.dialect()))
    end)
  end

  defp map_pins?(profiles)
       when is_map(profiles) and not is_struct(profiles) and map_size(profiles) <= 128,
       do: Enum.all?(profiles, fn {operation, digest} -> name?(operation) and digest?(digest) end)

  defp map_pins?(_), do: false

  @spec names?(term()) :: boolean()
  def names?(names) when is_list(names) and length(names) <= 128,
    do: unique?(names) and Enum.all?(names, &name?/1)

  def names?(_), do: false

  @spec name?(term()) :: boolean()
  def name?(value), do: is_binary(value) and byte_size(value) in 1..512 and String.valid?(value)
  @spec timestamp?(term()) :: boolean()
  def timestamp?(value), do: is_integer(value) and value in -@safe_max..@safe_max
  @spec clock?(term()) :: boolean()
  def clock?(value), do: is_integer(value) and value in 0..@safe_max

  @spec digest?(term()) :: boolean()
  def digest?(%Digest{} = value), do: is_binary(Digest.to_tagged(value))
  def digest?(_), do: false

  defp unique?(values), do: MapSet.size(MapSet.new(values)) == length(values)

  defp time_limits?(%TimeLimits{} = limits) when map_size(limits) == 5,
    do:
      Projection.closed?(limits, TimeLimits) and
        Enum.all?(Map.values(Map.from_struct(limits)), &clock?/1)

  defp time_limits?(_), do: false

  @spec wire_time(binary(), [binary()]) :: {:ok, integer()} | {:error, Error.t()}
  def wire_time(value, subject) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, 0} -> {:ok, DateTime.to_unix(datetime, :millisecond)}
      _ -> error(:invalid_type, subject)
    end
  end

  @spec fresh?(integer(), integer(), non_neg_integer()) :: boolean()
  def fresh?(observed_at, now, age), do: observed_at <= now and now - observed_at <= age

  @spec expect(boolean(), Error.code(), Error.subject()) :: :ok | {:error, Error.t()}
  def expect(true, _code, _subject), do: :ok
  def expect(false, code, subject), do: error(code, subject)
  @spec error(Error.code(), Error.subject()) :: {:error, Error.t()}
  def error(code, subject), do: {:error, %Error{code: code, subject: subject}}
end
