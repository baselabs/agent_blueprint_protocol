# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.Canonicalization do
  @moduledoc """
  This module encodes tagged JSON values using RFC 8785 canonicalization and verifies canonical input bytes.

  Use it when producing canonical bytes or checking whether received JSON is already canonical.

  This module does not authorize operations.

  ## Example

  ```elixir
  value = {:object, [{"ready", {:boolean, true}}]}
  {:ok, bytes} = AgentBlueprintProtocol.Canonicalization.encode(value)
  ```
  """
  @moduledoc since: "1.0.0"

  alias AgentBlueprintProtocol.{Bounds, Json}

  # I-JSON (RFC 7493) / RFC 8785 §3.1, mirrored from the decoder: a tagged
  # integer above it cannot round-trip a JS peer.
  @ijson_max 9_007_199_254_740_991
  # ECMA-262 §7.1.12.1: decimal notation covers 10^-6 <= x < 10^21, which in
  # terms of the decimal exponent n is -5 <= n <= 21.
  @decimal_high 21
  @decimal_low -5
  @short_escapes %{?\b => "b", ?\t => "t", ?\n => "n", ?\f => "f", ?\r => "r"}

  @spec encode(Json.value(), Bounds.t() | map()) ::
          {:ok, binary()} | {:error, AgentBlueprintProtocol.Error.t()}
  @doc """
  Encodes a tagged JSON value as RFC 8785 canonical UTF-8 bytes.

  ## Example

      iex> value = {:object, [{"a", {:integer, 1}}]}
      iex> match?({:ok, ~S({"a":1})}, AgentBlueprintProtocol.Canonicalization.encode(value))
      true
      iex> match?({:ok, ~S({"a":1})}, AgentBlueprintProtocol.Canonicalization.encode(value, %{bytes: 32}))
      true
  """
  @doc since: "1.0.0"
  def encode(value, bounds \\ Bounds.maximum()) do
    with {:ok, bounds} <- Bounds.coerce(bounds),
         {:ok, _nodes} <- shape(value, bounds, 0, 0),
         {:ok, iodata} <- iodata(value, bounds.number_lexeme) do
      binary = IO.iodata_to_binary(iodata)

      if byte_size(binary) > bounds.bytes,
        do: {:error, %AgentBlueprintProtocol.Error{code: {:ceiling, :bytes}}},
        else: {:ok, binary}
    end
  end

  @doc false
  @spec sort_key(binary()) :: binary() | {:error, AgentBlueprintProtocol.Error.t()}
  def sort_key(name) when is_binary(name) do
    if String.valid?(name),
      do: :unicode.characters_to_binary(name, :utf8, {:utf16, :big}),
      else: {:error, %AgentBlueprintProtocol.Error{code: :invalid_encoding}}
  end

  def sort_key(_), do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

  @doc false
  @spec number(float()) :: {:ok, binary()} | {:error, AgentBlueprintProtocol.Error.t()}
  def number(f) when is_float(f) do
    cond do
      f == 0 -> {:ok, "0"}
      f < 0 -> {:ok, "-" <> elem(number(-f), 1)}
      true -> {:ok, es6_digits(f)}
    end
  end

  def number(_), do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

  @spec verify(binary(), Bounds.t() | map()) ::
          {:ok, Json.value()} | {:error, AgentBlueprintProtocol.Error.t()}
  @doc """
  Decodes bounded JSON and requires the input bytes to equal its canonical encoding.
  Returns `{:ok, tagged_value}` or a typed denial, including `:non_canonical_bytes`.

  ## Example

      iex> match?({:ok, {:object, [{"a", {:integer, 1}}]}}, AgentBlueprintProtocol.Canonicalization.verify(~S({"a":1})))
      true
      iex> match?({:ok, {:object, [{"a", {:integer, 1}}]}}, AgentBlueprintProtocol.Canonicalization.verify(~S({"a":1}), %{bytes: 32}))
      true
  """
  @doc since: "1.0.0"
  def verify(input, bounds \\ Bounds.maximum())

  def verify(input, bounds) when is_binary(input) do
    with {:ok, value} <- Json.decode(input, bounds),
         {:ok, canonical} <- encode(value, bounds) do
      if canonical == input,
        do: {:ok, value},
        else: {:error, %AgentBlueprintProtocol.Error{code: :non_canonical_bytes}}
    end
  end

  def verify(_, _), do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

  # ---- encode walk ------------------------------------------------------------

  defp shape(_value, bounds, _depth, nodes) when nodes >= bounds.nodes,
    do: {:error, %AgentBlueprintProtocol.Error{code: {:ceiling, :nodes}}}

  defp shape({tag, values}, bounds, depth, nodes)
       when tag in [:array, :object] and is_list(values) do
    limit = if tag == :array, do: bounds.items, else: bounds.members
    field = if tag == :array, do: :items, else: :members

    if depth >= bounds.depth do
      {:error, %AgentBlueprintProtocol.Error{code: {:ceiling, :depth}}}
    else
      with :ok <- container_size(values, limit, field),
           do: shape_children(values, tag, bounds, depth + 1, nodes + 1)
    end
  end

  defp shape({:string, value}, bounds, _depth, nodes) when is_binary(value) do
    cond do
      byte_size(value) > bounds.bytes ->
        {:error, %AgentBlueprintProtocol.Error{code: {:ceiling, :bytes}}}

      byte_size(value) > bounds.string ->
        {:error, %AgentBlueprintProtocol.Error{code: {:ceiling, :string}}}

      true ->
        {:ok, nodes + 1}
    end
  end

  defp shape(:null, _bounds, _depth, nodes), do: {:ok, nodes + 1}

  defp shape({:boolean, value}, _bounds, _depth, nodes) when is_boolean(value),
    do: {:ok, nodes + 1}

  defp shape({:integer, value}, _bounds, _depth, nodes) when is_integer(value),
    do: {:ok, nodes + 1}

  defp shape({:float, value}, _bounds, _depth, nodes) when is_float(value), do: {:ok, nodes + 1}
  defp shape(_, _, _, _), do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

  defp container_size([], _remaining, _field), do: :ok

  defp container_size([_ | _], 0, field),
    do: {:error, %AgentBlueprintProtocol.Error{code: {:ceiling, field}}}

  defp container_size([_ | rest], remaining, field),
    do: container_size(rest, remaining - 1, field)

  defp container_size(_, _, _), do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

  defp shape_children([], _tag, _bounds, _depth, nodes), do: {:ok, nodes}

  defp shape_children([value | rest], :array, bounds, depth, nodes) do
    with {:ok, next} <- shape(value, bounds, depth, nodes),
         do: shape_children(rest, :array, bounds, depth, next)
  end

  defp shape_children([{name, value} | rest], :object, bounds, depth, nodes)
       when is_binary(name) do
    if byte_size(name) > bounds.key do
      {:error, %AgentBlueprintProtocol.Error{code: {:ceiling, :key}}}
    else
      with {:ok, next} <- shape(value, bounds, depth, nodes),
           do: shape_children(rest, :object, bounds, depth, next)
    end
  end

  defp shape_children(_, _, _, _, _),
    do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

  defp iodata(:null, _limit), do: {:ok, "null"}
  defp iodata({:boolean, true}, _limit), do: {:ok, "true"}
  defp iodata({:boolean, false}, _limit), do: {:ok, "false"}

  defp iodata({:integer, n}, limit) when is_integer(n) do
    if abs(n) > @ijson_max,
      do: {:error, %AgentBlueprintProtocol.Error{code: :integer_magnitude}},
      else: number_token(Integer.to_string(n), limit)
  end

  defp iodata({:float, f}, limit) when is_float(f) do
    with {:ok, token} <- number(f), do: number_token(token, limit)
  end

  defp iodata({:string, s}, _limit) when is_binary(s), do: string_iodata(s)

  defp iodata({:array, items}, limit) do
    with {:ok, inner} <- sequence(items, limit, []) do
      {:ok, [?[, inner, ?]]}
    end
  end

  defp iodata({:object, members}, limit) do
    with :ok <- check_names(members),
         {:ok, sorted} <- sort_members(members),
         :ok <- reject_adjacent_duplicates(sorted),
         {:ok, inner} <- member_sequence(sorted, limit, []) do
      {:ok, [?{, inner, ?}]}
    end
  end

  defp number_token(token, limit) when byte_size(token) <= limit, do: {:ok, token}

  defp number_token(_token, _limit),
    do: {:error, %AgentBlueprintProtocol.Error{code: {:ceiling, :number_lexeme}}}

  defp sequence([], _limit, acc), do: {:ok, Enum.reverse(acc)}

  defp sequence([item | rest], limit, acc) do
    with {:ok, element} <- iodata(item, limit) do
      sequence(rest, limit, [[maybe_comma(acc), element] | acc])
    end
  end

  defp member_sequence([], _limit, acc), do: {:ok, Enum.reverse(acc)}

  defp member_sequence([{name, value} | rest], limit, acc) do
    with {:ok, key} <- string_iodata(name),
         {:ok, element} <- iodata(value, limit) do
      member_sequence(rest, limit, [[maybe_comma(acc), key, ?:, element] | acc])
    end
  end

  defp maybe_comma([]), do: []
  defp maybe_comma(_), do: ","

  # Every key must be valid UTF-8 BEFORE sort_key/1 runs: the conversion
  # returns an error tuple, not a binary, on invalid input.
  defp check_names(members) do
    if Enum.all?(members, fn {name, _} -> String.valid?(name) end),
      do: :ok,
      else: {:error, %AgentBlueprintProtocol.Error{code: :invalid_encoding}}
  end

  defp sort_members(members) do
    {:ok, Enum.sort_by(members, fn {name, _} -> sort_key(name) end)}
  end

  defp reject_adjacent_duplicates([{name, _} | [{name, _} | _rest]]),
    do: {:error, %AgentBlueprintProtocol.Error{code: :duplicate_member}}

  defp reject_adjacent_duplicates([_ | rest]), do: reject_adjacent_duplicates(rest)
  defp reject_adjacent_duplicates([]), do: :ok

  # ---- strings (RFC 8785 §3.2.2.2) --------------------------------------------

  defp string_iodata(s) do
    if String.valid?(s),
      do: {:ok, [?", escape(s), ?"]},
      else: {:error, %AgentBlueprintProtocol.Error{code: :invalid_encoding}}
  end

  defp escape(<<>>), do: []

  defp escape(<<?", rest::binary>>),
    do: ["\\\"" | escape(rest)]

  defp escape(<<?\\, rest::binary>>),
    do: ["\\\\" | escape(rest)]

  defp escape(<<c, rest::binary>>) when c in [?\b, ?\t, ?\n, ?\f, ?\r],
    do: ["\\" <> @short_escapes[c] | escape(rest)]

  defp escape(<<c, rest::binary>>) when c < 0x20,
    do: ["\\u" <> hex4(c) | escape(rest)]

  defp escape(<<c::utf8, rest::binary>>),
    do: [<<c::utf8>> | escape(rest)]

  defp hex4(c) do
    c
    |> Integer.to_string(16)
    |> String.downcase()
    |> String.pad_leading(4, "0")
  end

  # ---- numbers (ECMA-262 §7.1.12.1) -------------------------------------------

  # f is finite, positive, non-zero. Erlang's [:short] supplies the shortest
  # round-tripping digit string; notation is re-derived from (digits, n)
  # where value = s * 10^(n - k), k = digit count, per ECMA-262.
  defp es6_digits(f) do
    {digits, n} = shortest(f)
    k = byte_size(digits)

    cond do
      k <= n and n <= @decimal_high ->
        digits <> String.duplicate("0", n - k)

      0 < n and n <= @decimal_high ->
        {head, tail} = String.split_at(digits, n)
        head <> "." <> tail

      @decimal_low <= n and n <= 0 ->
        "0." <> String.duplicate("0", -n) <> digits

      true ->
        exponential(digits, n)
    end
  end

  defp exponential(digits, n) do
    {first, rest} = String.split_at(digits, 1)
    mantissa = if rest == "", do: first, else: first <> "." <> rest
    exponent = n - 1
    sign = if exponent >= 0, do: "+", else: "-"
    mantissa <> "e" <> sign <> Integer.to_string(abs(exponent))
  end

  # Parse Erlang's [:short] output ("D.DDD" / "0.DDD" / "D.DDDe±EE") into
  # {digits without zero padding, n}. An unforeseen form crashes the pattern
  # match loudly rather than degrading silently.
  defp shortest(f) do
    bin = :erlang.float_to_binary(f, [:short])

    {mantissa, exp} =
      case String.split(bin, "e") do
        [m, e] -> {m, String.to_integer(e)}
        [m] -> {m, 0}
      end

    # No dot (an unforeseen [:short] form) is a loud MatchError, never a
    # silently degraded parse.
    [int_part, frac_part] = String.split(mantissa, ".")

    raw = int_part <> frac_part
    point = byte_size(int_part) + exp

    stripped = String.trim_leading(raw, "0")
    lead_zeros = byte_size(raw) - byte_size(stripped)
    digits = String.trim_trailing(stripped, "0")

    {digits, point - lead_zeros}
  end
end
