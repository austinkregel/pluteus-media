defmodule Pluteus.Ingest.PlexmatchTest do
  use ExUnit.Case, async: true

  alias Pluteus.Ingest.Plexmatch

  defp member(line), do: Plexmatch.read("Title: Pinwheel\n" <> line <> "\n").members

  test "an episode line names a file with its season and episode" do
    assert [%{season: 3, episode: 7, path: "Season 3/Pinwheel - S03E07.mkv"}] =
             member("Episode: S03E07: Season 3/Pinwheel - S03E07.mkv")
  end

  test "a line stating a season and no episode states only the season" do
    assert [%{season: 1, episode: nil}] = member("Episode: S01: Specials/Clementine.mkv")
  end

  test "a special is an episode of season 0" do
    assert [%{season: 0, episode: 7, path: "Specials/Pinwheel - S00E07.mkv"}] =
             member("Episode: SP07: Specials/Pinwheel - S00E07.mkv")
  end

  test "a line numbering several episodes states the first of them" do
    assert [%{season: 3, episode: 18, path: "Season 3/Sozin's Comet.mkv"}] =
             member("Episode: S03E18-E19-E20-E21: Season 3/Sozin's Comet.mkv")
  end

  test "a marker of any other shape names no member" do
    assert member("Episode: E07: Season 3/Pinwheel.mkv") == []
    assert member("Episode: S03E07-08: Season 3/Pinwheel.mkv") == []
  end

  test "the match file's own fields are the show's" do
    assert %{fields: %{"title" => "Pinwheel", "year" => "1977"}} =
             Plexmatch.read("Title: Pinwheel\nYear: 1977\n")
  end
end
