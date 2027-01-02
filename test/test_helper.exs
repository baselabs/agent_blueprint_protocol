# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

Code.require_file("support/scratch.exs", __DIR__)
Code.require_file("support/shipped_documents.exs", __DIR__)
Code.require_file("support/architecture_scan.exs", __DIR__)
Code.require_file("support/blueprint_fixture.exs", __DIR__)
Code.require_file("support/deployment_fixture.exs", __DIR__)
Code.require_file("support/ed25519_strict_fixture.exs", __DIR__)
Code.require_file("support/federation_fixture.exs", __DIR__)
Code.require_file("support/strict_import_fixture.exs", __DIR__)

defmodule AgentBlueprintProtocol.TestProgress do
  @moduledoc false
  use GenServer

  @impl true
  def init(_options), do: {:ok, nil}

  @impl true
  def handle_cast({:test_started, %ExUnit.Test{module: module, name: name}}, state) do
    IO.puts("\n#{inspect(module)}: #{name}")
    {:noreply, state}
  end

  def handle_cast(_event, state), do: {:noreply, state}
end

ExUnit.start()
