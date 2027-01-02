# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol do
  @moduledoc """
  The facade decodes and verifies protocol artifacts through the Elixir reference implementation.

  Decode the received bytes with `Blueprint.decode_checked/2` and
  `Deployment.decode_checked/2`, then use `strict_import/3` with the host's
  own policy and observations. See the
  [host integration guide](../documentation/how-to/host-integration.md).
  Authorization stays separate.

  ## Example

  ```elixir
  bytes = File.read!(Application.app_dir(:agent_blueprint_protocol, "priv/examples/echo-blueprint.json"))
  match?({:ok, %AgentBlueprintProtocol.Blueprint.Checked{}}, AgentBlueprintProtocol.Blueprint.decode_checked(bytes))
  ```
  """
  @moduledoc since: "1.0.0"

  alias AgentBlueprintProtocol.{
    Blueprint,
    Bounds,
    BoundsAlgebra,
    Compatibility,
    Deployment,
    Federation,
    Negotiation,
    Reconcile
  }

  @typedoc """
  A typed error result returned by a fallible facade operation.
  """
  @type failure :: {:error, AgentBlueprintProtocol.Error.t()}

  @spec decode_blueprint(binary(), Bounds.t() | map()) ::
          {:ok, Blueprint.t()} | failure()
  @doc """
  Decodes and validates Blueprint bytes under the supplied parse limits.

  ## Example
      iex> bytes = File.read!(Application.app_dir(:agent_blueprint_protocol, "priv/examples/echo-blueprint.json"))
      iex> match?({:ok, %AgentBlueprintProtocol.Blueprint{}}, AgentBlueprintProtocol.decode_blueprint(bytes))
      true
      iex> match?({:ok, %AgentBlueprintProtocol.Blueprint{}}, AgentBlueprintProtocol.decode_blueprint(bytes, %{bytes: 5000}))
      true
  """
  @doc since: "1.0.0"
  def decode_blueprint(bytes, bounds \\ Bounds.maximum()),
    do: Blueprint.decode(bytes, bounds)

  @spec decode_deployment(binary(), Bounds.t() | map()) ::
          {:ok, Deployment.t()} | failure()
  @doc """
  Decodes and validates Deployment bytes under the supplied parse limits.

  ## Example
      iex> bytes = File.read!(Application.app_dir(:agent_blueprint_protocol, "priv/examples/echo-deployment.json"))
      iex> match?({:ok, %AgentBlueprintProtocol.Deployment{}}, AgentBlueprintProtocol.decode_deployment(bytes))
      true
      iex> match?({:ok, %AgentBlueprintProtocol.Deployment{}}, AgentBlueprintProtocol.decode_deployment(bytes, %{bytes: 5000}))
      true
  """
  @doc since: "1.0.0"
  def decode_deployment(bytes, bounds \\ Bounds.maximum()),
    do: Deployment.decode(bytes, bounds)

  @doc "Imports a checked Blueprint and Deployment under a strict host policy."
  @doc since: "1.7.0"
  @spec strict_import(Blueprint.Checked.t(), Deployment.Checked.t(), Reconcile.StrictInputs.t()) ::
          {:ok, Reconcile.CheckedImport.t()} | failure()
  defdelegate strict_import(blueprint, deployment, inputs), to: Reconcile

  @spec negotiate(
          Blueprint.t() | Deployment.t() | AgentBlueprintProtocol.Json.value(),
          Negotiation.Support.t()
        ) ::
          {:ok, Negotiation.Outcome.t()} | failure()
  @doc """
  Checks an artifact against a consumer support posture.

  ## Example
      iex> with {:ok, blueprint} <- AgentBlueprintProtocol.Blueprint.decode(File.read!(Application.app_dir(:agent_blueprint_protocol, "priv/examples/echo-blueprint.json"))), support = %AgentBlueprintProtocol.Negotiation.Support{revisions: MapSet.new([1]), core_fields: MapSet.new([])}, do: match?({:ok, %AgentBlueprintProtocol.Negotiation.Outcome{}}, AgentBlueprintProtocol.negotiate(blueprint, support))
      true
  """
  @doc since: "1.0.0",
       deprecated:
         "Use Negotiation.negotiate_checked/3 for host-required support and semantics before the next major version."
  def negotiate(artifact, %Negotiation.Support{} = support),
    do: Negotiation.negotiate(artifact, support)

  def negotiate(artifact, _)
      when is_struct(artifact, Blueprint) or is_struct(artifact, Deployment),
      do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type, subject: ["support"]}}

  def negotiate({:object, _}, _),
    do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type, subject: ["support"]}}

  def negotiate(_, _),
    do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type, subject: ["artifact"]}}

  @spec intersect(BoundsAlgebra.Sources.t()) ::
          {:ok, BoundsAlgebra.Result.t()} | failure()
  @doc """
  Intersects the Blueprint, Deployment, and host bound sources.

  ## Example
      iex> with {:ok, blueprint} <- AgentBlueprintProtocol.Blueprint.decode(File.read!(Application.app_dir(:agent_blueprint_protocol, "priv/examples/echo-blueprint.json"))), {:ok, deployment} <- AgentBlueprintProtocol.Deployment.decode(File.read!(Application.app_dir(:agent_blueprint_protocol, "priv/examples/echo-deployment.json"))), {:ok, blueprint_bounds} <- AgentBlueprintProtocol.BoundsAlgebra.from_blueprint(blueprint), {:ok, deployment_bounds} <- AgentBlueprintProtocol.BoundsAlgebra.from_deployment(deployment), sources = %AgentBlueprintProtocol.BoundsAlgebra.Sources{blueprint: blueprint_bounds, deployment: deployment_bounds, host: deployment_bounds, protected_clamp: :acknowledge}, do: match?({:ok, %AgentBlueprintProtocol.BoundsAlgebra.Result{}}, AgentBlueprintProtocol.intersect(sources))
      true
  """
  @doc since: "1.0.0"
  def intersect(%BoundsAlgebra.Sources{} = sources),
    do: BoundsAlgebra.intersect(sources)

  def intersect(_),
    do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type, subject: ["sources"]}}

  @doc "Compares exact installed build identities from a fresh host observation."
  @doc since: "1.7.0"
  @spec verify_checked_compatibility(Deployment.Checked.t(), Compatibility.Inputs.t()) ::
          {:ok, Compatibility.Facts.t()} | failure()
  defdelegate verify_checked_compatibility(deployment, inputs),
    to: Compatibility,
    as: :verify_checked

  @spec verify_compatibility(Deployment.t(), Compatibility.Observed.t()) ::
          {:ok, AgentBlueprintProtocol.Evidence.t()} | failure()
  @doc """
  Compares manifest identities with identities reported by a host.

  ## Example

      iex> match?({:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}, AgentBlueprintProtocol.verify_compatibility(:invalid, :invalid))
      true
  """
  @doc since: "1.0.0"
  @doc deprecated: "Use verify_checked_compatibility/2 before the next major version."
  def verify_compatibility(%Deployment{} = deployment, %Compatibility.Observed{} = observed),
    do: Compatibility.verify(deployment, observed)

  def verify_compatibility(%Deployment{}, _),
    do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type, subject: ["observed"]}}

  def verify_compatibility(_, _),
    do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type, subject: ["deployment"]}}

  @spec reconcile(Blueprint.t(), Deployment.t(), Reconcile.Inputs.t()) ::
          {:ok, AgentBlueprintProtocol.Evidence.t()} | failure()
  @doc """
  Runs the older composed verification pass for a Blueprint and Deployment
  pair. See the [migration table](../documentation/how-to/upgrading.md) for
  its scope and the checked replacement.

  ## Example
      iex> with {:ok, blueprint} <- AgentBlueprintProtocol.Blueprint.decode(File.read!(Application.app_dir(:agent_blueprint_protocol, "priv/examples/echo-blueprint.json"))), {:ok, deployment} <- AgentBlueprintProtocol.Deployment.decode(File.read!(Application.app_dir(:agent_blueprint_protocol, "priv/examples/echo-deployment.json"))), {:ok, host_bounds} <- AgentBlueprintProtocol.BoundsAlgebra.from_deployment(deployment), inputs = %AgentBlueprintProtocol.Reconcile.Inputs{host_bounds: host_bounds, support: %AgentBlueprintProtocol.Negotiation.Support{revisions: MapSet.new([1]), core_fields: MapSet.new([])}, keys: [], protected_clamp: :acknowledge, observations: %AgentBlueprintProtocol.Deployment.Observations{}}, do: match?({:ok, %AgentBlueprintProtocol.Evidence{}}, AgentBlueprintProtocol.reconcile(blueprint, deployment, inputs))
      true
  """
  @doc since: "1.0.0",
       deprecated:
         "Use strict_import/3 with checked artifact bytes and host policy before the next major version."
  def reconcile(
        %Blueprint{} = blueprint,
        %Deployment{} = deployment,
        %Reconcile.Inputs{} = inputs
      ),
      do: Reconcile.reconcile(blueprint, deployment, inputs)

  def reconcile(%Blueprint{}, %Deployment{}, _),
    do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type, subject: ["inputs"]}}

  def reconcile(%Blueprint{}, _, _),
    do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type, subject: ["deployment"]}}

  def reconcile(_, _, _),
    do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type, subject: ["blueprint"]}}

  @spec decode_federation_envelope(binary(), Bounds.t() | map()) ::
          {:ok, Federation.t()} | failure()
  @doc """
  Decodes and validates Federation envelope bytes under the supplied parse limits.

  ## Example
      iex> bytes = File.read!(Application.app_dir(:agent_blueprint_protocol, "priv/examples/federation-envelope.json"))
      iex> match?({:ok, %AgentBlueprintProtocol.Federation{}}, AgentBlueprintProtocol.decode_federation_envelope(bytes))
      true
      iex> match?({:ok, %AgentBlueprintProtocol.Federation{}}, AgentBlueprintProtocol.decode_federation_envelope(bytes, %{bytes: 5000}))
      true
  """
  @doc since: "1.0.0"
  def decode_federation_envelope(bytes, bounds \\ Bounds.maximum()),
    do: Federation.decode(bytes, bounds)

  @spec federation_mapping() :: [Federation.Mapping.Row.t()]
  @doc """
  Returns the field mapping data for the supported federation carriers.

  ## Example

      iex> is_list(AgentBlueprintProtocol.federation_mapping())
      true
  """
  @doc since: "1.0.0"
  def federation_mapping, do: Federation.mapping()

  @spec canonical_bytes(
          Blueprint.t()
          | Blueprint.Checked.t()
          | Deployment.t()
          | Deployment.Checked.t()
          | Federation.t()
        ) ::
          {:ok, binary()} | failure()
  @doc """
  Returns canonical JSON bytes for the supplied artifact.

  ## Example
      iex> with {:ok, blueprint} <- AgentBlueprintProtocol.Blueprint.decode(File.read!(Application.app_dir(:agent_blueprint_protocol, "priv/examples/echo-blueprint.json"))), do: match?({:ok, bytes} when is_binary(bytes), AgentBlueprintProtocol.canonical_bytes(blueprint))
      true
  """
  @doc since: "1.0.0"
  def canonical_bytes(%Blueprint{} = blueprint), do: Blueprint.canonical_bytes(blueprint)
  def canonical_bytes(%Deployment{} = deployment), do: Deployment.canonical_bytes(deployment)

  def canonical_bytes(%Blueprint.Checked{} = blueprint) do
    with {:ok, snapshot} <- Blueprint.snapshot(blueprint), do: {:ok, snapshot.bytes}
  end

  def canonical_bytes(%Deployment.Checked{} = deployment) do
    with {:ok, snapshot} <- Deployment.snapshot(deployment), do: {:ok, snapshot.bytes}
  end

  def canonical_bytes(%Federation{} = envelope), do: Federation.canonical_bytes(envelope)

  def canonical_bytes(_),
    do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type, subject: ["artifact"]}}
end
