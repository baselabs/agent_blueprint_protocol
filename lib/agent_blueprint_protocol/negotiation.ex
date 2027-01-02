# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.Negotiation do
  @moduledoc """
  This module checks an artifact against a consumer support posture.

  Use it when checking revision, required core fields, and registered extensions.

  This module does not authorize operations.

  ## Example

  ```elixir
  {:ok, blueprint} =
    AgentBlueprintProtocol.Blueprint.decode(
      File.read!(Application.app_dir(:agent_blueprint_protocol, "priv/examples/echo-blueprint.json"))
    )
  support = %AgentBlueprintProtocol.Negotiation.Support{revisions: MapSet.new([1]), core_fields: MapSet.new([])}
  match?(
    {:ok, %AgentBlueprintProtocol.Negotiation.Outcome{}},
    AgentBlueprintProtocol.Negotiation.negotiate(blueprint, support)
  )
  ```
  """
  @moduledoc since: "1.0.0"

  alias AgentBlueprintProtocol.{
    Blueprint,
    Canonicalization,
    Deployment,
    Digest,
    ExtensionRegistry,
    Json,
    Schema
  }

  @all_core_members ~w(
    blueprint_id
    capability_requirements
    ceilings
    classification_ceiling
    content_digest
    effect_intents
    evaluation_assertions
    extensions
    input_ports
    output_contract
    output_ports
    producer
    protocol_revision
    release_number
    required_core_fields
    signatures
    attestations
    triggers
  )

  @deployment_core_members ~w(
    authority_requirement
    blueprint_release
    build_identities
    data_bindings
    deployment_digest
    effect_owner
    eligibility
    evaluation_binding
    extensions
    host_bounds
    lifecycle
    model_policy
    protocol_revision
    required_core_fields
    scope_projection
    signer_custody
    signatures
    attestations
    tool_bindings
  )

  @evidence_members ~w(content_digest signatures attestations)
  @deployment_evidence_members ~w(deployment_digest signatures attestations)

  @vocabularies %{
    1 => %{
      blueprint: {@all_core_members, @evidence_members},
      deployment: {@deployment_core_members, @deployment_evidence_members}
    }
  }

  # The protected families plus the eight ceilings, snake and camel: a
  # legitimate extension body has no member shaped like a core bound.
  # Kebab/upper/case-collapsed spellings are the same reserved name; homoglyph spellings remain the accepted residual of
  # any name list.
  defp reserved_shape(name) do
    name |> String.downcase() |> String.replace("-", "_")
  end

  # Stored as NORMALIZED forms (snake + folded): the input-side
  # reserved_shape/1 converges kebab/SCREAMING/camel spellings onto
  # these at compare time.
  @reserved_names MapSet.new([
                    "approval_trait",
                    "approvaltrait",
                    "authority_trait",
                    "authoritytrait",
                    "classification_ceiling",
                    "classificationceiling",
                    "disclosure_ceiling",
                    "disclosureceiling",
                    "effect_impact_ceiling",
                    "effectimpactceiling",
                    "max_attempts",
                    "max_concurrency",
                    "max_cost",
                    "max_depth",
                    "max_descendants",
                    "max_elapsed_ms",
                    "max_fan_out",
                    "max_tokens",
                    "maxattempts",
                    "maxconcurrency",
                    "maxcost",
                    "maxdepth",
                    "maxdescendants",
                    "maxelapsedms",
                    "maxfanout",
                    "maxtokens"
                  ])

  defmodule Support do
    @moduledoc """
    This struct describes the revisions and core fields a consumer supports.

    Use it when supplying the consumer posture to negotiation. `registry`
    accepts host-owned entries for namespaces absent from the shipped registry;
    `schemas` holds the corresponding parsed schema documents. For shipped
    entries, only lifecycle state can be overridden, preserving criticality and
    schema digest pins.

    This module does not authorize operations.

    ## Example

    ```elixir
    %AgentBlueprintProtocol.Negotiation.Support{revisions: MapSet.new([1]), core_fields: MapSet.new([])}
    ```
    """
    @moduledoc since: "1.0.0"

    alias AgentBlueprintProtocol.ExtensionRegistry

    defstruct revisions: MapSet.new(), core_fields: MapSet.new(), registry: %{}, schemas: %{}

    @typedoc """
    The public data type for AgentBlueprintProtocol.Negotiation.Support.

    **Deprecated shape.** Before the next major version, use per-side revision and core support,
    required namespaces, and registered schema and semantic rules.
    """
    @type t :: %__MODULE__{
            revisions: MapSet.t(integer()),
            core_fields: MapSet.t(binary()),
            registry: %{optional(binary()) => ExtensionRegistry.t()},
            schemas: %{optional(binary()) => Json.value()}
          }
  end

  defmodule Outcome do
    @moduledoc """
    This struct contains the result of a negotiation check.

    Use it when reading the supported revision and extension outcomes.

    This module does not authorize operations.

    ## Example

    ```elixir
    %AgentBlueprintProtocol.Negotiation.Outcome{protocol_revision: 1, required_core_fields: [], critical_extensions: [], optional_retained: [], quarantined_extensions: [], notices: []}
    ```
    """
    @moduledoc since: "1.0.0"

    defstruct [
      :protocol_revision,
      :required_core_fields,
      :critical_extensions,
      :optional_retained,
      :quarantined_extensions,
      :notices
    ]

    @typedoc """
    The negotiation result. Notice values may grow, so match known names and keep a catch-all branch.

    **Deprecated shape.** Before the next major version, read typed facts by artifact side and
    namespace. Derive any `optional_retained` display list from their disposition.
    """
    @type t :: %__MODULE__{
            protocol_revision: integer(),
            required_core_fields: [binary()],
            critical_extensions: [binary()],
            optional_retained: [binary()],
            quarantined_extensions: [binary()],
            notices: [atom()]
          }
  end

  defmodule SemanticRule do
    @moduledoc "A host-pinned schema and predicate for a declared kind. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @enforce_keys [:kind, :schema, :predicate]
    defstruct @enforce_keys

    @type t :: %__MODULE__{kind: binary(), schema: Json.value(), predicate: Json.value()}
  end

  defmodule ExtensionRule do
    @moduledoc "A host extension registration with its schema and semantic predicate. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @enforce_keys [:registration, :schema, :predicate]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            registration: ExtensionRegistry.t(),
            schema: Json.value() | nil,
            predicate: Json.value() | nil
          }
  end

  defmodule StrictSupport do
    @moduledoc "Side-specific support and required rules for strict negotiation. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @enforce_keys [:revisions, :core_fields, :required_core_fields, :required_extensions]
    defstruct @enforce_keys ++ [extensions: %{}, eligibility: %{}]

    @type eligibility_field :: :owner | :beneficiary | :runtime_principal
    @type t :: %__MODULE__{
            revisions: [1 | 2],
            core_fields: [binary()],
            required_core_fields: [binary()],
            required_extensions: [binary()],
            extensions: %{optional(binary()) => ExtensionRule.t()},
            eligibility: %{optional(eligibility_field()) => [SemanticRule.t()]}
          }
  end

  defmodule ExtensionFact do
    @moduledoc "The lifecycle, comparisons and disposition for one extension on one side. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @enforce_keys [
      :side,
      :namespace,
      :lifecycle,
      :schema_digest,
      :semantic_rule,
      :disposition,
      :notices
    ]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            side: :blueprint | :deployment,
            namespace: binary(),
            lifecycle: ExtensionRegistry.state() | :unregistered,
            schema_digest: binary() | nil,
            semantic_rule: AgentBlueprintProtocol.Digest.t() | :procedure | nil,
            disposition: :checked | :retained | :quarantined,
            notices: [
              :extension_deprecated | :extension_retired | :extension_unknown_optional_retained
            ]
          }
  end

  defmodule EligibilityFact do
    @moduledoc "The declared eligibility kind and exact rule that was checked. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @enforce_keys [:field, :kind, :rule_digest]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            field: StrictSupport.eligibility_field(),
            kind: binary(),
            rule_digest: AgentBlueprintProtocol.Digest.t()
          }
  end

  defmodule StrictOutcome do
    @moduledoc "The core fields, extension facts and eligibility comparisons for one artifact. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @enforce_keys [:side, :revision, :core_fields, :extensions, :eligibility, :procedure]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            side: :blueprint | :deployment,
            revision: 1 | 2,
            core_fields: [binary()],
            extensions: [ExtensionFact.t()],
            eligibility: [EligibilityFact.t()],
            procedure: AgentBlueprintProtocol.Procedure.InventoryFacts.t() | nil
          }
  end

  alias AgentBlueprintProtocol.{ArtifactSnapshot, Error, Predicate, Procedure}
  alias AgentBlueprintProtocol.Reconcile.Projection

  @mandatory %{
    blueprint:
      ~w(blueprint_id release_number producer capability_requirements effect_intents ceilings classification_ceiling input_ports output_ports output_contract protocol_revision required_core_fields extensions),
    deployment:
      ~w(blueprint_release build_identities eligibility effect_owner lifecycle tool_bindings host_bounds model_policy protocol_revision required_core_fields extensions)
  }

  @doc "Checks the host's required support and semantic rules over a checked artifact."
  @doc since: "1.7.0"
  @spec negotiate_checked(
          Blueprint.Checked.t() | Deployment.Checked.t(),
          StrictSupport.t(),
          Procedure.InventoryInputs.t() | nil
        ) :: {:ok, StrictOutcome.t()} | {:error, Error.t()}
  def negotiate_checked(%Blueprint.Checked{} = blueprint, support, procedure) do
    with {:ok, snapshot} <- Blueprint.snapshot(blueprint),
         do: negotiate_snapshot(snapshot, support, procedure)
  end

  def negotiate_checked(%Deployment.Checked{} = deployment, support, procedure) do
    with {:ok, snapshot} <- Deployment.snapshot(deployment),
         do: negotiate_snapshot(snapshot, support, procedure)
  end

  def negotiate_checked(_, _, _), do: strict_error(:invalid_type, [])

  @doc false
  @spec negotiate_snapshot(
          ArtifactSnapshot.t(),
          StrictSupport.t(),
          Procedure.InventoryInputs.t() | nil
        ) ::
          {:ok, StrictOutcome.t()} | {:error, Error.t()}
  def negotiate_snapshot(%ArtifactSnapshot{} = snapshot, %StrictSupport{} = support, procedure) do
    value = snapshot.value

    with :ok <- strict_support_shape(support),
         :ok <- require_revision(snapshot, support),
         {:ok, core_fields} <- strict_core_fields(snapshot, support),
         {:object, regions} <- member_of(value, "extensions"),
         :ok <- procedure_carrier_check(value, regions),
         :ok <- reserved_semantics_check(regions),
         :ok <- required_extensions_present(regions, support),
         {:ok, extensions, procedure_facts} <-
           strict_extensions(snapshot, regions, support, procedure),
         {:ok, eligibility} <- strict_eligibility(snapshot, support) do
      {:ok,
       %StrictOutcome{
         side: snapshot.kind,
         revision: snapshot.revision,
         core_fields: core_fields,
         extensions: extensions,
         eligibility: eligibility,
         procedure: procedure_facts
       }}
    end
  end

  def negotiate_snapshot(_, _, _), do: strict_error(:invalid_type, ["support"])

  @doc false
  @spec strict_support_shape(term()) :: :ok | {:error, Error.t()}
  def strict_support_shape(%StrictSupport{} = support) when map_size(support) == 7 do
    with true <- Projection.closed?(support, StrictSupport),
         true <-
           Projection.list_within?(support.revisions, 2) and
             unique?(support.revisions) and Enum.all?(support.revisions, &(&1 in [1, 2])),
         true <-
           names?(support.core_fields) and names?(support.required_core_fields) and
             names?(support.required_extensions),
         true <-
           is_map(support.extensions) and not is_struct(support.extensions) and
             map_size(support.extensions) <= 128,
         true <-
           is_map(support.eligibility) and not is_struct(support.eligibility) and
             map_size(support.eligibility) <= 3,
         :ok <- extension_rules_shape(support.extensions),
         :ok <- eligibility_rules_shape(support.eligibility) do
      :ok
    else
      {:error, _} = failure -> failure
      _ -> strict_error(:invalid_type, ["support"])
    end
  end

  def strict_support_shape(_), do: strict_error(:invalid_type, ["support"])

  defp names?(names) when is_list(names) and length(names) <= 128,
    do: unique?(names) and Enum.all?(names, &bounded_name?/1)

  defp names?(_), do: false

  defp bounded_name?(name),
    do: is_binary(name) and byte_size(name) in 1..512 and String.valid?(name)

  defp unique?(list), do: MapSet.size(MapSet.new(list)) == length(list)

  defp extension_rules_shape(rules) do
    Enum.find_value(Enum.sort(rules), :ok, fn
      {ns, %ExtensionRule{registration: %ExtensionRegistry{namespace: ns} = row} = rule} ->
        with true <- Projection.closed?(rule, ExtensionRule) and registration?(row),
             :ok <- exact_registration(row),
             true <- extension_terms?(rule) do
          nil
        else
          {:error, _} = failure -> failure
          _ -> strict_error(:invalid_type, ["support", "extensions"])
        end

      _ ->
        strict_error(:invalid_type, ["support", "extensions"])
    end)
  end

  defp registration?(row) do
    Projection.closed?(row, ExtensionRegistry) and bounded_name?(row.namespace) and
      bounded_name?(row.owner) and row.criticality in [:critical, :optional] and
      row.state in [:reserved, :active, :deprecated, :retired] and
      (is_nil(row.schema_digest) or match?({:ok, _}, Digest.from_tagged(row.schema_digest))) and
      federation_registration?(row)
  end

  defp federation_registration?(row) do
    (is_nil(row.a2a_uri) or bounded_name?(row.a2a_uri)) and
      (is_nil(row.promoted_at_revision) or
         (is_integer(row.promoted_at_revision) and
            row.promoted_at_revision in 1..9_007_199_254_740_991))
  end

  defp exact_registration(row) do
    subject = ["support", "extensions", row.namespace]

    case ExtensionRegistry.entry(row.namespace) do
      {:ok, compiled} when compiled.criticality != row.criticality ->
        strict_error(:extension_criticality_conflict, subject)

      {:ok, compiled} when compiled.schema_digest != row.schema_digest ->
        strict_error(:extension_schema_digest_mismatch, subject)

      _ ->
        :ok
    end
  end

  defp extension_terms?(%ExtensionRule{schema: nil, predicate: nil}), do: true

  defp extension_terms?(%ExtensionRule{schema: schema, predicate: predicate}),
    do: rule_terms?(schema, predicate)

  defp eligibility_rules_shape(rules) do
    Enum.find_value(Enum.sort(rules), :ok, fn {field, entries} ->
      if field not in [:owner, :beneficiary, :runtime_principal] or
           not Projection.list_within?(entries, 128) or
           not Enum.all?(entries, &valid_eligibility_rule?/1) or
           not unique?(Enum.map(entries, & &1.kind)) do
        strict_error(:invalid_type, ["support", "eligibility"])
      end
    end)
  end

  defp valid_eligibility_rule?(
         %SemanticRule{kind: kind, schema: schema, predicate: predicate} = row
       ),
       do:
         map_size(row) == 4 and bounded_name?(kind) and predicate != nil and
           rule_terms?(schema, predicate)

  defp valid_eligibility_rule?(_), do: false

  defp rule_terms?(schema, predicate) do
    match?({:ok, _}, Schema.parse(schema, Schema.dialect())) and
      (is_nil(predicate) or
         (Predicate.validate(predicate, ["body"]) == :ok and content_predicate?(predicate)))
  end

  defp content_predicate?(value) do
    case member_of(value, "op") do
      {:string, "and"} ->
        case member_of(value, "args") do
          {:array, [_ | _] = conjunction} -> Enum.all?(conjunction, &content_predicate?/1)
          _ -> false
        end

      {:string, op} when op in ~w(eq in lt lte gt gte) ->
        match?({:array, [{:string, "body"}, {:string, _} | _]}, member_of(value, "path"))

      _ ->
        false
    end
  end

  defp require_revision(snapshot, support) do
    if snapshot.revision in support.revisions,
      do: :ok,
      else: strict_error(:protocol_revision_unsupported, ["protocol_revision"])
  end

  defp strict_core_fields(snapshot, support) do
    value = snapshot.value
    {core, evidence} = @vocabularies[1][snapshot.kind]

    fields =
      (@mandatory[snapshot.kind] ++ support.required_core_fields ++ required_fields_of(value))
      |> Enum.uniq()
      |> Enum.sort()

    result =
      Enum.find_value(fields, :ok, fn name ->
        cond do
          name in evidence ->
            strict_error(:required_core_field_not_digest_covered, ["required_core_fields"])

          name not in core or name not in support.core_fields or is_nil(member_of(value, name)) ->
            strict_error(:required_core_field_unsupported, ["required_core_fields"])

          true ->
            nil
        end
      end)

    with :ok <- result, do: {:ok, fields}
  end

  defp required_extensions_present(regions, support) do
    available = region_namespaces(regions, "critical") ++ region_namespaces(regions, "optional")

    case Enum.find(Enum.sort(support.required_extensions), &(&1 not in available)) do
      nil -> :ok
      ns -> strict_error(:missing_required_field, ["extensions", ns])
    end
  end

  defp strict_extensions(snapshot, regions, posture, procedure) do
    rows = Map.new(posture.extensions, fn {ns, rule} -> {ns, rule.registration} end)

    schemas =
      for {ns, rule} <- posture.extensions,
          not is_nil(rule.schema),
          into: %{},
          do: {ns, rule.schema}

    support = %Support{registry: rows, schemas: schemas}

    entries =
      for kind <- ~w(critical optional),
          ns <- Enum.sort(region_namespaces(regions, kind)),
          do: {kind, ns}

    result =
      Enum.reduce_while(entries, {:ok, [], nil}, fn {kind, ns}, {:ok, facts, proc} ->
        body = region_body(regions, kind, ns)

        case strict_extension(snapshot, body, kind, ns, support, posture, procedure) do
          {:ok, fact, detail} ->
            {:cont, {:ok, [fact | facts], detail || proc}}

          {:error, %Error{} = error} ->
            {:halt, {:error, %{error | subject: ["extensions", kind, ns | error.subject]}}}
        end
      end)

    with {:ok, facts, proc} <- result,
         true <-
           is_nil(proc) == is_nil(procedure) or strict_error(:binding_incomplete, ["procedure"]) do
      {:ok, Enum.reverse(facts), proc}
    end
  end

  defp strict_extension(snapshot, body, "critical", ns, support, posture, procedure) do
    with {:ok, registration} <- resolve_entry(ns, support),
         :ok <- critical_state_check(registration),
         :ok <- criticality_check(registration, :critical),
         :ok <- critical_body_check(registration, body, support, ns),
         {:ok, semantic, proc} <- extension_semantics(snapshot, body, ns, posture, procedure) do
      {:ok,
       extension_fact(
         snapshot.kind,
         ns,
         registration,
         registration.schema_digest,
         semantic,
         :checked
       ), proc}
    else
      :error -> strict_error(:extension_unknown_critical, [])
      {:error, _} = failure -> failure
    end
  end

  defp strict_extension(snapshot, body, "optional", ns, support, posture, _procedure) do
    must_check? = ns in posture.required_extensions
    rule = Map.get(posture.extensions, ns)

    case {resolve_entry(ns, support), optional_judgment(ns, support)} do
      {{:ok, _entry}, {:error, _} = failure} ->
        failure

      {{:ok, entry}, _status} ->
        verify_optional(snapshot.kind, ns, entry, body, support, rule, must_check?)

      {:error, judgment} when judgment == {:quarantine} and not must_check? ->
        {:ok, extension_fact(snapshot.kind, ns, nil, nil, nil, :quarantined), nil}

      _ ->
        strict_error(:extension_schema_unavailable, [])
    end
  end

  defp verify_optional(side, ns, entry, body, support, rule, must_check?) do
    checked_schema? =
      entry.state in [:active, :deprecated] and
        match?(%ExtensionRule{schema: schema} when not is_nil(schema), rule)

    with {:ok, schema_digest} <- optional_schema(checked_schema?, entry, body, support, ns),
         {:ok, semantic} <- optional_semantics(checked_schema?, rule, body),
         true <-
           not must_check? or not is_nil(semantic) or
             strict_error(:extension_schema_unavailable, []) do
      disposition = if semantic, do: :checked, else: :retained
      {:ok, extension_fact(side, ns, entry, schema_digest, semantic, disposition), nil}
    end
  end

  defp optional_schema(false, _, _, _, _), do: {:ok, nil}

  defp optional_schema(true, entry, body, support, ns) do
    with :ok <- critical_body_check(entry, body, support, ns), do: {:ok, entry.schema_digest}
  end

  defp optional_semantics(true, %ExtensionRule{predicate: predicate} = rule, body)
       when not is_nil(predicate), do: apply_semantic_rule(rule, body)

  defp optional_semantics(_, _, _), do: {:ok, nil}

  defp extension_semantics(snapshot, body, ns, posture, procedure) do
    rule = Map.get(posture.extensions, ns)

    cond do
      ns == Procedure.namespace() and snapshot.kind == :deployment ->
        with {:ok, facts} <- Procedure.verify_inventory(snapshot, procedure),
             {:ok, semantic} <- optional_semantics(true, rule, body),
             do: {:ok, semantic || :procedure, facts}

      not is_nil(rule) and not is_nil(rule.predicate) ->
        with {:ok, digest} <- apply_semantic_rule(rule, body), do: {:ok, digest, nil}

      true ->
        strict_error(:extension_unknown_critical, [])
    end
  end

  defp extension_fact(side, ns, registration, schema, semantic, disposition) do
    state = if registration, do: registration.state, else: :unregistered

    notices =
      case state do
        :deprecated -> [:extension_deprecated]
        :retired -> [:extension_retired]
        state when state in [:unregistered, :reserved] -> [:extension_unknown_optional_retained]
        _ -> []
      end

    %ExtensionFact{
      side: side,
      namespace: ns,
      lifecycle: state,
      schema_digest: schema,
      semantic_rule: semantic,
      disposition: disposition,
      notices: notices
    }
  end

  defp strict_eligibility(%ArtifactSnapshot{kind: :blueprint}, _), do: {:ok, []}

  defp strict_eligibility(snapshot, support) do
    eligibility = member_of(snapshot.value, "eligibility")

    Enum.reduce_while([:beneficiary, :owner, :runtime_principal], {:ok, []}, fn field,
                                                                                {:ok, facts} ->
      subject = ["eligibility", Atom.to_string(field)]
      body = member_of(eligibility, Atom.to_string(field))

      with {:string, kind} <- member_of(body, "kind"),
           %SemanticRule{} = rule <-
             Enum.find(Map.get(support.eligibility, field, []), &(&1.kind == kind)),
           :ok <- Schema.validate_instance(rule.schema, body, Schema.dialect()),
           {:ok, digest} <- apply_semantic_rule(rule, body) do
        {:cont, {:ok, [%EligibilityFact{field: field, kind: kind, rule_digest: digest} | facts]}}
      else
        {:error, %Error{} = error} ->
          {:halt, {:error, %{error | subject: subject ++ error.subject}}}

        _ ->
          {:halt, strict_error(:invalid_constraint, subject ++ ["kind"])}
      end
    end)
    |> case do
      {:ok, facts} -> {:ok, Enum.reverse(facts)}
      failure -> failure
    end
  end

  defp apply_semantic_rule(rule, body) do
    case Predicate.evaluate(rule.predicate, %{"body" => body}) do
      {:ok, true} -> Projection.digest(:import_policy, rule)
      {:ok, false} -> strict_error(:invalid_constraint, ["semantic_rule"])
      failure -> failure
    end
  end

  defp strict_error(code, subject), do: {:error, %Error{code: code, subject: subject}}

  @spec negotiate(Blueprint.t() | Deployment.t() | Json.value(), Support.t()) ::
          {:ok, Outcome.t()} | {:error, AgentBlueprintProtocol.Error.t()}
  @doc """
  Checks an artifact against a consumer support posture.

  ## Example
      iex> with {:ok, blueprint} <- AgentBlueprintProtocol.Blueprint.decode(File.read!(Application.app_dir(:agent_blueprint_protocol, "priv/examples/echo-blueprint.json"))), support = %AgentBlueprintProtocol.Negotiation.Support{revisions: MapSet.new([1]), core_fields: MapSet.new([])}, do: match?({:ok, %AgentBlueprintProtocol.Negotiation.Outcome{}}, AgentBlueprintProtocol.Negotiation.negotiate(blueprint, support))
      true
  """
  @doc since: "1.0.0",
       deprecated:
         "Use negotiate_checked/3 for host-required support and semantics before the next major version."
  def negotiate(%Blueprint{} = blueprint, support),
    do: negotiate(Blueprint.to_value(blueprint), support)

  def negotiate(%Deployment{} = deployment, support),
    do: negotiate(Deployment.to_value(deployment), support)

  def negotiate(value, %Support{} = support) do
    # Revision stays FIRST (the pinned order; a max+1 artifact reports
    # its revision reason before any other defect, including an undecidable
    # kind); the vocabulary follows and feeds the fields check.
    with :ok <- support_shape(support),
         {:ok, _} <- Canonicalization.encode(value),
         {:ok, revision} <- revision_check(value, support),
         {:ok, vocabulary} <- vocabulary_of(value, Map.fetch!(@vocabularies, revision)),
         :ok <- required_fields_check(value, support, vocabulary),
         {:ok, extensions} <- extensions_check(value, support) do
      {:ok,
       %Outcome{
         protocol_revision: revision,
         required_core_fields: required_fields_of(value),
         critical_extensions: extensions.critical,
         optional_retained: extensions.retained,
         quarantined_extensions: extensions.quarantined,
         notices: extensions.notices
       }}
    end
  end

  def negotiate(_, _), do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

  defp support_shape(%Support{
         revisions: %MapSet{},
         core_fields: %MapSet{},
         registry: registry,
         schemas: schemas
       })
       when is_map(registry) and is_map(schemas), do: :ok

  defp support_shape(_), do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

  # The artifact kind resolves through MACHINERY only (content
  # digests are protocol machinery): which digest member the value carries
  # selects the vocabulary the required-fields checks run against. Neither
  # member is an absent-machinery deny; both is an undecidable kind.
  defp vocabulary_of(value, vocabulary) do
    deployment = member_of(value, "deployment_digest")
    blueprint = member_of(value, "content_digest")

    cond do
      tagged_string?(deployment) and tagged_string?(blueprint) ->
        {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

      tagged_string?(deployment) ->
        {:ok, vocabulary.deployment}

      tagged_string?(blueprint) ->
        {:ok, vocabulary.blueprint}

      # A present-but-malformed digest member is malformed machinery (the
      # same wrong-tag convention as every other machinery member), and an
      # absent one is the missing-machinery deny.
      deployment != nil or blueprint != nil ->
        {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

      true ->
        {:error, %AgentBlueprintProtocol.Error{code: :missing_required_field}}
    end
  end

  defp tagged_string?(value), do: match?({:string, _tagged}, value)

  # ---- revision (first in the pinned order) -----------------------------------

  defp revision_check(value, support) do
    case member_of(value, "protocol_revision") do
      {:integer, revision} when is_integer(revision) -> revision_verdict(revision, support)
      nil -> {:error, %AgentBlueprintProtocol.Error{code: :missing_required_field}}
      _malformed_tag -> {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}
    end
  end

  defp revision_verdict(revision, support) do
    implemented? = Map.has_key?(@vocabularies, revision)

    cond do
      revision < 1 ->
        {:error, %AgentBlueprintProtocol.Error{code: :invalid_constraint}}

      not implemented? or not MapSet.member?(support.revisions, revision) ->
        {:error,
         %AgentBlueprintProtocol.Error{
           code: :protocol_revision_unsupported,
           subject: ["protocol_revision"]
         }}

      true ->
        {:ok, revision}
    end
  end

  # ---- required_core_fields (second) --------------------------------------------

  defp required_fields_check(value, support, vocabulary) do
    case member_of(value, "required_core_fields") do
      {:array, items} ->
        Enum.find_value(items, :ok, fn
          {:string, name} -> field_judgment(name, support, vocabulary)
          _malformed -> {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}
        end)
        |> case do
          :ok -> :ok
          {:error, _reason} = error -> error
        end

      nil ->
        {:error, %AgentBlueprintProtocol.Error{code: :missing_required_field}}

      _malformed ->
        {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}
    end
  end

  defp field_judgment(name, support, {core_members, evidence_members}) do
    cond do
      name not in core_members ->
        {:error,
         %AgentBlueprintProtocol.Error{
           code: :required_core_field_unsupported,
           subject: ["required_core_fields"]
         }}

      name in evidence_members ->
        {:error,
         %AgentBlueprintProtocol.Error{
           code: :required_core_field_not_digest_covered,
           subject: ["required_core_fields"]
         }}

      not MapSet.member?(support.core_fields, name) ->
        {:error,
         %AgentBlueprintProtocol.Error{
           code: :required_core_field_unsupported,
           subject: ["required_core_fields"]
         }}

      true ->
        nil
    end
  end

  defp required_fields_of(value) do
    {:array, items} = member_of(value, "required_core_fields")
    for {:string, name} <- items, do: name
  end

  # ---- extensions (third) ---------------------------------------------------------

  defp extensions_check(value, support) do
    case member_of(value, "extensions") do
      {:object, regions} ->
        with :ok <- regions_well_formed(regions),
             :ok <- procedure_carrier_check(value, regions) do
          critical = region_namespaces(regions, "critical")
          optional = region_namespaces(regions, "optional")
          extensions_flow(regions, critical, optional, support)
        end

      nil ->
        {:error, %AgentBlueprintProtocol.Error{code: :missing_required_field}}

      _malformed ->
        {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}
    end
  end

  # Procedure meaning is enforced only by Deployment binding, never Blueprint.
  # Check both regions before lifecycle or criticality can accept or reclassify it.
  defp procedure_carrier_check(value, regions) do
    namespaces = region_namespaces(regions, "critical") ++ region_namespaces(regions, "optional")

    if tagged_string?(member_of(value, "content_digest")) and
         "io.github.baselabs/procedure" in namespaces do
      {:error,
       %AgentBlueprintProtocol.Error{code: :extension_payload_forbidden, subject: ["extensions"]}}
    else
      :ok
    end
  end

  # Both regions present, both objects; anything else is malformed
  # machinery (untrusted bytes reach negotiate BEFORE from_value's shape
  # validation, so the typed deny is load-bearing here).
  defp regions_well_formed(regions) do
    names = Enum.map(regions, fn {name, _} -> name end)

    if Enum.sort(names) == ["critical", "optional"] and
         Enum.all?(regions, fn {_n, v} -> match?({:object, _}, v) end) do
      :ok
    else
      {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}
    end
  end

  defp extensions_flow(regions, critical, optional, support) do
    with :ok <- reserved_semantics_check(regions),
         {:ok, acc} <-
           walk_critical(critical, regions, support, %{
             critical: [],
             retained: [],
             quarantined: [],
             notices: []
           }),
         {:ok, acc} <- walk_optional(optional, regions, support, acc) do
      # Wire order for the mirror: the walkers prepend, so reverse the
      # accumulators once at the boundary.
      {:ok,
       %{
         acc
         | critical: Enum.reverse(acc.critical),
           retained: Enum.reverse(acc.retained),
           quarantined: Enum.reverse(acc.quarantined),
           notices: Enum.reverse(acc.notices)
       }}
    end
  end

  defp region_namespaces(regions, name) do
    for {^name, {:object, namespaces}} <- List.wrap(List.keyfind(regions, name, 0)),
        {ns, _body} <- namespaces,
        do: ns
  end

  defp region_body(regions, name, namespace) do
    {^name, {:object, namespaces}} = List.keyfind(regions, name, 0)
    {^namespace, body} = List.keyfind(namespaces, namespace, 0)
    body
  end

  # The host-pinned view is LIFECYCLE-ONLY over compiled entries: state may
  # be supplied (the pinning posture and the test seam), but criticality
  # and the schema digest pin are the registry's alone; a host cannot
  # re-classify or re-pin what the release compiled in. Entries for
  # third-party namespaces the registry does not carry pass through as given.
  defp resolve_entry(namespace, support) do
    case Map.fetch(support.registry, namespace) do
      {:ok, override} ->
        case compiled_or_self(namespace, override) do
          {:ok, entry} -> {:ok, entry}
          :malformed_override -> ExtensionRegistry.entry(namespace)
        end

      :error ->
        ExtensionRegistry.entry(namespace)
    end
  end

  # A malformed host override (not an entry struct, or out-of-vocabulary
  # atoms) falls back to the compiled entry; the host's own config error
  # must never raise the gate.
  defp compiled_or_self(namespace, %ExtensionRegistry{} = override) do
    if override.criticality in [:critical, :optional] and
         override.state in [:reserved, :active, :deprecated, :retired] do
      override_entry(namespace, override)
    else
      :malformed_override
    end
  end

  defp compiled_or_self(_namespace, _not_an_entry), do: :malformed_override

  defp override_entry(namespace, override) do
    case ExtensionRegistry.entry(namespace) do
      {:ok, compiled} -> {:ok, %{compiled | state: override.state}}
      :error -> protocol_owned_override(namespace, override)
    end
  end

  defp protocol_owned_override(namespace, override) do
    if String.starts_with?(namespace, ["io.github.baselabs/", "io.github.baselabs."]),
      do: :malformed_override,
      else: {:ok, override}
  end

  defp walk_critical([], _regions, _support, acc), do: {:ok, acc}

  defp walk_critical([ns | rest], regions, support, acc) do
    case critical_judgment(ns, regions, support) do
      :ok -> walk_critical(rest, regions, support, %{acc | critical: [ns | acc.critical]})
      {:deprecated, :ok} -> walk_critical(rest, regions, support, deprecated_notice(ns, acc))
      {:error, _reason} = error -> error
    end
  end

  defp critical_judgment(ns, regions, support) do
    case resolve_entry(ns, support) do
      :error ->
        {:error, %AgentBlueprintProtocol.Error{code: :extension_unknown_critical}}

      {:ok, entry} ->
        critical_body_judgment(ns, entry, regions, support)
    end
  end

  defp critical_body_judgment(ns, entry, regions, support) do
    with :ok <- critical_state_check(entry),
         :ok <- criticality_check(entry, :critical),
         body = region_body(regions, "critical", ns),
         :ok <- critical_body_check(entry, body, support, ns) do
      case entry.state do
        :deprecated -> {:deprecated, :ok}
        _live -> :ok
      end
    end
  end

  defp deprecated_notice(ns, acc) do
    %{
      acc
      | critical: [ns | acc.critical],
        notices: [:extension_deprecated | acc.notices]
    }
  end

  defp walk_optional([], _regions, _support, acc), do: {:ok, acc}

  defp walk_optional([ns | rest], regions, support, acc) do
    case optional_judgment(ns, support) do
      {:retain, notice} ->
        acc = %{acc | retained: [ns | acc.retained], notices: [notice | acc.notices]}
        walk_optional(rest, regions, support, acc)

      :ok ->
        walk_optional(rest, regions, support, %{acc | retained: [ns | acc.retained]})

      {:quarantine} ->
        acc = %{
          acc
          | quarantined: [ns | acc.quarantined],
            notices: [:extension_unknown_optional_retained | acc.notices]
        }

        walk_optional(rest, regions, support, acc)

      {:error, _reason} = error ->
        error
    end
  end

  # Held and dead labels do not enforce criticality at the optional
  # position; old artifacts retain regardless of classification.
  defp optional_judgment(ns, support) do
    case resolve_entry(ns, support) do
      :error ->
        {:quarantine}

      {:ok, entry} ->
        optional_state_judgment(entry)
    end
  end

  defp optional_state_judgment(entry) do
    case entry.state do
      :retired -> {:retain, :extension_retired}
      s when s in [:reserved, :unknown] -> {:retain, :extension_unknown_optional_retained}
      :deprecated -> deprecated_optional(entry)
      :active -> criticality_check(entry, :optional)
    end
  end

  defp deprecated_optional(entry) do
    case criticality_check(entry, :optional) do
      :ok -> {:retain, :extension_deprecated}
      error -> error
    end
  end

  # Criticality match governs LIVE states only (active/deprecated): the
  # deprecated x mismatch cell is conflict-deny, not notice. Held and dead
  # labels do not enforce criticality; denying old artifacts over a
  # retired namespace's classification would freeze the registry.
  defp criticality_check(entry, position) do
    if entry.criticality == position,
      do: :ok,
      else: {:error, %AgentBlueprintProtocol.Error{code: :extension_criticality_conflict}}
  end

  defp critical_state_check(entry) do
    case entry.state do
      :retired -> {:error, %AgentBlueprintProtocol.Error{code: :extension_retired}}
      :reserved -> {:error, %AgentBlueprintProtocol.Error{code: :extension_unknown_critical}}
      _live -> :ok
    end
  end

  defp critical_body_check(entry, body, support, namespace) do
    with :ok <- schema_available(entry),
         {:ok, schema} <- schema_of(support, namespace),
         :ok <- digest_check(entry, schema) do
      Schema.validate_instance(schema, body, Schema.dialect())
    end
  end

  defp schema_available(entry) do
    if entry.schema_digest != nil,
      do: :ok,
      else: {:error, %AgentBlueprintProtocol.Error{code: :extension_schema_unavailable}}
  end

  defp schema_of(support, namespace) do
    case Map.fetch(support.schemas, namespace) do
      {:ok, schema} -> {:ok, schema}
      :error -> {:error, %AgentBlueprintProtocol.Error{code: :extension_schema_unavailable}}
    end
  end

  # The pin: JCS of the parsed document (Schema.parse keeps the document
  # verbatim in `.root`) under the extension-schema domain, the same
  # contract the registry author used.
  defp digest_check(entry, schema) do
    with {:ok, parsed} <- Schema.parse(schema, Schema.dialect()),
         {:ok, jcs} <- Canonicalization.encode(parsed.root) do
      tagged = Digest.to_tagged(Digest.hash(:extension_schema, jcs))

      if tagged == entry.schema_digest,
        do: :ok,
        else: {:error, %AgentBlueprintProtocol.Error{code: :extension_schema_digest_mismatch}}
    end
  end

  # ---- reserved-semantics denylist ---------------------------------------------------

  defp reserved_semantics_check(regions) do
    regions
    |> Enum.any?(fn {_name, {:object, namespaces}} ->
      Enum.any?(namespaces, fn {_ns, body} -> bound_shaped_name?(body) end)
    end)
    |> then(fn found ->
      if found,
        do: {:error, %AgentBlueprintProtocol.Error{code: :extension_payload_forbidden}},
        else: :ok
    end)
  end

  defp bound_shaped_name?(value), do: bound_shaped_walk(value)

  defp bound_shaped_walk({:object, members}) when is_list(members) do
    Enum.any?(members, fn {name, value} ->
      MapSet.member?(@reserved_names, reserved_shape(name)) or bound_shaped_walk(value)
    end)
  end

  defp bound_shaped_walk({:array, items}) when is_list(items),
    do: Enum.any?(items, &bound_shaped_walk/1)

  defp bound_shaped_walk(_leaf), do: false

  # ---- shared member access -----------------------------------------------------------

  defp member_of({:object, members}, name) do
    case List.keyfind(members, name, 0) do
      {^name, value} -> value
      nil -> nil
    end
  end

  defp member_of(_other, _name), do: nil
end
