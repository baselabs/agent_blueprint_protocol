# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

Code.require_file("../../scripts/procedure_cases.exs", __DIR__)

defmodule AgentBlueprintProtocol.StrictReplayTest do
  use ExUnit.Case, async: true

  alias AgentBlueprintProtocol.{
    Blueprint,
    Deployment,
    Digest,
    ExtensionRegistry,
    Negotiation,
    Procedure,
    ProcedureCases,
    Reconcile,
    Scratch,
    StrictImportFixture
  }

  alias AgentBlueprintProtocol.Reconcile.{Projection, Skip}

  @namespace "io.github.baselabs/procedure"
  @optional "example.demo/notes"
  @root_byte_limit 5_000_000

  test "an independent BEAM instance replays the serialized recipe against the retained scope" do
    {bp, dep, inputs} = StrictImportFixture.pair(2)
    assert {:ok, checked} = Reconcile.strict_import(bp, dep, inputs)
    assert {:ok, scope} = Reconcile.scope(checked)

    Scratch.with_dir("strict-replay", fn root ->
      recipe_path = Path.join(root, "checked.etf")
      scope_path = Path.join(root, "scope.etf")
      program_path = Path.join(root, "replay.exs")
      File.write!(recipe_path, :erlang.term_to_binary(checked))
      File.write!(scope_path, :erlang.term_to_binary(scope))

      # The Windows launcher is a batch file, which cuts an inline program at its first newline.
      File.write!(program_path, """
      :ok = Application.load(:agent_blueprint_protocol)
      for module <- Application.spec(:agent_blueprint_protocol, :modules), do: Code.ensure_loaded!(module)
      [recipe_path, scope_path] = System.argv()
      checked = recipe_path |> File.read!() |> :erlang.binary_to_term([:safe])
      scope = scope_path |> File.read!() |> :erlang.binary_to_term([:safe])
      {:ok, evidence} = AgentBlueprintProtocol.Reconcile.evidence(checked, scope)
      IO.write(AgentBlueprintProtocol.Digest.to_tagged(evidence.scope.input_digest))
      """)

      app = Application.app_dir(:agent_blueprint_protocol, "ebin")

      assert {out, 0} =
               System.cmd(
                 "elixir",
                 ["--erl", "+S 2:2", "-pa", app, program_path, recipe_path, scope_path],
                 stderr_to_stdout: true
               )

      assert out == Digest.to_tagged(scope.input_digest)
    end)
  end

  @tag timeout: 180_000
  test "replay supports a maximum artifact and a full Procedure closure" do
    base = ProcedureCases.body()
    {root, children} = closure(base)
    bare = fn artifact -> add_optional(artifact, note_chunks(0)) end

    {small, _, _} = StrictImportFixture.pair(2, blueprint: bare)
    assert {:ok, small} = Blueprint.snapshot(small)
    filler_bytes = @root_byte_limit - byte_size(small.bytes)

    {bp, dep, input} =
      StrictImportFixture.pair(2,
        blueprint: fn artifact -> add_optional(artifact, note_chunks(filler_bytes)) end,
        deployment: fn artifact ->
          put_in(artifact, ["extensions", "critical", @namespace], root)
        end
      )

    assert {:ok, %{bytes: bytes}} = Blueprint.snapshot(bp)
    assert byte_size(bytes) == @root_byte_limit
    assert {:ok, %{content_digest: dep_digest}} = Deployment.snapshot(dep)
    assert length(children) == 255

    {:ok, registration} = ExtensionRegistry.entry(@namespace)

    rule = %Negotiation.ExtensionRule{
      registration: registration,
      schema: Procedure.schema(),
      predicate: nil
    }

    skippable = {:optional_extension, :blueprint, @optional}
    input = put_in(input.policy.deployment_support.extensions, %{@namespace => rule})

    input = %{
      input
      | policy: %{input.policy | skippable: [skippable]},
        procedure: procedure(root, children, dep_digest, input.installed_builds.builds),
        acknowledgments: [%Skip{check: skippable, reason: :payload_quarantined}]
    }

    assert {:ok, checked} = Reconcile.strict_import(bp, dep, input)
    assert {:ok, scope} = Reconcile.scope(checked)
    {elapsed_us, result} = :timer.tc(fn -> Reconcile.evidence(checked, scope) end)
    assert {:ok, %{procedure: %Procedure.InventoryFacts{} = facts}} = result
    assert length(facts.facts.children) == 255

    IO.puts(
      "strict replay: #{byte_size(bytes)} artifact bytes, #{length(children)} children, #{elapsed_us} microseconds"
    )
  end

  defp closure(base) do
    leaves =
      for index <- 1..251 do
        [instance] = base["instances"]
        body = %{base | "instances" => [%{instance | "id" => "example.instances/n-#{index}"}]}
        {bytes, digest} = ProcedureCases.manifest(body)
        {body, bytes, digest}
      end

    parents = leaves |> Enum.chunk_every(63) |> Enum.map(&ProcedureCases.parent(base, &1))
    {root, _, _} = ProcedureCases.parent(base, parents)
    {root, Enum.map(parents ++ leaves, &elem(&1, 1))}
  end

  defp note_chunks(bytes) do
    Map.new(0..49, fn index ->
      size = div(bytes, 50) + if(index < rem(bytes, 50), do: 1, else: 0)
      text = :binary.copy("note ", div(size, 5)) <> binary_part("note ", 0, rem(size, 5))
      {"part-#{index}", text}
    end)
  end

  defp add_optional(blueprint, chunks),
    do: put_in(blueprint, ["extensions", "optional", @optional], chunks)

  defp procedure(root, children, deployment_digest, builds) do
    attempt = ProcedureCases.hash("strict attempt")
    boundary = ProcedureCases.hash("strict boundary")

    inventory = %Procedure.Inventory{
      manifest_digest: Digest.to_tagged(deployment_digest),
      attempt: attempt,
      execution_boundary: boundary,
      phase: :before_send,
      builds: builds,
      instances: Enum.map(root["instances"], &Projection.tagged/1)
    }

    %Procedure.InventoryInputs{
      inventory: inventory,
      attempt: attempt,
      execution_boundary: boundary,
      phase: :before_send,
      accepted_profiles: [ProcedureCases.hash(root["profile"])],
      children: children
    }
  end
end
