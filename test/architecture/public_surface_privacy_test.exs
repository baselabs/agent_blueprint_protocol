# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

Code.require_file("../../scripts/check_public_privacy.exs", __DIR__)

defmodule AgentBlueprintProtocol.Architecture.PublicSurfacePrivacyTest do
  use ExUnit.Case, async: false

  import PublicPrivacyScan,
    only: [
      scan_repo: 3,
      scan_repo: 4,
      historical_content_forbidden?: 3,
      load_config!: 1,
      forbidden?: 3,
      candidates: 1,
      fingerprint: 2,
      privacy_key!: 1
    ]

  @moduletag timeout: :infinity
  @test_canary "public privacy canary"
  @test_key "public-test-key-for-privacy-scan-32-bytes"
  @test_config %{"key_env" => "PUBLIC_PRIVACY_TEST_KEY"}

  # maintenance.auto false: a commit in the throwaway repository must not
  # start git's detached background maintenance (the geometric repack, the
  # default from git 2.54), which writes into .git after the command returns
  # and races the on_exit cleanup.
  @git_env [
    {"GIT_GRAFT_FILE", "/dev/null"},
    {"GIT_CONFIG_COUNT", "2"},
    {"GIT_CONFIG_KEY_0", "advice.graftFileDeprecated"},
    {"GIT_CONFIG_VALUE_0", "false"},
    {"GIT_CONFIG_KEY_1", "maintenance.auto"},
    {"GIT_CONFIG_VALUE_1", "false"}
  ]

  test "a missing or short privacy key fails closed" do
    for key <- [nil, "", String.duplicate("k", 31), "  " <> String.duplicate("k", 31) <> "  "] do
      with_env([{@test_config["key_env"], key}], fn ->
        assert_raise RuntimeError, ~r/privacy key is required/, fn ->
          privacy_key!(@test_config)
        end
      end)
    end
  end

  test "a present privacy key is trimmed and enforces the scan" do
    with_env([{@test_config["key_env"], "  " <> @test_key <> "  "}], fn ->
      assert privacy_key!(@test_config) == @test_key
    end)
  end

  test "candidate normalization is red-capable without publishing protected terms" do
    test_hmacs = test_hmacs()
    assert forbidden?(@test_canary, test_hmacs, @test_key)

    parts = String.split(@test_canary, " ")

    for separator <- ["", " ", "_", "-"] do
      assert forbidden?(Enum.join(parts, separator), test_hmacs, @test_key)
    end
  end

  test "invalid UTF-8 is handled deterministically" do
    refute forbidden?(<<255, 254, 0, 1>>, test_hmacs(), @test_key)
    assert forbidden?("PUBLIC" <> <<255>> <> " PRIVACY CANARY", test_hmacs(), @test_key)
    assert forbidden?("publicpri" <> <<255>> <> "vacycanary", test_hmacs(), @test_key)
  end

  test "candidates are every run of one to three tokens or components, in each joining" do
    samples = [
      "",
      "solo",
      "two words",
      "Mixed-case_tokens and-hyphen_runs: 42 x_y-z\nnext line",
      Enum.map_join(1..40, " ", &"t#{&1}-c#{rem(&1, 7)}_d#{rem(&1, 3)}")
    ]

    for sample <- samples do
      assert MapSet.new(candidates(String.downcase(sample))) == reference_candidates(sample)
    end
  end

  # Work is counted in BEAM reductions, not wall time, so the bound holds on any
  # runner. Doubling the input doubles the reductions of a linear scan (2.0 on
  # the box) and quadruples those of the per-offset slicing it replaced (3.9).
  test "a long input is scanned in work linear in its length" do
    small = scan_reductions(10_000)
    large = scan_reductions(20_000)

    assert large / small < 2.5
  end

  test "historical contents are read whole from every reachable file version" do
    AgentBlueprintProtocol.Scratch.with_dir("public-privacy-batch", fn repo ->
      AgentBlueprintProtocol.Scratch.init_git!(repo)

      # Contents that would desynchronize a reader that frames objects by lines:
      # NUL bytes, a line shaped like a batch header, an empty file, no final newline.
      versions = [
        {"binary.bin", <<0, 1, 2, 0>> <> "\n0000000000000000000000000000000000000000 blob 9\n"},
        {"empty.txt", ""},
        {"no-newline.txt", "public protocol"},
        {"binary.bin", <<255, 0>> <> String.duplicate("x\n", 5000)}
      ]

      for {{path, content}, index} <- Enum.with_index(versions) do
        File.write!(Path.join(repo, path), content)
        git!(repo, ["add", path])
        git!(repo, ["commit", "-m", "version #{index}"])
      end

      refute historical_content_forbidden?(repo, test_hmacs(), @test_key)

      canary = @test_canary |> String.split(" ") |> Enum.join()
      File.write!(Path.join(repo, "late.txt"), <<0>> <> "\n" <> canary)
      git!(repo, ["add", "late.txt"])
      git!(repo, ["commit", "-m", "late"])
      git!(repo, ["rm", "late.txt"])
      git!(repo, ["commit", "-m", "remove late"])

      assert historical_content_forbidden?(repo, test_hmacs(), @test_key)
    end)
  end

  test "Git plumbing detects tracked, historical, merge, ref-name, and tag violations" do
    repo = AgentBlueprintProtocol.Scratch.dir!("public-privacy")

    on_exit(fn -> File.rm_rf!(repo) end)

    AgentBlueprintProtocol.Scratch.init_git!(repo)

    File.write!(Path.join(repo, "README.md"), "public protocol\n")
    git!(repo, ["add", "README.md"])
    git!(repo, ["commit", "-m", "clean root"])
    test_hmacs = test_hmacs()
    assert scan_repo(repo, test_hmacs, @test_key) == {0, false, false, false, false, false}

    canary = @test_canary |> String.split(" ") |> Enum.join()

    git!(repo, ["tag", "v-#{canary}"])
    assert scan_repo(repo, test_hmacs, @test_key) == {0, false, false, false, false, true}
    git!(repo, ["tag", "-d", "v-#{canary}"])

    git!(repo, ["tag", "-a", "v-canary", "-m", canary])
    assert scan_repo(repo, test_hmacs, @test_key) == {0, false, false, false, true, false}
    git!(repo, ["tag", "-d", "v-canary"])

    git!(repo, ["switch", "-c", "side"])
    File.write!(Path.join(repo, "side.txt"), "side\n")
    git!(repo, ["add", "side.txt"])
    git!(repo, ["commit", "-m", "side"])
    git!(repo, ["switch", "main"])
    File.write!(Path.join(repo, "main.txt"), "main\n")
    git!(repo, ["add", "main.txt"])
    git!(repo, ["commit", "-m", "main"])
    git!(repo, ["merge", "--no-commit", "side"])
    merge_path = canary <> ".txt"
    File.write!(Path.join(repo, merge_path), "merge-only path\n")
    git!(repo, ["add", merge_path])
    git!(repo, ["commit", "-m", "merge"])
    git!(repo, ["config", "log.diffMerges", "off"])

    original_merge = git!(repo, ["rev-parse", "HEAD"]) |> String.trim()
    first_parent = git!(repo, ["rev-parse", "HEAD^1"]) |> String.trim()
    second_parent = git!(repo, ["rev-parse", "HEAD^2"]) |> String.trim()
    clean_tree = git!(repo, ["rev-parse", "HEAD^1^{tree}"]) |> String.trim()

    replacement_merge =
      git!(repo, [
        "commit-tree",
        clean_tree,
        "-p",
        first_parent,
        "-p",
        second_parent,
        "-m",
        "merge"
      ])
      |> String.trim()

    git_with_replacements!(repo, ["replace", original_merge, replacement_merge])

    refute forbidden?(
             git_with_replacements!(repo, [
               "log",
               "--all",
               "--format=",
               "--name-only",
               "--diff-merges=separate"
             ]),
             test_hmacs,
             @test_key
           )

    merge_patch = git!(repo, ["show", "--format=", "--diff-merges=separate", "HEAD"])
    assert forbidden?(merge_patch, test_hmacs, @test_key)
    assert scan_repo(repo, test_hmacs, @test_key) == {1, false, true, false, false, false}

    git!(repo, ["rm", merge_path])
    git!(repo, ["commit", "-m", "remove merge-only file"])
    assert scan_repo(repo, test_hmacs, @test_key) == {0, false, true, false, false, false}

    content_path = "historical-content.txt"
    File.write!(Path.join(repo, content_path), canary <> "\n")
    git!(repo, ["add", content_path])
    git!(repo, ["commit", "-m", "historical content"])

    content_commit = git!(repo, ["rev-parse", "HEAD"]) |> String.trim()
    content_parent = git!(repo, ["rev-parse", "HEAD^1"]) |> String.trim()
    content_clean_tree = git!(repo, ["rev-parse", "HEAD^1^{tree}"]) |> String.trim()

    replacement_content =
      git!(repo, [
        "commit-tree",
        content_clean_tree,
        "-p",
        content_parent,
        "-m",
        "historical content"
      ])
      |> String.trim()

    git_with_replacements!(repo, ["replace", content_commit, replacement_content])

    {_output, replacement_grep_status} =
      System.cmd(
        "git",
        ["-C", repo, "grep", "--quiet", "-I", "-F", "-e", canary, content_commit, "--"],
        stderr_to_stdout: true
      )

    assert replacement_grep_status == 1
    assert historical_content_forbidden?(repo, test_hmacs, @test_key)

    git!(repo, ["rm", content_path])
    git!(repo, ["commit", "-m", "remove historical content"])
    assert scan_repo(repo, test_hmacs, @test_key) == {0, false, true, true, false, false}

    git_with_replacements!(repo, ["replace", "-d", original_merge])
    git_with_replacements!(repo, ["replace", "-d", content_commit])
    tip = git!(repo, ["rev-parse", "HEAD"]) |> String.trim()
    grafts_path = repo_git_path(repo, "info/grafts")
    shallow_path = repo_git_path(repo, "shallow")

    File.mkdir_p!(Path.dirname(grafts_path))
    File.write!(grafts_path, tip <> "\n")

    refute forbidden?(
             git_with_replacements!(repo, [
               "log",
               "--all",
               "--format=",
               "--name-only",
               "--diff-merges=separate"
             ]),
             test_hmacs,
             @test_key
           )

    assert scan_repo(repo, test_hmacs, @test_key) == {0, false, true, true, false, false}

    File.write!(shallow_path, tip <> "\n")

    assert_raise RuntimeError, ~r/full reachable history is required/, fn ->
      scan_repo(repo, test_hmacs, @test_key)
    end
  end

  test "the standalone command rejects a planted canary and accepts a clean repository" do
    AgentBlueprintProtocol.Scratch.with_dir("public-privacy-command", fn repo ->
      AgentBlueprintProtocol.Scratch.init_git!(repo)
      File.write!(Path.join(repo, "README.md"), "public protocol\n")
      git!(repo, ["add", "README.md"])
      git!(repo, ["commit", "-m", "clean root"])

      config_path = Path.join(repo, "privacy.json")

      File.write!(
        config_path,
        JSON.encode!(Map.put(@test_config, "forbidden_hmacs", MapSet.to_list(test_hmacs())))
      )

      script = Path.expand("scripts/check_public_privacy.exs")
      env = [{@test_config["key_env"], @test_key}]

      assert {_output, 0} =
               System.cmd("elixir", [script, config_path, repo],
                 env: env,
                 stderr_to_stdout: true
               )

      File.write!(Path.join(repo, "README.md"), @test_canary <> "\n")

      {output, status} =
        System.cmd("elixir", [script, config_path],
          cd: repo,
          env: env,
          stderr_to_stdout: true
        )

      assert status != 0
      assert output =~ "tracked files"
      refute output =~ @test_canary
      refute output =~ @test_key
    end)
  end

  test "recent fingerprints refuse new history and tracked files, not history before since" do
    AgentBlueprintProtocol.Scratch.with_dir("public-privacy-recent", fn repo ->
      AgentBlueprintProtocol.Scratch.init_git!(repo)
      canary = @test_canary |> String.split(" ") |> Enum.join()

      # Published before the boundary: a message, a path and a removed file version.
      File.write!(Path.join(repo, canary <> ".txt"), canary <> "\n")
      git!(repo, ["add", "."])
      git!(repo, ["commit", "-m", "old " <> canary])
      old = git!(repo, ["rev-parse", "HEAD"]) |> String.trim()
      tag!(repo, "v-old", old, canary, "2000-01-01T00:00:00Z")
      git!(repo, ["rm", canary <> ".txt"])
      File.write!(Path.join(repo, "README.md"), "public protocol\n")
      git!(repo, ["add", "README.md"])
      git!(repo, ["commit", "-m", "clean boundary"])
      since = git!(repo, ["rev-parse", "HEAD"]) |> String.trim()
      published = MapSet.new([git!(repo, ["rev-parse", "v-old"]) |> String.trim()])
      boundary = {since, published}
      hmacs = test_hmacs()

      assert scan_repo(repo, hmacs, @test_key) == {0, true, true, true, true, false}
      assert scan_repo(repo, hmacs, @test_key, boundary) == {0, false, false, false, false, false}

      # A local tool ref outside branches, tags and remote-tracking refs is never pushed.
      File.write!(Path.join(repo, "checkpoint.txt"), canary <> "\n")
      git!(repo, ["add", "checkpoint.txt"])
      checkpoint_tree = git!(repo, ["write-tree"]) |> String.trim()
      git!(repo, ["rm", "--cached", "--quiet", "checkpoint.txt"])
      File.rm!(Path.join(repo, "checkpoint.txt"))

      checkpoint =
        git!(repo, ["commit-tree", checkpoint_tree, "-p", since, "-m", "checkpoint " <> canary])
        |> String.trim()

      git!(repo, ["update-ref", "refs/checkpoints/" <> canary, checkpoint])
      assert scan_repo(repo, hmacs, @test_key, boundary) == {0, false, false, false, false, false}
      git!(repo, ["update-ref", "-d", "refs/checkpoints/" <> canary])

      # Only the listed tag objects are grandfathered: a new tag on a published commit
      # is refused even when its tagger date is set before the boundary.
      tag!(repo, "v-backdated", old, canary, "1999-01-01T00:00:00Z")
      assert scan_repo(repo, hmacs, @test_key, boundary) == {0, false, false, false, true, false}
      git!(repo, ["tag", "-d", "v-backdated"])

      File.write!(Path.join(repo, "README.md"), canary <> "\n")
      assert scan_repo(repo, hmacs, @test_key, boundary) == {1, false, false, false, false, false}

      git!(repo, ["commit", "-am", "new " <> canary])
      git!(repo, ["rm", "README.md"])
      git!(repo, ["commit", "-m", "remove"])
      assert scan_repo(repo, hmacs, @test_key, boundary) == {0, true, false, true, false, false}

      tip = git!(repo, ["rev-parse", "HEAD"]) |> String.trim()
      tag!(repo, "v-new", tip, canary, "2000-01-01T00:00:00Z")
      assert scan_repo(repo, hmacs, @test_key, boundary) == {0, true, false, true, true, false}

      assert_raise RuntimeError, ~r/boundary commit is not in this repository/, fn ->
        scan_repo(repo, hmacs, @test_key, {String.duplicate("0", 40), published})
      end
    end)
  end

  test "the configuration admits only a well-formed recent section" do
    AgentBlueprintProtocol.Scratch.with_dir("public-privacy-config", fn dir ->
      digest = String.duplicate("a", 64)
      base = %{"key_env" => "PUBLIC_PRIVACY_TEST_KEY", "forbidden_hmacs" => [digest]}

      recent = %{
        "since" => String.duplicate("b", 40),
        "published_tags" => [String.duplicate("c", 40)],
        "forbidden_hmacs" => [digest]
      }

      path = Path.join(dir, "privacy.json")

      load = fn config ->
        File.write!(path, JSON.encode!(config))
        load_config!(path)
      end

      assert load.(base) == base
      assert load.(Map.put(base, "recent", recent)) == Map.put(base, "recent", recent)

      for bad <- [
            Map.put(recent, "since", "HEAD"),
            Map.put(recent, "forbidden_hmacs", []),
            Map.put(recent, "forbidden_hmacs", ["not-a-digest"]),
            Map.put(recent, "extra", true),
            Map.delete(recent, "since"),
            Map.delete(recent, "published_tags"),
            Map.put(recent, "published_tags", ["v1.0.0"]),
            [recent]
          ] do
        assert_raise RuntimeError, ~r/invalid privacy scan configuration/, fn ->
          load.(Map.put(base, "recent", bad))
        end
      end
    end)
  end

  test "the standalone command applies the recent section past its boundary" do
    AgentBlueprintProtocol.Scratch.with_dir("public-privacy-recent-command", fn repo ->
      AgentBlueprintProtocol.Scratch.init_git!(repo)
      canary = @test_canary |> String.split(" ") |> Enum.join()
      File.write!(Path.join(repo, "README.md"), "public protocol\n")
      git!(repo, ["add", "README.md"])
      git!(repo, ["commit", "-m", "old " <> canary])
      since = git!(repo, ["rev-parse", "HEAD"]) |> String.trim()

      config_path = Path.join(repo, "privacy.json")
      unrelated = [fingerprint("unrelated protected term", @test_key)]

      File.write!(
        config_path,
        JSON.encode!(
          Map.merge(@test_config, %{
            "forbidden_hmacs" => unrelated,
            "recent" => %{
              "since" => since,
              "published_tags" => [],
              "forbidden_hmacs" => MapSet.to_list(test_hmacs())
            }
          })
        )
      )

      script = Path.expand("scripts/check_public_privacy.exs")
      env = [{@test_config["key_env"], @test_key}]

      run = fn ->
        System.cmd("elixir", [script, config_path, repo], env: env, stderr_to_stdout: true)
      end

      assert {_output, 0} = run.()

      File.write!(Path.join(repo, "NOTES.md"), "notes\n")
      git!(repo, ["add", "NOTES.md"])
      git!(repo, ["commit", "-m", "new " <> canary])

      {output, status} = run.()
      assert status != 0
      assert output =~ "commit messages"
      refute output =~ "tracked files"
      refute output =~ @test_canary
      refute output =~ @test_key
    end)
  end

  defp git!(repo, args) do
    {output, 0} =
      System.cmd("git", ["--no-replace-objects", "-C", repo | args],
        stderr_to_stdout: true,
        env: @git_env
      )

    output
  end

  defp tag!(repo, name, commit, message, date) do
    {_output, 0} =
      System.cmd("git", ["-C", repo, "tag", "-a", name, commit, "-m", message],
        stderr_to_stdout: true,
        env: [{"GIT_COMMITTER_DATE", date} | @git_env]
      )

    :ok
  end

  defp git_with_replacements!(repo, args) do
    {output, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)
    output
  end

  defp repo_git_path(repo, name) do
    path = repo |> git_with_replacements!(["rev-parse", "--git-path", name]) |> String.trim()

    case Path.type(path) do
      :absolute -> path
      _relative -> Path.expand(path, repo)
    end
  end

  # The definition by slicing: every contiguous run of one to three tokens, and of
  # one to three hyphen- or underscore-separated components, joined four ways.
  defp reference_candidates(content) do
    tokens =
      ~r/[a-z0-9_]+(?:-[a-z0-9_]+)*/
      |> Regex.scan(String.downcase(content), capture: :first)
      |> List.flatten()

    components = Enum.flat_map(tokens, &String.split(&1, ["-", "_"], trim: true))

    for list <- [tokens, components],
        size <- 1..3,
        offset <- 0..(length(list) - size)//1,
        separator <- ["", " ", "_", "-"],
        into: MapSet.new(),
        do: list |> Enum.slice(offset, size) |> Enum.join(separator)
  end

  defp test_hmacs do
    [@test_canary, String.replace(@test_canary, " ", "")]
    |> Enum.map(&fingerprint(&1, @test_key))
    |> MapSet.new()
  end

  # Reductions this process spends scanning `words` filler tokens and the canary;
  # every candidate is built before matching, so the whole input is scanned.
  defp scan_reductions(words) do
    content = Enum.map_join(1..words, " ", &"w#{&1}") <> " " <> @test_canary
    hmacs = test_hmacs()
    {:reductions, before} = Process.info(self(), :reductions)
    assert forbidden?(content, hmacs, @test_key)
    {:reductions, after_scan} = Process.info(self(), :reductions)
    after_scan - before
  end

  defp with_env(pairs, fun) do
    originals = Enum.map(pairs, fn {key, _} -> {key, System.get_env(key)} end)

    Enum.each(pairs, fn
      {key, nil} -> System.delete_env(key)
      {key, value} -> System.put_env(key, value)
    end)

    try do
      fun.()
    after
      Enum.each(originals, fn
        {key, nil} -> System.delete_env(key)
        {key, value} -> System.put_env(key, value)
      end)
    end
  end
end
