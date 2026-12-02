# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.Architecture.PackagedArtifactsTest do
  use ExUnit.Case, async: false

  @moduletag timeout: :infinity

  # The kit's shipped declarations import `node:` types, so they compile against
  # the oldest Node the package supports, never a newer one.
  test "Node typings track the engines floor" do
    package = :json.decode(File.read!("package.json"))
    lock = :json.decode(File.read!("package-lock.json"))
    [floor] = Regex.run(~r/\A>=(\d+)\z/, package["engines"]["node"], capture: :all_but_first)

    assert package["devDependencies"]["@types/node"] == "^#{floor}.0.0"

    assert [^floor | _] =
             String.split(lock["packages"]["node_modules/@types/node"]["version"], ".")
  end

  test "the shipped Hex corpus verifies through the conformance runner" do
    alias AgentBlueprintProtocol.Conformance.{Corpus, Report, Runner}

    AgentBlueprintProtocol.Scratch.with_dir("packaged-corpus", fn dir ->
      unpack_dir = Path.join(dir, "package")

      {_output, 0} =
        System.cmd("mix", ["hex.build", "--unpack", "--output", unpack_dir],
          stderr_to_stdout: true,
          env: [{"MIX_QUIET", "1"}]
        )

      corpus_dir = Path.join(unpack_dir, "priv/conformance")

      # Every shipped corpus file, dotfiles included, feeds the loader.
      corpus_map =
        ~c"**/*"
        |> :filelib.wildcard(String.to_charlist(corpus_dir))
        |> Enum.map(&Path.join(corpus_dir, List.to_string(&1)))
        |> Enum.reject(&File.dir?/1)
        |> Map.new(&{Path.relative_to(&1, corpus_dir), File.read!(&1)})

      assert {:ok, corpus} = Corpus.load(corpus_map)
      report = Report.build(corpus, Runner.run(corpus))

      assert report.agreement,
             "the installed corpus does not verify: #{inspect(Map.from_struct(report))}"
    end)
  end
end
