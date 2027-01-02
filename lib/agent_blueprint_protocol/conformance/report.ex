# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.Conformance.Report do
  @moduledoc """
  This module builds deterministic reports from corpus results.

  Use it when summarizing agreement and encoding a report for a loaded corpus.

  This module does not authorize operations.

  ## Example

  ```elixir
  corpus_root = Application.app_dir(:agent_blueprint_protocol, "priv/conformance")
  files =
    for relative <- :filelib.wildcard(~c"**/*", String.to_charlist(corpus_root)),
        path = Path.join(corpus_root, relative),
        File.regular?(path),
        into: %{},
        do: {List.to_string(relative), File.read!(path)}
  {:ok, corpus} = AgentBlueprintProtocol.Conformance.Corpus.load(files)
  results = AgentBlueprintProtocol.Conformance.Runner.run(corpus)
  match?(%AgentBlueprintProtocol.Conformance.Report{}, AgentBlueprintProtocol.Conformance.Report.build(corpus, results))
  ```
  """
  @moduledoc since: "1.0.0"

  alias AgentBlueprintProtocol.{Canonicalization, Conformance.Corpus, Conformance.Runner}

  @format "agent-blueprint-protocol-conformance-report"

  @enforce_keys [:agreement, :exit_status, :total, :agreed, :disagreed]
  defstruct [:agreement, :exit_status, :total, :agreed, :disagreed]

  @typedoc """
  The public data type for AgentBlueprintProtocol.Conformance.Report.
  """
  @type t :: %__MODULE__{
          agreement: boolean(),
          exit_status: 0 | 1,
          total: non_neg_integer(),
          agreed: non_neg_integer(),
          disagreed: non_neg_integer()
        }

  @spec build(Corpus.t(), [{binary(), [%{case_id: binary(), agree: boolean()}]}]) ::
          t() | {:error, AgentBlueprintProtocol.Error.t()}
  @doc """
  Summarizes the outcomes for each case in a loaded corpus.
  A report requires exactly one result for every case in its corpus file.

  ## Example

  ```elixir
  corpus_root = Application.app_dir(:agent_blueprint_protocol, "priv/conformance")
  files =
    for relative <- :filelib.wildcard(~c"**/*", String.to_charlist(corpus_root)),
        path = Path.join(corpus_root, relative),
        File.regular?(path),
        into: %{},
        do: {List.to_string(relative), File.read!(path)}

  {:ok, corpus} = AgentBlueprintProtocol.Conformance.Corpus.load(files)
  results = AgentBlueprintProtocol.Conformance.Runner.run(corpus)
  match?(%AgentBlueprintProtocol.Conformance.Report{}, AgentBlueprintProtocol.Conformance.Report.build(corpus, results))
  ```
  """
  @doc since: "1.0.0"
  def build(%Corpus{cases: cases}, results) do
    with {:ok, expected} <- case_groups(cases, %{}),
         true <- results_cover?(results, expected) do
      build_results(results)
    else
      _ -> {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}
    end
  end

  def build(_, _), do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

  defp case_groups([], groups), do: {:ok, groups}

  defp case_groups([{path, cases} | rest], groups) when is_binary(path) and is_list(cases) do
    ids = for %{"id" => id} <- cases, is_binary(id), do: id
    group = MapSet.new(ids)

    if MapSet.size(group) == length(cases) and not Map.has_key?(groups, path),
      do: case_groups(rest, Map.put(groups, path, group)),
      else: :error
  end

  defp case_groups(_, _), do: :error

  defp results_cover?([], expected), do: map_size(expected) == 0

  defp results_cover?([{path, rows} | rest], expected) do
    case Map.pop(expected, path) do
      {nil, _} -> false
      {ids, remaining} -> rows_cover?(rows, ids) and results_cover?(rest, remaining)
    end
  end

  defp results_cover?(_, _), do: false

  defp rows_cover?([], ids), do: MapSet.size(ids) == 0

  defp rows_cover?([%{case_id: id, agree: agree} | rest], ids) when is_boolean(agree),
    do: MapSet.member?(ids, id) and rows_cover?(rest, MapSet.delete(ids, id))

  defp rows_cover?(_, _), do: false

  defp build_results(results) do
    all = results |> Enum.flat_map(&elem(&1, 1))

    total = length(all)
    agreed = Enum.count(all, & &1.agree)
    disagreed = total - agreed
    agreement = total > 0 and disagreed == 0

    %__MODULE__{
      agreement: agreement,
      exit_status: if(agreement, do: 0, else: 1),
      total: total,
      agreed: agreed,
      disagreed: disagreed
    }
  end

  @spec to_bytes(Corpus.t(), [{binary(), [%{case_id: binary(), agree: boolean()}]}]) ::
          {:ok, binary()} | {:error, AgentBlueprintProtocol.Error.t()}
  @doc """
  Encodes the report as canonical JSON bytes.

  ## Example

  ```elixir
  corpus_root = Application.app_dir(:agent_blueprint_protocol, "priv/conformance")
  files =
    for relative <- :filelib.wildcard(~c"**/*", String.to_charlist(corpus_root)),
        path = Path.join(corpus_root, relative),
        File.regular?(path),
        into: %{},
        do: {List.to_string(relative), File.read!(path)}

  {:ok, corpus} = AgentBlueprintProtocol.Conformance.Corpus.load(files)
  results = AgentBlueprintProtocol.Conformance.Runner.run(corpus)
  match?(
    {:ok, bytes} when is_binary(bytes),
    AgentBlueprintProtocol.Conformance.Report.to_bytes(corpus, results)
  )
  ```
  """
  @doc since: "1.0.0"
  def to_bytes(%Corpus{identity: identity} = corpus, results) do
    with %__MODULE__{} = report <- build(corpus, results) do
      encode_report(identity, report)
    end
  end

  def to_bytes(_, _), do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

  @doc false
  @spec results_bytes(Corpus.t()) :: {:ok, binary()} | {:error, AgentBlueprintProtocol.Error.t()}
  def results_bytes(%Corpus{} = corpus) do
    with {:ok, bytes, _status} <- results_with_status(corpus), do: {:ok, bytes}
  end

  def results_bytes(_), do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

  @doc false
  @spec results_with_status(Corpus.t()) ::
          {:ok, binary(), 0 | 1} | {:error, AgentBlueprintProtocol.Error.t()}
  def results_with_status(%Corpus{cases: files} = corpus) when is_list(files) do
    cases = Enum.flat_map(files, &elem(&1, 1))

    {rows, agreement} =
      Enum.map_reduce(cases, true, fn row, agreement ->
        {result, agree} = Runner.project_with_agreement(row, corpus.data, corpus.raws)

        {%{"id" => row["id"], "surface" => row["surface"], "result" => result},
         agreement and agree}
      end)

    document = %{
      "format" => "agent-blueprint-protocol-conformance-results",
      "corpus_digest" => corpus.identity,
      "registry_digest" => corpus.index["registry_digest"],
      "results" => Enum.sort_by(rows, & &1["id"])
    }

    with {:ok, bytes} <- Canonicalization.encode(tagged(document)) do
      {:ok, bytes, if(agreement and rows != [], do: 0, else: 1)}
    end
  end

  def results_with_status(_), do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

  defp tagged(nil), do: :null
  defp tagged(value) when is_boolean(value), do: {:boolean, value}
  defp tagged(value) when is_integer(value), do: {:integer, value}
  defp tagged(value) when is_float(value), do: {:float, value}
  defp tagged(value) when is_binary(value), do: {:string, value}
  defp tagged(value) when is_list(value), do: {:array, Enum.map(value, &tagged/1)}

  defp tagged(value) when is_map(value),
    do: {:object, Enum.map(value, fn {k, v} -> {k, tagged(v)} end)}

  defp encode_report(identity, report) do
    value =
      {:object,
       [
         {"format", {:string, @format}},
         {"agreement", {:boolean, report.agreement}},
         {"exit_status", {:integer, report.exit_status}},
         {"total", {:integer, report.total}},
         {"agreed", {:integer, report.agreed}},
         {"disagreed", {:integer, report.disagreed}},
         {"corpus_digest", {:string, identity}}
       ]}

    Canonicalization.encode(value)
  end
end
