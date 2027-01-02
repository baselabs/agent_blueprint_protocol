# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.Reconcile do
  @moduledoc """
  Checks a Blueprint and Deployment against a host import policy.

  For `strict_import/3`, supply checked artifacts, independent signer pins, a release rule,
  lifecycle records, a clock, timestamped observations, and any permitted omissions.
  Read and retain the scope with `scope/1`. Use it to obtain `evidence/2` or check
  a call before sending and after it returns. Authorization stays separate.

  ## Permissive reconciliation

  The existing `reconcile/3` accepts decoded artifacts and returns `Evidence`.
  It leaves lifecycle and signature time judgments to the host.

  ## Example

  ```elixir
  {:ok, blueprint} =
    AgentBlueprintProtocol.Blueprint.decode(
      File.read!(Application.app_dir(:agent_blueprint_protocol, "priv/examples/echo-blueprint.json"))
    )
  {:ok, deployment} =
    AgentBlueprintProtocol.Deployment.decode(
      File.read!(Application.app_dir(:agent_blueprint_protocol, "priv/examples/echo-deployment.json"))
    )
  {:ok, host_bounds} = AgentBlueprintProtocol.BoundsAlgebra.from_deployment(deployment)
  support = %AgentBlueprintProtocol.Negotiation.Support{revisions: MapSet.new([1]), core_fields: MapSet.new([])}
  inputs = %AgentBlueprintProtocol.Reconcile.Inputs{
    host_bounds: host_bounds,
    support: support,
    keys: [],
    protected_clamp: :acknowledge,
    observations: %AgentBlueprintProtocol.Deployment.Observations{}
  }
  match?(
    {:ok, %AgentBlueprintProtocol.Evidence{}},
    AgentBlueprintProtocol.reconcile(blueprint, deployment, inputs)
  )
  ```
  """
  @moduledoc since: "1.0.0"

  alias AgentBlueprintProtocol.{
    Blueprint,
    BoundsAlgebra,
    Deployment,
    Digest,
    Error,
    Evidence,
    Extension,
    Negotiation,
    Portability,
    Registry,
    Signature
  }

  alias AgentBlueprintProtocol.BoundsAlgebra.{BoundSet, ClampEvidence, Result, Sources}
  alias AgentBlueprintProtocol.Deployment.Observations
  alias AgentBlueprintProtocol.Negotiation.Support
  alias AgentBlueprintProtocol.Reconcile.Strict
  alias AgentBlueprintProtocol.Signature.PublicKey

  defmodule SignerRequirement do
    @moduledoc "The independent signer scope and verification keys pinned for one artifact. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @enforce_keys [:signer_scope, :keys, :required, :additional]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            signer_scope: binary(),
            keys: [AgentBlueprintProtocol.Signature.ScopedKey.t()],
            required: [Digest.t(), ...],
            additional: [Digest.t()]
          }
  end

  defmodule ReleaseRule do
    @moduledoc "A minimum release or an exact content pin for one Blueprint and publisher. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @enforce_keys [:kind, :publisher, :blueprint_id, :release_number]
    defstruct @enforce_keys ++ [:content_digest]

    @type t :: %__MODULE__{
            kind: :minimum | :exact,
            publisher: binary(),
            blueprint_id: binary(),
            release_number: pos_integer(),
            content_digest: Digest.t() | nil
          }
  end

  defmodule Skip do
    @moduledoc "One precisely identified check and why it did not run. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @type key ::
            {:received_bytes, :blueprint | :deployment}
            | {:descriptor_observation | :schema_observation | :observation_freshness, binary()}
            | {:installed_builds, :deployment}
            | {:optional_extension, :blueprint | :deployment, binary()}

    @enforce_keys [:check, :reason]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            check: key(),
            reason:
              :encoded_draft | :missing_observation | :payload_retained | :payload_quarantined
          }
  end

  defmodule TimeLimits do
    @moduledoc "The maximum ages of host snapshots, signed times and observations. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @enforce_keys [:lifecycle, :signature, :attestation, :observation]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            lifecycle: non_neg_integer(),
            signature: non_neg_integer(),
            attestation: non_neg_integer(),
            observation: non_neg_integer()
          }
  end

  defmodule Policy do
    @moduledoc "Stable host rules for a strict import. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @enforce_keys [
      :name,
      :blueprint_signers,
      :deployment_signers,
      :release,
      :blueprint_support,
      :deployment_support,
      :required_operations,
      :skippable,
      :host_bounds,
      :protected_clamp,
      :maximum_impact,
      :time_limits,
      :recovery_profiles
    ]
    defstruct @enforce_keys

    @type impact :: :ordinary | :money | :authority | :secret
    @type t :: %__MODULE__{
            name: binary(),
            blueprint_signers: SignerRequirement.t(),
            deployment_signers: SignerRequirement.t(),
            release: ReleaseRule.t(),
            blueprint_support: Negotiation.StrictSupport.t(),
            deployment_support: Negotiation.StrictSupport.t(),
            required_operations: [binary()],
            skippable: [Skip.key()],
            host_bounds: BoundSet.t(),
            protected_clamp: :deny | :acknowledge,
            maximum_impact: impact(),
            time_limits: TimeLimits.t(),
            recovery_profiles: %{optional(binary()) => Digest.t()}
          }
  end

  defmodule ArtifactIdentity do
    @moduledoc "The content, full snapshot and byte source of an artifact. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @enforce_keys [:content_digest, :snapshot_digest, :source]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            content_digest: Digest.t(),
            snapshot_digest: Digest.t(),
            source: :received_bytes | :encoded_draft
          }
  end

  defmodule Scope do
    @moduledoc "The artifact, policy and input identities a host retains after its own import. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @enforce_keys [:blueprint, :deployment, :policy_digest, :input_digest]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            blueprint: ArtifactIdentity.t(),
            deployment: ArtifactIdentity.t(),
            policy_digest: Digest.t(),
            input_digest: Digest.t()
          }
  end

  defmodule Lifecycle do
    @moduledoc "The host's timed snapshot of artifact and signing-key states. Authorization stays separate."
    @moduledoc since: "1.7.0"

    defmodule Artifact do
      @moduledoc "The observed state of one artifact under a signer scope. Authorization stays separate."
      @moduledoc since: "1.7.0"
      @enforce_keys [:side, :signer_scope, :digest, :state]
      defstruct @enforce_keys

      @type t :: %__MODULE__{
              side: :blueprint | :deployment,
              signer_scope: binary(),
              digest: Digest.t(),
              state: :active | :draft | :retired | :revoked
            }
    end

    defmodule Key do
      @moduledoc "The observed state and inclusive validity interval of a scoped key. Authorization stays separate."
      @moduledoc since: "1.7.0"
      @enforce_keys [:purpose, :signer_scope, :fingerprint, :state, :not_before, :not_after]
      defstruct @enforce_keys

      @type t :: %__MODULE__{
              purpose: :blueprint | :deployment,
              signer_scope: binary(),
              fingerprint: Digest.t(),
              state: :active | :revoked | :retired,
              not_before: integer(),
              not_after: integer()
            }
    end

    @enforce_keys [:observed_at, :valid_until, :artifacts, :keys]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            observed_at: integer(),
            valid_until: integer(),
            artifacts: [Artifact.t()],
            keys: [Key.t()]
          }
  end

  defmodule LifecycleFacts do
    @moduledoc "The artifact and key states compared at the supplied clock. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @enforce_keys [:clock, :observed_at, :valid_until, :artifacts, :keys]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            clock: integer(),
            observed_at: integer(),
            valid_until: integer(),
            artifacts: [Lifecycle.Artifact.t()],
            keys: [Lifecycle.Key.t()]
          }
  end

  defmodule Observation do
    @moduledoc "A timestamped adapter observation tied to one Deployment binding. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @enforce_keys [:deployment_digest, :operation, :adapter, :observed_at]
    defstruct @enforce_keys ++ [:descriptor_digest, :argument_schema, :result_schema]

    @type t :: %__MODULE__{
            deployment_digest: Digest.t(),
            operation: binary(),
            adapter: binary(),
            observed_at: integer(),
            descriptor_digest: Digest.t() | nil,
            argument_schema: AgentBlueprintProtocol.Json.value() | nil,
            result_schema: AgentBlueprintProtocol.Json.value() | nil
          }
  end

  defmodule InstalledBuilds do
    @moduledoc "The timestamped build identities observed for one Deployment. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @enforce_keys [:deployment_digest, :observed_at, :builds]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            deployment_digest: Digest.t(),
            observed_at: integer(),
            builds: [AgentBlueprintProtocol.Compatibility.build_identity()]
          }
  end

  defmodule RecoveryObservation do
    @moduledoc "A timestamped observation of the recovery interface for one bound mutation. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @enforce_keys [
      :deployment_digest,
      :operation,
      :adapter,
      :effect_owner_adapter,
      :observed_at,
      :build,
      :interface_digest,
      :status_lookup
    ]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            deployment_digest: Digest.t(),
            operation: binary(),
            adapter: binary(),
            effect_owner_adapter: binary(),
            observed_at: integer(),
            build: AgentBlueprintProtocol.Compatibility.build_identity(),
            interface_digest: Digest.t(),
            status_lookup: :observed | :unsupported | :indeterminate
          }
  end

  defmodule RecoveryFacts do
    @moduledoc "The build and effect-owner adapter independently matched for one recovery observation. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @enforce_keys [
      :operation,
      :observed_at,
      :effect_owner_adapter,
      :build,
      :interface_digest,
      :effect_owner_check,
      :build_check
    ]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            operation: binary(),
            observed_at: integer(),
            effect_owner_adapter: binary(),
            build: AgentBlueprintProtocol.Compatibility.build_identity(),
            interface_digest: Digest.t(),
            effect_owner_check: :matched,
            build_check: :matched
          }
  end

  defmodule CheckedImport do
    @moduledoc "A bounded, replayable strict import recipe. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @enforce_keys [:blueprint, :deployment, :inputs]
    defstruct @enforce_keys

    @opaque t :: %__MODULE__{
              blueprint: Blueprint.Checked.t(),
              deployment: Deployment.Checked.t(),
              inputs: AgentBlueprintProtocol.Reconcile.StrictInputs.t()
            }
  end

  defmodule ImportEvidence do
    @moduledoc "The scope, executed checks and acknowledged omissions of a strict import. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @enforce_keys [
      :scope,
      :signatures,
      :negotiation,
      :release,
      :binding,
      :procedure,
      :bounds,
      :lifecycle,
      :acknowledgments,
      :not_verified
    ]
    defstruct @enforce_keys

    @type host_fact ::
            :tenancy
            | :live_policy
            | :authority
            | :effect_ownership
            | :execution
            | :billing
            | :evaluation_truth
            | :signature_created_at

    @type t :: %__MODULE__{
            scope: Scope.t(),
            signatures: [Signature.Verified.t()],
            negotiation: [Negotiation.StrictOutcome.t()],
            release: ReleaseRule.t(),
            binding: Deployment.BindingFacts.t(),
            procedure: AgentBlueprintProtocol.Procedure.InventoryFacts.t() | nil,
            bounds: Result.t(),
            lifecycle: LifecycleFacts.t(),
            acknowledgments: [Skip.t()],
            not_verified: [host_fact()]
          }
  end

  defmodule Inputs do
    @moduledoc """
    This struct carries the host inputs used by reconcile.

    Use it when assembling values for a reconcile call.

    This module does not authorize operations.

    Supply all thirteen bounds in the host set. The
    [host integration guide](../../documentation/how-to/host-integration.md)
    shows the full input construction and when to supply procedure inputs.
    """
    @moduledoc since: "1.0.0"

    defstruct [:host_bounds, :support, :keys, :protected_clamp, :observations, :procedure]

    @typedoc """
    The public data type for AgentBlueprintProtocol.Reconcile.Inputs.

    **Deprecated shape.** Before the next major version, use strict import inputs that carry
    the host policy, clock, lifecycle snapshot, and scoped observations.
    """
    @type t :: %__MODULE__{
            host_bounds: BoundSet.t(),
            support: Support.t(),
            keys: [PublicKey.t()],
            protected_clamp: :deny | :acknowledge,
            observations: Observations.t(),
            procedure: AgentBlueprintProtocol.Procedure.Inputs.t() | nil
          }
  end

  @postures [:deny, :acknowledge]

  defmodule StrictInputs do
    @moduledoc "Host policy, clock, lifecycle and observations supplied to strict import. Authorization stays separate."
    @moduledoc since: "1.7.0"

    defstruct [
      :policy,
      :clock,
      :lifecycle,
      :installed_builds,
      :procedure,
      binding_observations: [],
      recovery: [],
      acknowledgments: []
    ]

    @type t :: %__MODULE__{
            procedure: AgentBlueprintProtocol.Procedure.InventoryInputs.t() | nil,
            policy: Policy.t(),
            clock: non_neg_integer(),
            lifecycle: Lifecycle.t(),
            installed_builds: InstalledBuilds.t() | nil,
            binding_observations: [Observation.t()],
            recovery: [RecoveryObservation.t()],
            acknowledgments: [Skip.t()]
          }
  end

  @doc "Checks a Blueprint and Deployment under the supplied strict import policy."
  @doc since: "1.7.0"
  @spec strict_import(Blueprint.Checked.t(), Deployment.Checked.t(), StrictInputs.t()) ::
          {:ok, CheckedImport.t()} | {:error, Error.t()}
  def strict_import(blueprint, deployment, inputs) do
    with {:ok, _verified} <-
           Strict.run(blueprint, deployment, inputs) do
      {:ok, %CheckedImport{blueprint: blueprint, deployment: deployment, inputs: inputs}}
    end
  end

  @doc "Reads the scope of a strict import the host just performed."
  @doc since: "1.7.0"
  @spec scope(CheckedImport.t()) :: {:ok, Scope.t()} | {:error, Error.t()}
  def scope(checked) do
    with {:ok, state} <- Strict.replay(checked),
         do: {:ok, state.evidence.scope}
  end

  @doc "Replays the checked import and compares the host's independently held scope."
  @doc since: "1.7.0"
  @spec evidence(CheckedImport.t(), Scope.t()) :: {:ok, ImportEvidence.t()} | {:error, Error.t()}
  def evidence(checked, scope) do
    with {:ok, state} <- Strict.replay(checked, scope),
         do: {:ok, state.evidence}
  end

  defmodule CallContext do
    @moduledoc "The independently held import scope and current lifecycle observation. Authorization stays separate."
    @moduledoc since: "1.7.0"
    @enforce_keys [:scope, :clock, :lifecycle]
    defstruct @enforce_keys

    @type t :: %__MODULE__{scope: Scope.t(), clock: integer(), lifecycle: Lifecycle.t()}
  end

  defmodule Call do
    @moduledoc "One proposed or returned call with exact operation and artifact identities. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @enforce_keys [
      :phase,
      :id,
      :blueprint_digest,
      :deployment_digest,
      :operation,
      :kind,
      :adapter,
      :descriptor_digest,
      :schema_digest,
      :impact,
      :maximum_impact,
      :classification,
      :classification_ceiling,
      :disclosure_ceiling,
      :argument_bytes
    ]
    defstruct @enforce_keys ++
                [
                  :effect_owner_adapter,
                  :recovery_interface_digest,
                  :attempt,
                  :execution_boundary,
                  :result_bytes,
                  :result_classification,
                  :expected_commitment
                ]

    @type classification :: %{
            ordinal: :public | :internal | :confidential | :restricted,
            markers: MapSet.t(:pci | :phi)
          }
    @type t :: %__MODULE__{
            phase: :before_send | :returned,
            id: binary(),
            blueprint_digest: Digest.t(),
            deployment_digest: Digest.t(),
            operation: binary(),
            kind: binary(),
            adapter: binary(),
            descriptor_digest: Digest.t(),
            schema_digest: Digest.t(),
            impact: Policy.impact(),
            maximum_impact: Policy.impact(),
            classification: classification(),
            classification_ceiling: classification(),
            disclosure_ceiling: :none | :summary | :detail | :full,
            argument_bytes: binary(),
            effect_owner_adapter: binary() | nil,
            recovery_interface_digest: Digest.t() | nil,
            attempt: binary() | nil,
            execution_boundary: binary() | nil,
            result_bytes: binary() | nil,
            result_classification: classification() | nil,
            expected_commitment: Digest.t() | nil
          }
  end

  defmodule CallFacts do
    @moduledoc "The checked call phase, schema comparisons and effective obligations. Authorization stays separate."
    @moduledoc since: "1.7.0"
    @enforce_keys [
      :phase,
      :operation,
      :maximum_impact,
      :bounds,
      :argument_digest,
      :commitment,
      :result_digest,
      :limitations,
      :recovery
    ]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            phase: :before_send | :returned,
            operation: binary(),
            maximum_impact: Policy.impact(),
            bounds: BoundSet.t(),
            argument_digest: Digest.t(),
            commitment: Digest.t(),
            result_digest: Digest.t() | nil,
            limitations: [binary()],
            recovery: RecoveryFacts.t() | nil
          }
  end

  defmodule RunUse do
    @moduledoc "Current host-observed structure of one run. Authorization stays separate."
    @moduledoc since: "1.7.0"
    @enforce_keys [:attempts, :concurrency, :children, :descendants, :depth, :elapsed_ms]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            attempts: non_neg_integer(),
            concurrency: non_neg_integer(),
            children: non_neg_integer(),
            descendants: non_neg_integer(),
            depth: non_neg_integer(),
            elapsed_ms: non_neg_integer()
          }
  end

  defmodule RunStep do
    @moduledoc "A proposed structural step and the host's current elapsed time. Authorization stays separate."
    @moduledoc since: "1.7.0"
    @enforce_keys [:kind, :elapsed_ms]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            kind: :attempt | :child | :child_attempt,
            elapsed_ms: non_neg_integer()
          }
  end

  defmodule RunFacts do
    @moduledoc "The six observed and projected values compared with their limits. Authorization stays separate."
    @moduledoc since: "1.7.0"
    @enforce_keys [:observed, :projected, :limits]
    defstruct @enforce_keys

    @type t :: %__MODULE__{observed: RunUse.t(), projected: RunUse.t(), limits: RunUse.t()}
  end

  defmodule ModelCall do
    @moduledoc "The model role and per-call token and cost maxima for one call. Authorization stays separate."
    @moduledoc since: "1.7.0"
    @enforce_keys [:model_role, :max_tokens, :max_cost]
    defstruct @enforce_keys

    @type cost :: %{amount: non_neg_integer(), currency: binary()}
    @type t :: %__MODULE__{model_role: binary(), max_tokens: pos_integer(), max_cost: cost()}
  end

  defmodule ModelCallFacts do
    @moduledoc "The model role, compared per-call maxima and policy limits. Authorization stays separate."
    @moduledoc since: "1.7.0"
    @enforce_keys [:deployment_digest, :declared, :limits]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            deployment_digest: Digest.t(),
            declared: ModelCall.t(),
            limits: ModelCall.t()
          }
  end

  @doc "Checks the operation, arguments or result, and current facts for one call."
  @doc since: "1.7.0"
  @spec call_check(CheckedImport.t(), CallContext.t(), Call.t()) ::
          {:ok, CallFacts.t()} | {:error, Error.t()}
  defdelegate call_check(checked, context, call), to: AgentBlueprintProtocol.Reconcile.Calls

  @doc "Compares one proposed step's six structural dimensions with the imported limits."
  @doc since: "1.7.0"
  @spec check_run_limits(CheckedImport.t(), CallContext.t(), RunUse.t(), RunStep.t()) ::
          {:ok, RunFacts.t()} | {:error, Error.t()}
  defdelegate check_run_limits(checked, context, observed, step),
    to: AgentBlueprintProtocol.Reconcile.Calls

  @doc "Checks one call's model role and per-call maxima against the revision 2 model policy."
  @doc since: "1.7.0"
  @spec check_model_call(CheckedImport.t(), CallContext.t(), ModelCall.t()) ::
          {:ok, ModelCallFacts.t()} | {:error, Error.t()}
  defdelegate check_model_call(checked, context, call), to: AgentBlueprintProtocol.Reconcile.Calls

  @spec reconcile(Blueprint.t(), Deployment.t(), Inputs.t()) ::
          {:ok, Evidence.t()} | {:error, Error.t()}
  @doc """
  Runs the composed verification pass for a Blueprint and Deployment pair.

  ## Example

  ```elixir
  match?(
    {:error, %AgentBlueprintProtocol.Error{}},
    AgentBlueprintProtocol.Reconcile.reconcile(nil, nil, nil)
  )
  ```
  """
  @doc since: "1.0.0",
       deprecated:
         "Use strict_import/3 to enforce host import policy before the next major version."
  def reconcile(%Blueprint{} = blueprint, %Deployment{} = deployment, %Inputs{} = inputs) do
    with :ok <- check_inputs(inputs) do
      run_stages(blueprint, deployment, inputs)
    end
  end

  def reconcile(%Blueprint{}, %Deployment{}, _),
    do: {:error, %Error{code: :invalid_type, subject: ["inputs"]}}

  def reconcile(%Blueprint{}, _, _),
    do: {:error, %Error{code: :invalid_type, subject: ["deployment"]}}

  def reconcile(_, _, _), do: {:error, %Error{code: :invalid_type, subject: ["blueprint"]}}

  defp check_inputs(%Inputs{} = inputs) do
    with :ok <- struct_field(inputs, :support, Support, "support"),
         :ok <- struct_field(inputs, :observations, Observations, "observations"),
         :ok <- struct_field(inputs, :host_bounds, BoundSet, "host_bounds"),
         :ok <- keys_check(inputs.keys) do
      posture_check(inputs.protected_clamp)
    end
  end

  defp struct_field(inputs, field, module, name) do
    if is_struct(Map.get(inputs, field), module),
      do: :ok,
      else: {:error, %Error{code: :invalid_type, subject: ["inputs", name]}}
  end

  defp keys_check(keys) when is_list(keys) do
    case invalid_key_index(keys, 0) do
      nil -> :ok
      index -> {:error, %Error{code: :invalid_type, subject: ["inputs", "keys", index]}}
    end
  end

  defp keys_check(_), do: {:error, %Error{code: :invalid_type, subject: ["inputs", "keys"]}}

  defp invalid_key_index([], _index), do: nil
  defp invalid_key_index([%PublicKey{} | rest], index), do: invalid_key_index(rest, index + 1)
  defp invalid_key_index(_, index), do: index

  defp posture_check(posture) when posture in @postures, do: :ok

  defp posture_check(_),
    do: {:error, %Error{code: :invalid_type, subject: ["inputs", "protected_clamp"]}}

  # ---- the staged pipeline -------------------------------------------------------------

  defp run_stages(blueprint, deployment, inputs) do
    with {:ok, canonical} <- stage_canonical(blueprint, deployment),
         {:ok, digest, bp_digest, dep_digest} <- stage_digest(blueprint, deployment),
         {:ok, negotiation, bp_outcome, dep_outcome} <-
           stage_negotiation(blueprint, deployment, inputs.support),
         {:ok, structure} <- stage_structure(blueprint, deployment),
         {:ok, portability} <- stage_portability(blueprint, deployment, bp_outcome, dep_outcome),
         {:ok, signatures} <-
           stage_signatures(blueprint, deployment, inputs.keys, bp_digest, dep_digest),
         {:ok, bind, procedure_unverified} <-
           stage_bind(deployment, blueprint, inputs.observations, inputs.procedure),
         {:ok, bounds, effective, clamps} <- stage_bounds(blueprint, deployment, inputs) do
      Evidence.build(
        protocol_revision: revision_of(blueprint),
        blueprint_digest: bp_digest,
        deployment_digest: dep_digest,
        checks:
          canonical ++
            digest ++ negotiation ++ structure ++ portability ++ signatures ++ bind ++ bounds,
        not_verified: procedure_unverified,
        effective_bounds: effective,
        clamps: clamps,
        optional_extensions_retained:
          Enum.uniq(bp_outcome.optional_retained ++ dep_outcome.optional_retained)
      )
    end
  end

  # The artifact ROOT must be an object before any member-reading stage
  # runs; the composed pass gates the root before reading artifact members.
  defp stage_canonical(blueprint, deployment) do
    with :ok <- object_root(Blueprint.to_value(blueprint), "blueprint"),
         {:ok, _} <- Blueprint.canonical_bytes(blueprint) |> typed("blueprint"),
         :ok <- object_root(Deployment.to_value(deployment), "deployment"),
         {:ok, _} <- Deployment.canonical_bytes(deployment) |> typed("deployment") do
      {:ok, [check(:canonical, "blueprint"), check(:canonical, "deployment")]}
    end
  end

  defp object_root({:object, members}, _subject) when is_list(members), do: :ok

  defp object_root(_forged, subject),
    do: {:error, %Error{code: :invalid_type, subject: [subject]}}

  defp stage_digest(blueprint, deployment) do
    with :ok <- Blueprint.verify_content_digest(blueprint) |> typed("blueprint"),
         :ok <- Deployment.verify_content_digest(deployment) |> typed("deployment"),
         %Digest{} = bp_digest <- Blueprint.content_digest(blueprint) |> digest_of("blueprint"),
         %Digest{} = dep_digest <-
           Deployment.content_digest(deployment) |> digest_of("deployment") do
      {:ok,
       [
         %{surface: :digest, subject: ["blueprint"], verified: true, detail: bp_digest},
         %{surface: :digest, subject: ["deployment"], verified: true, detail: dep_digest}
       ], bp_digest, dep_digest}
    end
  end

  defp stage_negotiation(blueprint, deployment, support) do
    with {:ok, bp_outcome} <- Negotiation.negotiate(blueprint, support) |> typed("blueprint"),
         {:ok, dep_outcome} <- Negotiation.negotiate(deployment, support) |> typed("deployment") do
      checks = [
        check(:negotiation, "blueprint"),
        check(:negotiation, "deployment")
      ]

      {:ok, checks ++ extension_checks(bp_outcome) ++ extension_checks(dep_outcome), bp_outcome,
       dep_outcome}
    end
  end

  defp extension_checks(outcome) do
    quarantined =
      Enum.map(outcome.quarantined_extensions, fn ns ->
        %{surface: :extensions, subject: [ns], verified: false, detail: :quarantined}
      end)

    retained =
      Enum.map(outcome.optional_retained, fn ns ->
        %{surface: :extensions, subject: [ns], verified: false, detail: :retained}
      end)

    quarantined ++ retained
  end

  defp stage_structure(blueprint, deployment) do
    with :ok <-
           Registry.validate(Blueprint.table(), Blueprint.to_value(blueprint))
           |> typed("blueprint"),
         :ok <-
           Registry.validate(Deployment.table(), Deployment.to_value(deployment))
           |> typed("deployment") do
      {:ok, [check(:structure, "blueprint"), check(:structure, "deployment")]}
    end
  end

  # The portability stage runs the DIRECT scans under the authored channel
  # re-derived from THIS import's negotiated critical extensions, NOT
  # `from_value/2` (its registry half would re-run `stage_structure`'s
  # checks, making that stage's guard unobservable). The per-position scan
  # MODES mirror each artifact's own decode-side composition exactly (the
  # F8 re-derivation): authored regions (blueprint schema documents and
  # predicate operands; deployment eligibility expressions) scan
  # names+exempting-values; the blueprint's five identifier member tables
  # scan exempting over their named members; every other position scans
  # strict; signature key_ids (the one free string inside evidence
  # members) scan strict. Unparseable signature entries are the registry
  # stage's deny, not this scan's.
  defp stage_portability(blueprint, deployment, bp_outcome, dep_outcome) do
    with :ok <-
           scan_artifact(
             Blueprint.to_value(blueprint),
             bp_outcome.critical_extensions,
             :blueprint
           )
           |> typed("blueprint"),
         :ok <-
           scan_artifact(
             Deployment.to_value(deployment),
             dep_outcome.critical_extensions,
             :deployment
           )
           |> typed("deployment") do
      {:ok, [check(:portability, "blueprint"), check(:portability, "deployment")]}
    end
  end

  @evidence_names ~w(signatures attestations content_digest deployment_digest)

  defp scan_artifact({:object, members}, authored, kind) do
    authored_ns = MapSet.new(authored)

    scans =
      [Extension.scan_bodies(members, authored_ns)] ++
        authored_scans(members, kind) ++
        core_string_scans(members, kind) ++
        evidence_key_id_scans(members)

    Enum.find_value(scans, :ok, fn
      :ok -> nil
      {:error, _reason} = error -> error
    end)
  end

  # Authored JSON per artifact kind (blueprint.ex / deployment.ex's own
  # open-region compositions, mirrored).
  defp authored_scans(members, :blueprint) do
    (schema_documents(members) ++ predicate_operands(members))
    |> Enum.map(&Portability.scan_authored/1)
  end

  defp authored_scans(members, :deployment), do: eligibility_scans(members)

  # Post-structure the deployment's eligibility member is a present
  # validated object; this private reader fails loud on the impossible.
  defp eligibility_scans(members) do
    {"eligibility", {:object, expressions}} = List.keyfind(members, "eligibility", 0)

    Enum.map(expressions, fn {_name, value} -> Portability.scan_authored(value) end)
  end

  defp core_string_scans(members, :blueprint) do
    members
    |> Enum.reject(fn {name, _} -> name in @evidence_names or name == "extensions" end)
    |> Enum.map(fn {name, value} -> blueprint_core_scan(name, value) end)
  end

  defp core_string_scans(members, :deployment) do
    members
    |> Enum.reject(fn {name, _} ->
      name in @evidence_names or name in ~w(extensions eligibility)
    end)
    |> Enum.map(fn {_name, value} -> Portability.scan_value(value) end)
  end

  # The blueprint's identifier member tables: ONLY the named members scan
  # (exempting mode); every other member is an enum/number, an open
  # region handled above, or format-checked elsewhere (blueprint.ex's own
  # table, mirrored).
  defp blueprint_core_scan(name, value) when name in ~w(input_ports output_ports),
    do: identifier_positions(value, ["name"])

  defp blueprint_core_scan("capability_requirements", value),
    do: identifier_positions(value, ["operation_family"])

  defp blueprint_core_scan("effect_intents", value),
    do: identifier_positions(value, ["logical_operation"])

  defp blueprint_core_scan("evaluation_assertions", value),
    do: identifier_positions(value, ~w(dataset member operation_family parameter))

  defp blueprint_core_scan(_name, value), do: Portability.scan_value(value)

  # Post-structure every array element is a validated object; a
  # non-object element fails loud on the impossible shape.
  defp identifier_positions({:array, items}, names) do
    items
    |> Enum.find_value(fn {:object, element_members} when is_list(element_members) ->
      named_identifier_scan(element_members, names)
    end)
    |> case do
      nil -> :ok
      {:error, _reason} = error -> error
    end
  end

  defp named_identifier_scan(element_members, names) do
    element_members
    |> Enum.filter(fn {name, _} -> name in names end)
    |> Enum.find_value(fn {_name, value} ->
      case Portability.scan_identifier(value) do
        :ok -> nil
        {:error, _reason} = error -> error
      end
    end)
  end

  defp schema_documents(members) do
    port_schemas(members, "input_ports") ++
      port_schemas(members, "output_ports") ++
      capability_schemas(members) ++
      assertion_schemas(members)
  end

  defp port_schemas(members, member_name) do
    for {:object, port_members} <- member_array(members, member_name),
        {"schema", schema} <- List.wrap(List.keyfind(port_members, "schema", 0)),
        do: schema
  end

  defp capability_schemas(members) do
    for {:object, capability} <- member_array(members, "capability_requirements"),
        name <- ["argument_schema", "result_schema"],
        {^name, schema} <- List.wrap(List.keyfind(capability, name, 0)),
        do: schema
  end

  defp assertion_schemas(members) do
    for {:object, assertion} <- member_array(members, "evaluation_assertions"),
        {"kind", {:string, "output_schema"}} <- List.wrap(List.keyfind(assertion, "kind", 0)),
        {"schema", schema} <- List.wrap(List.keyfind(assertion, "schema", 0)),
        do: schema
  end

  # The arbitrary-JSON operands a deterministic_predicate carries: open
  # content in a digest-covered core position (blueprint.ex's own rule).
  defp predicate_operands(members) do
    for {:object, assertion} <- member_array(members, "evaluation_assertions"),
        {"kind", {:string, "deterministic_predicate"}} <-
          List.wrap(List.keyfind(assertion, "kind", 0)),
        {"predicate", predicate} <- List.wrap(List.keyfind(assertion, "predicate", 0)),
        do: predicate
  end

  # Post-structure these members are present validated arrays; anything
  # else fails loud on the impossible shape.
  defp member_array(members, name) do
    {^name, {:array, items}} = List.keyfind(members, name, 0)
    items
  end

  defp evidence_key_id_scans(members) do
    case List.keyfind(members, "signatures", 0) do
      {"signatures", {:array, entries}} when is_list(entries) ->
        entries
        |> Enum.map(&key_id_of/1)
        |> Enum.concat()
        |> Enum.map(&Portability.scan_value({:string, &1}))

      _absent ->
        []
    end
  end

  # Post-structure every signatures entry parses (the registry's element
  # check runs the same `Signature.attributes`); this reader fails loud on
  # the impossible shape.
  defp key_id_of(entry) do
    {:ok, %Signature.Attributes{key_id: key_id}} = Signature.attributes(entry)
    [key_id]
  end

  defp stage_signatures(blueprint, deployment, keys, bp_digest, dep_digest) do
    with {:ok, bp_entries} <- signature_entries(blueprint),
         {:ok, dep_entries} <- signature_entries(deployment),
         :ok <- verify_entries(bp_entries, keys, bp_digest, "blueprint"),
         :ok <- verify_entries(dep_entries, keys, dep_digest, "deployment") do
      {:ok,
       [
         signatures_check("blueprint", bp_entries),
         signatures_check("deployment", dep_entries)
       ]}
    end
  end

  # An empty signature list establishes no signature fact.
  defp signatures_check(subject, []) do
    %{surface: :signatures, subject: [subject], verified: false, detail: :no_signatures_present}
  end

  defp signatures_check(subject, entries) do
    %{
      surface: :signatures,
      subject: [subject],
      verified: true,
      detail: %Evidence.Signatures{
        key_ids:
          Enum.map(entries, fn entry ->
            {:ok, attrs} = Signature.attributes(entry)
            attrs.key_id
          end)
          |> Enum.uniq()
      }
    }
  end

  defp signature_entries(%Blueprint{} = blueprint),
    do: read_signature_member(Blueprint.to_value(blueprint))

  defp signature_entries(%Deployment{} = deployment),
    do: read_signature_member(Deployment.to_value(deployment))

  defp read_signature_member({:object, members}) do
    # Absent member = no signatures (legitimate); post-structure the
    # registry stage has pinned the array shape, so anything else fails
    # loud on the impossible.
    case List.keyfind(members, "signatures", 0) do
      nil -> {:ok, []}
      {"signatures", {:array, entries}} -> {:ok, entries}
    end
  end

  defp verify_entries(entries, keys, artifact_digest, side) do
    entries
    |> Enum.with_index()
    |> Enum.reduce_while(:ok, fn {entry, index}, :ok ->
      verify_one(entry, index, keys, artifact_digest, side)
    end)
  end

  defp verify_one(entry, index, keys, artifact_digest, side) do
    case Signature.verify(entry, keys) |> typed_signature(index, side) do
      {:ok, %Signature.Attributes{content_digest: %Digest{} = signed}} ->
        if Digest.equal?(signed, artifact_digest),
          do: {:cont, :ok},
          else:
            {:halt,
             {:error, %Error{code: :digest_mismatch, subject: [side, "signatures", index]}}}

      error ->
        {:halt, error}
    end
  end

  defp typed_signature({:ok, value}, _index, _side), do: {:ok, value}

  defp typed_signature({:error, reason}, index, side),
    do: {:error, signature_error(reason, index, side)}

  defp signature_error(reason, index, side),
    do: %{reason | subject: [side, "signatures", index] ++ reason.subject}

  defp stage_bind(deployment, blueprint, observations, procedure) do
    with {:ok, binding} <- stage_binding(deployment, blueprint, observations) do
      present =
        MapSet.member?(
          Extension.critical_namespaces(elem(Deployment.to_value(deployment), 1)),
          "io.github.baselabs/procedure"
        )

      cond do
        not present ->
          {:ok, binding, []}

        procedure == nil ->
          {:error, %Error{code: :binding_incomplete, subject: ["deployment", "procedure"]}}

        true ->
          procedure_binding(deployment, procedure, binding)
      end
    end
  end

  defp procedure_binding(deployment, procedure, binding) do
    case AgentBlueprintProtocol.Procedure.verify(deployment, procedure) do
      {:ok, evidence} -> {:ok, binding ++ evidence.checks, evidence.not_verified}
      error -> typed(error, "deployment")
    end
  end

  defp stage_binding(deployment, blueprint, observations) do
    case Deployment.verify_binding(deployment, blueprint, observations) do
      :ok ->
        {:object, members} = Deployment.to_value(deployment)
        {"tool_bindings", {:array, bindings}} = List.keyfind(members, "tool_bindings", 0)

        names =
          for {:object, entry} <- bindings,
              {"logical_operation", {:string, name}} <- entry,
              do: name

        staleness? =
          bindings != [] and observations.now != nil and
            observations.max_attestation_age_ms != nil

        descriptors? = names != [] and Enum.all?(names, &Map.has_key?(observations.observed, &1))
        {complete?, recovery_covered?} = Deployment.binding_coverage(blueprint, names)

        checks = [
          {:binding_completeness, complete?},
          {:effect_recovery, recovery_covered?},
          {:binding_staleness, staleness?},
          {:binding_descriptors, descriptors?}
        ]

        checked = for {surface, true} <- checks, do: surface
        skipped = for {surface, false} <- checks, do: surface

        detail = %Evidence.Binding{
          checked: [:release_binding | checked],
          not_verified: skipped
        }

        {:ok,
         [%{surface: :bind, subject: ["deployment"], verified: skipped == [], detail: detail}]}

      {:error, reason} ->
        {:error, %{reason | subject: ["deployment"] ++ reason.subject}}
    end
  end

  defp stage_bounds(blueprint, deployment, inputs) do
    with {:ok, bp_bounds} <- BoundsAlgebra.from_blueprint(blueprint),
         {:ok, dep_bounds} <- BoundsAlgebra.from_deployment(deployment),
         {:ok, %Result{effective: effective, clamps: clamps}} <-
           BoundsAlgebra.intersect(%Sources{
             blueprint: bp_bounds,
             deployment: dep_bounds,
             host: inputs.host_bounds,
             protected_clamp: inputs.protected_clamp
           }) do
      clamp_checks =
        Enum.map(clamps, fn %ClampEvidence{} = clamp ->
          %{surface: :bounds, subject: [to_string(clamp.field)], verified: true, detail: clamp}
        end)

      {:ok, [check(:bounds, "bounds")] ++ clamp_checks, effective, clamps}
    end
  end

  # ---- small helpers -------------------------------------------------------------------

  defp check(surface, subject),
    do: %{surface: surface, subject: [subject], verified: true, detail: nil}

  defp typed(:ok, _subject), do: :ok
  defp typed({:ok, value}, _subject), do: {:ok, value}

  defp typed({:error, reason}, subject),
    do: {:error, %{reason | subject: [subject] ++ reason.subject}}

  defp digest_of(%Digest{} = digest, _subject), do: digest

  defp revision_of(%Blueprint{} = blueprint) do
    {:object, members} = Blueprint.to_value(blueprint)

    # Post-structure the member is a validated positive integer.
    {"protocol_revision", {:integer, n}} = List.keyfind(members, "protocol_revision", 0)
    n
  end
end
