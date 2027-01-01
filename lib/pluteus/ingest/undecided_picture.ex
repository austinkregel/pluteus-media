defmodule Pluteus.Ingest.UndecidedPicture do
  @moduledoc "The picture a file of no decided kind holds, in the formats every browser draws."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Assets
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Finding
  alias Pluteus.Repo
  alias Pluteus.Storage

  @signature_bytes 12
  @drawn ~w(image/png image/jpeg image/gif image/webp)

  @doc "Whether files of a media type are drawn."
  @spec drawn?(String.t()) :: boolean()
  def drawn?(media_type), do: media_type in @drawn

  @doc "Where the picture an open undecided finding is about lies and what its bytes are, or `:error` where it is none."
  @spec fetch(Ecto.UUID.t()) :: {:ok, %{path: Path.t(), media_type: String.t()}} | :error
  def fetch(finding_id) do
    with %Acquisition{} = acquisition <- Repo.one(undecided(finding_id)),
         {:ok, path} <- lying(acquisition),
         {:ok, media_type} <- path |> Storage.leading_file(@signature_bytes) |> media_type(),
         do: {:ok, %{path: path, media_type: media_type}},
         else: (_none -> :error)
  end

  defp undecided(finding_id) do
    from a in Acquisition,
      join: f in Finding,
      on: f.acquisition_id == a.id,
      where: f.id == ^finding_id and f.kind == "category_undecided" and is_nil(f.cleared_at),
      where: a.state in [:recorded, :stored] and is_nil(a.digital_item_id)
  end

  defp lying(%Acquisition{root: nil, state: :recorded, inbox_path: relative}) do
    with {:ok, safe} <- Path.safe_relative(relative, Ingest.inbox()) do
      path = Path.join(Ingest.inbox(), safe)
      if match?({:ok, %File.Stat{type: :regular}}, File.lstat(path)), do: {:ok, path}, else: :gone
    end
  end

  defp lying(%Acquisition{root: nil, location: location}), do: {:ok, Storage.path(location)}

  defp lying(%Acquisition{location: location} = acquisition) do
    case Assets.as_recorded(location, acquisition) do
      :as_recorded ->
        {:ok, Storage.path(location)}

      {:not_checked, _replaced_or_gone} ->
        :gone

      {:unreadable, reason} ->
        raise File.Error, reason: reason, action: "read", path: location
    end
  end

  defp media_type(<<0x89, "PNG\r\n", 0x1A, "\n", _rest::binary>>), do: {:ok, "image/png"}
  defp media_type(<<0xFF, 0xD8, 0xFF, _rest::binary>>), do: {:ok, "image/jpeg"}
  defp media_type(<<"GIF87a", _rest::binary>>), do: {:ok, "image/gif"}
  defp media_type(<<"GIF89a", _rest::binary>>), do: {:ok, "image/gif"}
  defp media_type(<<"RIFF", _size::32, "WEBP", _rest::binary>>), do: {:ok, "image/webp"}
  defp media_type(_other), do: :not_drawn
end
