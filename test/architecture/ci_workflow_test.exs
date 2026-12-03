# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.Architecture.CIWorkflowTest do
  use ExUnit.Case, async: true

  @workflows ~w(ci publish pages)
  @publish_upload_jobs ~w(upload)
  @runtimes [
    {"erlef/setup-beam", [{"elixir", "elixir-version"}, {"erlang", "otp-version"}]},
    {"actions/setup-node", [{"nodejs", "node-version"}]},
    {"actions/setup-go", [{"golang", "go-version"}]}
  ]

  test "qualification runs once on landing pushes and requires every job to succeed" do
    ci = workflow("ci")
    [_, triggers] = String.split(ci, "\non:\n", parts: 2)
    [triggers | _] = String.split(triggers, "\npermissions:", parts: 2)
    assert String.trim(triggers) == "push:\n    branches: ['kci/**']"
    refute ci =~ "pull_request"
    refute ci =~ "workflow_dispatch"
    assert ci =~ "ABP_PUBLIC_PRIVACY_HMAC_KEY: ${{ secrets.ABP_PUBLIC_PRIVACY_HMAC_KEY }}"

    jobs = jobs(ci)
    assert {"qualified", qualified} = List.last(jobs)
    assert qualified =~ "    if: always()\n"
    [_, needs] = Regex.run(~r/^    needs: \[([^\]]+)\]$/m, qualified)
    expected = for {name, _} <- jobs, name != "qualified", do: name
    assert needs |> String.split(", ") |> Enum.sort() == Enum.sort(expected)
    assert qualified =~ "NEEDS: ${{ toJSON(needs) }}"
    assert qualified =~ "job['result'] != 'success'"
    assert qualified =~ "sys.exit(bool(failed) or not results)"
    refute qualified =~ "continue-on-error"
  end

  test "one shared reader supplies defaults and compatibility lanes" do
    ci = workflow("ci")
    jobs = Map.new(jobs(ci))
    reader = Map.fetch!(jobs, "gate")
    assert reader =~ ~s|run: scripts/toolchain.sh >> "$GITHUB_OUTPUT"|

    for output <- ~w(elixir otp nodejs golang beam_lanes nodejs_lanes) do
      assert reader =~ "#{output}: ${{ steps.versions.outputs.#{output} }}"
    end

    for {name, job} <- jobs, name != "gate" do
      refute job =~ ~s|scripts/toolchain.sh >> "$GITHUB_OUTPUT"|, name
    end

    assert jobs["compatibility"] =~ "include: ${{ fromJSON(needs.gate.outputs.beam_lanes) }}"

    assert jobs["typescript-consumers"] =~
             "node: ${{ fromJSON(needs.gate.outputs.nodejs_lanes) }}"

    refute File.exists?("scripts/read_release_inputs.py")

    publish_verify = workflow("publish") |> jobs() |> Map.new() |> Map.fetch!("verify")

    for output <- ~w(nodejs elixir otp) do
      assert publish_verify =~ "#{output}: ${{ steps.versions.outputs.#{output} }}"
    end

    for name <- @workflows do
      source = workflow(name)
      refute source =~ "read_release_inputs.py"
      refute source =~ "version-file:"
      refute Regex.match?(~r/\b(?:ba)?sh scripts\/toolchain\.sh/, source), name
      refute Regex.match?(~r/^\s+(?:elixir|otp|node):\s*[\["'\d]/m, source)

      for {job_name, job} <- jobs(source),
          {action, _tools} <- @runtimes,
          job =~ "uses: #{action}@" do
        cond do
          name == "ci" ->
            :ok

          name == "publish" and job_name in @publish_upload_jobs ->
            refute job =~ "id: versions", job_name
            refute job =~ ~s|scripts/toolchain.sh >> "$GITHUB_OUTPUT"|, job_name
            # The publish environment runs no repository code.
            refute job =~ "workflow-tools", job_name
            refute job =~ "scripts/toolchain.sh", job_name

          true ->
            assert job =~ "id: versions", "#{name}/#{job_name}"
            assert job =~ ~s|run: scripts/toolchain.sh >> "$GITHUB_OUTPUT"|, "#{name}/#{job_name}"
        end
      end
    end
  end

  test "every runtime uses reader outputs and immediately verifies its installed version" do
    for name <- @workflows,
        {job_name, job} <- jobs(workflow(name)),
        {setup, index} <- job |> steps() |> Enum.with_index(),
        {action, tools} <- @runtimes,
        setup =~ "uses: #{action}@" do
      check = Enum.at(steps(job), index + 1)
      assert is_binary(check), "#{name}/#{job_name}: missing installed check"
      assert check =~ "shell: bash", "#{name}/#{job_name}: check must follow setup"

      arguments =
        for {tool, input} <- tools do
          [_, version] = Regex.run(~r/^          #{input}: (.+)$/m, setup)

          default = %{
            "elixir" => "elixir",
            "erlang" => "otp",
            "nodejs" => "nodejs",
            "golang" => "golang"
          }

          expected =
            case {name, job_name, tool} do
              {"ci", "compatibility", "elixir"} ->
                "${{ matrix.elixir }}"

              {"ci", "compatibility", "erlang"} ->
                "${{ matrix.otp }}"

              {"ci", "typescript-consumers", "nodejs"} ->
                "${{ matrix.node }}"

              {"ci", "gate", _} ->
                "${{ steps.versions.outputs.#{default[tool]} }}"

              {"ci", "coverage", _} ->
                "${{ needs.coverage-producer.outputs.#{default[tool]} }}"

              {"ci", _, _} ->
                "${{ needs.gate.outputs.#{default[tool]} }}"

              {"publish", upload, _} when upload in @publish_upload_jobs ->
                "${{ needs.verify.outputs.#{default[tool]} }}"

              _ ->
                "${{ steps.versions.outputs.#{default[tool]} }}"
            end

          assert version == expected, "#{name}/#{job_name}: #{input}"
          variable = "TOOLCHAIN_" <> String.upcase(tool)
          assert check =~ "#{variable}: #{version}\n"
          tool <> ~s|="$#{variable}"|
        end

      if name == "publish" and job_name in @publish_upload_jobs do
        refute check =~ "toolchain.sh", "#{name}/#{job_name}: no repository code"

        for {tool, _input} <- tools do
          assert check =~ ~s|$TOOLCHAIN_#{String.upcase(tool)}"|, "#{name}/#{job_name}"
        end
      else
        assert check =~
                 "run: scripts/toolchain.sh --installed " <> Enum.join(arguments, " ") <> "\n"
      end

      assert length(Regex.scan(~r/^          TOOLCHAIN_[A-Z]+:/m, check)) == length(tools)

      if action == "erlef/setup-beam" do
        assert setup =~ "version-type: strict"
        assert setup =~ "install-hex: false"
      end

      if action == "actions/setup-go" do
        assert setup =~ "actions/setup-go@d8cbb8045d7f43706b9177cceb36c1f91a6644d5 # v7.1.0"
      end
    end
  end

  test "the jobs in the publish environment are exactly the upload jobs" do
    credential_jobs =
      for {job_name, job} <- jobs(workflow("publish")),
          job =~ "    environment: publish\n",
          do: job_name

    assert Enum.sort(credential_jobs) == Enum.sort(@publish_upload_jobs)
  end

  # A credential job runs no release_commit code: its toolchain reader is the
  # workflow revision's byte copy, checked out alone before any artifact arrives.
  test "publication and Pages runner jobs keep their measured timeouts" do
    unmeasured = [{"publish", "upload"}, {"publish", "read-back"}]

    for name <- ~w(publish pages), {job_name, job} <- jobs(workflow(name)) do
      assert job =~ "    runs-on:", "#{name}/#{job_name} must be a measured runner job"

      if {name, job_name} in unmeasured do
        assert job =~ "timeout-minutes: 10 # No green run yet."
      else
        assert [_, duration, _run, timeout] =
                 Regex.run(
                   ~r/# Twice the slowest green run, at least 5 min: (\d+\.\d+) min, run (\d+)\.\n    timeout-minutes: (\d+)\n/,
                   job
                 )

        assert String.to_integer(timeout) == max(5, ceil(2 * String.to_float(duration)))
      end
    end
  end

  test "CI timeouts record a green duration and margin within each job's bound" do
    bounds = %{
      "gate" => 12,
      "compatibility" => 7,
      "quality-setup" => 5,
      "quality" => 22,
      "hex-qualification" => 5,
      "platforms" => 14,
      "coverage-producer" => 7,
      "coverage" => 5,
      "typescript-consumers" => 6,
      "qualified" => 5
    }

    for {name, job} <- jobs(workflow("ci")) do
      assert [_, policy, timeout] =
               Regex.run(~r/((?:^    # [^\n]+\n)+)^    timeout-minutes: (\d+)$/m, job),
             name

      assert policy =~ ~r/\(\d{11}(?:, [^)]+)?\)/, name
      pattern = ~r/(\d+)s\s+(?:\([^)]*\)\s+)?(?:# )?\+ (\d+)s/

      assert [_, measured, margin] = Regex.run(pattern, policy), name

      seconds = String.to_integer(measured) + String.to_integer(margin)
      minutes = String.to_integer(timeout)
      assert String.to_integer(margin) > 0, name
      assert seconds == minutes * 60 and minutes <= Map.fetch!(bounds, name), name
    end
  end

  test "all runners are pinned public images and every checkout discards credentials" do
    for name <- @workflows do
      source = workflow(name)
      refute source =~ "vars."
      refute source =~ "self-hosted"
      refute source =~ "BASELABS_RUNNER"

      for {_name, job} <- jobs(source),
          [_, runner] <- Regex.scan(~r/^    runs-on: (.+)$/m, job) do
        assert runner in ["ubuntu-24.04", "${{ matrix.os }}"]

        if runner == "${{ matrix.os }}" do
          assert job =~ "os: [ubuntu-24.04, macos-15, windows-2025]"
        end
      end

      for step <- steps(source), step =~ "uses: actions/checkout@" do
        assert step =~ "persist-credentials: false"
      end
    end
  end

  test "project dependency fetches are locked and the edit gate audits both lockfiles" do
    gate_script = File.read!("scripts/ci-gate.sh")

    for source <- [workflow("ci"), workflow("publish"), gate_script] do
      assert source =~ "mix deps.get --check-locked"
      refute Regex.match?(~r/mix deps.get(?! --check-locked)/, source)
    end

    gate = Map.new(jobs(workflow("ci")))["gate"]
    assert gate =~ "run: python3 scripts/covering_parity.py check"
    assert gate =~ "shell: bash\n        run: python3 scripts/covering_parity.py check"
    assert gate =~ "shell: bash\n        run: scripts/ci-gate.sh"
    refute gate =~ "--dispatch"

    assert gate_script =~ "mix hex.audit"
    assert gate_script =~ "mix 'do' deps.audit + credo --strict"
    assert gate_script =~ "mix deps.unlock --check-unused"
    assert gate_script =~ "mix format --check-formatted"

    assert [_, locked, audit] =
             Regex.run(
               ~r/(npm ci --dry-run[^\n]*)\n[^\n]*(npm audit[^\n]*)/,
               gate_script
             )

    assert locked == "npm ci --dry-run --ignore-scripts --no-audit --no-fund"
    assert audit == "npm audit --audit-level=high"
  end

  test "product proofs wait for the edit gate and the coverage floor waits for its producer" do
    ci = YamlElixir.read_from_file!(".github/workflows/ci.yml")["jobs"]
    assert ci["gate"]["env"]["GATE_CLASS"] == "edit-computable"
    refute ci["gate"]["needs"]

    for {name, job} <- Map.drop(ci, ["gate", "coverage", "qualified"]) do
      assert "gate" in List.wrap(job["needs"]), name
      refute job["if"], name
    end

    assert ci["coverage"]["needs"] == "coverage-producer"
    producer = ci["coverage-producer"]
    assert producer["runs-on"] == "ubuntu-24.04"

    for name <- ["compatibility", "platforms", "coverage-producer"] do
      assert Enum.any?(ci[name]["steps"], fn step ->
               (step["run"] || "") =~ "mix test --formatter ExUnit.CLIFormatter" and
                 step["run"] =~ "--formatter AgentBlueprintProtocol.TestProgress"
             end),
             name
    end

    coverage_options = "--cover --export-coverage contributor --seed 42 --warnings-as-errors"

    assert Enum.any?(producer["steps"], fn step ->
             (step["run"] || "") =~ coverage_options
           end)

    assert Enum.any?(producer["steps"], &(&1["with"]["path"] == "cover/contributor.coverdata"))

    assert Enum.any?(ci["coverage"]["steps"], fn step ->
             (step["run"] || "") =~ "test -s cover/contributor.coverdata\nmix test.coverage"
           end)
  end

  test "full checkouts belong only to jobs that inspect repository history" do
    readers = %{
      "gate" => "fetch-depth: 0",
      "platforms" => "fetch-depth: 0",
      "quality" => "fetch-depth: ${{ matrix.proof == 'packages' && '0' || '1' }}"
    }

    for {name, job} <- jobs(workflow("ci")) do
      if Map.has_key?(readers, name) do
        assert job =~ Map.fetch!(readers, name), name
        assert job =~ "# History:", name
      else
        refute job =~ "fetch-depth:", name
      end
    end
  end

  defp workflow(name), do: File.read!(".github/workflows/#{name}.yml")

  defp jobs(workflow) do
    [_, jobs] = String.split(workflow, "\njobs:\n", parts: 2)

    for [_, name, body] <-
          Regex.scan(~r/^  ([a-z][a-z0-9-]*):\n(.*?)(?=^  [a-z][a-z0-9-]*:\n|\z)/ms, jobs),
        do: {name, body}
  end

  defp steps(source), do: source |> String.split("      - name: ") |> tl()
end
