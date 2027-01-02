# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

Code.require_file("gate_command.exs", __DIR__)

# The verifier agreement gate: the Elixir escript
# and the TypeScript verifier must produce BYTE-IDENTICAL JCS reports over
# the same corpus — repo-side AND from the built Hex archive — and the TS
# self-check battery (RFC 8785 Appendix B, the integer-window matrix, the
# Ed25519 key acceptance list, the stored JOSE vectors) must pass.
#
#   mix verifier.agreement
#
# Any divergence, non-zero exit, or missing node is a hard failure. Seeded
# reds run after the agreement checks: scratch-copy mutations of the
# verifier, each DIRECTIONAL and asserted to have caused the expected
# divergence — a seed that fails to diverge raises (the vacuous-seed guard;
# member-ORDER mutations are byte-inert under JCS and are banned as seeds
# by design). The calibration entry proves the divergence detector fires.

Code.require_file("../test/support/scratch.exs", __DIR__)

Code.require_file("release_identity.exs", __DIR__)
Code.require_file("gate_node.exs", __DIR__)

defmodule AgentBlueprintProtocol.VerifierAgreementGate do
  alias AgentBlueprintProtocol.Scratch

  # The node runtime floor lives in the shared GateNode locator
  # (scripts/gate_node.exs), sourced from release_identity.exs.

  @root Path.expand("..", __DIR__)
  @corpus "priv/conformance"
  @verifier "verifier"

  def run do
    node = AgentBlueprintProtocol.GateNode.find_node!()

    version_sync!()

    escript_bytes = run_escript!()
    ts_bytes = run_ts!(node, Path.join(@root, @corpus))

    if escript_bytes != ts_bytes do
      raise """
      report byte drift (repo corpus):
        escript: #{escript_bytes}
        node:    #{ts_bytes}
      """
    end

    IO.puts("agreement: repo corpus byte-identical")

    Scratch.with_dir("verifier-agreement", fn build_dir ->
      archive_corpus = build_and_unpack_archive!(build_dir)
      archive_bytes = run_ts!(node, archive_corpus)

      if escript_bytes != archive_bytes do
        raise """
        report byte drift (archive corpus):
          escript: #{escript_bytes}
          node:    #{archive_bytes}
        """
      end

      IO.puts("agreement: archive corpus byte-identical")
    end)

    {_, self_status} =
      System.cmd(node, [Path.join([@root, @verifier, "self_checks.ts"])],
        into: IO.stream(),
        stderr_to_stdout: true,
        env: [{"MIX_ENV", "dev"}]
      )

    unless self_status == 0, do: raise("self-checks failed: exit #{self_status}")

    kit_checks!(node, escript_bytes)

    seeded_native_carrier_red!()
    seeded_reds(node, escript_bytes)
    IO.puts("verifier agreement gate: ok")
  end

  # ---- the agreement runs ---------------------------------------------------------

  defp run_escript! do
    {_, build_status} =
      System.cmd("mix", ["escript.build"],
        into: IO.stream(),
        cd: @root,
        stderr_to_stdout: true,
        env: [{"MIX_ENV", "test"}]
      )

    unless build_status == 0, do: raise("escript build failed: exit #{build_status}")

    {out, status} =
      AgentBlueprintProtocol.GateCommand.capture(
        "escript",
        [Path.join(@root, "agent_blueprint_protocol_conformance"), "--corpus", @corpus],
        cd: @root,
        stderr_to_stdout: false
      )

    unless status == 0, do: raise("escript disagreement over the shipped corpus:\n#{out}")
    out
  end

  defp run_ts!(node, corpus_dir) do
    # The verifier is REPO-side (never shipped in the archive): the script
    # always runs from @root; only the corpus directory moves.
    {out, status} =
      AgentBlueprintProtocol.GateCommand.capture(
        node,
        [Path.join(@root, "verifier/cli.ts"), "--corpus", corpus_dir],
        cd: @root,
        stderr_to_stdout: false
      )

    unless status == 0, do: raise("TS verifier disagreement:\n#{out}")
    out
  end

  defp build_and_unpack_archive!(build_dir) do
    unpack_dir = Path.join(build_dir, "pkg")

    {_, status} =
      System.cmd("mix", ["hex.build", "--unpack", "--output", unpack_dir],
        into: IO.stream(),
        cd: @root,
        stderr_to_stdout: true,
        env: [{"MIX_QUIET", "1"}, {"MIX_ENV", "test"}]
      )

    unless status == 0, do: raise("hex archive build failed: exit #{status}")
    Path.join(unpack_dir, "priv/conformance")
  end

  # ---- version sync (npm axis) --------------------------------------------------------
  #
  # The npm kit @agent-blueprint-protocol/verifier carries its own semver
  # (the fifth permitted version axis, bound == the Hex release line by the
  # no-versioning-rule amendment). Drift between package.json and mix.exs
  # fails here BEFORE any agreement work. Self-proving red: a one-side bump
  # must redden this check (mutate, expect raise, restore, expect green).

  @package_json Path.expand("../package.json", __DIR__)

  defp version_sync! do
    version_sync_compare!()
    seeded_version_red!()
  end

  defp version_sync_compare! do
    expected = Mix.Project.config()[:version]
    actual = package_json_version()
    Version.parse!(actual)
    Version.parse!(expected)

    unless actual == expected do
      raise "version drift: npm package.json #{inspect(actual)} != protocol #{inspect(expected)} " <>
              "(one release line, two registries — bump both together)"
    end

    :ok
  end

  defp package_json_version do
    case Regex.run(~r/"version"\s*:\s*"([^"]+)"/, File.read!(@package_json)) do
      [_, version] -> version
      _ -> raise "package.json carries no readable version member"
    end
  end

  defp seeded_version_red! do
    original = File.read!(@package_json)

    bumped =
      String.replace(original, ~r/"version"\s*:\s*"[^"]+"/, "\"version\": \"999.0.0\"",
        global: false
      )

    if bumped == original, do: raise("version-sync seed: the version member was not mutable")

    File.write!(@package_json, bumped)

    raised =
      try do
        version_sync_compare!()
        false
      rescue
        RuntimeError -> true
      after
        File.write!(@package_json, original)
      end

    unless raised do
      raise "version-sync seed did not diverge: the equality check is vacuous"
    end

    # Restored state must be green again (the seed never leaves drift).
    version_sync_compare!()
    :ok
  end

  # ---- kit checks (the installable verifier) -------------------------------------------
  #
  # The npm kit is BUILD STATE (gitignored dist/) built from this same tree;
  # a missing build is a hard error naming the build command, never a skip.
  # Two claims are proven here: (1) the kit, running its EMBEDDED corpus
  # through its own bin, produces the exact escript report bytes — the
  # installed-package agreement; (2) the kit-only --artifact mode reproduces
  # decode-surface verdicts and denies terminal receipts with no trusted
  # keys supplied. The report carries the kind or the typed denial code.
  # One inverted expectation must produce a sweep failure.

  @kit_bin Path.expand("../dist/kit/cli.mjs", __DIR__)
  @artifact_surfaces %{
    "blueprint.decode" => "blueprint",
    "deployment.decode" => "deployment",
    "federation.decode" => "federation"
  }

  # Multi-input decode cases deliberately OUTSIDE the single-artifact
  # sweep (companion inputs a one-file mode does not claim). A new
  # exclusion MUST be named here or the breadth guard reds — coverage
  # cannot erode silently.
  @sweep_excluded_cases [
    "deployment-binding-type-max_attestation_age_ms-array",
    "deployment-binding-type-max_attestation_age_ms-false",
    "deployment-binding-type-max_attestation_age_ms-object",
    "deployment-binding-type-max_attestation_age_ms-string",
    "deployment-binding-type-now-false",
    "deployment-decode-binding-type-array",
    "deployment-decode-binding-type-false",
    "deployment-decode-binding-type-null",
    "deployment-decode-binding-type-number",
    "deployment-decode-binding-type-string",
    "blueprint-decode-maximum-plus-one",
    "deployment-decode-maximum-plus-one",
    "deployment-decode-binding-stale",
    "deployment-decode-mutation-name-__proto__",
    "deployment-decode-mutation-name-constructor",
    "deployment-decode-mutation-name-hasOwnProperty",
    "deployment-decode-mutation-name-toString",
    "deployment-decode-digest-mismatch",
    "federation-decode-a2a-state-valid",
    "federation-decode-a2a-state-invalid"
  ]

  # The published tarball must hold only modules that run from it: the
  # repo-side self-check battery (verifier/self_checks.ts reads
  # verifier/testdata/, which never ships) stays out of the package, and no
  # packed module may reference testdata. Read from `npm pack --dry-run`,
  # the file list npm would publish.
  defp packed_files_check! do
    # npm runs through Node (scripts/npm.mjs): Windows cannot spawn npm's
    # .cmd launcher, and the gate runs the same way on every platform.
    {json, 0} =
      AgentBlueprintProtocol.GateCommand.capture(
        AgentBlueprintProtocol.GateNode.find_node!(),
        ["scripts/npm.mjs", "pack", ".", "--dry-run", "--json", "--ignore-scripts"],
        cd: @root,
        stderr_to_stdout: false
      )

    [%{"files" => files}] = Jason.decode!(json)
    paths = Enum.map(files, & &1["path"])

    # Every packed file under dist/ is scanned whatever its type (.js,
    # .mjs, .cjs, .d.ts, source maps, JSON): a reference to the
    # repo-side test data or self-check battery from anything the tarball
    # ships is a module that cannot run from it. The top-level documents
    # (README, CHANGELOG, LICENSE, NOTICE) are prose, not code.
    offenders =
      for path <- paths,
          String.starts_with?(path, "dist/"),
          String.starts_with?(path, ["dist/verifier/self_checks", "dist/verifier/run_corpus."]) or
            File.read!(Path.join(@root, path)) =~ ~r/testdata|self_checks/,
          do: path

    unless offenders == [] do
      raise "the npm tarball ships modules that cannot run from it: #{inspect(offenders)}"
    end

    IO.puts("kit: packed tarball holds #{length(paths)} files, none repo-side only")
  end

  defp kit_checks!(node, escript_bytes) do
    unless File.exists?(@kit_bin) do
      raise "npm kit not built — run `mix kit.build` before the agreement gate"
    end

    # The kit embeds the release-identity manifest byte-identically (npm
    # consumers hold the same contract as the Hex package). Seeded red:
    # a divergent embedded copy must redden this comparison.
    manifest = File.read!(Path.join(@root, "priv/release-metadata.json"))
    embedded_manifest_path = Path.expand("../dist/release-metadata.json", __DIR__)

    embedded_manifest =
      if File.exists?(embedded_manifest_path) do
        File.read!(embedded_manifest_path)
      else
        "MISSING"
      end

    assert_embedded_manifest!(manifest, embedded_manifest)
    seed_embedded_manifest_red!(manifest)

    packed_files_check!()

    {kit_out, kit_status} =
      AgentBlueprintProtocol.GateCommand.capture(node, [@kit_bin], stderr_to_stdout: false)

    unless kit_status == 0 and kit_out == escript_bytes do
      raise """
      kit/escript drift over the embedded corpus:
        escript: #{escript_bytes}
        kit:     #{kit_out}
      """
    end

    {explicit_out, explicit_status} =
      AgentBlueprintProtocol.GateCommand.capture(
        node,
        [@kit_bin, "--corpus", Path.join(@root, @corpus)],
        stderr_to_stdout: false
      )

    unless explicit_status == 0 and explicit_out == escript_bytes do
      raise """
      kit/escript drift over an EXPLICIT --corpus run (wrapper forwarding):
        escript: #{escript_bytes}
        kit:     #{explicit_out}
      """
    end

    Scratch.with_dir("artifact-sweep", fn sweep_dir ->
      assert_sweep_breadth!()

      failures = artifact_sweep_failures(node, sweep_dir, nil)

      if failures != [],
        do: raise("single-artifact sweep failures:\n" <> Enum.join(failures, "\n"))

      inverted = artifact_sweep_failures(node, sweep_dir, :invert_first)
      if inverted == [], do: raise("single-artifact sweep seed did not diverge (vacuous sweep)")
    end)

    :ok
  end

  defp assert_embedded_manifest!(manifest, embedded) do
    if embedded != manifest do
      raise """
      kit/escript manifest drift:
        package: #{manifest}
        kit:     #{embedded}
      """
    end
  end

  # The embedded-manifest equality is self-proving WITHOUT touching the
  # build tree: the gate's own comparator must raise on a divergent
  # string and pass on the real bytes (a tampered dist/ copy would also
  # redden the comparison above; mutating build state and restoring it
  # risks leaving drift behind on a kill).
  defp seed_embedded_manifest_red!(manifest) do
    raised =
      try do
        assert_embedded_manifest!(
          manifest,
          String.replace(manifest, "manifest_version", "tampered")
        )

        false
      rescue
        RuntimeError -> true
      end

    unless raised, do: raise("embedded-manifest seed did not diverge (vacuous comparison)")
    assert_embedded_manifest!(manifest, manifest)
    IO.puts("seeded red fired: kit-embedded manifest")
    :ok
  end

  # Breadth guard: every text-bearing decode-surface case is either
  # swept (text-only input) or EXPLICITLY allowlisted as multi-input.
  # A case that gains an input key drops out of the sweep and reds here
  # until it is deliberately allowlisted — silent erosion is impossible.
  defp assert_sweep_breadth! do
    {swept, excluded} = sweep_partition()

    unlisted = excluded -- @sweep_excluded_cases

    if unlisted != [] do
      raise "decode cases excluded from the artifact sweep without allowlisting: " <>
              inspect(unlisted)
    end

    floor = 79

    if length(swept) < floor do
      raise "artifact sweep shrank to #{length(swept)} cases (floor #{floor})"
    end
  end

  # Null bounds select the same profile as omitted bounds.
  defp single_artifact_input?(input) do
    input = if input["bounds"] == nil, do: Map.delete(input, "bounds"), else: input
    Map.keys(input) == ["text"]
  end

  defp sweep_partition do
    cases =
      for relative <-
            :filelib.wildcard(~c"priv/conformance/cases/*.json", String.to_charlist(@root))
            |> Enum.sort(),
          not Enum.any?(Path.split(List.to_string(relative)), &String.starts_with?(&1, ".")),
          path = Path.join(@root, List.to_string(relative)),
          %{"cases" => entries} = path |> File.read!() |> Jason.decode!(),
          entry <- entries,
          @artifact_surfaces[entry["surface"]] != nil,
          text = entry["input"]["text"],
          text != nil do
        {entry["id"], single_artifact_input?(entry["input"])}
      end

    swept = for {id, true} <- cases, do: id
    excluded = for {id, false} <- cases, do: id
    {swept, excluded}
  end

  # The sweep's own seed lives in invert_first_expectation/2: with
  # :invert_first the FIRST case's expectation flips and the checker must
  # report that case as a failure — a sweep that cannot fail cannot pass.
  defp invert_first_expectation(cases, :invert_first) do
    cases
    |> Enum.with_index()
    |> Enum.map(fn
      {{id, kind, text, expected}, 0} ->
        flipped =
          if expected["verdict"] == "valid",
            do: Map.merge(expected, %{"verdict" => "invalid"}),
            else: Map.put(expected, "code", "seeded_inverted_code")

        {id, kind, text, flipped}

      {case_, _index} ->
        case_
    end)
  end

  defp invert_first_expectation(cases, _), do: cases

  defp artifact_sweep_failures(node, dir, override) do
    cases =
      for relative <-
            :filelib.wildcard(~c"priv/conformance/cases/*.json", String.to_charlist(@root))
            |> Enum.sort(),
          not Enum.any?(Path.split(List.to_string(relative)), &String.starts_with?(&1, ".")),
          path = Path.join(@root, List.to_string(relative)),
          %{"cases" => entries} = path |> File.read!() |> Jason.decode!(),
          entry <- entries,
          kind = @artifact_surfaces[entry["surface"]],
          kind != nil,
          # Text-ONLY inputs: a case carrying extra input members (a parse
          # ceiling override, a companion artifact for the binding stage)
          # exercises multi-input semantics the single-file mode does not
          # claim — those cases stay covered by the corpus run itself.
          single_artifact_input?(entry["input"]),
          text = entry["input"]["text"] do
        {entry["id"], kind, text, artifact_expectation(kind, text, entry["expected"])}
      end
      |> invert_first_expectation(override)

    Enum.flat_map(cases, fn {id, kind, text, expected} ->
      file = Path.join(dir, id <> ".json")
      File.write!(file, text)

      {out, status} =
        AgentBlueprintProtocol.GateCommand.capture(node, [@kit_bin, "--artifact", file],
          stderr_to_stdout: true
        )

      report =
        case Jason.decode(out) do
          {:ok, %{} = report} -> report
          _ -> %{}
        end

      case expected["verdict"] do
        "valid" ->
          if status == 0 and report["verdict"] == "valid" and report["kind"] == kind do
            []
          else
            ["#{id}: expected valid #{kind}, got exit #{status} #{inspect(report)}"]
          end

        "invalid" ->
          if status == 1 and report["verdict"] == "invalid" and report[kind] == expected["code"] do
            []
          else
            [
              "#{id}: expected invalid #{kind} code #{inspect(expected["code"])}, got exit #{status} #{inspect(report)}"
            ]
          end
      end
    end)
  end

  defp artifact_expectation("federation", text, %{"verdict" => "valid"} = expected) do
    if Map.has_key?(Jason.decode!(text), "terminal_state"),
      do: %{"verdict" => "invalid", "code" => "signature_key_unsupported"},
      else: expected
  end

  defp artifact_expectation(_kind, _text, expected), do: expected

  # ---- seeded reds ------------------------------------------------------------------

  defp seeded_native_carrier_red! do
    path = Path.join(@root, "lib/agent_blueprint_protocol/negotiation.ex")
    source = File.read!(path)

    denial =
      ~s({:error,\n       %AgentBlueprintProtocol.Error{code: :extension_payload_forbidden, subject: ["extensions"]}})

    unless length(:binary.matches(source, denial)) == 1,
      do: raise("native carrier seed: denial anchor must be unique")

    mutant = AgentBlueprintProtocol.CarrierRemovalSeed

    source =
      source
      |> String.replace(
        "defmodule AgentBlueprintProtocol.Negotiation do",
        "defmodule #{inspect(mutant)} do",
        global: false
      )
      |> String.replace(denial, ":ok", global: false)

    modules = Code.compile_string(source, path)

    try do
      rows =
        Path.join(@root, "priv/conformance/cases/procedure-carriers.json")
        |> File.read!()
        |> Jason.decode!()
        |> Map.fetch!("cases")
        |> Enum.filter(&(&1["surface"] == "negotiation.negotiate"))

      unless length(rows) == 2, do: raise("native carrier seed: expected both regions")

      for row <- rows do
        {:ok, artifact} =
          row["input"]["artifact"] |> Jason.encode!() |> AgentBlueprintProtocol.Json.decode()

        {:ok, schema} =
          row["input"]["support"]["schemas"]["io.github.baselabs/procedure"]
          |> Jason.encode!()
          |> AgentBlueprintProtocol.Json.decode()

        support =
          struct(Module.concat(mutant, "Support"),
            revisions: MapSet.new([1]),
            schemas: %{"io.github.baselabs/procedure" => schema}
          )

        case apply(mutant, :negotiate, [artifact, support]) do
          {:ok, _} ->
            unless row["id"] == "procedure-blueprint-critical-negotiate",
              do: raise("native carrier seed accepted optional region")

          {:error, %AgentBlueprintProtocol.Error{code: :extension_criticality_conflict}} ->
            unless row["id"] == "procedure-blueprint-optional-negotiate",
              do: raise("native carrier seed misclassified critical region")

          other ->
            raise "native carrier seed did not expose the removed denial: #{inspect(other)}"
        end
      end

      IO.puts(
        "seeded red fired: native-procedure-blueprint-carrier-denial-removed (both regions)"
      )
    after
      for {module, _binary} <- Enum.reverse(modules) do
        :code.purge(module)
        :code.delete(module)
      end
    end
  end

  @seeded_reds [
    %{
      name: "procedure-blueprint-carrier-denial-removed",
      path: "negotiation.ts",
      from:
        ~s|  if (memberOf(value, "content_digest")?.t === "str" && [...critical, ...optional].includes("io.github.baselabs/procedure")) {\n    return { ok: false, e: "extension_payload_forbidden", subject: ["extensions"] };\n  }\n|,
      to: "",
      expect: :carrier_denial_removed
    },
    %{
      name: "procedure-object-union-openness",
      path: "procedure.ts",
      from: "Array.isArray(s.type)?s.type.includes('object'):s.type==='object'",
      to: "s.type==='object'",
      expect: :byte_drift
    },
    %{
      name: "procedure-false-schema-ignored",
      path: "procedure.ts",
      from: "if(Object.hasOwn(role,'schema'))",
      to: "if(role.schema)",
      expect: :byte_drift
    },
    %{
      name: "procedure-observation-equality-removed",
      path: "procedure.ts",
      from: "hash(matches[0])===hash(inst)",
      to: "true",
      expect: :byte_drift
    },
    %{
      name: "procedure-depth-widened",
      path: "procedure.ts",
      from: "depth<8",
      to: "depth<9",
      expect: :byte_drift
    },
    %{
      name: "procedure-compatibility-checks-removed",
      path: "procedure.ts",
      from: "...members,...compatible.checks",
      to: "...members",
      expect: :byte_drift
    },
    %{
      name: "procedure-member-order-drift",
      path: "procedure.ts",
      from: ".sort((a,b)=>Buffer.compare(Buffer.from(a),Buffer.from(b)))",
      to: ".sort()",
      expect: :byte_drift
    },
    %{
      name: "procedure-pairing-subject-lost",
      path: "procedure.ts",
      from: "...path,...firstDifference(inst,matches[0])",
      to: "...path",
      expect: :byte_drift
    },
    %{
      name: "procedure-shared-depth-widened",
      path: "procedure.ts",
      from: "depth+entry.height<=8",
      to: "depth+entry.height<=9",
      expect: :byte_drift
    },
    %{
      name: "procedure-part-of-removed",
      path: "procedure.ts",
      from: "const covered=b.relation==='part_of'&&target&&",
      to: "const covered=false&&target&&",
      expect: :byte_drift
    },
    %{
      name: "procedure-bounds-ignored",
      path: "procedure.ts",
      from: "coerce(bounds===undefined?{}:bounds)",
      to: "coerce({})",
      expect: :self_check_failure
    },
    %{
      # DIRECTIONAL disagreement-forcing: every invalid-case code comparison
      # inverts, so the TS side disagrees where the escript agrees — report
      # bytes differ (agreed 86 vs fewer) and the exit flips to 1.
      name: "verdict-comparison-inverted",
      path: "runner.ts",
      from: "    if (!actual.ok) return actual.e === memberString(expected, \"code\");",
      to: "    if (!actual.ok) return actual.e !== memberString(expected, \"code\");",
      expect: :byte_drift
    },
    %{
      # CALIBRATION: a report MEMBER VALUE change must byte-drift (JCS sorts
      # members, so ORDER mutations are inert and banned; the format member
      # is load-bearing content). Proves the divergence detector fires.
      name: "calibration-report-format-drift",
      path: "report.ts",
      from: "const FORMAT = \"agent-blueprint-protocol-conformance-report\";",
      to: "const FORMAT = \"agent-blueprint-protocol-conformance-report-x\";",
      expect: :byte_drift
    },
    %{
      # Window-check deletion must fail the SELF-CHECK battery (the
      # inherited MUST is falsifiable only through the vectors — the
      # corpus ships zero window-deny cases).
      name: "window-check-deleted",
      path: "decode.ts",
      from: "      if (beyondIjsonMax(lexeme)) {",
      to: "      if (false) {",
      expect: :self_check_failure
    },
    %{
      # The key rule dropped from check(): the small-order, y = p, and off-curve
      # key cases stop denying signature_algorithm_unsupported (and node 22
      # verifies the identity-key forgery). Red on node 22.23.1 and 24.19.0.
      name: "key-usable-check-removed",
      path: "signature.ts",
      from: "  const usable = candidates.filter((key) => usableEd25519Key(key.key));",
      to: "  const usable = candidates.filter((key) => key.key.length === 32);",
      expect: :byte_drift
    },
    %{
      # S < L dropped: the corpus's pinned strict predicate disagrees on the
      # S = L and S + L cases even where the backend rejects them.
      name: "corpus-scalar-bound-removed",
      path: "signature.ts",
      from:
        "return leInt(signature.subarray(32)) < ED_L && usableEd25519Key(signature.subarray(0, 32));",
      to: "return usableEd25519Key(signature.subarray(0, 32));",
      expect: :byte_drift
    },
    %{
      # The R point rule dropped: every weak-R case's pinned predicate disagrees.
      name: "corpus-r-point-rule-removed",
      path: "signature.ts",
      from:
        "return leInt(signature.subarray(32)) < ED_L && usableEd25519Key(signature.subarray(0, 32));",
      to: "return leInt(signature.subarray(32)) < ED_L;",
      expect: :byte_drift
    },
    %{
      # y >= p accepted: the y = p key and the non-canonical R cases flip.
      name: "corpus-canonical-y-removed",
      path: "signature.ts",
      from: "  if (y >= ED_P) return false; // non-canonical y",
      to: "  if (false) return false; // non-canonical y",
      expect: :byte_drift
    },
    %{
      # The y = 0 (order-4) test dropped: the order-4 key and R cases flip.
      name: "corpus-small-order-y-zero-removed",
      path: "signature.ts",
      from: "  return y === 0n || ySqrtM1 === x || ySqrtM1 === ED_P - x;",
      to: "  return ySqrtM1 === x || ySqrtM1 === ED_P - x;",
      expect: :byte_drift
    },
    %{
      # The y*sqrt(-1) = x order-8 test dropped: two order-8 cases flip.
      name: "corpus-small-order-plus-x-removed",
      path: "signature.ts",
      from: "  return y === 0n || ySqrtM1 === x || ySqrtM1 === ED_P - x;",
      to: "  return y === 0n || ySqrtM1 === ED_P - x;",
      expect: :byte_drift
    },
    %{
      # The y*sqrt(-1) = -x order-8 test dropped: the other two order-8 cases flip.
      name: "corpus-small-order-minus-x-removed",
      path: "signature.ts",
      from: "  return y === 0n || ySqrtM1 === x || ySqrtM1 === ED_P - x;",
      to: "  return y === 0n || ySqrtM1 === x;",
      expect: :byte_drift
    },
    %{
      # The root == 0 branch dropped: the sign-set identity and order-2
      # encodings decode as usable points and flip.
      name: "corpus-root-zero-branch-removed",
      path: "signature.ts",
      from: "  if (root === 0n) return false;",
      to: "  if (false) return false;",
      expect: :byte_drift
    },
    %{
      # One digit of sqrt(-1) changed: honest keys, the order-8 cases, and the
      # second-key case flip.
      name: "corpus-sqrt-m1-digit",
      path: "signature.ts",
      from: "  19681161376707505956807079304988542015446066515923890162744021073123829784752n;",
      to: "  19681161376707505956807079304988542015446066515923890162744021073123829784753n;",
      expect: :byte_drift
    },
    %{
      # The strict rule's call in check() deleted: node 24.19.0's backend
      # rejects every byte string the rule rejects, so no verdict moves
      # there; the structural order self-check fails on every runtime.
      name: "strict-call-site-removed",
      path: "signature.ts",
      from:
        "  if (!strictSignature(signature)) return { ok: false, e: \"signature_not_verified\" };",
      to: "",
      expect: :self_check_failure
    },
    %{
      # The point rule's 32-byte length guard dropped: a wrong-length
      # matched key is no longer refused, and the self-checks' 31-byte key
      # case fails (the key decoder reads past the buffer).
      name: "key-length-guard-removed",
      path: "signature.ts",
      from: "  if (!(input instanceof Uint8Array) || input.length !== 32) return false;\n",
      to: "  if (!(input instanceof Uint8Array)) return false;\n",
      expect: :self_check_failure
    },
    %{
      # One digit of L changed: the S = L - 1 (or S = L) case's pinned
      # predicate disagrees, and the self-checks' [L]B = O derivation fails.
      name: "group-order-digit",
      path: "signature.ts",
      from: "const ED_L = 2n ** 252n + 27742317777372353535851937790883648493n;",
      to: "const ED_L = 2n ** 252n + 27742317777372353535851937790883648492n;",
      expect: :byte_drift
    },
    %{
      # The key-object cache's eviction dropped: the cache grows past
      # KEY_OBJECT_CACHE_LIMIT and the bound self-check fails.
      name: "key-cache-eviction-removed",
      path: "signature.ts",
      from: "  if (keyObjectCache.size >= KEY_OBJECT_CACHE_LIMIT) {",
      to: "  if (false) {",
      expect: :self_check_failure
    },
    %{
      # The strict signature rule's scalar clause (S < L) dropped: the
      # S = L, S = L + 1, and honest S + L self-checks fail on the
      # predicate even where the runtime's backend rejects the bytes.
      name: "strict-signature-scalar-clause-dropped",
      path: "signature.ts",
      from:
        "return leInt(signature.subarray(32)) < ED_L && usableEd25519Key(signature.subarray(0, 32));",
      to: "return usableEd25519Key(signature.subarray(0, 32));",
      expect: :self_check_failure
    },
    %{
      # The strict signature rule's point clause (R canonical, not
      # small-order) dropped: every weak-R self-check fails.
      name: "strict-signature-point-clause-dropped",
      path: "signature.ts",
      from:
        "return leInt(signature.subarray(32)) < ED_L && usableEd25519Key(signature.subarray(0, 32));",
      to: "return leInt(signature.subarray(32)) < ED_L;",
      expect: :self_check_failure
    },
    %{
      # One digit of the curve constant d changed: the re-derivation check
      # and the generated-honest-key battery fail (the predicate on the
      # wrong curve rejects about half of all honest keys).
      name: "curve-constant-d-digit",
      path: "signature.ts",
      from: "  37095705934669439343138083508754565189542113879843219016388785533085940283555n;",
      to: "  37095705934669439343338083508754565189542113879843219016388785533085940283555n;",
      expect: :self_check_failure
    }
  ]

  defp seeded_reds(node, baseline_bytes) do
    Enum.each(@seeded_reds, &run_seeded_red(&1, node, baseline_bytes))
  end

  defp run_seeded_red(seed, node, baseline_bytes) do
    Scratch.with_dir("verifier-seed-#{seed.name}", fn scratch ->
      File.cp_r!(Path.join(@root, @verifier), Path.join(scratch, "verifier"))
      File.cp_r!(Path.join(@root, @corpus), Path.join(scratch, "corpus"))

      File.cp!(
        Path.join(@root, "priv/release-metadata.json"),
        Path.join(scratch, "release-metadata.json")
      )

      mutate_once!(
        Path.join(Path.join(scratch, "verifier"), seed.path),
        seed.from,
        seed.to
      )

      case seed.expect do
        expectation when expectation in [:byte_drift, :carrier_denial_removed] ->
          {out, status} =
            AgentBlueprintProtocol.GateCommand.capture(
              node,
              [Path.join(scratch, "verifier/cli.ts"), "--corpus", Path.join(scratch, "corpus")],
              stderr_to_stdout: false
            )

          if out == baseline_bytes do
            raise "seeded red did not diverge: #{seed.name} (vacuous seed or broken detector)"
          end

          if expectation == :carrier_denial_removed do
            unless status == 1 and Jason.decode!(out)["disagreed"] == 4,
              do:
                raise(
                  "carrier seed must produce exactly four behavioral disagreements, not an exception"
                )
          end

          # The verdict seed must also flip the exit contract; the format
          # seed may legitimately exit 0 with drifted bytes.
          if seed.name == "verdict-comparison-inverted" and status == 0 do
            raise "seeded red exited 0 despite forced disagreement: #{seed.name}"
          end

        :self_check_failure ->
          {_, status} =
            System.cmd(node, [Path.join(scratch, "verifier/self_checks.ts")],
              into: IO.stream(),
              stderr_to_stdout: true
            )

          if status == 0 do
            raise "seeded red did not fail self-checks: #{seed.name}"
          end
      end

      IO.puts("seeded red fired: #{seed.name}")
    end)
  end

  defp mutate_once!(path, from, to) do
    content = File.read!(path)

    case :binary.match(content, from) do
      {at, _len} ->
        case :binary.match(content, from, [{:scope, {at + 1, byte_size(content) - at - 1}}]) do
          :nomatch ->
            File.write!(path, :binary.replace(content, from, to, [:global]))
            :ok

          _second_match ->
            raise "mutation anchor not unique: #{path}: #{inspect(from)}"
        end

      :nomatch ->
        raise "mutation anchor not found: #{path}: #{inspect(from)}"
    end
  end

  # ---- environment --------------------------------------------------------------------
end

AgentBlueprintProtocol.VerifierAgreementGate.run()
