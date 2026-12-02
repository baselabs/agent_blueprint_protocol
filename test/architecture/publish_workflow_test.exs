# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.Architecture.PublishWorkflowTest do
  use ExUnit.Case, async: true

  @owners ~s|contains(fromJSON('["corepay","palermo-git"]'), github.actor) && | <>
            ~s|contains(fromJSON('["corepay","palermo-git"]'), github.triggering_actor)|
  @package "agent_blueprint_protocol"
  @hex_action "baselabs/.github/.github/actions/hex-publish@654fcd0ef63daf8e3f79dfeb4ca900adffd0d4e2"
  @release_commit "${{ inputs.release_commit }}"
  @changelog_stamp "Refuse a package whose changelog is not stamped for its version"
  @changelog_stamp_sha256 "2a912ae3e07700555d8827da491b8875207341808b4a6c1137c07129f0cbfa30"

  test "publication uses one commit input and one owner-gated upload environment" do
    workflow = read_workflow("publish")
    jobs = workflow["jobs"]
    assert %{"workflow_dispatch" => %{"inputs" => inputs}} = workflow["on"]
    assert Map.keys(workflow["on"]) == ["workflow_dispatch"]
    assert Map.keys(inputs) == ["release_commit"]
    assert %{"required" => true, "type" => "string"} = inputs["release_commit"]
    assert workflow["permissions"] == %{"contents" => "read"}
    assert workflow["concurrency"] == %{"group" => "publish", "cancel-in-progress" => false}
    assert Enum.sort(Map.keys(jobs)) == ~w(livebooks read-back smoke upload verify)

    for {name, job} <- jobs do
      if name == "read-back" do
        assert job["if"] == @owners <> " && needs.upload.outputs.publication == 'served'"
      else
        assert job["if"] == @owners
      end

      assert hd(job["steps"])["name"] == "Refuse refs outside the default branch"

      if name == "upload" do
        assert job["environment"] == "publish"

        assert job["permissions"] == %{
                 "actions" => "read",
                 "contents" => "read",
                 "id-token" => "write"
               }
      else
        refute Map.has_key?(job, "environment")
        refute (job["permissions"] || %{})["id-token"] == "write"
      end
    end

    source = workflow("publish")
    refute source =~ "contents: write"
    refute source =~ ~r/\bgh\s+release\b|^\s+git (?:push|tag)\b/m
    refute source =~ ~r{^\s+uses:\s*\./}m
    refute File.exists?(".github/workflows/postpublish.yml")
  end

  test "source, qualification and consumer checks precede the registry uploads" do
    publish = read_workflow("publish")["jobs"]
    verify = publish["verify"]
    upload = publish["upload"]
    assert upload["needs"] == "verify"

    assert verify["permissions"] == %{
             "actions" => "read",
             "checks" => "read",
             "contents" => "read"
           }

    assert named(verify, "Check out source")["with"]["ref"] ==
             "${{ steps.release.outputs.commit }}"

    assert verify["outputs"]["release_commit"] == "${{ steps.release.outputs.commit }}"
    assert verify["outputs"]["qualification-run"] == "${{ steps.qualification.outputs.run }}"
    assert verify["outputs"]["package-sha256"] == "${{ steps.packages.outputs.package-sha256 }}"

    choice = named(verify, "Select the earliest retained Hex qualification")
    assert choice["env"]["RELEASE_COMMIT"] == "${{ steps.release.outputs.commit }}"
    assert choice["run"] =~ "actions/workflows/ci.yml/runs?head_sha="
    assert choice["run"] =~ ~s|.head_branch == ("kci/" + $sha)|
    assert choice["run"] =~ "sort_by([.run_started_at, .id])"
    assert choice["run"] =~ ".expired == false"

    assert named(verify, "Download qualified Hex archives for the consumer gates")["with"] == %{
             "name" => "hex-hexpm-#{@package}",
             "path" => "${{ runner.temp }}/qualified-hex",
             "github-token" => "${{ github.token }}",
             "run-id" => "${{ steps.qualification.outputs.run }}",
             "digest-mismatch" => "error"
           }

    body = workflow("publish") |> job("verify")
    assert_before(body, "Validate the release commit", "uses: actions/checkout@")
    assert_before(body, "Require default-branch ancestry", "Select the earliest retained")
    assert_before(body, "Require successful qualification", "Select the earliest retained")
    assert_before(body, "Download qualified Hex archives", "Verify both release packages")
    assert_before(body, "Verify the packed npm artifact", "Verify both release packages")
    assert_before(body, "Verify both release packages", "Plan the npm upload")
    assert_before(body, "Check final-release promotion", "npm pack . --ignore-scripts")
    assert body =~ ~S(mix release.promote --check-final "$VERSION")
    assert body =~ ~S|expected="$(jq -er .package_sha256 "$qualified")"|
    assert body =~ ~S(test "$sha" = "$expected")
    refute body =~ "mix hex.build"

    absent = named(verify, "Refuse serving Hex before npm")
    assert absent["if"] == "steps.npm.outputs.npm == 'upload'"
    assert absent["run"] =~ "https://hex.pm/api/packages/#{@package}/releases/"
    assert absent["run"] =~ ~S("$status" != 404)
    assert absent["run"] =~ "https://repo.hex.pm/docs/#{@package}-$VERSION.tar.gz"
    assert absent["run"] =~ ~S("$docs" != 404)

    served = named(verify, "Exercise the served npm kit before Hex upload")
    assert served["if"] == "steps.npm.outputs.npm == 'served'"
    assert served["run"] =~ ~s(npm install --ignore-scripts --no-audit --no-fund)
    assert served["run"] =~ "npx --no-install verifier"

    assert served["run"] =~
             ~S(cmp "$RUNNER_TEMP/kit-report.json" "$RUNNER_TEMP/verified-report.json")
  end

  test "only the serial Mix jobs disable the build-directory lock" do
    overrides =
      for path <- Path.wildcard(".github/workflows/*.{yml,yaml}"),
          {name, job} <- YamlElixir.read_from_file!(path)["jobs"],
          {:ok, value} <- [Map.fetch(job["env"] || %{}, "MIX_OS_CONCURRENCY_LOCK")] do
        {Path.basename(path), name, value}
      end

    assert Enum.sort(overrides) == [
             {"ci.yml", "compatibility", "0"},
             {"ci.yml", "coverage", "0"},
             {"ci.yml", "coverage-producer", "0"},
             {"ci.yml", "gate", "0"},
             {"ci.yml", "hex-qualification", "0"},
             {"ci.yml", "platforms", "0"},
             {"ci.yml", "quality", "0"},
             {"ci.yml", "typescript-consumers", "0"},
             {"publish.yml", "read-back", "0"},
             {"publish.yml", "upload", "0"}
           ]
  end

  test "qualification, upload and read-back use the same action and Hex client pins" do
    ci = read_workflow("ci")["jobs"]
    publish = read_workflow("publish")["jobs"]
    qualification = ci["hex-qualification"]
    upload = publish["upload"]
    read_back = publish["read-back"]
    step = hex_step(qualification)

    assert step["with"] == %{
             "operation" => "qualify",
             "package" => @package,
             "package-directory" => "."
           }

    assert List.last(qualification["steps"]) == step
    assert "hex-qualification" in ci["qualified"]["needs"]
    refute Map.has_key?(qualification, "environment")
    refute Map.has_key?(step, "if")

    [_, pin] = String.split(@hex_action, "@")

    version_url =
      "https://raw.githubusercontent.com/baselabs/.github/#{pin}/.github/actions/hex-publish/hex-version"

    for job <- [qualification, upload, read_back] do
      hex = hex_step(job)
      setup = named(job, "Set up BEAM")
      installed = named(job, "Verify installed BEAM versions")
      client = named(job, "Install the Hex client pinned by the release action")
      assert client["working-directory"] == "${{ runner.temp }}"
      assert client["run"] =~ version_url
      assert client["run"] =~ ~S(mix local.hex "$version" --force)

      [setup_at, installed_at, hex_at, action_at] =
        Enum.map([setup, installed, client, hex], fn step ->
          Enum.find_index(job["steps"], &(&1 == step))
        end)

      assert setup_at < installed_at and installed_at < hex_at and hex_at < action_at
    end

    for job <- [publish["verify"], upload, read_back] do
      checkout = named(job, "Check out source")
      assert checkout["with"]["fetch-depth"] == 0
      assert checkout["with"]["persist-credentials"] == false
    end

    for job <- [upload, read_back] do
      assert named(job, "Check out source")["with"]["ref"] == @release_commit
    end

    declared = ".github/hex-packages.json" |> File.read!() |> :json.decode()
    assert Map.keys(declared) == [@package]
    assert %{"app" => @package, "directory" => ".", "files" => files} = declared[@package]
    refute Map.has_key?(declared[@package], "aliases")
    assert files == Enum.sort(Enum.uniq(files))

    assert Enum.all?(
             [
               "CHANGELOG.md",
               "LICENSE",
               "LICENSES/Apache-2.0.txt",
               "mix.exs",
               "lib/#{@package}.ex"
             ],
             &(&1 in files)
           )

    refute "REUSE.toml" in files
  end

  test "upload stages npm first and gives only the pinned Hex action the organization key" do
    workflow = read_workflow("publish")
    upload = workflow["jobs"]["upload"]
    hex = hex_step(upload)
    assert hex["if"] == "needs.verify.outputs.npm == 'served'"

    assert hex["with"] == %{
             "operation" => "upload",
             "package" => @package,
             "package-directory" => ".",
             "release-commit" => @release_commit,
             "qualification-run" => "${{ needs.verify.outputs.qualification-run }}",
             "organization-read-key" => "${{ secrets.HEX_ORG_KEY_PUBLISH_API_READ }}"
           }

    for output <- ~w(qualification-run qualification-sha256 version) do
      assert upload["outputs"][output] == "${{ steps.hex.outputs.#{output} }}"
    end

    assert length(Regex.scan(~r/secrets\.HEX_ORG_KEY_PUBLISH_API_READ/, workflow("publish"))) == 1

    for path <- Path.wildcard(".github/workflows/*.yml") do
      refute File.read!(path) =~ "HEX_API_KEY"
    end

    stage = named(upload, "Publish the npm kit (staged trusted publishing, provenance)")
    assert stage["id"] == "stage"
    assert stage["if"] == "needs.verify.outputs.npm == 'upload'"
    assert stage["working-directory"] == "${{ runner.temp }}"
    assert stage["run"] =~ "npm stage publish"
    assert stage["run"] =~ "--ignore-scripts --access public --provenance"

    # A refused stage fails the job; an accepted stage is its own outcome, not a failure.
    [submit, accepted] = String.split(stage["run"], "\nfi\n", parts: 2)
    assert submit =~ "exit 1"
    refute accepted =~ "exit 1"
    assert accepted =~ ~S(printf 'npm=staged\nintegrity=%s\n' "$integrity" >> "$GITHUB_OUTPUT")
    assert accepted =~ "GITHUB_STEP_SUMMARY"
    assert stage["run"] =~ ~S(openssl dgst -sha512 -binary "$archive")

    assert upload["outputs"]["publication"] ==
             "${{ steps.stage.outputs.npm || needs.verify.outputs.npm }}"

    assert accepted =~ "::notice title=Staged for approval::"
    assert upload["outputs"]["npm-integrity"] == "${{ steps.stage.outputs.integrity }}"

    for name <- [
          "Set up BEAM",
          "Verify installed BEAM versions",
          "Install the Hex client pinned by the release action",
          "Check out source"
        ] do
      assert named(upload, name)["if"] == "needs.verify.outputs.npm == 'served'"
    end

    download = named(upload, "Download the verified release artifacts")
    assert download["with"]["digest-mismatch"] == "error"

    body = workflow("publish") |> job("upload")
    assert_before(body, "npm stage publish", "Check out source")
    assert_before(body, "Check out source", "Upload qualified Hex archives")

    for step <- upload["steps"], command = step["run"] || "" do
      refute command =~ ~r/mix (?:run|compile|deps|docs|hex\.build)/
      refute command =~ "npm run"
      refute command =~ "scripts/"
    end
  end

  test "read-back binds both registries and every consumer file into one release asset bundle" do
    publish = read_workflow("publish")["jobs"]
    read_back = publish["read-back"]
    assert read_back["needs"] == ["verify", "upload"]
    assert read_back["permissions"] == %{"actions" => "read", "contents" => "read"}

    assert hex_step(read_back)["with"] == %{
             "operation" => "read-back",
             "package" => @package,
             "package-directory" => ".",
             "release-commit" => @release_commit,
             "qualification-run" => "${{ needs.upload.outputs.qualification-run }}",
             "qualification-sha256" => "${{ needs.upload.outputs.qualification-sha256 }}",
             "release-assets-directory" => "${{ runner.temp }}/release-assets"
           }

    compare = named(read_back, "Verify and assemble consumer release assets")
    assert compare["env"]["SERVED_COMMIT"] == "${{ steps.served.outputs.commit }}"

    assert compare["env"]["VERIFIED_PACKAGE_SHA256"] ==
             "${{ needs.verify.outputs.package-sha256 }}"

    assert compare["run"] =~ ~S(test "$SERVED_COMMIT" = "$RELEASE_COMMIT")
    assert compare["run"] =~ ~S(test "$HEX_VERSION" = "$VERSION")
    assert compare["run"] =~ "sha256sum --check SHA256SUMS"
    assert compare["run"] =~ "node scripts/npm_release_state.mjs read-back"

    for file <- ~w(release-manifest.json certified-results.json verifier-${VERSION}.tar.gz) do
      assert compare["run"] =~ file
    end

    artifacts =
      for {_name, job} <- publish,
          step <- job["steps"],
          step["with"]["name"] == "release-assets",
          do: step

    assert [assets] = artifacts
    assert assets["uses"] =~ "actions/upload-artifact@"

    assert assets["with"] == %{
             "name" => "release-assets",
             "path" => "${{ runner.temp }}/release-assets/",
             "if-no-files-found" => "error",
             "retention-days" => 7
           }

    body = workflow("publish") |> job("read-back")
    assert_before(body, "Verify served Hex archives", compare["name"])
    assert_before(body, "Verify and assemble consumer release assets", "name: release-assets")
    assert List.last(read_back["steps"])["if"] == "always()"
  end

  test "the first job checks ancestry, exact-commit qualification, versions and tag before building" do
    verify = workflow("publish") |> job("verify")
    assert step(verify, "Check out source") =~ "fetch-depth: 0"
    ancestry = step(verify, "Require default-branch ancestry")
    assert ancestry =~ "RELEASE_COMMIT: ${{ steps.release.outputs.commit }}"
    assert ancestry =~ "DEFAULT_BRANCH: ${{ github.event.repository.default_branch }}"

    assert ancestry =~
             ~s|git merge-base --is-ancestor "$RELEASE_COMMIT" "refs/remotes/origin/$DEFAULT_BRANCH"|

    assert ancestry =~ "exit 1"
    qualified = step(verify, "Require successful qualification of the release commit")
    assert qualified =~ "RELEASE_COMMIT: ${{ steps.release.outputs.commit }}"
    assert qualified =~ "GITHUB_TOKEN: ${{ github.token }}"
    assert qualified =~ ~s|os.environ["GITHUB_TOKEN"]|

    assert qualified =~
             ~s|/commits/{commit}/check-runs?check_name=qualified&filter=all&per_page=100&page={page}|

    assert qualified =~ ~s|check.get("name") == "qualified"|
    assert qualified =~ ~s|check.get("head_sha") == commit|
    assert qualified =~ ~s|check.get("conclusion") == "success"|
    assert qualified =~ "page += 1"
    assert qualified =~ "raise SystemExit"
    refute qualified =~ "continue-on-error"

    assert_before(verify, "Require default-branch ancestry", "Read the default toolchain")
    assert_before(verify, "Require successful qualification", "Read the default toolchain")

    assert_before(
      verify,
      "Read and compare the source package versions",
      "bash scripts/check_publication.sh"
    )

    assert_before(verify, "bash scripts/check_publication.sh", "Install the pinned Hex client")
    assert_before(verify, "bash scripts/check_publication.sh", "mix deps.get --check-locked")
  end

  test "publication refuses either package tag and any existing historical bare tag" do
    AgentBlueprintProtocol.Scratch.with_dir("publication-tags", fn dir ->
      script = Path.expand("scripts/check_publication.sh")
      remote = AgentBlueprintProtocol.Scratch.dir!(dir, "origin")
      checkout = AgentBlueprintProtocol.Scratch.dir!(dir, "checkout")
      AgentBlueprintProtocol.Scratch.init_git!(remote)
      AgentBlueprintProtocol.Scratch.init_git!(checkout)

      assert {_, 0} =
               System.cmd("git", ["commit", "--allow-empty", "--no-gpg-sign", "-m", "release"],
                 cd: remote
               )

      assert {_, 0} = System.cmd("git", ["remote", "add", "origin", remote], cd: checkout)

      for {version, tag} <- [
            {"9.8.7", "baselabs_agent_blueprint_protocol-v9.8.7"},
            {"9.8.6", "baselabs_agent_blueprint_protocol_verifier-v9.8.6"},
            {"9.8.5", "v9.8.5"}
          ] do
        assert {_, 0} = System.cmd("git", ["tag", tag], cd: remote)

        assert {output, 1} =
                 System.cmd("bash", [script],
                   cd: checkout,
                   env: [{"VERSION", version}],
                   stderr_to_stdout: true
                 )

        assert output =~ "Refusing an existing release tag"
      end
    end)
  end

  test "npm keeps the standard changelog gate before staging" do
    workflow = workflow("publish")
    verify = job(workflow, "verify")
    [stamp] = changelog_steps(workflow)
    [^stamp] = changelog_steps(verify)
    archive = ~S|"verified-release/agent-blueprint-protocol-verifier-${VERSION}.tgz"|
    assert stamp =~ ~s|python3 -I - #{archive} "$VERSION" <<'PY'|

    normalized =
      ("- name: " <> String.trim_trailing(stamp, "\n") <> "\n")
      |> String.replace(~r/^ {6}/m, "")
      |> String.replace(archive, "path/to/package-archive", global: false)

    assert Base.encode16(:crypto.hash(:sha256, normalized), case: :lower) ==
             @changelog_stamp_sha256

    assert_before(verify, "Verify both release packages", stamp)
    assert_before(workflow, stamp, "Plan the npm upload")
    assert_before(workflow, stamp, "npm stage publish")
  end

  @tag skip: match?({:win32, _}, :os.type())
  test "the npm changelog gate accepts a stamped archive and refuses Unreleased entries" do
    [stamp] = changelog_steps(workflow("publish"))
    version = Mix.Project.config()[:version]
    changelog = File.read!("CHANGELOG.md")

    unreleased =
      String.replace(changelog, "## [Unreleased]\n", "## [Unreleased]\n\n- Unshipped entry.\n",
        global: false
      )

    AgentBlueprintProtocol.Scratch.with_dir("changelog-stamp", fn dir ->
      script_path = Path.join(dir, "check.py")
      npm = Path.join(dir, "package.tgz")
      [_, script] = Regex.run(~r/<<'PY'\n(.*?)^ {10}PY$/ms, stamp)
      File.write!(script_path, String.replace(script, ~r/^ {10}/m, ""))

      for {text, expected_status, message} <- [
            {changelog, 0, "the packaged CHANGELOG is stamped for #{version}"},
            {unreleased, 1, ~s|entries above #{version}, under "[Unreleased]"|}
          ] do
        assert :ok =
                 :erl_tar.create(
                   String.to_charlist(npm),
                   [{~c"package/CHANGELOG.md", text}],
                   [:compressed]
                 )

        {output, status} =
          System.cmd("python3", ["-I", script_path, npm, version], stderr_to_stdout: true)

        assert status == expected_status, output
        assert output =~ message
      end
    end)
  end

  test "actions stay fully pinned and uncached and shell inputs enter through env" do
    for name <- ~w(ci publish pages) do
      source = workflow(name)
      assert source =~ "permissions:\n  contents: read"
      refute source =~ "actions/cache"
      refute source =~ "BASELABS_RUNNER"

      for [_, action] <- Regex.scan(~r/^\s+uses: (.+)$/m, source) do
        assert action == @hex_action or Regex.match?(~r/@[0-9a-f]{40} # v\d+\.\d+\.\d+$/, action)
      end

      for step <- steps(source) do
        if step =~ "uses: actions/checkout@", do: assert(step =~ "persist-credentials: false")
        if step =~ "uses: actions/setup-node@", do: assert(step =~ "package-manager-cache: false")

        if step =~ "uses: erlef/setup-beam@" do
          assert step =~ "version-type: strict"
          assert step =~ "install-hex: false"
        end

        if step =~ "        run:" do
          [_, run] = String.split(step, "        run:", parts: 2)
          [run | _] = Regex.split(~r/^        (?:env|shell):/m, run, parts: 2)
          refute run =~ "${{"
        end
      end
    end
  end

  test "every uploaded artifact expires after one day in-run or seven days for maintainers" do
    retention =
      for name <- ~w(ci pages publish),
          step <- steps(workflow(name)),
          Regex.match?(~r/uses: actions\/upload-(pages-)?artifact@/, step) do
        artifact =
          case Regex.run(~r/^\s+name: (\S+)$/m, step) do
            [_, artifact] -> artifact
            nil -> "#{name}:pages"
          end

        [_, days] = Regex.run(~r/^\s+retention-days: (\d+)$/m, step) || [nil, nil]
        {artifact, days}
      end

    assert Enum.sort(retention) ==
             [
               {"contributor-coverage", "1"},
               {"pages:pages", "1"},
               {"quality-kit", "1"},
               {"release-assets", "7"},
               {"verified-release", "1"}
             ]
  end

  test "credential-free published-package checks need the upload and retain their measured platforms" do
    workflow = workflow("publish")

    for {name, duration, run, limit} <- [
          {"smoke", "0.5", "44085034568", 5},
          {"livebooks", "2.9", "44022461020", 6}
        ] do
      job = job(workflow, name)
      assert job =~ "needs: [verify, read-back]"
      assert job =~ "permissions:\n      contents: read"
      assert job =~ "ABP_VERSION: ${{ needs.verify.outputs.version }}"
      assert job =~ "os: [ubuntu-24.04, macos-15, windows-2025]"
      assert job =~ "# Measured as this repository's postpublish.yml #{name} job."
      assert job =~ "#{duration} min, run #{run}.\n    timeout-minutes: #{limit}"
      refute job =~ "environment:"
      refute job =~ "secrets."
      refute job =~ "HEX_HOME"
    end

    assert job(workflow, "smoke") =~ "node scripts/postpublish_smoke.mjs"
    livebooks = job(workflow, "livebooks")
    assert livebooks =~ "fetch-depth: 0"
    assert livebooks =~ "elixir scripts/verify_release_packages.exs --registry"
  end

  test "Pages stays an owner's default-branch dispatch" do
    pages = workflow("pages")
    refute pages =~ "head_sha"
    [_, triggers] = String.split(pages, "\non:\n", parts: 2)
    [triggers | _] = String.split(triggers, "\npermissions:", parts: 2)
    assert String.trim(triggers) == "workflow_dispatch:"

    for {_name, job} <- jobs(pages) do
      assert_default_branch_first(job)
      assert job =~ "    if: " <> @owners <> "\n"
    end

    assert job(pages, "deploy") =~ "name: github-pages"

    assert pages =~
             "# This default-branch checkout deploys site/; it does not identify a package release."
  end

  @tag skip: match?({:win32, _}, :os.type())
  test "the actual SHA guard refuses refs, malformed SHAs and shell text before use" do
    validation = workflow("publish") |> job("verify") |> step("Validate the release commit")
    [_, script] = String.split(validation, "        run: |\n", parts: 2)

    AgentBlueprintProtocol.Scratch.with_dir("release-sha", fn dir ->
      output = Path.join(dir, "output")
      sha = String.duplicate("a1", 20)

      assert {_, 0} =
               System.cmd("bash", ["-c", script],
                 env: [{"RELEASE_COMMIT", sha}, {"GITHUB_OUTPUT", output}]
               )

      assert File.read!(output) == "commit=#{sha}\n"
      File.rm!(output)

      for value <- [
            "",
            String.upcase(sha),
            "main",
            "refs/heads/main",
            String.duplicate("a", 39),
            String.duplicate("a", 41),
            String.duplicate("g", 40),
            " #{sha}",
            "#{sha}\n",
            "#{sha}\n#{sha}",
            "$(exit 0)"
          ] do
        assert {_, 1} =
                 System.cmd("bash", ["-c", script],
                   env: [{"RELEASE_COMMIT", value}, {"GITHUB_OUTPUT", output}]
                 )

        refute File.exists?(output)
      end
    end)
  end

  @tag skip: match?({:win32, _}, :os.type())
  test "the actual ref guard and prerelease npm tag selection execute correctly" do
    workflow = workflow("publish")

    [_, guard] =
      workflow |> job("verify") |> steps() |> hd() |> String.split("        run: |\n", parts: 2)

    for {ref, default, status} <- [
          {"refs/heads/main", "main", 0},
          {"refs/heads/stable", "stable", 0},
          {"refs/heads/main", "stable", 1},
          {"refs/tags/v1.0.0", "main", 1}
        ] do
      assert {_, ^status} =
               System.cmd("bash", ["-c", guard],
                 env: [{"RELEASE_REF", ref}, {"DEFAULT_BRANCH", default}]
               )
    end

    [npm] = Regex.run(~r/NPM_TAG=latest\n[^\n]*if \[\[ [^\n]*NPM_TAG=rc; fi/, workflow)

    for {version, tag} <- [{"1.0.0-rc.1", "rc"}, {"1.0.0", "latest"}] do
      assert {^tag, 0} =
               System.cmd("bash", ["-c", npm <> ~s(\nprintf '%s' "$NPM_TAG")],
                 env: [{"VERSION", version}]
               )
    end
  end

  defp read_workflow(name), do: YamlElixir.read_from_file!(".github/workflows/#{name}.yml")

  defp named(job, name), do: Enum.find(job["steps"], &(&1["name"] == name))

  defp hex_step(job) do
    assert [step] = Enum.filter(job["steps"], &(&1["uses"] == @hex_action))
    step
  end

  defp workflow(name), do: File.read!(".github/workflows/#{name}.yml")

  defp jobs(source) do
    [_, body] = String.split(source, "\njobs:\n", parts: 2)

    for [_, name, job] <-
          Regex.scan(~r/^  ([a-z][a-z0-9-]*):\n(.*?)(?=^  [a-z][a-z0-9-]*:\n|\z)/ms, body),
        do: {name, job}
  end

  defp job(source, name), do: source |> jobs() |> Map.new() |> Map.fetch!(name)

  defp steps(source) do
    source
    |> String.split("      - name: ")
    |> tl()
    |> Enum.map(fn step ->
      Regex.split(~r/^  [a-z][a-z0-9-]*:\n/m, step, parts: 2) |> hd()
    end)
  end

  defp step(job, name), do: Enum.find(steps(job), &String.starts_with?(&1, name <> "\n"))

  defp changelog_steps(source) do
    Enum.filter(steps(source), &String.starts_with?(&1, @changelog_stamp <> "\n"))
  end

  defp assert_default_branch_first(job) do
    [guard | _] = steps(job)
    assert String.starts_with?(guard, "Refuse refs outside the default branch\n")
    assert guard =~ "RELEASE_REF: ${{ github.ref }}"
    assert guard =~ "DEFAULT_BRANCH: ${{ github.event.repository.default_branch }}"
    assert guard =~ ~s|if [ "$RELEASE_REF" != "refs/heads/$DEFAULT_BRANCH" ]; then|
    assert guard =~ "exit 1"
  end

  defp assert_before(source, earlier, later) do
    {first, _} = :binary.match(source, earlier)
    {second, _} = :binary.match(source, later)
    assert first < second
  end
end
