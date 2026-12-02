# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.Architecture.ReleaseScriptsTest do
  use ExUnit.Case, async: true

  @moduletag timeout: 180_000
  @version "1.1.0"

  test "npm state compares real published integrity and emits only a missing upload for an absent version" do
    AgentBlueprintProtocol.Scratch.with_dir("npm-state", fn dir ->
      File.cp!(".tool-versions", Path.join(dir, ".tool-versions"))
      script = Path.expand("scripts/npm_release_state.mjs")
      File.write!(Path.join(dir, "wrong.tgz"), "deliberately wrong archive")
      output_file = Path.join(dir, "output")
      options = [cd: dir, env: [{"GITHUB_OUTPUT", output_file}], stderr_to_stdout: true]
      {output, status} = System.cmd("node", [script, "plan", @version, "wrong.tgz"], options)
      assert status != 0
      assert output =~ "served bytes differ"
      refute File.exists?(output_file)
      assert {_, 0} = System.cmd("node", [script, "plan", "9999.0.0", "wrong.tgz"], options)
      assert File.read!(output_file) == "npm=upload\n"

      fetch = Path.join(dir, "fetch.mjs")

      File.write!(fetch, """
      import {writeFileSync} from 'node:fs';
      const metadata = await fetch('https://registry.npmjs.org/@agent-blueprint-protocol%2fverifier/#{@version}');
      if (metadata.status !== 200) throw new Error('real npm metadata unavailable');
      const release = await metadata.json();
      const response = await fetch(release.dist.tarball);
      if (response.status !== 200) throw new Error('real npm archive unavailable');
      writeFileSync('package.tgz', Buffer.from(await response.arrayBuffer()));
      """)

      assert {_, 0} = System.cmd("node", [fetch], cd: dir, stderr_to_stdout: true)
      File.rm!(output_file)
      assert {_, 0} = System.cmd("node", [script, "plan", @version, "package.tgz"], options)
      assert File.read!(output_file) == "npm=served\n"
      assert {_, 0} = System.cmd("node", [script, "read-back", @version, "package.tgz"], options)
    end)
  end

  defp git!(repository, args) do
    {output, status} = System.cmd("git", ["-C", repository | args], stderr_to_stdout: true)
    assert status == 0, output
    String.trim(output)
  end

  test "release promotion discovers both Hex tag forms and refuses a final without either" do
    AgentBlueprintProtocol.Scratch.with_dir("promotion-tags", fn dir ->
      script = Path.expand("scripts/check_release_promotion.mjs")
      package = Path.join(dir, "package.json")

      promotion = fn args ->
        System.cmd("node", [script | args], cd: dir, stderr_to_stdout: true)
      end

      AgentBlueprintProtocol.Scratch.init_git!(dir)

      write_package = fn version ->
        File.write!(package, Jason.encode!(%{"version" => version}))
      end

      write_package.("9.8.7-rc.9")
      git!(dir, ["add", "package.json"])
      git!(dir, ["commit", "--no-gpg-sign", "-m", "Legacy candidate"])
      git!(dir, ["tag", "baselabs_agent_blueprint_protocol_verifier-v9.8.7-rc.9"])
      write_package.("9.8.7")

      assert {output, 1} = promotion.(["--check-final", "9.8.7"])
      assert output =~ "A final release requires a candidate tag"

      git!(dir, ["tag", "v9.8.7-rc.9"])
      assert {_, 0} = promotion.(["--check-final", "9.8.7"])
      assert {_, 0} = promotion.(["--check", "v9.8.7-rc.9"])

      write_package.("9.8.7-rc.10")
      File.write!(Path.join(dir, "frozen.txt"), "New candidate content")
      git!(dir, ["add", "package.json", "frozen.txt"])
      git!(dir, ["commit", "--no-gpg-sign", "-m", "Scoped candidate"])
      git!(dir, ["tag", "baselabs_agent_blueprint_protocol-v9.8.7-rc.10"])
      write_package.("9.8.7")

      assert {_, 0} = promotion.(["--check-final", "9.8.7"])
      assert {_, 0} = promotion.(["--check", "baselabs_agent_blueprint_protocol-v9.8.7-rc.10"])
      git!(dir, ["tag", "-d", "v9.8.7-rc.9"])
      assert {_, 0} = promotion.(["--check-final", "9.8.7"])
    end)
  end

  test "the existing artifact reader requires one equal source package version" do
    AgentBlueprintProtocol.Scratch.with_dir("release-inputs", fn dir ->
      File.cp!(".tool-versions", Path.join(dir, ".tool-versions"))
      script = Path.expand("scripts/release_artifact_info.mjs")

      File.mkdir_p!(Path.join(dir, "priv"))

      for file <- ["mix.exs", "package.json", "priv/release-metadata.json"] do
        File.cp!(file, Path.join(dir, file))
      end

      assert {version, 0} = System.cmd("node", [script, "version"], cd: dir)
      assert version == Mix.Project.config()[:version]

      package = :json.decode(File.read!("package.json"))
      mismatched = Map.put(package, "version", package["version"] <> "-mismatch")
      File.write!(Path.join(dir, "package.json"), :json.encode(mismatched))

      assert {_, 1} =
               System.cmd("node", [script, "version"],
                 cd: dir,
                 stderr_to_stdout: true
               )

      File.cp!("package.json", Path.join(dir, "package.json"))

      metadata = :json.decode(File.read!("priv/release-metadata.json"))

      for mismatched <- [
            Map.put(metadata, "package_version", "0.0.0"),
            Map.delete(metadata, "package_version")
          ] do
        File.write!(Path.join(dir, "priv/release-metadata.json"), :json.encode(mismatched))

        assert {_, 1} =
                 System.cmd("node", [script, "version"], cd: dir, stderr_to_stdout: true)
      end

      File.cp!("priv/release-metadata.json", Path.join(dir, "priv/release-metadata.json"))

      for invalid <- ["", ~s|@version "1.0.0"\n@version "1.0.0"|, ~s|@version "main"|] do
        File.write!(Path.join(dir, "mix.exs"), invalid)

        assert {_, 1} =
                 System.cmd("node", [script, "version"], cd: dir, stderr_to_stdout: true)
      end
    end)
  end
end
