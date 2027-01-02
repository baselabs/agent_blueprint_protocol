# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.Signature do
  @moduledoc """
  Parses signature entries and verifies them against host-supplied public keys.

  Use `verify/3` to bind signatures to a checked artifact. The host supplies the
  expected purpose, independent signer scope and scoped keys. Strict import uses
  the host clock and lifecycle records to check signature freshness and validity.
  Authorization stays separate.

  ## Complete setup

  Run stages 1 to 3 of the [compose and sign guide](../../documentation/how-to/compose-and-sign.md#3-sign-both-artifacts-and-reconcile-them)
  to obtain the valid `entry`, `public_key_record`, and `blueprint_digest` used
  below. It constructs and signs both artifacts in memory without a checkout.
  The examples below continue that setup; keys are not printed.

  ```elixir
  {:ok, attributes} = AgentBlueprintProtocol.Signature.verify(entry, [public_key_record])
  true = attributes.purpose == :blueprint
  true = AgentBlueprintProtocol.Digest.to_tagged(attributes.content_digest) == blueprint_digest
  ```
  """
  @moduledoc since: "1.0.0"

  alias AgentBlueprintProtocol.{
    ArtifactSnapshot,
    Base64Url,
    Blueprint,
    Canonicalization,
    Deployment,
    Digest,
    Error,
    Json
  }

  defmodule PublicKey do
    @moduledoc """
    This struct contains a public key supplied to signature verification.

    Use it when providing a key to the Signature module.

    This module does not authorize operations.

    ## Example

    Use the `public_key_record` from the [complete setup](`m:AgentBlueprintProtocol.Signature#module-complete-setup`).
    A zero-filled key is only a negative test input and cannot verify a signature.
    """
    @moduledoc since: "1.0.0"

    @enforce_keys [:key_id, :algorithm, :key]
    defstruct [:key_id, :algorithm, :key]

    @typedoc """
    The public data type for AgentBlueprintProtocol.Signature.PublicKey.
    """
    @type t :: %__MODULE__{key_id: binary(), algorithm: :ed25519, key: <<_::256>>}
  end

  defmodule Attributes do
    @moduledoc """
    This struct contains validated attributes returned by the Signature module.

    Use it when reading parsed signature attributes.

    This module does not authorize operations.

    ## Example

    ```elixir
    match?({:error, %AgentBlueprintProtocol.Error{}}, AgentBlueprintProtocol.Signature.attributes(nil))
    ```
    """
    @moduledoc since: "1.0.0"

    @enforce_keys [:algorithm, :content_digest, :created_at, :key_id, :purpose]
    defstruct [:algorithm, :content_digest, :created_at, :key_id, :purpose]

    @typedoc """
    A signature purpose value. Match known names and keep a catch-all branch.
    """
    @type purpose :: atom()

    @typedoc """
    The public data type for AgentBlueprintProtocol.Signature.Attributes.

    **Deprecated shape.** Before the next major version, use separate parsed attributes and
    artifact-bound verification facts.
    """
    @type t :: %__MODULE__{
            algorithm: binary(),
            content_digest: Digest.t(),
            created_at: binary(),
            key_id: binary(),
            purpose: purpose()
          }
  end

  defmodule Target do
    @moduledoc "The artifact purpose and independent host signer scope. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @enforce_keys [:purpose, :signer_scope]
    defstruct @enforce_keys

    @type t :: %__MODULE__{purpose: :blueprint | :deployment, signer_scope: binary()}
  end

  defmodule ScopedKey do
    @moduledoc "An Ed25519 verification key pinned to one artifact purpose and signer scope. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @enforce_keys [:purpose, :signer_scope, :key_id, :algorithm, :key]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            purpose: :blueprint | :deployment,
            signer_scope: binary(),
            key_id: binary(),
            algorithm: :ed25519,
            key: <<_::256>>
          }
  end

  defmodule Verified do
    @moduledoc "Parsed attributes and the exact artifact and key verified for a signer scope. Authorization stays separate."
    @moduledoc since: "1.7.0"

    @enforce_keys [:attributes, :snapshot_digest, :signer_scope, :key_fingerprint]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            attributes: Attributes.t(),
            snapshot_digest: Digest.t(),
            signer_scope: binary(),
            key_fingerprint: Digest.t()
          }
  end

  @purposes %{
    "blueprint" => :blueprint,
    "deployment" => :deployment,
    "federation-envelope" => :federation_envelope
  }

  # The attestation kind registry: EMPTY by design; no kinds are
  # spec-named. Unknown kinds deny :attestation_malformed (fail-closed);
  # kinds become data when real consumers exist.
  @kinds %{}

  # RFC 3339 Z-form, whole seconds, no offset: the timestamp format profile.
  @created_at ~r/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\z/

  @entry_members ["protected", "signature", "signed_attributes"]
  @header_members ["alg", "b64", "crit", "kid"]
  @signature_attr_members ["algorithm", "content_digest", "created_at", "key_id", "purpose"]
  @attestation_attr_members ["algorithm", "created_at", "key_id", "kind", "statement_digest"]

  @spec signing_input(Json.value()) ::
          {:ok, binary()} | {:error, AgentBlueprintProtocol.Error.t()}
  @doc """
  Returns the exact protected-header and detached payload bytes to sign.

  Continue the [complete setup](#module-complete-setup) from the module documentation.

  ```elixir
  {:ok, signing_input} = AgentBlueprintProtocol.Signature.signing_input(entry)
  true = is_binary(signing_input)
  ```
  """
  @doc since: "1.0.0"
  def signing_input(entry) do
    with {:ok, parts} <- parts(entry, :signature) do
      {:ok, parts.header_b64 <> "." <> parts.payload}
    end
  end

  @spec attributes(Json.value()) ::
          {:ok, Attributes.t()} | {:error, AgentBlueprintProtocol.Error.t()}
  @doc """
  Parses attributes; it does not verify their signature.

  Continue the [complete setup](#module-complete-setup) from the module documentation.

  ```elixir
  {:ok, %AgentBlueprintProtocol.Signature.Attributes{purpose: :blueprint} = attributes} =
    AgentBlueprintProtocol.Signature.attributes(entry)
  true = AgentBlueprintProtocol.Digest.to_tagged(attributes.content_digest) == blueprint_digest
  ```
  """
  @doc since: "1.0.0"
  @doc deprecated: "Use verify/3 for artifact-bound verification before the next major version."
  def attributes(entry) do
    with {:ok, parts} <- parts(entry, :signature) do
      {:ok, parts.attributes}
    end
  end

  @doc "Identifies the exact Ed25519 public-key encoding."
  @doc since: "1.7.0"
  @spec fingerprint(PublicKey.t() | ScopedKey.t()) :: {:ok, Digest.t()} | {:error, Error.t()}
  def fingerprint(%module{algorithm: :ed25519, key: <<_::256>> = raw})
      when module in [PublicKey, ScopedKey] do
    {:ok, Digest.hash(:signer_fingerprint, ["Ed25519", <<0>>, raw])}
  end

  def fingerprint(_), do: {:error, %Error{code: :invalid_type}}

  @doc "Verifies every carried signature against a checked artifact and the specified signer scope."
  @doc since: "1.7.0"
  @spec verify(Blueprint.Checked.t() | Deployment.Checked.t(), Target.t(), [ScopedKey.t()]) ::
          {:ok, [Verified.t(), ...]} | {:error, Error.t()}
  def verify(%Blueprint.Checked{} = artifact, target, keys) do
    with {:ok, snapshot} <- Blueprint.snapshot(artifact),
         do: verify_snapshot(snapshot, target, keys)
  end

  def verify(%Deployment.Checked{} = artifact, target, keys) do
    with {:ok, snapshot} <- Deployment.snapshot(artifact),
         do: verify_snapshot(snapshot, target, keys)
  end

  def verify(_, _, _), do: {:error, %Error{code: :invalid_type}}

  @doc false
  @spec verify_snapshot(ArtifactSnapshot.t(), Target.t(), [ScopedKey.t()]) ::
          {:ok, [Verified.t()]} | {:error, Error.t()}
  def verify_snapshot(
        %ArtifactSnapshot{kind: purpose, value: {:object, fields}} = snapshot,
        %Target{purpose: purpose, signer_scope: scope} = target,
        keys
      )
      when map_size(target) == 3 and is_binary(scope) and byte_size(scope) in 1..512 and
             is_list(keys) and length(keys) <= 64 do
    with :ok <- scoped_keys(keys),
         :ok <- producer_scope(purpose, fields, scope),
         {"signatures", {:array, [_ | _] = entries}} <- List.keyfind(fields, "signatures", 0) do
      pinned = Enum.filter(keys, &(&1.purpose == purpose and &1.signer_scope == scope))
      verify_entries(entries, snapshot, scope, pinned)
    else
      {:error, _} = failure -> failure
      _ -> {:error, %Error{code: :signature_not_verified, subject: ["signatures"]}}
    end
  end

  def verify_snapshot(%ArtifactSnapshot{}, %Target{}, _),
    do: {:error, %Error{code: :invalid_type, subject: ["signer_scope"]}}

  def verify_snapshot(_, _, _), do: {:error, %Error{code: :invalid_type}}

  defp scoped_keys(keys) do
    if Enum.all?(keys, &scoped_key?/1) do
      if MapSet.size(MapSet.new(keys)) == length(keys),
        do: :ok,
        else: {:error, %Error{code: :duplicate_member, subject: ["keys"]}}
    else
      {:error, %Error{code: :invalid_type, subject: ["keys"]}}
    end
  end

  defp scoped_key?(
         %ScopedKey{
           purpose: purpose,
           signer_scope: scope,
           key_id: key_id,
           algorithm: :ed25519,
           key: <<_::256>>
         } = key
       )
       when map_size(key) == 6 and purpose in [:blueprint, :deployment] and
              is_binary(scope) and byte_size(scope) in 1..512 and
              is_binary(key_id) and byte_size(key_id) in 1..512,
       do: String.valid?(scope) and String.valid?(key_id)

  defp scoped_key?(_), do: false

  defp producer_scope(:deployment, _fields, _scope), do: :ok

  defp producer_scope(:blueprint, fields, scope) do
    with {"producer", {:object, producer}} <- List.keyfind(fields, "producer", 0),
         {"identity", {:string, ^scope}} <- List.keyfind(producer, "identity", 0) do
      :ok
    else
      _ -> {:error, %Error{code: :signature_not_verified, subject: ["producer", "identity"]}}
    end
  end

  defp verify_entries(entries, snapshot, scope, keys) do
    entries
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {entry, index}, {:ok, facts} ->
      case verify_entry(entry, snapshot, scope, keys) do
        {:ok, verified} ->
          {:cont, {:ok, [verified | facts]}}

        {:error, %Error{} = error} ->
          {:halt, {:error, %{error | subject: ["signatures", index | error.subject]}}}
      end
    end)
    |> case do
      {:ok, facts} -> {:ok, Enum.reverse(facts)}
      {:error, _} = error -> error
    end
  end

  defp verify_entry(entry, snapshot, scope, keys) do
    with {:ok, parsed} <- parts(entry, :signature),
         %Attributes{purpose: purpose, content_digest: digest} <- parsed.attributes,
         true <- purpose == snapshot.kind or {:error, %Error{code: :signature_not_verified}},
         true <-
           Digest.equal?(digest, snapshot.content_digest) or
             {:error, %Error{code: :digest_mismatch}},
         {:ok, fingerprints} <- verifying_fingerprints(parsed, keys),
         [fingerprint] <- fingerprints do
      {:ok,
       %Verified{
         attributes: parsed.attributes,
         snapshot_digest: snapshot.snapshot_digest,
         signer_scope: scope,
         key_fingerprint: fingerprint
       }}
    else
      {:error, _} = failure -> failure
      _ -> {:error, %Error{code: :signature_not_verified}}
    end
  end

  defp verifying_fingerprints(parts, keys) do
    candidates = Enum.filter(keys, &(&1.key_id == parts.key_id))
    usable = Enum.filter(candidates, &strict_point?(&1.key))
    input = parts.header_b64 <> "." <> parts.payload

    cond do
      candidates == [] ->
        {:error, %Error{code: :signature_key_unsupported}}

      usable == [] ->
        {:error, %Error{code: :signature_algorithm_unsupported}}

      not strict_signature?(parts.signature) ->
        {:error, %Error{code: :signature_not_verified}}

      true ->
        fingerprints =
          for key <- usable, verifies?(key.key, input, parts.signature) do
            {:ok, fingerprint} = fingerprint(key)
            fingerprint
          end

        {:ok, Enum.uniq(fingerprints)}
    end
  end

  defp verifies?(key, input, signature),
    do: :crypto.verify(:eddsa, :none, input, signature, [key, :ed25519])

  @spec verify(Json.value(), [PublicKey.t()]) ::
          {:ok, Attributes.t()} | {:error, AgentBlueprintProtocol.Error.t()}
  @doc """
  Verifies the detached signature using the supplied public keys and returns verified attributes.

  Continue the [complete setup](#module-complete-setup) from the module documentation.
  Compare returned `purpose` and `content_digest` with the intended artifact;
  standalone verification has no expected-artifact argument. Reconciliation
  separately compares the signed digest with each artifact.

  ```elixir
  {:ok, %AgentBlueprintProtocol.Signature.Attributes{purpose: :blueprint} = attributes} =
    AgentBlueprintProtocol.Signature.verify(entry, [public_key_record])
  true = AgentBlueprintProtocol.Digest.to_tagged(attributes.content_digest) == blueprint_digest
  ```
  """
  @doc since: "1.0.0",
       deprecated:
         "Use verify/3 to verify a checked artifact with an independent signer scope before the next major version."
  def verify(entry, keys) when is_list(keys) do
    with true <- keys_shape?(keys) or {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}},
         {:ok, parts} <- parts(entry, :signature) do
      check(parts, parts.header_b64 <> "." <> parts.payload, keys)
    end
  end

  def verify(_, _), do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

  @spec verify_attestation(Json.value(), [PublicKey.t()]) ::
          {:ok, Attributes.t()} | {:error, AgentBlueprintProtocol.Error.t()}
  @doc """
  Validates an attestation entry against the accepted-kind set.
  This release has no accepted attestation kinds, so this operation returns a typed denial;
  it has no successful attestation-verification example in this release.

  ## Example

  ```elixir
  match?(
    {:error, %AgentBlueprintProtocol.Error{}},
    AgentBlueprintProtocol.Signature.verify_attestation(nil, [])
  )
  ```
  """
  @doc since: "1.0.0"
  def verify_attestation(entry, keys) when is_list(keys) do
    case parts(entry, :attestation) do
      {:error, reason} -> {:error, reason}
    end
  end

  def verify_attestation(_, _), do: {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

  @spec to_compact(Json.value()) :: {:ok, binary()} | {:error, AgentBlueprintProtocol.Error.t()}
  @doc """
  Formats the entry as detached compact serialization: protected header, two dots, signature.

  Continue the [complete setup](#module-complete-setup) from the module documentation.

  ```elixir
  {:ok, compact} = AgentBlueprintProtocol.Signature.to_compact(entry)
  [header, "", signature] = String.split(compact, ".")
  true = byte_size(header) > 0 and byte_size(signature) > 0
  ```
  """
  @doc since: "1.0.0"
  def to_compact(entry) do
    with {:ok, parts} <- parts(entry, :signature) do
      {:ok, parts.header_b64 <> "." <> "." <> Base64Url.encode(parts.signature)}
    end
  end

  defp keys_shape?([]), do: true
  defp keys_shape?([%PublicKey{} | rest]), do: keys_shape?(rest)
  defp keys_shape?(_), do: false

  # ---- shared engine ------------------------------------------------------------

  defp parts(entry, shape) do
    case Canonicalization.encode(entry) do
      {:ok, _} ->
        parsed_parts(entry, shape)

      {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}} ->
        {:error, %AgentBlueprintProtocol.Error{code: :invalid_type}}

      {:error, _} ->
        {:error, malformed(shape)}
    end
  end

  defp parsed_parts(entry, shape) do
    with {:ok, members} <- entry_members(entry, shape),
         {:ok, header} <- parse_header(members["protected"], shape) |> at(["protected"]),
         {:ok, attrs} <-
           parse_attrs(members["signed_attributes"], shape) |> at(["signed_attributes"]),
         :ok <- kid_matches(attrs, header, shape),
         {:ok, signature} <- parse_signature(members["signature"], shape) |> at(["signature"]),
         {:ok, header_b64, payload} <-
           canonical_input(members["protected"], members["signed_attributes"]) do
      attributes = if shape == :signature, do: attributes_struct(attrs), else: nil

      {:ok,
       %{
         header_b64: header_b64,
         payload: payload,
         signature: signature,
         key_id: elem(attrs["key_id"], 1),
         attributes: attributes
       }}
    else
      {:error, %AgentBlueprintProtocol.Error{code: code} = reason}
      when code in [
             :signature_malformed,
             :attestation_malformed,
             :signature_algorithm_unsupported
           ] ->
        {:error, reason}
    end
  end

  defp at({:error, error}, path), do: {:error, %{error | subject: path ++ error.subject}}
  defp at(other, _path), do: other

  defp entry_members({:object, members}, shape) do
    names = Enum.map(members, &elem(&1, 0))

    if length(names) == 3 and Enum.sort(names) == Enum.sort(@entry_members),
      do: {:ok, Map.new(members)},
      else: {:error, malformed(shape)}
  end

  defp entry_members(_not_an_object, shape), do: {:error, malformed(shape)}

  defp malformed(:signature), do: %AgentBlueprintProtocol.Error{code: :signature_malformed}
  defp malformed(:attestation), do: %AgentBlueprintProtocol.Error{code: :attestation_malformed}

  defp parse_header({:object, members}, shape) do
    names = Enum.map(members, &elem(&1, 0))

    if length(names) == 4 and Enum.sort(names) == Enum.sort(@header_members) do
      header = Map.new(members)

      with :ok <- alg_eddsa(header["alg"]),
           :ok <- exact_false(header["b64"]),
           :ok <- exact_crit(header["crit"]),
           {:ok, _kid} <- nonempty_string(header["kid"]) do
        {:ok, header}
      else
        {:error, %AgentBlueprintProtocol.Error{code: :signature_algorithm_unsupported}} =
            unsupported ->
          unsupported

        _other ->
          {:error, malformed(shape)}
      end
    else
      {:error, malformed(shape)}
    end
  end

  defp parse_header(_not_an_object, shape), do: {:error, malformed(shape)}

  defp alg_eddsa({:string, alg}) when alg in ["EdDSA", "Ed25519"], do: :ok

  defp alg_eddsa({:string, _other}),
    do: {:error, %AgentBlueprintProtocol.Error{code: :signature_algorithm_unsupported}}

  defp alg_eddsa(_), do: :error

  defp exact_false({:boolean, false}), do: :ok
  defp exact_false(_), do: :error

  defp exact_crit({:array, [{:string, "b64"}]}), do: :ok
  defp exact_crit(_), do: :error

  defp nonempty_string({:string, s}) when s != "", do: {:ok, s}
  defp nonempty_string(_), do: :error

  defp parse_attrs({:object, members}, shape) do
    expected =
      if shape == :signature, do: @signature_attr_members, else: @attestation_attr_members

    names = Enum.map(members, &elem(&1, 0))

    if length(names) == 5 and Enum.sort(names) == Enum.sort(expected) do
      attrs = Map.new(members)

      with :ok <- algorithm_ed25519(attrs["algorithm"]),
           :ok <- tagged_digest(attrs["content_digest"] || attrs["statement_digest"]),
           :ok <- z_form_timestamp(attrs["created_at"]),
           :ok <- nonempty_key_id(attrs["key_id"]),
           :ok <- closed_member(attrs["purpose"] || attrs["kind"], shape) do
        {:ok, attrs}
      else
        {:error, %AgentBlueprintProtocol.Error{code: :signature_algorithm_unsupported}} =
            unsupported ->
          unsupported

        _other ->
          {:error, malformed(shape)}
      end
    else
      {:error, malformed(shape)}
    end
  end

  defp parse_attrs(_not_an_object, shape), do: {:error, malformed(shape)}

  defp algorithm_ed25519({:string, "Ed25519"}), do: :ok

  defp algorithm_ed25519({:string, _other}),
    do: {:error, %AgentBlueprintProtocol.Error{code: :signature_algorithm_unsupported}}

  defp algorithm_ed25519(_), do: :error

  defp tagged_digest({:string, tagged}) do
    case Digest.from_tagged(tagged) do
      {:ok, _digest} -> :ok
      {:error, _reason} -> :error
    end
  end

  defp tagged_digest(_), do: :error

  defp z_form_timestamp({:string, stamped}) do
    if Regex.match?(@created_at, stamped) and match?({:ok, _, _}, DateTime.from_iso8601(stamped)),
      do: :ok,
      else: :error
  end

  defp z_form_timestamp(_), do: :error

  defp nonempty_key_id({:string, key_id}) when key_id != "", do: :ok

  defp nonempty_key_id(_), do: :error

  defp closed_member({:string, value}, :signature) do
    if Map.has_key?(@purposes, value), do: :ok, else: :error
  end

  defp closed_member({:string, value}, :attestation) do
    if Map.has_key?(@kinds, value), do: :ok, else: :error
  end

  defp closed_member(_, _), do: :error

  defp kid_matches(attrs, header, shape) do
    {:string, kid} = header["kid"]
    {:string, key_id} = attrs["key_id"]

    if kid == key_id, do: :ok, else: {:error, malformed(shape)}
  end

  defp parse_signature({:string, body}, shape) do
    case Base64Url.decode(body) do
      {:ok, <<_::512>> = signature} -> {:ok, signature}
      {:ok, _wrong_length} -> {:error, malformed(shape)}
      {:error, _reason} -> {:error, malformed(shape)}
    end
  end

  defp parse_signature(_, shape), do: {:error, malformed(shape)}

  defp canonical_input(header, attrs) do
    # RFC 7797 §5.1: detached payloads allow periods. The payload is signed
    # as JCS bytes and omitted from the compact serialization.
    {:ok, header_json} = Canonicalization.encode(header)
    {:ok, attrs_json} = Canonicalization.encode(attrs)
    {:ok, Base64Url.encode(header_json), attrs_json}
  end

  defp attributes_struct(attrs) do
    {:string, purpose} = attrs["purpose"]

    %Attributes{
      algorithm: "Ed25519",
      content_digest: elem(Digest.from_tagged(elem(attrs["content_digest"], 1)), 1),
      created_at: elem(attrs["created_at"], 1),
      key_id: elem(attrs["key_id"], 1),
      purpose: @purposes[purpose]
    }
  end

  defp check(parts, input, keys) do
    candidates = for %PublicKey{key_id: id} = key <- keys, id == parts.key_id, do: key

    ed25519_keys =
      Enum.filter(candidates, fn
        %PublicKey{algorithm: :ed25519, key: <<encoding::binary-size(32)>>} ->
          strict_point?(encoding)

        _not_usable_ed25519 ->
          false
      end)

    cond do
      candidates == [] ->
        {:error, %AgentBlueprintProtocol.Error{code: :signature_key_unsupported}}

      ed25519_keys == [] ->
        {:error, %AgentBlueprintProtocol.Error{code: :signature_algorithm_unsupported}}

      not strict_signature?(parts.signature) ->
        {:error, %AgentBlueprintProtocol.Error{code: :signature_not_verified}}

      Enum.any?(ed25519_keys, &verifies?(&1.key, input, parts.signature)) ->
        {:ok, parts.attributes}

      true ->
        {:error, %AgentBlueprintProtocol.Error{code: :signature_not_verified}}
    end
  end

  # ---- strict Ed25519: the point rule and the scalar rule ------------------------
  # One rule owner for every Ed25519 encoding verify/2 accepts, checked here
  # before :crypto.verify sees the bytes, so the verdict never rests on the
  # backend's own leniency.
  #
  # The point rule (strict_point?/1) holds for the public key A and for the
  # signature's R alike: the encoding is canonical (y < p; x = 0 never with
  # the sign bit set), decodes to an on-curve point, and that point is not
  # small-order. Confirmed live on this OTP: :crypto.verify ACCEPTS
  # forgeries under small-order public keys whenever such a key enters a
  # trust set. Under the identity key (y = 1), R = the identity with S = 0
  # verifies for every message (a universal forgery); under the all-zero
  # key (an order-4 point, exactly the "key failed to load"
  # misconfiguration), the all-zero signature verifies for about one
  # message in four. And under an honest prime-order key it ACCEPTS
  # R = the identity with S = k*a mod L (the cofactorless
  # equation holds). Only the key holder can build the latter, so it is not
  # a third-party forgery, but it is a second, verdict-divergent signature
  # that strict verifiers deny. The small-order test is the algebraic
  # characterization of the 8-torsion (as libsodium's
  # ge25519_has_small_order computes it): x = 0 (handled by the root == 0
  # branch), or y = 0, or y*sqrt(-1) = +/- x.
  #
  # The scalar rule: S < L (RFC 8032 5.1.7 step 1), never left to the
  # backend's own range check.
  #
  # Field and group constants per RFC 8032 5.1; the strict-signature tests
  # derive p, d, sqrt(-1), and L independently from the curve definition
  # and exercise these literals through verify/2.

  @ed_l 7_237_005_577_332_262_213_973_186_563_042_994_240_857_116_359_379_907_606_001_950_938_285_454_250_989
  @ed_p 57_896_044_618_658_097_711_785_492_504_343_953_926_634_992_332_820_282_019_728_792_003_956_564_819_949
  @ed_d 37_095_705_934_669_439_343_138_083_508_754_565_189_542_113_879_843_219_016_388_785_533_085_940_283_555
  @ed_sqrt_m1 19_681_161_376_707_505_956_807_079_304_988_542_015_446_066_515_923_890_162_744_021_073_123_829_784_752

  # The conformance runner's seam: the corpus pins this predicate's verdict
  # per signature case, so the agreement sees each clause of the rule even
  # where the backend rejects the same bytes. Not public API.
  @doc false
  @spec strict_signature?(binary()) :: boolean()
  def strict_signature?(<<r::binary-size(32), s::little-unsigned-256>>) do
    s < @ed_l and strict_point?(r)
  end

  def strict_signature?(_not_64_bytes), do: false

  defp strict_point?(<<encoding::binary-size(32)>>) do
    <<y_raw::little-unsigned-256>> = encoding
    # RFC 8032 5.1.2: bit 255 carries the sign of x; the low 255 bits are y.
    sign_x = Bitwise.band(y_raw, Bitwise.bsl(1, 255)) != 0
    y = Bitwise.band(y_raw, Bitwise.bsl(1, 255) - 1)

    if y >= @ed_p do
      # Non-canonical y: not a valid encoding.
      false
    else
      yy = Integer.mod(y * y, @ed_p)
      denominator = Integer.mod(@ed_d * yy + 1, @ed_p)

      x2 = Integer.mod((y * y - 1) * mod_pow(denominator, @ed_p - 2), @ed_p)

      # p = 2^255 - 19 is 5 mod 8: the square root is z = a^((p+3)/8),
      # corrected by sqrt(-1) when z^2 = -a. (The a^((p+1)/4) shortcut is
      # INVALID for this p; a mistake this comment records so it never
      # returns.)
      z = mod_pow(x2, div(@ed_p + 3, 8))

      root =
        cond do
          Integer.mod(z * z - x2, @ed_p) == 0 -> z
          Integer.mod(z * z + x2, @ed_p) == 0 -> Integer.mod(z * @ed_sqrt_m1, @ed_p)
          true -> nil
        end

      case root do
        nil ->
          # (y^2 - 1)/(d*y^2 + 1) is not a square: not on the curve.
          false

        0 ->
          # root == 0 happens iff y ∈ {1, p-1}: the identity (order 1) and
          # the order-2 point. The sign-set encodings are non-canonical
          # (RFC 8032 5.1.2) and the sign-clear ones are canonical but
          # small-order; BOTH reject. (Found by the second-language
          # verifier's torsion battery: the previous `not sign_x` admitted the
          # sign-clear half, the exact forgery class this guard exists for.)
          false

        root ->
          not small_order?(canonical_x(root, sign_x), y)
      end
    end
  end

  defp canonical_x(root, sign_x) do
    root_odd = Bitwise.band(root, 1) == 1

    if sign_x == root_odd,
      do: root,
      else: @ed_p - root
  end

  # x = 0 never reaches this test: x = 0 means root == 0, which strict_point?
  # already rejected (the identity and the order-2 point), so an `x == 0`
  # clause here would be unreachable and untestable.
  defp small_order?(x, y) do
    y_sqrt_m1 = Integer.mod(y * @ed_sqrt_m1, @ed_p)

    y == 0 or y_sqrt_m1 == x or y_sqrt_m1 == @ed_p - x
  end

  defp mod_pow(base, exponent) do
    mod_pow_loop(base, exponent, 1)
  end

  defp mod_pow_loop(_base, 0, acc), do: acc

  defp mod_pow_loop(base, exponent, acc) do
    acc = if Bitwise.band(exponent, 1) == 1, do: Integer.mod(acc * base, @ed_p), else: acc
    mod_pow_loop(Integer.mod(base * base, @ed_p), Bitwise.bsr(exponent, 1), acc)
  end
end
