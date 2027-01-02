# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

defmodule AgentBlueprintProtocol.ArtifactSnapshot do
  @moduledoc "The declared content and exact checked bytes of an artifact. Authorization stays separate."
  @moduledoc since: "1.7.0"

  alias AgentBlueprintProtocol.{Bounds, Digest, Error, Json}

  @enforce_keys [
    :kind,
    :revision,
    :content_digest,
    :snapshot_digest,
    :bytes,
    :bounds,
    :source,
    :value
  ]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          kind: :blueprint | :deployment,
          revision: 1 | 2,
          content_digest: Digest.t(),
          snapshot_digest: Digest.t(),
          bytes: binary(),
          bounds: Bounds.t(),
          source: :received_bytes | :encoded_draft,
          value: Json.value()
        }

  @doc false
  @spec build(
          :blueprint | :deployment,
          Json.value(),
          binary(),
          Bounds.t(),
          :received_bytes | :encoded_draft
        ) ::
          {:ok, t()} | {:error, Error.t()}
  def build(kind, {:object, fields} = value, bytes, bounds, source) do
    digest_member = if kind == :blueprint, do: "content_digest", else: "deployment_digest"

    with {"protocol_revision", {:integer, revision}} when revision in [1, 2] <-
           List.keyfind(fields, "protocol_revision", 0),
         {^digest_member, {:string, tagged}} <- List.keyfind(fields, digest_member, 0),
         {:ok, digest} <- Digest.from_tagged(tagged) do
      {:ok,
       %__MODULE__{
         kind: kind,
         revision: revision,
         content_digest: digest,
         snapshot_digest: Digest.hash(:artifact_snapshot, bytes),
         bounds: bounds,
         source: source,
         bytes: bytes,
         value: value
       }}
    else
      _ -> {:error, %Error{code: :protocol_revision_unsupported, subject: ["protocol_revision"]}}
    end
  end
end
