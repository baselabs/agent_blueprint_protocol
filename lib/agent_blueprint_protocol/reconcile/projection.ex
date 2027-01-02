# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.Reconcile.Projection do
  @moduledoc false

  alias AgentBlueprintProtocol.{Base64Url, Canonicalization, Digest, Error, Json, Signature}

  @spec digest(Digest.domain(), term()) :: {:ok, Digest.t()} | {:error, Error.t()}
  def digest(domain, value) do
    with {:ok, bytes} <- bytes(value), do: {:ok, Digest.hash(domain, bytes)}
  end

  @spec bytes(term()) :: {:ok, binary()} | {:error, Error.t()}
  def bytes(value), do: value |> tagged() |> Canonicalization.encode()

  @spec tagged(term()) :: Json.value() | :invalid
  def tagged(%Digest{} = digest), do: {:string, Digest.to_tagged(digest)}

  def tagged(%Signature.ScopedKey{} = key) do
    key |> Map.from_struct() |> Map.update!(:key, &Base64Url.encode/1) |> tagged()
  end

  def tagged(%MapSet{} = values), do: tagged(Enum.sort(MapSet.to_list(values)))

  def tagged(%module{} = value) when is_atom(module), do: value |> Map.from_struct() |> tagged()

  def tagged(value) when is_map(value) do
    {:object, Enum.map(value, fn {key, value} -> {name(key), tagged(value)} end)}
  end

  def tagged(value) when is_list(value), do: {:array, Enum.map(value, &tagged/1)}

  def tagged({:object, _} = value), do: value
  def tagged({:array, _} = value), do: value
  def tagged({:string, _} = value), do: value
  def tagged({:integer, _} = value), do: value
  def tagged({:boolean, _} = value), do: value
  def tagged({:float, _} = value), do: value
  def tagged(value) when is_tuple(value), do: value |> Tuple.to_list() |> tagged()

  def tagged(nil), do: :null
  def tagged(value) when is_boolean(value), do: {:boolean, value}
  def tagged(value) when is_integer(value), do: {:integer, value}
  def tagged(value) when is_float(value), do: {:float, value}
  def tagged(value) when is_binary(value), do: {:string, value}
  def tagged(value) when is_atom(value), do: {:string, Atom.to_string(value)}
  def tagged(_), do: :invalid

  @spec plain(Json.value()) :: term()
  def plain({:object, fields}), do: Map.new(fields, fn {key, value} -> {key, plain(value)} end)
  def plain({:array, values}), do: Enum.map(values, &plain/1)
  def plain(:null), do: nil
  def plain({_tag, value}), do: value

  @spec member(Json.value(), binary()) :: Json.value() | nil
  def member({:object, fields}, name) do
    case List.keyfind(fields, name, 0) do
      {^name, value} -> value
      nil -> nil
    end
  end

  def member(_, _), do: nil

  @spec closed?(term(), module()) :: boolean()
  def closed?(value, module) do
    is_struct(value, module) and Enum.sort(Map.keys(value)) == Enum.sort(Map.keys(struct(module)))
  end

  @spec list_within?(term(), integer()) :: boolean()
  def list_within?([], limit), do: limit >= 0
  def list_within?([_ | rest], limit) when limit > 0, do: list_within?(rest, limit - 1)
  def list_within?(_, _), do: false

  @spec sort_key(term()) :: binary()
  def sort_key(value) do
    {:ok, bytes} = bytes(value)
    bytes
  end

  defp name(key) when is_atom(key), do: Atom.to_string(key)
  defp name(key), do: key
end
