# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.Json do
  @moduledoc """
  This module decodes bounded JSON into an order-preserving tagged value.

  Use it when decoding protocol JSON before passing the value to another module.

  This module does not authorize operations.

  ## Example

  ```elixir
  {:ok, value} = AgentBlueprintProtocol.Json.decode(~s({"ready":true}))
  ```
  """
  @moduledoc since: "1.0.0"

  alias AgentBlueprintProtocol.{Bounds, Canonicalization}

  # I-JSON (RFC 7493) / RFC 8785 §3.1: every integer must round-trip a JS peer.
  @ijson_max 9_007_199_254_740_991

  @typedoc """
  A JSON value represented as a tagged scalar, array, or ordered object.
  """
  @type value ::
          :null
          | {:boolean, boolean()}
          | {:integer, integer()}
          | {:float, float()}
          | {:string, binary()}
          | {:array, [value()]}
          | {:object, [{binary(), value()}]}

  @spec decode(binary(), Bounds.t() | map()) ::
          {:ok, value()} | {:error, AgentBlueprintProtocol.Error.t()}
  @doc """
  Decodes bounded JSON into an order-preserving tagged value.

  ## Example

      iex> match?({:ok, {:object, [{"ready", {:boolean, true}}]}}, AgentBlueprintProtocol.Json.decode(~S({"ready":true})))
      true
      iex> match?({:ok, {:object, [{"ready", {:boolean, true}}]}}, AgentBlueprintProtocol.Json.decode(~S({"ready":true}), %{bytes: 32}))
      true
  """
  @doc since: "1.0.0"
  def decode(input, bounds \\ Bounds.maximum())

  def decode(input, bounds) when is_binary(input) do
    with {:ok, bounds} <- Bounds.coerce(bounds),
         :ok <- check_bytes(input, bounds) do
      # Live depth, monotonic node count, and source cursor for numeric tokens.
      counters = :counters.new(3, [:atomics])

      try do
        {value, :root, rest} = :json.decode(input, :root, decoders(input, bounds, counters))

        if blank?(rest) do
          finalize_root(value, input, bounds, counters)
        else
          {:error, %AgentBlueprintProtocol.Error{code: :trailing_bytes}}
        end
      catch
        # Ceiling, duplicate, and number violations we raise from container
        # callbacks or `finalize_root`. (`:json` swallows a throw from a scalar
        # decoder, so number checks run at the value sinks, never in the hook.)
        :throw, {:abp_error, reason} ->
          {:error, %AgentBlueprintProtocol.Error{code: reason}}

        # OTP 27 to 29 decode errors: unexpected_end, invalid_byte, and
        # unexpected_sequence (malformed Unicode escapes). Classify using the
        # whole input without returning the byte or sequence. Other errors,
        # including callback invariant failures, must still escape loudly.
        :error, :unexpected_end ->
          {:error, %AgentBlueprintProtocol.Error{code: classify_parse_error(input)}}

        :error, {:invalid_byte, _byte} ->
          {:error, %AgentBlueprintProtocol.Error{code: classify_parse_error(input)}}

        :error, {:unexpected_sequence, _bytes} ->
          {:error, %AgentBlueprintProtocol.Error{code: classify_parse_error(input)}}
      end
    end
  end

  # The API type boundary: a non-binary input is the decoder's one
  # invalid_type surface (the corpus floor's json.decode cell); typed
  # denial, never a FunctionClauseError raise.
  def decode(_input, _bounds), do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

  defp decoders(input, bounds, counters) do
    %{
      null: :null,
      # OTP can normalize numbers before calling these hooks. Recover the
      # source lexeme at the sink, where decoder limits are enforced.
      integer: fn _ -> :integer end,
      float: fn _ -> :float end,
      string: &{:string, &1},
      array_start: fn _acc ->
        enter(counters, bounds)
        {0, []}
      end,
      array_push: fn value, {n, items} ->
        guard(n + 1, bounds.items, :items)
        bump_nodes(counters, bounds)
        {n + 1, [sink(value, input, bounds, counters) | items]}
      end,
      array_finish: fn {_n, items}, old ->
        leave(counters)
        {{:array, :lists.reverse(items)}, old}
      end,
      object_start: fn _acc ->
        enter(counters, bounds)
        {0, []}
      end,
      object_push: fn {:string, key}, value, {n, members} ->
        guard(n + 1, bounds.members, :members)
        guard(byte_size(key), bounds.key, :key)
        bump_nodes(counters, bounds)
        {n + 1, [{key, sink(value, input, bounds, counters)} | members]}
      end,
      object_finish: fn {_n, members}, old ->
        leave(counters)
        members = :lists.reverse(members)
        reject_duplicates(members)
        {{:object, members}, old}
      end
    }
  end

  defp sink(tag, input, bounds, counters) when tag in [:integer, :float] do
    lexeme = next_number(input, counters)
    guard(byte_size(lexeme), bounds.number_lexeme, :number_lexeme)
    resolve_number(tag, lexeme)
  end

  defp sink({:string, s} = value, _input, bounds, _counters) do
    guard(byte_size(s), bounds.string, :string)
    value
  end

  defp sink(value, _input, _bounds, _counters), do: tag_scalar(value)

  defp finalize_root(value, input, bounds, counters) do
    # The root value is a node too; count it so `nodes` is an exact bound.
    bump_nodes(counters, bounds)
    {:ok, sink(value, input, bounds, counters)}
  end

  # Numeric sinks run in source order, including inside nested containers.
  # OTP validates the syntax. This cursor skips strings and measures each
  # original token, including a sign on zero or an exponent without a dot.
  defp next_number(input, counters) do
    cursor = :counters.get(counters, 3)
    <<_::binary-size(^cursor), rest::binary>> = input
    {token, start} = number_start(rest, cursor)
    size = number_size(token, 0)
    :counters.put(counters, 3, start + size)
    binary_part(token, 0, size)
  end

  defp number_start(<<byte, _::binary>> = token, offset) when byte in ?0..?9 or byte == ?-,
    do: {token, offset}

  defp number_start(<<?", rest::binary>>, offset), do: skip_string(rest, offset + 1)
  defp number_start(<<_, rest::binary>>, offset), do: number_start(rest, offset + 1)

  defp skip_string(<<?\\, _, rest::binary>>, offset), do: skip_string(rest, offset + 2)
  defp skip_string(<<?", rest::binary>>, offset), do: number_start(rest, offset + 1)
  defp skip_string(<<_, rest::binary>>, offset), do: skip_string(rest, offset + 1)

  defp number_size(<<byte, rest::binary>>, size) when byte in ~c"0123456789.eE+-",
    do: number_size(rest, size + 1)

  defp number_size(_rest, size), do: size

  defp resolve_number(:integer, lexeme) do
    integer = String.to_integer(lexeme)

    if abs(integer) > @ijson_max do
      # Integer window: admit iff the double's own canonical ES6 form IS
      # the lexeme, byte-exact round-trip through the one serializer. The
      # double must be the CORRECTLY-ROUNDED one an ECMAScript peer parses
      # from these digits: `Float.parse` (e.g. "73639773945516200000" ->
      # bits …1479, node-verified), while `integer * 1.0` lands one ULP low
      # for some large magnitudes and would falsely deny lexemes a peer
      # round-trips. Total over decoder-visible pure-digit lexemes.
      {float, ""} = Float.parse(lexeme)

      case Canonicalization.number(float) do
        {:ok, ^lexeme} -> {:float, float}
        _ -> throw({:abp_error, :number_not_double_expressible})
      end
    else
      {:integer, integer}
    end
  end

  defp resolve_number(:float, lexeme) do
    case Float.parse(lexeme) do
      {float, ""} -> {:float, float}
      _ -> throw({:abp_error, :invalid_number})
    end
  end

  defp check_bytes(input, bounds) do
    if byte_size(input) > bounds.bytes,
      do: {:error, %AgentBlueprintProtocol.Error{code: {:ceiling, :bytes}}},
      else: :ok
  end

  defp enter(counters, bounds) do
    guard(:counters.get(counters, 1) + 1, bounds.depth, :depth)
    :counters.add(counters, 1, 1)
  end

  defp leave(counters), do: :counters.sub(counters, 1, 1)

  defp bump_nodes(counters, bounds) do
    guard(:counters.get(counters, 2) + 1, bounds.nodes, :nodes)
    :counters.add(counters, 2, 1)
  end

  defp guard(observed, ceiling, name) when observed > ceiling,
    do: throw({:abp_error, {:ceiling, name}})

  defp guard(_observed, _ceiling, _name), do: :ok

  defp reject_duplicates(members) do
    keys = Enum.map(members, fn {key, _value} -> key end)
    if keys != Enum.uniq(keys), do: throw({:abp_error, :duplicate_member})
  end

  defp tag_scalar(true), do: {:boolean, true}
  defp tag_scalar(false), do: {:boolean, false}
  defp tag_scalar(other), do: other

  defp classify_parse_error(input) do
    if String.valid?(input), do: :invalid_syntax, else: :invalid_encoding
  end

  defp blank?(<<>>), do: true
  defp blank?(<<c, rest::binary>>) when c in [?\s, ?\t, ?\n, ?\r], do: blank?(rest)
  defp blank?(_rest), do: false
end
