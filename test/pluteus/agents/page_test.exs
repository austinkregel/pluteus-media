defmodule Pluteus.Agents.PageTest do
  @moduledoc "What an agent's page says of the holdings it is credited on."

  use Pluteus.DataCase, async: true

  alias Pluteus.Agents.Page
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Addressing
  alias Pluteus.Catalog.Profile
  alias Pluteus.Lifecycle
  alias Pluteus.MusicFixtures

  setup do
    library = MusicFixtures.library!()

    tracks =
      for {file, ms} <- [{"01 So What.flac", 60_000}, {"02 Freddie.flac", 5_000}] do
        {:ok, _} = Addressing.record_extent(library.songs[file], :millisecond, ms)
        library.songs[file]
      end

    %{artist: Catalog.get_res(library.artist_id), tracks: tracks}
  end

  describe "spec-01 §14.3 An album's length is that of its tracks" do
    test "a track in the recycle bin is none of it", context do
      [first, second] = context.tracks
      assert lengths(context) == [65_000]

      recycle!(first, context)
      assert lengths(context) == [5_000]

      recycle!(second, context)
      assert lengths(context) == [nil]
    end
  end

  defp recycle!(track, context),
    do: {:ok, _} = track |> Catalog.work_of() |> Lifecycle.recycle(context.actor.id)

  defp lengths(context) do
    for %{holdings: holdings} <- Page.of(context.artist, context.actor.id, %Profile{}).groups,
        %{category: "album", length_ms: ms} <- holdings,
        do: ms
  end
end
