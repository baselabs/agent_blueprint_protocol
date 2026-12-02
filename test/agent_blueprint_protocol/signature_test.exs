# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.SignatureTest do
  @moduledoc """
  Unit contract for the detached JWS envelope: RFC 7797 `b64=false` signing
  input over JCS bytes, the exact-shape protected header, the closed-world
  signed attributes and detached payload content, and the
  verify-only fact vocabulary.
  """

  use ExUnit.Case, async: true

  alias AgentBlueprintProtocol.{Base64Url, Canonicalization, Digest, Signature}
  alias AgentBlueprintProtocol.Ed25519StrictFixture, as: StrictFixture

  # RFC 8032 §7.1 TEST 1 (read first-hand 2026-08-21).
  @seed Base.decode16!("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",
          case: :lower
        )

  defp keys, do: [%Signature.PublicKey{key_id: "test-key", algorithm: :ed25519, key: pub()}]

  defp pub, do: elem(:crypto.generate_key(:eddsa, :ed25519, @seed), 0)
  defp priv, do: elem(:crypto.generate_key(:eddsa, :ed25519, @seed), 1)

  defp header(kid \\ "test-key") do
    {:object,
     [
       {"alg", {:string, "EdDSA"}},
       {"b64", {:boolean, false}},
       {"crit", {:array, [{:string, "b64"}]}},
       {"kid", {:string, kid}}
     ]}
  end

  defp attrs(opts \\ []) do
    {:object,
     [
       {"algorithm", {:string, "Ed25519"}},
       {"content_digest", {:string, Keyword.get(opts, :digest, honest_digest())}},
       {"created_at", {:string, "2026-08-20T00:00:00Z"}},
       {"key_id", {:string, Keyword.get(opts, :key_id, "test-key")}},
       {"purpose", {:string, Keyword.get(opts, :purpose, "blueprint")}}
     ]}
  end

  defp honest_digest,
    do: Digest.to_tagged(Digest.hash(:blueprint_content, ~s({"a":1})))

  # Independent construction of the RFC 7797 signing input (the KAT oracle:
  # built here from Canonicalization + Base64Url, not by the module).
  defp input_for(hdr, ats) do
    {:ok, h} = Canonicalization.encode(hdr)
    {:ok, a} = Canonicalization.encode(ats)
    Base64Url.encode(h) <> "." <> a
  end

  defp signed_entry(hdr \\ header(), ats \\ attrs(), signer \\ priv()) do
    sig = :crypto.sign(:eddsa, :none, input_for(hdr, ats), [signer, :ed25519])
    entry_with_signature(sig, hdr, ats)
  end

  defp entry_with_signature(sig, hdr \\ header(), ats \\ attrs()) do
    {:object,
     [
       {"protected", hdr},
       {"signed_attributes", ats},
       {"signature", {:string, Base64Url.encode(sig)}}
     ]}
  end

  describe "signing_input/1 (RFC 7797 b64=false over JCS bytes)" do
    test "matches the independently constructed input" do
      assert Signature.signing_input(signed_entry()) == {:ok, input_for(header(), attrs())}
    end

    test "the header segment is the JCS serialization of the four-member header" do
      {:ok, input} = Signature.signing_input(signed_entry())
      [segment, _payload] = String.split(input, ".", parts: 2)
      assert {:ok, hdr_json} = Canonicalization.encode(header())
      assert segment == Base64Url.encode(hdr_json)
    end
  end

  describe "header shape (exact, closed world)" do
    test "exactly the two declared algorithm spellings verify" do
      for alg <- ["EdDSA", "Ed25519"] do
        hdr = put_member(header(), "alg", {:string, alg})
        assert {:ok, %Signature.Attributes{}} = Signature.verify(signed_entry(hdr), keys())
      end

      for alg <- [
            "",
            "none",
            "Ed448",
            "eddsa",
            "ed25519",
            "ED25519",
            "EdDSA ",
            " Ed25519",
            "HS256",
            "ES256",
            "RS256",
            "__proto__",
            "constructor",
            "unknown"
          ] do
        hdr = put_member(header(), "alg", {:string, alg})

        assert {:error, %AgentBlueprintProtocol.Error{code: :signature_algorithm_unsupported}} =
                 Signature.verify(signed_entry(hdr), keys())
      end
    end

    test "alg other than EdDSA denies :signature_algorithm_unsupported" do
      bad = put_member(header(), "alg", {:string, "HS256"})

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_algorithm_unsupported}} =
               Signature.verify(signed_entry(bad), keys())
    end

    test "alg missing or non-string denies :signature_malformed" do
      no_alg = drop_member(header(), "alg")

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_malformed}} =
               Signature.signing_input(signed_entry(no_alg, attrs()))

      int_alg = put_member(header(), "alg", {:integer, 7})

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_malformed}} =
               Signature.signing_input(signed_entry(int_alg, attrs()))
    end

    test "b64 not exactly false denies :signature_malformed" do
      bad = put_member(header(), "b64", {:boolean, true})

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_malformed}} =
               Signature.signing_input(signed_entry(bad, attrs()))
    end

    test "crit not exactly [\"b64\"] denies :signature_malformed" do
      extra = put_member(header(), "crit", {:array, [{:string, "b64"}, {:string, "foo"}]})

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_malformed}} =
               Signature.signing_input(signed_entry(extra, attrs()))

      wrong_name = put_member(header(), "crit", {:array, [{:string, "exp"}]})

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_malformed}} =
               Signature.signing_input(signed_entry(wrong_name, attrs()))

      none = drop_member(header(), "crit")

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_malformed}} =
               Signature.signing_input(signed_entry(none, attrs()))
    end

    test "unknown header members deny :signature_malformed" do
      typ = add_member(header(), "typ", {:string, "JOSE"})

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_malformed}} =
               Signature.signing_input(signed_entry(typ, attrs()))
    end
  end

  describe "signed_attributes shape (exact, closed world)" do
    test "algorithm other than Ed25519 denies :signature_algorithm_unsupported" do
      bad = put_member(attrs(), "algorithm", {:string, "ES256"})

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_algorithm_unsupported}} =
               Signature.signing_input(signed_entry(header(), bad))
    end

    test "an unparsable content_digest denies :signature_malformed" do
      bad = put_member(attrs(), "content_digest", {:string, "sha256:not-a-digest"})

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_malformed}} =
               Signature.signing_input(signed_entry(header(), bad))
    end

    test "created_at must be Z-form, whole seconds, calendar-valid" do
      for bad <- ["2026-08-20T00:00:00.5Z", "2026-08-20T00:00:00+00:00", "2026-13-01T00:00:00Z"] do
        ats = put_member(attrs(), "created_at", {:string, bad})

        assert {:error, %AgentBlueprintProtocol.Error{code: :signature_malformed}} =
                 Signature.signing_input(signed_entry(header(), ats))
      end
    end

    test "key_id is nonempty" do
      for bad <- [""] do
        ats = put_member(attrs(), "key_id", {:string, bad})
        hdr = header(bad)

        assert {:error, %AgentBlueprintProtocol.Error{code: :signature_malformed}} =
                 Signature.signing_input(signed_entry(hdr, ats))
      end
    end

    test "detached signatures accept periods in key identifiers" do
      for kid <- ["example.prod.2026", ".", "example..key."] do
        hdr = header(kid)
        ats = attrs(key_id: kid)
        entry = signed_entry(hdr, ats)
        keys = [%Signature.PublicKey{key_id: kid, algorithm: :ed25519, key: pub()}]
        assert {:ok, verified} = Signature.verify(entry, keys)
        assert verified.key_id == kid
        assert Signature.signing_input(entry) == {:ok, input_for(hdr, ats)}
      end
    end

    test "a key_id that is not valid UTF-8 denies through the encode guard" do
      # Nothing can sign unencodable bytes, so the entry carries a
      # syntactically valid placeholder signature; the denial fires at
      # canonical serialization, before any crypto.
      entry =
        {:object,
         [
           {"protected", header(<<0xFF>>)},
           {"signed_attributes", put_member(attrs(), "key_id", {:string, <<0xFF>>})},
           {"signature", {:string, String.duplicate("A", 86)}}
         ]}

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_malformed}} =
               Signature.signing_input(entry)
    end

    test "purpose outside the closed set denies :signature_malformed" do
      bad = put_member(attrs(), "purpose", {:string, "attestation"})

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_malformed}} =
               Signature.signing_input(signed_entry(header(), bad))
    end

    test "unknown or missing members deny :signature_malformed" do
      extra = add_member(attrs(), "nonce", {:string, "x"})

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_malformed}} =
               Signature.signing_input(signed_entry(header(), extra))

      missing = drop_member(attrs(), "purpose")

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_malformed}} =
               Signature.signing_input(signed_entry(header(), missing))
    end

    test "non-object and non-string members deny :signature_malformed" do
      placeholder = {:string, String.duplicate("A", 86)}

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_malformed}} =
               Signature.signing_input({:string, "not-an-entry"})

      bad_protected =
        {:object,
         [
           {"protected", {:string, "not-an-object"}},
           {"signed_attributes", attrs()},
           {"signature", placeholder}
         ]}

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_malformed}} =
               Signature.signing_input(bad_protected)

      bad_attrs =
        {:object,
         [
           {"protected", header()},
           {"signed_attributes", {:array, []}},
           {"signature", placeholder}
         ]}

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_malformed}} =
               Signature.signing_input(bad_attrs)

      bad_signature =
        {:object,
         [
           {"protected", header()},
           {"signed_attributes", attrs()},
           {"signature", {:integer, 86}}
         ]}

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_malformed}} =
               Signature.signing_input(bad_signature)
    end

    test "non-string scalar members deny :signature_malformed" do
      for member <- ["algorithm", "content_digest", "created_at", "purpose"] do
        bad = put_member(attrs(), member, {:integer, 1})

        assert {:error, %AgentBlueprintProtocol.Error{code: :signature_malformed}} =
                 Signature.signing_input(signed_entry(header(), bad))
      end
    end
  end

  describe "kid / key_id anti-substitution" do
    test "a header kid that differs from the signed key_id denies :signature_malformed" do
      hdr = header("other-key")

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_malformed}} =
               Signature.signing_input(signed_entry(hdr, attrs()))
    end
  end

  describe "signature body" do
    test "non-alphabet, padded, and wrong-length bodies deny :signature_malformed" do
      for body <- ["!!not-b64!!", String.duplicate("A", 85), String.duplicate("A", 87), "A="] do
        entry =
          {:object,
           [
             {"protected", header()},
             {"signed_attributes", attrs()},
             {"signature", {:string, body}}
           ]}

        assert {:error, %AgentBlueprintProtocol.Error{code: :signature_malformed}} =
                 Signature.signing_input(entry)
      end
    end
  end

  describe "verify/2 facts" do
    test "a small-order public key never verifies anything (universal forgery tripwire)" do
      # Confirmed live: :crypto.verify accepts the all-zero (order-4)
      # public key with an all-zero signature for about one message in
      # four (under the identity key, R = identity with S = 0 verifies for
      # every message). The zero key must be unusable Ed25519, and the
      # forged envelope (all-zero signature over OUR signing input) must
      # never be :verified.
      zero_key = [%Signature.PublicKey{key_id: "test-key", algorithm: :ed25519, key: <<0::256>>}]

      forged =
        {:object,
         [
           {"protected", header()},
           {"signed_attributes", attrs()},
           {"signature", {:string, Base64Url.encode(<<0::512>>)}}
         ]}

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_algorithm_unsupported}} =
               Signature.verify(forged, zero_key)
    end

    test "degenerate and off-curve key encodings are unusable Ed25519" do
      # x = 0 with the sign bit set (non-canonical encoding, RFC 8032 5.1.2):
      y_one_sign =
        Base.decode16!("0100000000000000000000000000000000000000000000000000000000000080",
          case: :lower
        )

      # The identity point (x = 0, y = 1, sign clear) and the order-2 point
      # (x = 0, y = p-1, sign clear): canonical RFC 8032 encodings of
      # small-order points — root == 0 in strict_point?. Found by the
      # the second-language mirror's torsion battery: the `not sign_x`
      # branch admitted BOTH (the sign-set half was the non-canonical
      # reject, the sign-clear half is the order-1/order-2 forgery class).
      y_one_clear =
        Base.decode16!("0100000000000000000000000000000000000000000000000000000000000000",
          case: :lower
        )

      y_p_minus_one =
        Base.decode16!("ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
          case: :lower
        )

      # y >= p (all-ones low 255 bits):
      y_ge_p =
        Base.decode16!("ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff",
          case: :lower
        )

      # Valid canonical y whose recovered x^2 is a non-square (TEST 1 key,
      # byte 1 XORed 0x55 — derived deterministically):
      off_curve =
        Base.decode16!("d7f0980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a",
          case: :lower
        )

      for bad_key <- [y_one_sign, y_one_clear, y_p_minus_one, y_ge_p, off_curve] do
        keys = [%Signature.PublicKey{key_id: "test-key", algorithm: :ed25519, key: bad_key}]

        assert {:error, %AgentBlueprintProtocol.Error{code: :signature_algorithm_unsupported}} =
                 Signature.verify(signed_entry(), keys)
      end
    end

    test "a matched key of the wrong length is not usable Ed25519" do
      # The conformance runners reject a non-32-byte key in their own input
      # parsing (invalid_type), so the library's own denial is pinned here.
      for size <- [0, 31, 33, 64] do
        keys = [
          %Signature.PublicKey{
            key_id: "test-key",
            algorithm: :ed25519,
            key: :binary.copy(<<9>>, size)
          }
        ]

        assert {:error, %AgentBlueprintProtocol.Error{code: :signature_algorithm_unsupported}} =
                 Signature.verify(signed_entry(), keys),
               "a #{size}-byte key"
      end
    end

    test "an honest envelope verified under the supplied key" do
      assert {:ok, %Signature.Attributes{}} = Signature.verify(signed_entry(), keys())
    end

    test "an unknown key_id reports the key fact, never verified" do
      stranger = [%Signature.PublicKey{key_id: "other", algorithm: :ed25519, key: pub()}]

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_key_unsupported}} =
               Signature.verify(signed_entry(), stranger)
    end

    test "a matched key that is not usable Ed25519 denies :signature_algorithm_unsupported" do
      wrong_alg = [%Signature.PublicKey{key_id: "test-key", algorithm: :ed448, key: pub()}]

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_algorithm_unsupported}} =
               Signature.verify(signed_entry(), wrong_alg)
    end

    test "duplicate key_id: any candidate verifying is the fact" do
      {other_pub, other_priv} = :crypto.generate_key(:eddsa, :ed25519, :binary.copy(<<7>>, 32))

      rotated =
        keys() ++ [%Signature.PublicKey{key_id: "test-key", algorithm: :ed25519, key: other_pub}]

      assert {:ok, %Signature.Attributes{}} =
               Signature.verify(signed_entry(header(), attrs(), other_priv), rotated)

      {third_pub, _third_priv} = :crypto.generate_key(:eddsa, :ed25519, :binary.copy(<<9>>, 32))
      none = [%Signature.PublicKey{key_id: "test-key", algorithm: :ed25519, key: third_pub}]

      # Signed by the TEST 1 key; only the unrelated third key is supplied.
      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_not_verified}} =
               Signature.verify(signed_entry(), none)
    end

    test "purpose swapped after signing fails verification" do
      swapped =
        signed_entry(header(), attrs(purpose: "deployment"))
        |> put_nested("signed_attributes", "purpose", {:string, "blueprint"})

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_not_verified}} =
               Signature.verify(swapped, keys())
    end

    test "content_digest re-bound to another body after signing fails verification" do
      rebound =
        signed_entry(
          header(),
          attrs(digest: Digest.to_tagged(Digest.hash(:blueprint_content, "{}")))
        )
        |> put_nested("signed_attributes", "content_digest", {:string, honest_digest()})

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_not_verified}} =
               Signature.verify(rebound, keys())
    end
  end

  describe "verify/2 strict Ed25519 signature rule (R canonical, not small-order; S < L)" do
    # The rule is enforced before :crypto.verify is called, so the verdict
    # never depends on the backend's own leniency. Each rejection case
    # asserts the verdict AND that the backend was never consulted; the
    # honest case proves the call counter sees a real backend call.

    test "an honest signature verifies with exactly one backend call" do
      assert {{:ok, %Signature.Attributes{}}, 1} =
               StrictFixture.backend_verify_calls(fn ->
                 Signature.verify(signed_entry(), keys())
               end)
    end

    test "R = identity with S = k*a under the holder's own key is never verified" do
      input = input_for(header(), attrs())
      forged = StrictFixture.key_holder_signature(@seed, StrictFixture.identity(), input)

      # Non-vacuity: the cofactorless equation holds, so the backend alone
      # accepts this signature (a backend that tightens later reds here,
      # which is a fact worth knowing, never a reason to drop the rule).
      assert :crypto.verify(:eddsa, :none, input, forged, [pub(), :ed25519])

      assert StrictFixture.backend_verify_calls(fn ->
               Signature.verify(entry_with_signature(forged), keys())
             end) == {{:error, %AgentBlueprintProtocol.Error{code: :signature_not_verified}}, 0}
    end

    test "each of the eight small-order encodings as R is never verified" do
      encodings = StrictFixture.small_order_encodings()
      input = input_for(header(), attrs())

      assert length(Enum.uniq(encodings)) == 8

      for r <- encodings do
        assert StrictFixture.small_order?(r), "fixture encoding is not small-order: #{inspect(r)}"
        forged = StrictFixture.key_holder_signature(@seed, r, input)

        outcome =
          StrictFixture.backend_verify_calls(fn ->
            Signature.verify(entry_with_signature(forged), keys())
          end)

        assert outcome ==
                 {{:error, %AgentBlueprintProtocol.Error{code: :signature_not_verified}}, 0},
               "small-order R must deny before any backend call; got " <>
                 "{verdict, backend_calls} = #{inspect(outcome)} for #{Base.encode16(r)}"
      end
    end

    test "non-canonical R encodings (y >= p; x = 0 with the sign bit set) are never verified" do
      input = input_for(header(), attrs())

      for r <- StrictFixture.non_canonical_encodings() do
        forged = StrictFixture.key_holder_signature(@seed, r, input)

        outcome =
          StrictFixture.backend_verify_calls(fn ->
            Signature.verify(entry_with_signature(forged), keys())
          end)

        assert outcome ==
                 {{:error, %AgentBlueprintProtocol.Error{code: :signature_not_verified}}, 0},
               "non-canonical R must deny before any backend call; got " <>
                 "{verdict, backend_calls} = #{inspect(outcome)} for #{Base.encode16(r)}"
      end
    end

    test "S = L, S = L + 1, and the honest S + L are never verified" do
      input = input_for(header(), attrs())
      honest = :crypto.sign(:eddsa, :none, input, [priv(), :ed25519])
      <<r::binary-size(32), s::little-unsigned-256>> = honest
      l = StrictFixture.l()

      for bad_s <- [l, l + 1, s + l] do
        forged = r <> <<bad_s::little-unsigned-256>>

        outcome =
          StrictFixture.backend_verify_calls(fn ->
            Signature.verify(entry_with_signature(forged), keys())
          end)

        assert outcome ==
                 {{:error, %AgentBlueprintProtocol.Error{code: :signature_not_verified}}, 0},
               "S >= L must deny before any backend call; got " <>
                 "{verdict, backend_calls} = #{inspect(outcome)} for S - L = #{bad_s - l}"
      end
    end

    test "the strict predicate is exposed to the conformance runner" do
      input = input_for(header(), attrs())
      honest = :crypto.sign(:eddsa, :none, input, [priv(), :ed25519])
      <<r::binary-size(32), _s::binary>> = honest

      assert Signature.strict_signature?(honest)
      refute Signature.strict_signature?(r <> <<StrictFixture.l()::little-unsigned-256>>)
      refute Signature.strict_signature?(binary_part(honest, 0, 63))
    end

    test "the scalar bound is exactly L: S = L - 1 under the honest R reaches the backend" do
      # The package's L literal is pinned against the fixture's L, which is
      # itself proven to be the base point's order (next test): a typo
      # either way moves this case or the S = L case.
      input = input_for(header(), attrs())
      <<r::binary-size(32), _s::binary>> = :crypto.sign(:eddsa, :none, input, [priv(), :ed25519])
      below = r <> <<StrictFixture.l() - 1::little-unsigned-256>>

      assert StrictFixture.backend_verify_calls(fn ->
               Signature.verify(entry_with_signature(below), keys())
             end) == {{:error, %AgentBlueprintProtocol.Error{code: :signature_not_verified}}, 1}
    end

    test "the fixture's L is the base point's order, derived on the curve" do
      b = StrictFixture.base_point()
      l = StrictFixture.l()

      assert StrictFixture.scalar_mult(l, b) == StrictFixture.neutral()
      refute StrictFixture.scalar_mult(l - 1, b) == StrictFixture.neutral()
      assert Bitwise.bsl(1, 252) < l and l < Bitwise.bsl(1, 253)

      # B is the RFC 8032 base point: its encoding is 0x58 then 0x66 x 31.
      {_x, y} = b
      assert <<y::little-unsigned-256>> == <<0x58>> <> :binary.copy(<<0x66>>, 31)
    end

    test "the key facts keep precedence over the signature rule" do
      forged =
        StrictFixture.key_holder_signature(
          @seed,
          StrictFixture.identity(),
          input_for(header(), attrs())
        )

      stranger = [%Signature.PublicKey{key_id: "other", algorithm: :ed25519, key: pub()}]
      wrong_alg = [%Signature.PublicKey{key_id: "test-key", algorithm: :ed448, key: pub()}]

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_key_unsupported}} =
               Signature.verify(entry_with_signature(forged), stranger)

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_algorithm_unsupported}} =
               Signature.verify(entry_with_signature(forged), wrong_alg)
    end
  end

  describe "attributes/1" do
    test "parses the signed attributes into the typed struct" do
      assert {:ok, %Signature.Attributes{} = parsed} = Signature.attributes(signed_entry())
      assert parsed.algorithm == "Ed25519"
      assert parsed.purpose == :blueprint
      assert parsed.key_id == "test-key"
      assert parsed.created_at == "2026-08-20T00:00:00Z"

      assert Digest.from_tagged(Digest.to_tagged(parsed.content_digest)) ==
               {:ok, parsed.content_digest}
    end
  end

  describe "to_compact/1 (RFC 7515 detached compact)" do
    test "renders three segments with an empty payload segment" do
      {:ok, compact} = Signature.to_compact(signed_entry())
      assert [segment, "", sig] = String.split(compact, ".")
      {:ok, hdr_json} = Canonicalization.encode(header())
      assert segment == Base64Url.encode(hdr_json)
      assert byte_size(sig) == 86
    end

    test "a standard reconstruction of the detached form verifies" do
      # The RFC 7515 App F recipient move: re-insert the payload and verify
      # with a stock crypto call over the compact's own bytes.
      {:ok, compact} = Signature.to_compact(signed_entry())
      [segment, "", sig_b64] = String.split(compact, ".")
      {:ok, attrs_json} = Canonicalization.encode(attrs())

      {:ok, sig_bytes} = Base64Url.decode(sig_b64)

      assert :crypto.verify(
               :eddsa,
               :none,
               segment <> "." <> attrs_json,
               sig_bytes,
               [pub(), :ed25519]
             )
    end
  end

  describe "verify_attestation/2 (empty kind registry, fail-closed)" do
    test "any kind denies :attestation_malformed until kinds are registered" do
      ats =
        {:object,
         [
           {"algorithm", {:string, "Ed25519"}},
           {"statement_digest", {:string, honest_digest()}},
           {"created_at", {:string, "2026-08-20T00:00:00Z"}},
           {"key_id", {:string, "test-key"}},
           {"kind", {:string, "tool_binding"}}
         ]}

      entry = signed_entry(header(), ats)

      assert {:error, %AgentBlueprintProtocol.Error{code: :attestation_malformed}} =
               Signature.verify_attestation(entry, keys())
    end

    test "attestation shape errors use the attestation vocabulary" do
      bad = add_member(header(), "typ", {:string, "JOSE"})
      entry = signed_entry(bad, attrs())

      assert {:error, %AgentBlueprintProtocol.Error{code: :attestation_malformed}} =
               Signature.verify_attestation(entry, keys())
    end

    test "attestation algorithm denials share the signature vocabulary (pinned)" do
      bad_alg = put_member(header(), "alg", {:string, "HS256"})
      entry = signed_entry(bad_alg, attrs())

      assert {:error, %AgentBlueprintProtocol.Error{code: :signature_algorithm_unsupported}} =
               Signature.verify_attestation(entry, keys())
    end
  end

  # ---- tagged-algebra helpers ---------------------------------------------------

  defp put_member({:object, members}, name, value),
    do: {:object, Enum.map(members, fn {k, v} -> if k == name, do: {k, value}, else: {k, v} end)}

  defp add_member({:object, members}, name, value), do: {:object, members ++ [{name, value}]}

  defp drop_member({:object, members}, name), do: {:object, List.keydelete(members, name, 0)}

  defp put_nested(entry, object_name, member, value) do
    put_member(entry, object_name, put_member(member_of(entry, object_name), member, value))
  end

  defp member_of({:object, members}, name), do: List.keyfind(members, name, 0) |> elem(1)
end
