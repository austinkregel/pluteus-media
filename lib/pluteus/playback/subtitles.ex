defmodule Pluteus.Playback.Subtitles do
  @moduledoc "The subtitle tracks a person may choose between while a video plays."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog.Asset
  alias Pluteus.Catalog.Association
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Refinements
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Languages
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Lifecycle.Tombstone
  alias Pluteus.Playback
  alias Pluteus.Preferences.Registry, as: Preferences
  alias Pluteus.Presentation
  alias Pluteus.Presentation.Registry
  alias Pluteus.Repo
  alias Pluteus.Surfaces.Registry, as: Surfaces

  @typedoc "One subtitle track of a holding."
  @type track :: %{
          key: String.t(),
          subject: Ecto.UUID.t(),
          ordinal: non_neg_integer(),
          language: String.t() | nil,
          title: String.t() | nil,
          file: String.t() | nil,
          default?: boolean(),
          disposition: [String.t()],
          state: state()
        }

  @typedoc "Whether a track's cues can be shown."
  @type state :: {:held, non_neg_integer()} | :unread | :failed | :pictures

  @doc "Every subtitle track of a holding, given the streams Playback.medium/1 reads from it."
  @spec tracks(Playback.playable(), [Playback.track()]) :: [track()]
  def tracks(%{parts: [%{asset_id: asset_id} | _rest]}, streams) do
    %{manifestation: carrier, path: path} = carrying(asset_id)

    embedded(carrier, streams) ++ beside(carrier, path)
  end

  defp embedded(_carrier, []), do: []

  defp embedded(carrier, streams) do
    read = Presentation.ordinals(carrier, profile())

    Enum.with_index(streams, fn stream, ordinal ->
      %{
        key: Integer.to_string(stream.index),
        subject: carrier,
        ordinal: ordinal,
        language: stream.language,
        title: stream.title,
        file: nil,
        default?: stream.default?,
        disposition: stream.disposition,
        state:
          if(Surfaces.image_subtitle?(stream.codec), do: :pictures, else: state(read, ordinal))
      }
    end)
  end

  defp beside(carrier, path) do
    for {manifestation, beside} <- companions(carrier) do
      {language, disposition} = marks(beside, path)

      %{
        key: manifestation,
        subject: manifestation,
        ordinal: 0,
        language: language,
        title: nil,
        file: Path.basename(beside),
        default?: "default" in disposition,
        disposition: disposition,
        state: manifestation |> Presentation.ordinals(profile()) |> state(0)
      }
    end
  end

  defp state(%{held: held, failed: failed}, ordinal) do
    case held do
      %{^ordinal => asset} -> {:held, Map.fetch!(asset.descriptor, "cues")}
      %{} -> if MapSet.member?(failed, ordinal), do: :failed, else: :unread
    end
  end

  defp marks(beside, path) do
    case beside |> base() |> String.split(base(path) <> ".", parts: 2) do
      ["", marks] ->
        marks = String.split(marks, ".")
        language = Enum.find(marks, &Languages.known?/1)

        {language, marks |> List.delete(language) |> Surfaces.dispositions_marked()}

      _named_after_nothing ->
        {nil, []}
    end
  end

  defp base(path), do: path |> Path.basename() |> Path.rootname() |> String.normalize(:nfc)

  defp carrying(asset_id) do
    Repo.one!(
      from a in Asset,
        join: d in DigitalItem,
        on: d.id == a.digital_item_id,
        join: q in Acquisition,
        on: q.digital_item_id == d.id,
        where: a.id == ^asset_id,
        order_by: q.id,
        limit: 1,
        select: %{manifestation: d.manifestation_id, path: q.inbox_path}
    )
  end

  defp companions(carrier) do
    Repo.all(
      from link in Association,
        join: d in DigitalItem,
        on: d.manifestation_id == link.subject_id,
        join: q in Acquisition,
        on: q.digital_item_id == d.id,
        where: link.object_id == ^carrier,
        where: link.refinement == ^Refinements.name!("subtitles-of"),
        where: link.subject_id not in subquery(from r in RecycledRes, select: r.res_id),
        where: link.subject_id not in subquery(from t in Tombstone, select: t.res_id),
        order_by: [q.inbox_path, q.id],
        select: {link.subject_id, q.inbox_path}
    )
  end

  defp profile, do: Map.fetch!(Registry.text_track(), "name")

  @doc "Asks for the cues of every track whose cues have not been read, one per file."
  @spec ask([track()]) :: :ok
  def ask(tracks) do
    tracks
    |> Enum.filter(&(&1.state == :unread))
    |> Enum.uniq_by(& &1.subject)
    |> Enum.each(&Presentation.ask(&1.subject, profile(), &1.ordinal))
  end

  @doc "Whether a track can be shown, now or once its cues are read."
  @spec showable?(track()) :: boolean()
  def showable?(%{state: state}), do: state not in [:failed, :pictures]

  @doc "The track in use, or nil."
  @spec in_use([track()], String.t() | nil, %{String.t() => String.t()}) :: track() | nil
  def in_use(tracks, chosen, preferences) do
    showable = Enum.filter(tracks, &showable?/1)

    Enum.find(showable, &(&1.key == chosen)) ||
      showable
      |> Enum.filter(&preferred?(&1, preferences["subtitle_language"]))
      |> Enum.sort_by(&{partial?(&1), not &1.default?})
      |> List.first()
  end

  defp preferred?(track, range),
    do:
      range == Preferences.reserved("subtitle_language") or
        Languages.within?(track.language, range)

  defp partial?(%{disposition: disposition}),
    do: Enum.any?(~w(forced comment), &(&1 in disposition))

  @doc "The track among a holding's that is the same one as a track of another holding."
  @spec alike([track()], track() | nil) :: track() | nil
  def alike(_tracks, nil), do: nil

  def alike(tracks, track) do
    likeness = &{&1.language, &1.title, List.delete(&1.disposition, "default")}

    Enum.find(tracks, &(likeness.(&1) == likeness.(track)))
  end

  @doc "Whether the track in use is shown, and why."
  @spec shown(track() | nil, String.t() | nil, %{String.t() => String.t()}) ::
          {:shown | :hidden, :off | :on | :nothing | :foreign | :familiar | :unknown}
  def shown(track, audio, preferences) do
    case {preferences["subtitle_visibility"], track} do
      {"off", _track} -> {:hidden, :off}
      {_shown, nil} -> {:hidden, :nothing}
      {"on", _track} -> {:shown, :on}
      {"foreign_audio", _track} when audio == nil -> {:hidden, :unknown}
      {"foreign_audio", _track} -> foreign(audio, read_language(preferences))
    end
  end

  defp foreign(audio, read) do
    if Languages.within?(audio, read), do: {:hidden, :familiar}, else: {:shown, :foreign}
  end

  defp read_language(preferences) do
    Enum.find_value(
      ~w(subtitle_language language),
      Preferences.empty_request("language"),
      &if(preferences[&1] != Preferences.reserved(&1), do: preferences[&1])
    )
  end
end
