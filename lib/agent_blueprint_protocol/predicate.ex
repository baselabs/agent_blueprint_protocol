# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.Predicate do
  @moduledoc """
  This module validates and evaluates the protocol predicate algebra.

  Use it when handling deterministic predicates over named input ports.

  This module does not authorize operations.

  ## Example

  ```elixir
  predicate = {:object, [{"op", {:string, "present"}}, {"path", {:array, [{:string, "request"}]}}]}
  AgentBlueprintProtocol.Predicate.validate(predicate, ["request"])
  ```
  """
  @moduledoc since: "1.0.0"
  @node_ceiling 256

  alias AgentBlueprintProtocol.{Bounds, Canonicalization, Json, Schema}

  @json_member_ceiling Bounds.maximum().members
  @json_key_ceiling Bounds.maximum().key

  @fold_ops ["and", "or"]
  @not_ops ["not"]
  @compare_ops ["eq", "ne", "lt", "lte", "gt", "gte"]
  @member_ops ["in"]
  @presence_ops ["present", "absent"]
  @arg_ops @fold_ops ++ @not_ops
  @path_ops @compare_ops ++ @member_ops ++ @presence_ops

  # operand name lists per operator: plain lists; the MapSet round-trip on
  # fixed literals trips dialyzer's opaque contract for no gain at this size.
  @operands %{
    "and" => ["args"],
    "or" => ["args"],
    "not" => ["args"],
    "eq" => ["path", "value"],
    "ne" => ["path", "value"],
    "lt" => ["path", "value"],
    "lte" => ["path", "value"],
    "gt" => ["path", "value"],
    "gte" => ["path", "value"],
    "in" => ["path", "values"],
    "present" => ["path"],
    "absent" => ["path"]
  }

  @spec validate(Json.value(), [binary()] | :any_root) ::
          :ok | {:error, AgentBlueprintProtocol.Error.t()}
  @doc """
  Checks whether the supplied predicate has a valid shape for the given ports.

  ## Example

      iex> predicate = {:object, [{"op", {:string, "eq"}}, {"path", {:array, [{:string, "request"}, {:string, "name"}]}}, {"value", {:string, "Ada"}}]}
      iex> AgentBlueprintProtocol.Predicate.validate(predicate, ["request"])
      :ok
  """
  @doc since: "1.0.0"
  def validate(predicate, :any_root), do: validate_shape(predicate, :any_root)

  def validate(predicate, port_names) when is_list(port_names) do
    if port_names?(port_names) do
      validate_shape(predicate, MapSet.new(port_names))
    else
      {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}
    end
  end

  def validate(_predicate, _port_names),
    do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

  defp port_names?([]), do: true
  defp port_names?([name | rest]) when is_binary(name), do: port_names?(rest)
  defp port_names?(_), do: false

  defp validate_shape(predicate, ports) do
    with {:ok, _nodes} <- shape(predicate, ports, 0), do: :ok
  end

  defp tagged_value(value) do
    case Canonicalization.encode(value) do
      {:ok, _} -> :ok
      {:error, _} -> {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}
    end
  end

  @spec evaluate(Json.value(), %{optional(binary()) => Json.value()}) ::
          {:ok, boolean()} | {:error, AgentBlueprintProtocol.Error.t()}
  @doc """
  Evaluates a predicate against the supplied port values.

  ## Example

      iex> predicate = {:object, [{"op", {:string, "eq"}}, {"path", {:array, [{:string, "request"}, {:string, "name"}]}}, {"value", {:string, "Ada"}}]}
      iex> ports = %{"request" => {:object, [{"name", {:string, "Ada"}}]}}
      iex> AgentBlueprintProtocol.Predicate.evaluate(predicate, ports)
      {:ok, true}
  """
  @doc since: "1.0.0"
  def evaluate(predicate, ports) when is_map(ports) do
    # Shape-only: the root check belongs to decode-time validation against
    # DECLARED ports. At evaluation, a root the host did not supply is an
    # unresolvable path: a defined outcome for present/absent, an error
    # for value operators.
    with :ok <- tagged_value({:object, Map.to_list(ports)}),
         :ok <- validate(predicate, :any_root) do
      apply_node(predicate, ports)
    end
  end

  def evaluate(_predicate, _ports),
    do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

  # ---- shape walk ---------------------------------------------------------------

  defp shape({:object, members}, ports, count) when is_list(members) do
    with :ok <- count_ok(count + 1),
         :ok <- no_duplicate_members(members),
         {:ok, op} <- op_of(members),
         :ok <- closed_members(members, op),
         :ok <- operands_present(members, op) do
      operand_shapes(members, op, ports, count + 1)
    end
  end

  defp shape(_other, _ports, _count),
    do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

  defp count_ok(count) when count > @node_ceiling,
    do: {:error, %AgentBlueprintProtocol.Error{code: :predicate_nodes_exceeded}}

  defp count_ok(_count), do: :ok

  # Hand-built objects can carry duplicate members the decoder would have
  # rejected, and non-pair elements the algebra never admits; deny both
  # here rather than let keyfind pick a winner or the walk raise.
  defp no_duplicate_members(members),
    do: no_duplicate_members(members, %{}, @json_member_ceiling)

  defp no_duplicate_members([], _names, _remaining), do: :ok

  defp no_duplicate_members([{name, _value} | rest], names, remaining)
       when remaining > 0 and is_binary(name) and byte_size(name) <= @json_key_ceiling do
    if String.valid?(name) and not Map.has_key?(names, name),
      do: no_duplicate_members(rest, Map.put(names, name, true), remaining - 1),
      else: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}
  end

  defp no_duplicate_members(_malformed, _names, _remaining),
    do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

  defp op_of(members) do
    case List.keyfind(members, "op", 0) do
      {"op", {:string, op} = value} ->
        with :ok <- tagged_value(value), do: {:ok, op}

      {"op", _other} ->
        {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

      nil ->
        {:error, %AgentBlueprintProtocol.Error{code: :missing_required_field}}
    end
  end

  defp closed_members(members, op) do
    case Map.fetch(@operands, op) do
      :error -> {:error, %AgentBlueprintProtocol.Error{code: :predicate_op_unknown}}
      {:ok, operands} -> closed_member_check(members, ["op" | operands])
    end
  end

  defp closed_member_check(members, allowed) do
    # Non-binary names were denied by no_duplicate_members first; every
    # remaining name is binary.
    case Enum.find(members, fn {name, _} -> name not in allowed end) do
      nil -> :ok
      {_name, _} -> {:error, %AgentBlueprintProtocol.Error{code: :unknown_member}}
    end
  end

  defp operands_present(members, op) do
    required = Map.fetch!(@operands, op)

    case Enum.find(required, fn name -> List.keyfind(members, name, 0) == nil end) do
      nil -> :ok
      _missing -> {:error, %AgentBlueprintProtocol.Error{code: :missing_required_field}}
    end
  end

  defp operand_shapes(members, op, ports, count) when op in @arg_ops do
    with {:ok, items} <- array_member(members, "args"),
         :ok <- arity_check(op, items) do
      arg_shapes(items, ports, count)
    end
  end

  defp operand_shapes(members, op, ports, count) when op in @path_ops do
    with :ok <- json_operand(op, members),
         :ok <- path_member(members, ports) do
      {:ok, count}
    end
  end

  defp arity_check(op, [_ | _]) when op in @fold_ops, do: :ok
  defp arity_check("not", [_]), do: :ok

  defp arity_check(_op, items) when items == [] or length(items) >= 2,
    do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_cardinality}}

  defp arity_check(_op, _items),
    do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

  defp json_operand(op, members) when op in @compare_ops do
    {"value", value} = List.keyfind(members, "value", 0)
    tagged_value(value)
  end

  defp json_operand("in", members) do
    with {:ok, values} <- array_member(members, "values"), do: tagged_value({:array, values})
  end

  defp json_operand(_op, _members), do: :ok

  defp arg_shapes([], _ports, count), do: {:ok, count}

  defp arg_shapes([item | rest], ports, count) do
    with {:ok, next} <- shape(item, ports, count), do: arg_shapes(rest, ports, next)
  end

  defp arg_shapes(_malformed, _ports, _count),
    do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

  defp array_member(members, name) do
    case List.keyfind(members, name, 0) do
      {^name, {:array, items}} when is_list(items) -> {:ok, items}
      {^name, _other} -> {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}
    end
  end

  defp path_member(members, ports) do
    case List.keyfind(members, "path", 0) do
      {"path", {:array, segments} = path} ->
        with :ok <- tagged_value(path), do: path_segments(segments, ports)

      {"path", _other} ->
        {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}
    end
  end

  defp path_segments([], _ports), do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

  defp path_segments(segments, ports) do
    if Enum.all?(segments, &match?({:string, s} when is_binary(s), &1)) do
      [{:string, root} | _] = segments

      root_ok?(ports, root)
    else
      {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}
    end
  end

  defp root_ok?(:any_root, _root), do: :ok

  defp root_ok?(ports, root) do
    if MapSet.member?(ports, root),
      do: :ok,
      else: {:error, %AgentBlueprintProtocol.Error{code: :predicate_path_unresolved}}
  end

  # ---- evaluation ----------------------------------------------------------------

  defp apply_node({:object, members}, ports) do
    {"op", {:string, op}} = List.keyfind(members, "op", 0)

    case op do
      op when op in @fold_ops -> fold(op, args_of(members), ports)
      "not" -> not_apply(args_of(members), ports)
      op when op in @compare_ops -> compare(op, members, ports)
      "in" -> member_of(members, ports)
      op when op in @presence_ops -> presence_apply(op, members, ports)
    end
  end

  defp args_of(members) do
    {"args", {:array, items}} = List.keyfind(members, "args", 0)
    items
  end

  # Error-dominant: the first error wins and booleans never override it;
  # stop on error, never on a boolean.
  defp fold(op, items, ports) do
    items
    |> Enum.reduce_while({:ok, []}, fn item, {:ok, booleans} ->
      case apply_node(item, ports) do
        {:ok, boolean} -> {:cont, {:ok, [boolean | booleans]}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, booleans} ->
        combined = if(op == "and", do: Enum.all?(booleans), else: Enum.any?(booleans))
        {:ok, combined}

      {:error, _reason} = error ->
        error
    end
  end

  defp not_apply([arg], ports) do
    case apply_node(arg, ports) do
      {:ok, boolean} -> {:ok, not boolean}
      {:error, _reason} = error -> error
    end
  end

  defp compare(op, members, ports) do
    {"path", {:array, segments}} = List.keyfind(members, "path", 0)
    {"value", value} = List.keyfind(members, "value", 0)

    case resolve(segments, ports) do
      {:ok, actual} -> compare_values(op, actual, value)
      :unresolved -> {:error, %AgentBlueprintProtocol.Error{code: :predicate_path_unresolved}}
    end
  end

  defp compare_values(op, actual, value) when op in ["eq", "ne"] do
    equal = Schema.equal?(actual, value)
    {:ok, if(op == "eq", do: equal, else: not equal)}
  end

  defp compare_values(op, actual, value)
       when op in ["lt", "lte", "gt", "gte"] do
    case orderable_pair(actual, value) do
      {:ok, a, b} ->
        {:ok, order(op, a, b)}

      :mismatched_kinds ->
        {:error, %AgentBlueprintProtocol.Error{code: :predicate_path_unresolved}}
    end
  end

  # Orderable operands: both numbers (mathematical value, either tag) or both
  # strings (byte order). Anything else the operator cannot order.
  defp orderable_pair({:integer, a}, {:integer, b}), do: {:ok, a, b}
  defp orderable_pair({:integer, a}, {:float, b}), do: {:ok, a, b}
  defp orderable_pair({:float, a}, {:integer, b}), do: {:ok, a, b}
  defp orderable_pair({:float, a}, {:float, b}), do: {:ok, a, b}
  defp orderable_pair({:string, a}, {:string, b}), do: {:ok, a, b}
  defp orderable_pair(_actual, _value), do: :mismatched_kinds

  defp order("lt", a, b), do: a < b
  defp order("lte", a, b), do: a <= b
  defp order("gt", a, b), do: a > b
  defp order("gte", a, b), do: a >= b

  defp member_of(members, ports) do
    {"path", {:array, segments}} = List.keyfind(members, "path", 0)
    {"values", {:array, values}} = List.keyfind(members, "values", 0)

    case resolve(segments, ports) do
      {:ok, actual} -> {:ok, Enum.any?(values, &Schema.equal?(actual, &1))}
      :unresolved -> {:error, %AgentBlueprintProtocol.Error{code: :predicate_path_unresolved}}
    end
  end

  defp presence_apply(op, members, ports) do
    {"path", {:array, segments}} = List.keyfind(members, "path", 0)
    resolved = resolve(segments, ports) != :unresolved
    {:ok, if(op == "present", do: resolved, else: not resolved)}
  end

  # ---- path resolution -------------------------------------------------------------

  defp resolve([{:string, root} | rest], ports) do
    case Map.fetch(ports, root) do
      {:ok, value} -> resolve_rest(rest, value)
      :error -> :unresolved
    end
  end

  defp resolve_rest([], value), do: {:ok, value}

  defp resolve_rest([{:string, segment} | rest], {:object, members}) do
    case List.keyfind(members, segment, 0) do
      {^segment, value} -> resolve_rest(rest, value)
      nil -> :unresolved
    end
  end

  defp resolve_rest([{:string, segment} | rest], {:array, items}) do
    case canonical_index(segment) do
      {:ok, index} when index < length(items) -> resolve_rest(rest, Enum.at(items, index))
      _other -> :unresolved
    end
  end

  defp resolve_rest(_segments, _scalar), do: :unresolved

  # Canonical decimal only: "0", "17"; "01", "1x", "-1" do not address.
  defp canonical_index(segment) do
    case segment do
      "0" ->
        {:ok, 0}

      other when is_binary(other) ->
        if Regex.match?(~r/\A[1-9][0-9]*\z/, other),
          do: {:ok, String.to_integer(other)},
          else: :error
    end
  end
end
