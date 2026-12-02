# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.JsonTest do
  use ExUnit.Case, async: true

  alias AgentBlueprintProtocol.{Bounds, Canonicalization, Json}

  test "decodes scalars into the tagged algebra" do
    assert Json.decode("42") == {:ok, {:integer, 42}}
    assert Json.decode("-7") == {:ok, {:integer, -7}}
    assert Json.decode("0") == {:ok, {:integer, 0}}
    assert Json.decode("2.5") == {:ok, {:float, 2.5}}
    assert Json.decode("1e3") == {:ok, {:float, 1.0e3}}
    assert Json.decode("true") == {:ok, {:boolean, true}}
    assert Json.decode("false") == {:ok, {:boolean, false}}
    assert Json.decode("null") == {:ok, :null}
    assert Json.decode(~s("hi")) == {:ok, {:string, "hi"}}
  end

  test "decodes arrays preserving item order, including nesting" do
    assert Json.decode(~s([1, "a", true, null])) ==
             {:ok, {:array, [{:integer, 1}, {:string, "a"}, {:boolean, true}, :null]}}

    assert Json.decode("[[1],[2]]") ==
             {:ok, {:array, [{:array, [integer: 1]}, {:array, [integer: 2]}]}}
  end

  test "objects are order-preserving tagged pair lists with bare-binary keys" do
    assert Json.decode(~s({"b":1,"a":2})) ==
             {:ok, {:object, [{"b", {:integer, 1}}, {"a", {:integer, 2}}]}}

    assert Json.decode(~s({"outer":{"inner":[true]}})) ==
             {:ok, {:object, [{"outer", {:object, [{"inner", {:array, [boolean: true]}}]}}]}}
  end

  test "accepts trailing JSON whitespace, rejects trailing non-whitespace" do
    assert Json.decode("1 \n\t ") == {:ok, {:integer, 1}}
    assert {:error, %AgentBlueprintProtocol.Error{code: :trailing_bytes}} = Json.decode("1 x")
    assert {:error, %AgentBlueprintProtocol.Error{code: :trailing_bytes}} = Json.decode("{} []")
  end

  test "malformed input is a value-free syntax error, never a raise" do
    assert {:error, %AgentBlueprintProtocol.Error{code: :invalid_syntax}} = Json.decode("{")
    assert {:error, %AgentBlueprintProtocol.Error{code: :invalid_syntax}} = Json.decode("")
    assert {:error, %AgentBlueprintProtocol.Error{code: :invalid_syntax}} = Json.decode("nul")
    assert {:error, %AgentBlueprintProtocol.Error{code: :invalid_syntax}} = Json.decode("[1,]")
  end

  test "invalid Unicode escapes deny without exposing input through every decode surface" do
    decoders = [
      &Json.decode/1,
      &Json.decode(&1, Bounds.maximum()),
      &AgentBlueprintProtocol.decode_blueprint/1,
      &AgentBlueprintProtocol.decode_blueprint(&1, %{}),
      &AgentBlueprintProtocol.decode_deployment/1,
      &AgentBlueprintProtocol.decode_deployment(&1, %{}),
      &AgentBlueprintProtocol.decode_federation_envelope/1,
      &AgentBlueprintProtocol.decode_federation_envelope(&1, %{}),
      &Canonicalization.verify/1,
      &Canonicalization.verify(&1, %{})
    ]

    for input <- [
          ~S("\udc00"),
          ~S({"a":"\udfff"}),
          ~S({"\udc00":1}),
          ~S("\ud800A"),
          ~S("\ud800\u0041"),
          ~S("\ud800\ud800"),
          ~S("\uZZZZ"),
          ~S("\x"),
          ~S("\ud800)
        ],
        decode <- decoders do
      assert decode.(input) in [
               {:error, %AgentBlueprintProtocol.Error{code: :invalid_syntax}},
               {:error, %AgentBlueprintProtocol.Error{code: :invalid_syntax, subject: []}}
             ]

      assert decode.(input <> <<255>>) in [
               {:error, %AgentBlueprintProtocol.Error{code: :invalid_encoding}},
               {:error, %AgentBlueprintProtocol.Error{code: :invalid_encoding, subject: []}}
             ]
    end

    assert Json.decode(~S("\ud800\udc00")) == {:ok, {:string, <<0x10000::utf8>>}}
  end

  test "an overflowing float lexeme is a value-free invalid_number" do
    assert {:error, %AgentBlueprintProtocol.Error{code: :invalid_number}} = Json.decode("1e400")
  end

  test "the number lexeme ceiling measures source numbers outside strings" do
    text = ~S({"123":[2,"\"99.0e+99",{"x":-1E+22},-0]})

    assert {:ok,
            {:object,
             [
               {"123",
                {:array,
                 [
                   {:integer, 2},
                   {:string, "\"99.0e+99"},
                   {:object, [{"x", {:float, -1.0e22}}]},
                   {:integer, 0}
                 ]}}
             ]}} = Json.decode(text, %{number_lexeme: 6})

    for {input, limit} <- [{text, 5}, {"-1.0e+22", 6}, {"-0", 1}] do
      assert {:error, %AgentBlueprintProtocol.Error{code: {:ceiling, :number_lexeme}}} =
               Json.decode(input, %{number_lexeme: limit})
    end
  end

  test "propagates a bounds coercion error unchanged" do
    assert Json.decode("1", %{depth: 9999}) ==
             {:error, %AgentBlueprintProtocol.Error{code: {:ceiling, :depth}}}

    assert {:error, %AgentBlueprintProtocol.Error{code: :unknown_bound}} =
             Json.decode("1", %{bogus: 1})
  end

  test "accepts an explicit Bounds struct" do
    {:ok, bounds} = AgentBlueprintProtocol.Bounds.new(%{depth: 4})
    assert Json.decode("[1]", bounds) == {:ok, {:array, [integer: 1]}}
  end

  describe "non-binary input (the floor's json.decode × invalid_type cell)" do
    test "a non-binary input denies with a typed error, never raises" do
      assert {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}} = Json.decode(123)
      assert {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}} = Json.decode(nil)

      assert {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}} =
               Json.decode(:atom, %{})
    end
  end
end
