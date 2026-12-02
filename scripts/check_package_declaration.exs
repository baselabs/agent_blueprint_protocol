# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

Code.require_file("gate_command.exs", __DIR__)

Mix.start()
Mix.Local.append_archives()
Hex.start()

Mix.Project.in_project(:agent_blueprint_protocol, ".", fn _project ->
  # Read the pinned Hex client's own file expansion and requirements without an archive build.
  %{meta: metadata, config: config, organization: organization} =
    Mix.Tasks.Hex.Build.prepare_package()

  unless organization in [nil, "hexpm"] do
    Mix.raise("The Hex package must use the public registry")
  end

  object_push = fn key, value, fields ->
    if List.keymember?(fields, key, 0), do: Mix.raise("Duplicate Hex declaration key #{key}")
    [{key, value} | fields]
  end

  source = ".github/hex-packages.json" |> File.read!() |> String.trim()
  {declaration, :ok, ""} = :json.decode(source, :ok, %{object_push: object_push})
  identity = to_string(metadata.name)

  unless Map.keys(declaration) == [identity] do
    Mix.raise("Hex package declaration must name #{identity} exactly once")
  end

  {declared_files, declared_metadata} = declaration |> Map.fetch!(identity) |> Map.pop!("files")

  requirements =
    Map.new(metadata.requirements, fn %{name: name} = requirement ->
      fields =
        requirement
        |> Map.delete(:name)
        |> Map.update!(:app, &to_string/1)
        |> Map.new(fn {key, value} -> {to_string(key), value} end)

      {name, fields}
    end)

  expected_metadata = %{
    "app" => to_string(config[:app]),
    "directory" => ".",
    "requirements" => requirements
  }

  unless declared_metadata == expected_metadata do
    Mix.raise("Hex package declaration directory, app or requirements differ from mix.exs")
  end

  {tracked, 0} = AgentBlueprintProtocol.GateCommand.capture("git", ["ls-files", "-z"])
  tracked = tracked |> String.split(<<0>>, trim: true) |> MapSet.new()
  files = metadata.files |> Enum.filter(&File.regular?/1) |> Enum.sort()
  untracked = Enum.reject(files, &MapSet.member?(tracked, &1))

  unless declared_files == files and untracked == [] do
    Mix.raise("""
    Hex package declaration must list the sorted, tracked package files from mix.exs
      missing from declaration: #{inspect(files -- declared_files)}
      extra in declaration: #{inspect(declared_files -- files)}
      untracked package files: #{inspect(untracked)}
    """)
  end

  IO.puts("Hex package declaration: #{length(files)} tracked package files match mix.exs")
end)
