# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.Architecture.DocumentationCurrencyTest do
  @moduledoc """
  Public documentation tracks the current package version, install pins,
  supported releases, and configured coverage threshold. Consumer examples
  resolve installed resources independently of the working directory.
  """

  use ExUnit.Case, async: true

  @readme_path "README.md"
  @compatibility_path "documentation/topics/releases/stability.md"
  @typescript_path "documentation/tutorials/typescript.md"
  @last_bare_release %Version{major: 1, minor: 5, patch: 0}

  test "contributor release instructions describe dispatch, refusal, and maintainer-created tags" do
    for path <- ["AGENTS.md", "CONTRIBUTING.md"] do
      source = File.read!(path)
      assert source =~ "dispatch", path
      assert source =~ "publish", path
      refute source =~ "The tag starts the publish workflow", path
      refute source =~ "rerun the workflow on the same tag", path
      refute source =~ "deploys `site/` on tags", path
      refute source =~ "workflow_run", path
      refute source =~ "DevOps owner", path
    end

    contributing = File.read!("CONTRIBUTING.md")

    assert contributing =~
             "A second dispatch with the same `release_commit` finishes a held release"

    assert contributing =~ "new tag"
    assert contributing =~ "baselabs_agent_blueprint_protocol-v<version>"
    assert contributing =~ "baselabs_agent_blueprint_protocol_verifier-v<version>"
    assert contributing =~ ~r/Existing bare\s+tags remain valid/
    assert contributing =~ "No workflow creates a release or tag"
    assert contributing =~ "environment `publish`"
    assert contributing =~ ~r/environment admits only the\s+default branch/
    refute contributing =~ "maintainer review"
    assert contributing =~ "kci/**"
    assert contributing =~ "qualified"
    assert contributing =~ "scripts/toolchain.sh"

    assert contributing =~ "shared Hex action qualifies the package and ExDoc archives"
    assert contributing =~ "`HEX_ORG_KEY_PUBLISH_API_READ` is an environment secret"
    assert contributing =~ "same OTP application"

    assert contributing =~ "`github-pages` environment"
    assert contributing =~ "Pages accepts only `workflow_dispatch`"
    assert contributing =~ "No tag push or workflow event starts Pages"
  end

  test "contributor release instructions identify a qualified commit independently of dispatch head" do
    for path <- ["AGENTS.md", "CONTRIBUTING.md"] do
      source = File.read!(path)
      assert source =~ "release_commit", path
      assert source =~ "qualified", path
      assert source =~ ~r/same `release_commit` (to finish|finishes) a held release/, path
      refute source =~ "without inputs", path
      refute source =~ "no inputs", path
      refute source =~ "does not re-check `qualified`", path
    end

    assert File.read!("AGENTS.md") =~ "landing head"

    verification = File.read!("documentation/how-to/verifying-releases.md")
    assert verification =~ "qualified commit"
    assert verification =~ "release.json"
    assert verification =~ "GitHub release"
    assert verification =~ "release_commit"
    assert verification =~ "sha256sum --check SHA256SUMS"
    refute verification =~ "landing head"
    refute verification =~ "workflow_dispatch"
  end

  test "shipped document fences have at most a bare language info string" do
    offenders =
      for file <- shipped_markdown(),
          {line, number} <- file |> File.read!() |> String.split("\n") |> Enum.with_index(1),
          [_, info] <- Regex.scan(~r/^ {0,3}(?:`{3,}|~{3,})([^`~]*)$/, line),
          length(String.split(info)) > 1,
          do: "#{file}:#{number}: #{String.trim(info)}"

    assert offenders == [],
           "fence info strings must contain only a language; use a preceding <!-- fragment --> comment:\n" <>
             Enum.join(offenders, "\n")
  end

  test "the migration checklist distinguishes historical and current verification semantics" do
    metadata = Jason.decode!(File.read!("priv/release-metadata.json"))
    history = Jason.decode!(File.read!("priv/release-history.json"))
    historic = Enum.find(history["rows"], &(&1["package_version"] == "1.0.0"))
    current = metadata["verification_semantics_version"]

    # Include the current candidate so a new semantics version has a starting
    # point before its first final release. Skip other prereleases here.
    since =
      history["rows"]
      |> Enum.filter(fn row ->
        version = row["package_version"]
        version == current_version() or Version.parse!(version).pre == []
      end)
      |> Enum.reverse()
      |> Enum.take_while(&(&1["verification_semantics_version"] == current))
      |> List.last()
      |> Map.fetch!("package_version")
      |> String.split(".")
      |> Enum.take(2)
      |> Enum.join(".")

    checklist =
      File.read!("documentation/how-to/migrating-to-1.0.md")
      |> String.split("## Migration checklist")
      |> List.last()

    assert checklist =~
             "verification semantics is `#{historic["verification_semantics_version"]}` at 1.0 and `#{current}` from #{since}",
           "migration checklist must distinguish 1.0 semantics from current release semantics #{current}"

    assert checklist =~
             "[#{since} changes](upgrading.md#changes-in-#{String.replace(since, ".", "-")})",
           "migration checklist must link the upgrade instructions that introduced the current semantics"
  end

  test "TypeScript migration maps aggregate reports separately from per-case results" do
    facade = File.read!("verifier/facade.ts")

    exports =
      Regex.scan(~r/export function (\w+)\(/, facade, capture: :all_but_first) |> List.flatten()

    mappings = [
      {"blueprint", "decode", "decodeBlueprint"},
      {"deployment", "decode", "decodeDeployment"},
      {"federation", "decode", "decodeFederationEnvelope"},
      {"negotiation", "negotiate", "negotiate"},
      {"bounds_algebra", "intersect", "intersect"},
      {"compatibility", "verify", "verifyCompatibility"},
      {"signature", "verify", "verifySignature"},
      {"corpus", "load", "loadCorpus"},
      {"runner", "run", "runCorpus"},
      {"report", "build", "buildReport"}
    ]

    migration =
      "../how-to/migrating-to-1.0.md#1-import-typescript-functions-from-the-package-root"

    assert File.read!(@typescript_path) =~ "(#{migration})"
    file = "documentation/how-to/migrating-to-1.0.md"
    source = File.read!(file)

    for {mod, previous, replacement} <- mappings do
      assert replacement in exports

      assert source =~ "| `dist/verifier/#{mod}.js`: `#{previous}` | `#{replacement}`",
             "#{file}: #{mod}.#{previous} must map to #{replacement} in its own row"
    end

    assert source =~ "| Artifact modules: `canonicalBytes` | `canonicalBytes` |"
    assert "canonicalBytes" in exports

    assert source =~ "| `dist/verifier/report.js`: `toBytes` | No package-root byte encoder.",
           "#{file}: report.toBytes must name the missing aggregate byte API, not buildResultsDocument"

    assert source =~
             "npx @agent-blueprint-protocol/verifier@#{current_version()} --corpus <dir> > report.json",
           "#{file}: report.toBytes migration must show the canonical aggregate-report CLI command"
  end

  test "locally installed npm commands use pinned npx" do
    for path <- [@readme_path, @typescript_path] do
      refute Regex.match?(~r/^agent-blueprint-protocol\s/m, File.read!(path)),
             "#{path} must use pinned npx for its locally installed CLI"
    end
  end

  test "directly spawned walkthrough adapters use a portable executable" do
    for file <- [
          "documentation/how-to/conformance.md",
          "documentation/tutorials/livebooks/conformance-and-attacks.livemd"
        ] do
      source = File.read!(file)

      adapters =
        Regex.scan(~r/^.*conformance run .* -- (.+)$/m, source, capture: :all_but_first)
        |> List.flatten()

      assert length(adapters) == 2

      for adapter <- adapters do
        assert String.starts_with?(
                 adapter,
                 "node node_modules/@agent-blueprint-protocol/verifier/dist/kit/cli.mjs "
               ),
               "#{file}: walkthrough adapters must run the installed CLI with node, not a Windows batch launcher"
      end

      assert source =~ "started directly without a shell"
      assert source =~ "`.cmd` or `.bat` launcher must be run through its interpreter"
    end
  end

  test "every TypeScript doc comment directly precedes a declaration" do
    offenders =
      for file <- Path.wildcard("verifier/*.ts"),
          source = File.read!(file),
          [{at, size}] <- Regex.scan(~r{/\*\*.*?\*/}s, source, return: :index),
          following = binary_part(source, at + size, byte_size(source) - at - size),
          not Regex.match?(
            ~r/\A\s*(?:(?:export|declare)\s+)*(?:async\s+)?(?:function|const|let|var|class|interface|type|enum|namespace)\b|\A\s*export\s*[\{*]/,
            following
          ),
          do: "#{file}:#{length(String.split(binary_part(source, 0, at), "\n"))}"

    assert offenders == [], "orphan TypeScript doc comments: " <> Enum.join(offenders, ", ")
  end

  test "consumer examples never locate resources relative to the working directory" do
    documents =
      Enum.uniq(
        shipped_markdown() ++
          AgentBlueprintProtocol.ShippedDocuments.extra_paths() ++
          Path.wildcard("lib/**/*.ex")
      )

    offenders =
      for file <- documents,
          source = File.read!(file),
          code <- consumer_code(file, source),
          reference <- relative_resources(code),
          do: {file, reference}

    assert offenders == [],
           "consumer examples depend on checkout-relative resources: #{inspect(offenders, limit: :infinity)}"
  end

  defp consumer_code("lib/" <> _, source) do
    {_ast, docs} =
      source
      |> Code.string_to_quoted!()
      |> Macro.prewalk([], fn
        {:@, _, [{name, _, [doc]}]} = node, docs
        when name in [:moduledoc, :doc, :typedoc] and is_binary(doc) ->
          {node, [doc | docs]}

        node, docs ->
          {node, docs}
      end)

    docs
  end

  defp consumer_code(_file, source) do
    ~r/^```(?:elixir|iex|js|javascript|ts|typescript)\r?\n(.*?)^```/ms
    |> Regex.scan(source, capture: :all_but_first)
    |> Enum.map(&hd/1)
  end

  defp relative_resources(code) do
    code =
      Regex.replace(
        ~r/Application\.app_dir\(\s*:agent_blueprint_protocol\s*,\s*"[^"]+"\s*\)/s,
        code,
        "installed_resource"
      )

    paths =
      ~r/["'](?:\.{1,2}\/)*(?:examples|priv|spec|documentation|docs|lib)(?:\/[^"'\n]*)?["']/
      |> Regex.scan(code)
      |> Enum.map(&hd/1)

    locators =
      ~r/Mix\.Project\.deps_paths\(\)|File\.cwd!\(\)/
      |> Regex.scan(code)
      |> Enum.map(&hd/1)

    paths ++ locators
  end

  test "installation and security support name the current released version" do
    version = current_version()
    line = version |> String.split(".") |> Enum.take(2) |> Enum.join(".")

    readme = File.read!(@readme_path)
    pins = requirement_pins(readme)

    assert pins != [], "README must carry the install requirement snippet"

    assert Enum.uniq(pins) == ["~> " <> version],
           "README install requirement is stale: #{inspect(pins)}. The " <>
             "current version is #{version}"

    notebooks = Path.wildcard("documentation/tutorials/livebooks/*.livemd")
    assert notebooks != [], "the Livebook set is missing"

    for notebook <- notebooks do
      pins = requirement_pins(File.read!(notebook))

      assert pins == ["~> " <> version],
             "#{notebook} must pin the current package version, found #{inspect(pins)}"
    end

    assert npm_pins(readme, "(?:npm install|npx)") == ["@" <> version],
           "README must install the exact npm release #{version}"

    typescript = File.read!(@typescript_path)

    assert typescript =~ "\nnpx @agent-blueprint-protocol/verifier@#{version}\n"

    assert npm_pins(typescript, "(?:npm install|npx)") == ["@" <> version],
           "the TypeScript tutorial must run the exact npm release #{version}"

    assert readme =~ "npm view @agent-blueprint-protocol/verifier dist-tags",
           "README must say how to inspect npm release tags"

    refute Regex.match?(~r/\b\d+ tests\b|\(\d+ properties\)|\b\d+% coverage\b/, readme),
           "README must not carry test statistics"

    contributing = File.read!("CONTRIBUTING.md")

    assert_claim(
      contributing,
      ~r/\b(\d+)% coverage\b/,
      coverage_threshold(),
      "coverage threshold"
    )

    compatibility = File.read!(@compatibility_path)

    supported = if Version.parse!(version).pre == [], do: "#{line}.x", else: version

    assert first_supported_row(compatibility) == {supported, "yes"},
           "compatibility supported table's first row must be the #{line}.x " <>
             "line marked yes (got #{inspect(first_supported_row(compatibility))})"
  end

  test "no shipped document outside the release docs carries a stale concrete version claim" do
    version = current_version()
    # Release documents retain historical versions; other shipped markdown
    # may state only the current version or an explicitly permitted pin.
    release_docs = ["README.md", "CHANGELOG.md"]

    offenders =
      for file <- shipped_markdown(),
          file not in release_docs,
          content = File.read!(file),
          claim <- version_claims(version_claim_text(file, content)),
          not allowed_document_version?(file, String.trim_leading(claim, "v"), version),
          uniq: true do
        {file, claim}
      end

    assert offenders == [],
           "shipped documents carry stale concrete version claims " <>
             "(only #{version} may appear): #{inspect(offenders)}"

    assert version_claims("1.0.0-rc.1") == ["1.0.0-rc.1"]

    # The promotion classifier owns which documents can change release pins.
    # Read it once, including pages outside the Hex package.
    {rules_json, 0} = System.cmd("node", ["scripts/check_release_promotion.mjs", "--rules"])
    rules = Jason.decode!(rules_json)

    documents = Enum.uniq(shipped_markdown() ++ Path.wildcard("site/**/*.html"))

    pin_offenders =
      for file <- documents,
          rule = Map.fetch!(rules, file),
          rule != "changelog",
          ref <- release_pins(File.read!(file)),
          not current_release_ref?(file, ref, version, rule),
          uniq: true do
        {file, ref, rule}
      end

    assert pin_offenders == [],
           "documents must link the current release #{version} or main when frozen: " <>
             inspect(pin_offenders)

    assert release_pins(
             "[a](https://hexdocs.pm/agent_blueprint_protocol/0.9.9/x.html) " <>
               "https://raw.githubusercontent.com/baselabs/agent_blueprint_protocol/0123abc/x " <>
               ~s(<a href="https://github.com/baselabs/agent_blueprint_protocol/blob/v0.9.9/y">) <>
               "https://github.com/baselabs/agent_blueprint_protocol/tree/v0.9.9/z " <>
               "https://github.com/baselabs/agent_blueprint_protocol/releases/download/v0.9.9/a.tar.gz " <>
               "https://agent-blueprint-protocol.hexdocs.pm/0.9.9/ " <>
               "npx @agent-blueprint-protocol/verifier@0.9.9"
           ) == ["0.9.9", "0123abc", "v0.9.9", "v0.9.9", "v0.9.9", "0.9.9", "0.9.9"]

    refute current_release_ref?("README.md", "0123abc", "2.0.0", "version")
    last_bare = Version.to_string(@last_bare_release)
    next = %{@last_bare_release | patch: @last_bare_release.patch + 1, pre: ["rc", 1]}
    next_release = Version.to_string(next)
    assert current_release_ref?("README.md", "v" <> last_bare, last_bare, "version")
    refute current_release_ref?("README.md", "v" <> next_release, next_release, "version")
    refute current_release_ref?("README.md", "v2.0.0", "2.0.0", "version")

    assert current_release_ref?(
             "README.md",
             "baselabs_agent_blueprint_protocol-v2.0.0",
             "2.0.0",
             "version"
           )

    assert current_release_ref?(
             "documentation/how-to/conformance.md",
             "baselabs_agent_blueprint_protocol_verifier-v2.0.0",
             "2.0.0",
             "version"
           )

    refute current_release_ref?(
             "README.md",
             "baselabs_other-v2.0.0",
             "2.0.0",
             "version"
           )

    refute current_release_ref?(
             "README.md",
             "baselabs_agent_blueprint_protocol-v1.9.9",
             "2.0.0",
             "version"
           )

    refute current_release_ref?("README.md", "main", "2.0.0", "version")
    refute current_release_ref?("SUPPORT.md", "v2.0.0", "2.0.0", "frozen")
    refute current_release_ref?("SUPPORT.md", "0123abc", "2.0.0", "frozen")
    assert current_release_ref?("SUPPORT.md", "main", "2.0.0", "frozen")

    assert current_release_ref?(
             "documentation/how-to/migrating-to-1.0.md",
             "v0.8.4",
             "2.0.0",
             "version"
           )

    assert allowed_document_version?(
             "documentation/how-to/verifying-releases.md",
             "2.0.0",
             "2.0.0-rc.1"
           )

    refute allowed_document_version?(
             "documentation/how-to/verifying-releases.md",
             "1.0.0",
             "2.0.0-rc.1"
           )

    document = File.read!("documentation/topics/verification/errors.md")

    listed =
      document
      |> String.split("\n")
      |> Enum.flat_map(fn line ->
        case Regex.run(~r/^\| ([a-z][a-z0-9_]*(?::[a-z_]+)?) \|/, line) do
          [_, code] -> [code]
          _ -> []
        end
      end)

    expected_errors = Enum.map(AgentBlueprintProtocol.Error.codes(), &Atom.to_string/1)

    expected_ceilings =
      Enum.map(AgentBlueprintProtocol.Error.ceiling_keys(), &"ceiling:#{Atom.to_string(&1)}")

    assert Enum.sort(listed) == Enum.sort(expected_errors ++ expected_ceilings)
    assert length(listed) == length(Enum.uniq(listed))
  end

  test "the landing page's visible text names only the current version" do
    version = current_version()

    # Tags and attribute values (SVG path data carries dotted numbers) are
    # stripped first; what remains is the text a visitor reads.
    visible = Regex.replace(~r/<[^>]*>/s, File.read!("site/index.html"), " ")

    stale =
      ~r/(?<![\d.])\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?(?![\d.])/
      |> Regex.scan(visible)
      |> Enum.map(&hd/1)
      |> Enum.uniq()
      |> Kernel.--([version])

    assert stale == [],
           "site/index.html names stale versions #{inspect(stale)}. Only #{version} may appear"

    source = File.read!("site/extensions/federation/index.html")
    registry = File.read!("spec/registry/registry.json") |> Jason.decode!()
    entry = Enum.find(registry["entries"], &(&1["namespace"] == "io.github.baselabs/federation"))

    for field <- ["namespace", "criticality", "state", "schema_digest"] do
      assert source =~ entry[field]
    end

    assert source =~ "spec/protocol.md#11-federation-profile"
    assert source =~ "spec/registry/registry.json"
    assert File.read!(".github/workflows/pages.yml") =~ "path: site"
    assert File.exists?(Path.expand("../../styles.css", "site/extensions/federation"))
  end

  defp shipped_markdown, do: AgentBlueprintProtocol.ShippedDocuments.paths()

  # Security support includes historical release rows. The first row is
  # independently pinned to the release under test.
  defp version_claim_text(@compatibility_path, content) do
    Regex.replace(~r/^\| \S+ \| (?:yes|no; upgrade to the current line) \|\n/m, content, "")
  end

  defp version_claim_text(_file, content), do: content

  # A version claim is a three-part number standing ALONE (not a
  # §-prefixed section reference, not part of a longer dotted
  # sequence like RFC subsection numbering). Bare-number matches
  # require a word boundary, so a `v`-tagged token does not match. Scan
  # this-project version tags separately so they must name the current
  # release, including its prerelease identifier.
  defp version_claims(content) do
    # Version text in a Markdown link destination can include an archive
    # extension, which is not a package-version claim (for example, a
    # release asset ending in `.tar.gz`). Scan the linked label and prose.
    content = Regex.replace(~r/\]\([^)]*\)/, content, "](link)")

    bare =
      ~r/(?<!§)(?<!\.)\b\d+\.\d+\.\d+(?:-[0-9A-Za-z]+(?:[.-][0-9A-Za-z]+)*)?(?:\+[0-9A-Za-z]+(?:[.-][0-9A-Za-z]+)*)?\b(?![0-9A-Za-z-]|\.[0-9A-Za-z])/
      |> Regex.scan(content)
      |> Enum.map(&hd/1)

    vtagged =
      ~r/@version\s+"(v?\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)"/
      |> Regex.scan(content)
      |> Enum.map(fn [_, value] -> value end)

    bare ++ vtagged
  end

  defp current_version, do: Mix.Project.config()[:version]

  # The release a link names, read from the positions that identify one of
  # this project's releases: a HexDocs version, a GitHub ref of this
  # repository, and the npm verifier pin.
  defp release_pins(content) do
    [
      ~r{agent-blueprint-protocol\.hexdocs\.pm/([^/\s)"'#?]+)/},
      ~r{hexdocs\.pm/agent_blueprint_protocol/([^/\s)"'#?]+)/},
      ~r{github\.com/baselabs/agent_blueprint_protocol/(?:blob|tree)/([^/\s)"'#?]+)},
      ~r{github\.com/baselabs/agent_blueprint_protocol/releases/download/([^/\s)"'#?]+)},
      ~r{raw\.githubusercontent\.com/baselabs/agent_blueprint_protocol/([^/\s)"'#?]+)},
      ~r{@agent-blueprint-protocol/verifier@(\d[0-9A-Za-z.+-]*[0-9A-Za-z])}
    ]
    |> Enum.flat_map(&Regex.scan(&1, content, capture: :all_but_first, return: :index))
    |> List.flatten()
    |> Enum.sort()
    |> Enum.map(fn {start, length} -> binary_part(content, start, length) end)
  end

  # Frozen documents cannot change pins during promotion, so they link main.
  # Release documents name this version/tag or an existing allowed example.
  defp current_release_ref?(_file, ref, _version, "frozen"), do: ref == "main"

  defp current_release_ref?(file, "v" <> bare_version, version, _rule) do
    with {:ok, release} <- Version.parse(bare_version),
         true <- Version.compare(release, @last_bare_release) != :gt do
      allowed_document_version?(file, bare_version, version)
    else
      _ -> false
    end
  end

  defp current_release_ref?(file, ref, version, _rule) do
    scoped_tags = [
      "baselabs_agent_blueprint_protocol-v" <> version,
      "baselabs_agent_blueprint_protocol_verifier-v" <> version
    ]

    ref in scoped_tags or
      (ref =~ ~r/^\d+\.\d+\.\d+/ and allowed_document_version?(file, ref, version))
  end

  # The migration guide must show the exact previous package pin it
  # replaces. CONTRIBUTING may name the exact configured toolchain versions.
  defp allowed_document_version?("documentation/how-to/migrating-to-1.0.md", claim, version),
    do: claim in [version, "0.8.4"]

  # The release guide names 1.5.0 as the start of published contents checksums.
  defp allowed_document_version?("documentation/how-to/verifying-releases.md", claim, version),
    do: claim in [version, "0.8.4", "1.5.0", hd(String.split(version, "-"))]

  # These guides reproduce the shipped echo Deployment Manifest, whose
  # build identities intentionally name the fixtures' original package versions.
  defp allowed_document_version?(file, claim, version)
       when file in [
              "documentation/tutorials/examples.md",
              "documentation/topics/protocol/what-a-deployment-is.md"
            ],
       do: claim in [version, "0.1.0", "0.1.0-dev.abc"]

  defp allowed_document_version?("CONTRIBUTING.md", claim, version) do
    claim == version or claim in configured_toolchain_versions()
  end

  defp allowed_document_version?(file, claim, version)
       when file in [
              @compatibility_path,
              "documentation/tutorials/typescript.md",
              "docs/adr/0013-stability-policy.md",
              "spec/protocol.md"
            ] do
    package = :json.decode(File.read!("package.json"))

    floor =
      String.replace_prefix(package["devDependencies"]["typescript-floor"], "npm:typescript@", "")

    claim == version or claim == floor
  end

  defp allowed_document_version?(_file, claim, version), do: claim == version

  defp configured_toolchain_versions do
    {output, 0} = System.cmd("scripts/toolchain.sh", [])

    ~r/\b(\d+(?:\.\d+)+)(?:-otp-\d+)?/
    |> Regex.scan(output)
    |> Enum.map(fn [_, version] -> version end)
    |> Enum.uniq()
  end

  defp coverage_threshold, do: Mix.Project.config()[:test_coverage][:summary][:threshold]

  defp assert_claim(doc, regex, expected, label) do
    claims = regex |> Regex.scan(doc) |> Enum.map(fn [_, value] -> value end)

    assert claims != [], "document makes no #{label} claim"

    stale = Enum.uniq(claims) -- [to_string(expected)]
    assert stale == [], "#{label} claims #{inspect(stale)}. The live value is #{expected}"
  end

  # Every hex requirement string in README is an install pin; they must all
  # name the current version.
  defp requirement_pins(readme) do
    ~r/"(~> [^"]+)"/
    |> Regex.scan(readme)
    |> Enum.map(fn [_, pin] -> pin end)
  end

  defp npm_pins(source, command) do
    ~r/\b#{command}\s+(@agent-blueprint-protocol\/verifier)(@[A-Za-z0-9.+-]+)?/
    |> Regex.scan(source)
    |> Enum.map(fn
      [_, _, pin] -> pin
      [_, _] -> ""
    end)
    |> Enum.uniq()
  end

  # The supported table's first DATA row (a stale first row, a wrong line,
  # or the current line marked no, reds; older lines may follow).
  defp first_supported_row(compatibility) do
    case Regex.run(
           ~r/^\| Version \| Supported \|\n\| -+ \| -+ \|\n\| ([^|]+?) \| ([^|]+?) \|/m,
           compatibility
         ) do
      [_, version, status] -> {String.trim(version), String.trim(status)}
      nil -> {nil, nil}
    end
  end
end
