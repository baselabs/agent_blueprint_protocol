# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.Architecture.ExamplesGalleryTest do
  @moduledoc """
  Examples-gallery gate: every example artifact is a byte-exact
  conformance corpus case — the gallery cannot drift from the corpus
  that verifies it — and the quickstart executes green end-to-end
  exactly as written (its claims are mirror-checked by the
  documentation mirror gate; this gate additionally proves the example
  FILES are corpus bytes).
  """

  use ExUnit.Case, async: true

  @examples_dir "priv/examples"

  test "displayed example JSON equals its named source, including signatures" do
    blocks =
      for file <- AgentBlueprintProtocol.ShippedDocuments.paths(),
          source = File.read!(file),
          [{at, _}, {body_at, body_size}] <-
            Regex.scan(~r/^```json\r?\n(.*?)^```/ms, source, return: :index),
          context = source |> binary_part(0, at) |> String.split(~r/^## /m) |> List.last(),
          [_, name] <- Enum.take(Regex.scan(~r/priv\/examples\/([a-z-]+\.json)/, context), -1) do
        fields =
          case Regex.run(~r/<!-- example-fields: ([a-z_ ]+) -->\s*\z/, context) do
            [_, fields] -> String.split(fields)
            nil -> nil
          end

        {file, name, fields, binary_part(source, body_at, body_size)}
      end

    gallery_count =
      length(Regex.scan(~r/^```json$/m, File.read!("documentation/tutorials/examples.md")))

    assert gallery_count > 0

    assert Enum.count(blocks, &(elem(&1, 0) == "documentation/tutorials/examples.md")) ==
             gallery_count,
           "every gallery JSON block must name its priv/examples source"

    assert Enum.any?(blocks, fn {file, name, fields, _body} ->
             file == "documentation/tutorials/examples.md" and name == "echo-blueprint.json" and
               is_nil(fields)
           end)

    excerpts =
      for {"documentation/tutorials/examples.md", name, fields, _body} <- blocks,
          not is_nil(fields),
          into: %{},
          do: {name, fields}

    assert excerpts == %{
             "extension-blueprint.json" => ["content_digest", "extensions"],
             "signed-blueprint.json" => ["signatures"]
           }

    offenders =
      for {file, name, fields, body} <- blocks,
          expected = File.read!(Path.join(@examples_dir, name)) |> Jason.decode!(),
          expected = if(fields, do: Map.take(expected, fields), else: expected),
          Jason.decode!(body) != expected,
          do: "#{file}: JSON differs from priv/examples/#{name}"

    assert offenders == [],
           "displayed JSON drifted from its source (all members are compared):\n" <>
             Enum.join(offenders, "\n")
  end

  test "every example artifact is a byte-exact corpus case" do
    examples =
      for(
        relative <- :filelib.wildcard(~c"*.json", String.to_charlist(@examples_dir)),
        not Enum.any?(Path.split(List.to_string(relative)), &String.starts_with?(&1, ".")),
        do: Path.join(@examples_dir, List.to_string(relative))
      )
      |> Enum.sort()

    assert examples != [],
           "no example artifacts found — the gallery would be vacuous"

    corpus_texts = corpus_case_texts()

    offenders =
      for path <- examples,
          bytes = File.read!(path),
          bytes not in corpus_texts do
        "#{path} is not a byte-exact conformance corpus case"
      end

    assert offenders == [],
           "example artifacts drifted from the corpus:\n" <> Enum.join(offenders, "\n")
  end

  test "the gallery documents at least one blueprint + deployment pair" do
    names =
      for(
        relative <- :filelib.wildcard(~c"*.json", String.to_charlist(@examples_dir)),
        not Enum.any?(Path.split(List.to_string(relative)), &String.starts_with?(&1, ".")),
        do: Path.join(@examples_dir, List.to_string(relative))
      )
      |> Enum.map(&Path.basename(&1, ".json"))

    assert Enum.any?(names, &String.contains?(&1, "blueprint")),
           "no blueprint example in the gallery"

    assert Enum.any?(names, &String.contains?(&1, "deployment")),
           "no deployment example in the gallery"
  end

  # VALID-verdict corpus case texts only: an example whose only corpus
  # appearances are DENIAL cases (tampered bytes, mismatched digests)
  # is not a verified example — the gallery shows artifacts the corpus
  # accepts.
  defp corpus_case_texts do
    "priv/conformance/cases/*.json"
    |> Path.wildcard()
    |> Enum.flat_map(fn path ->
      %{"cases" => cases} = path |> File.read!() |> Jason.decode!()

      cases
      |> Enum.filter(&(&1["expected"]["verdict"] == "valid"))
      |> Enum.map(& &1["input"]["text"])
    end)
  end
end
