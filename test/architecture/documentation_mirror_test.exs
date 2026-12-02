# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.Architecture.DocumentationMirrorTest do
  @moduledoc """
  Mirror-test gate: every result-claiming example in the documentation
  corpus (the guides under `documentation/` and the README) is executed against the real package, line by line, in order,
  with the claimed value compared to the evaluated one — a guide
  example that would not run (wrong API shape, wrong return form,
  fabricated output) reds. A non-running example is worse than none.
  """

  use ExUnit.Case, async: true

  @guides_dir "documentation"

  test "every result-claiming guide example mirrors the real package" do
    examples = guide_examples()

    assert examples != [],
           "no result-claiming guide examples found — the mirror suite would be vacuous"

    offenders =
      for {file, index, body} <- examples,
          offence <- mirror_offences(body) do
        "#{file} (block #{index}): #{offence}"
      end

    assert offenders == [],
           "guide examples that do not mirror the package:\n" <> Enum.join(offenders, "\n")
  end

  # The README's first-verification example is a guide example too.
  defp guide_examples do
    guides =
      for relative <- :filelib.wildcard(~c"**/*.md", String.to_charlist(@guides_dir)),
          not Enum.any?(Path.split(List.to_string(relative)), &String.starts_with?(&1, ".")),
          do: Path.join(@guides_dir, List.to_string(relative))

    for file <- ["README.md" | Enum.sort(guides)],
        {index, body} <- extract_blocks(File.read!(file)) do
      {file, index, body}
    end
  end

  defp extract_blocks(markdown) do
    markdown
    |> String.split(~r/```elixir\n/)
    |> Enum.drop(1)
    |> Enum.with_index()
    |> Enum.map(fn {block, index} ->
      {index, block |> String.split("```") |> hd() |> String.trim()}
    end)
    |> Enum.filter(fn {_i, body} -> body =~ ~r/#\s*=>/ end)
  end

  test "multiline setup is evaluated before checking each claim" do
    example = """
    values =
      for value <- [1, 2],
          do: value * 2
    values # => [2, 4]
    """

    assert mirror_offences(example) == []
    assert mirror_offences(String.replace(example, "# => [2, 4]", "# => [2, 5]")) != []
    assert mirror_offences("values =\n") != []
    assert mirror_offences("raise \"setup failed\"\ntrue # => true") != []
  end

  # Setup can span multiple lines; claims retain their line-by-line comparison.
  defp mirror_offences(body) do
    lines = String.split(body, "\n")

    {offences, binding, setup} =
      Enum.reduce(lines, {[], [], []}, fn line, {offs, binding, setup} ->
        if Regex.match?(~r/\s+#\s*=>\s*\S/, line) do
          {offs, binding} =
            setup_line(setup |> Enum.reverse() |> Enum.join("\n"), {offs, binding})

          {offs, binding} = mirror_line(line, {offs, binding})
          {offs, binding, []}
        else
          {offs, binding, [line | setup]}
        end
      end)

    {offences, _binding} =
      setup_line(setup |> Enum.reverse() |> Enum.join("\n"), {offences, binding})

    offences
  end

  defp mirror_line(line, {offs, binding}) do
    case Regex.run(~r/^(.*?)\s+#\s*=>\s*(.+)$/, line) do
      [_, expr_src, claim_src] ->
        case eval_pair(expr_src, claim_src, binding) do
          {:equal, binding} ->
            {offs, binding}

          {:drift, value} ->
            {offs ++ ["#{expr_src} evaluated to #{inspect(value)}, guide claims #{claim_src}"],
             binding}

          {:error, reason} ->
            {offs ++ ["line failed (#{reason}): #{inspect(line)}"], binding}
        end

      nil ->
        setup_line(line, {offs, binding})
    end
  end

  defp setup_line(line, {offs, binding}) do
    if String.trim(line) == "" do
      {offs, binding}
    else
      case Code.string_to_quoted(line) do
        {:ok, expr} ->
          eval_setup(expr, binding, line, offs)

        {:error, _} ->
          {offs ++ ["a setup block does not parse: #{inspect(line)}"], binding}
      end
    end
  end

  # safe_eval returns {:ok, value, binding} | {:error, exception} —
  # the tagged success shape cannot collide with any evaluation RESULT,
  # so a raising line is never mistaken for a successful one.
  defp eval_setup(expr, binding, line, offs) do
    case safe_eval(expr, binding) do
      {:ok, _value, binding} ->
        {offs, binding}

      {:error, reason} ->
        {offs ++ ["setup block raised #{inspect(reason)}: #{inspect(line)}"], binding}
    end
  end

  defp eval_pair(expr_src, claim_src, binding) do
    with {:ok, expr} <- Code.string_to_quoted(expr_src),
         {:ok, claim} <- Code.string_to_quoted(claim_src),
         {:ok, value, binding} <- safe_eval(expr, binding),
         {:ok, claimed, _} <- safe_eval(claim, []) do
      if equivalent?(value, claimed) do
        {:equal, binding}
      else
        {:drift, value}
      end
    else
      {:error, {_meta, _msg, _token} = parse_error} ->
        {:error, "does not parse (#{parse_kind(parse_error)})"}

      {:error, exception} when is_exception(exception) ->
        {:error, "raised #{inspect(exception)}"}

      {:error, other} ->
        {:error, inspect(other)}
    end
  end

  defp parse_kind({_, msg, _}), do: msg

  defp safe_eval(quoted, binding) do
    {value, new_binding} = Code.eval_quoted(quoted, binding, eval_env())
    {:ok, value, new_binding}
  rescue
    e -> {:error, e}
  end

  defp eval_env do
    import AgentBlueprintProtocol, warn: false
    __ENV__
  end

  # Structural equality: structs normalize to maps (concise claims);
  # tuples stay tuples — a guide claiming a LIST where the API returns
  # a TUPLE is a wrong-return-form red, not a pass.
  defp equivalent?(left, right), do: normalize(left) == normalize(right)

  defp normalize(%_{} = value) do
    value |> Map.from_struct() |> normalize()
  end

  defp normalize(%{} = map),
    do: Map.new(map, fn {k, v} -> {normalize(k), normalize(v)} end)

  defp normalize(list) when is_list(list), do: Enum.map(list, &normalize/1)

  defp normalize(value), do: value
end
