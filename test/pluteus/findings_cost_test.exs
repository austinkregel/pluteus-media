defmodule Pluteus.FindingsCostTest do
  @moduledoc "Query cost of reading and acting on findings by group."

  use Pluteus.DataCase, async: false

  import Pluteus.FindingFixtures

  alias Pluteus.Catalog.Profile
  alias Pluteus.Findings
  alias Pluteus.Principals

  @anyone %Profile{}
  @kind "numbered_only_by_file_name"

  setup do
    _system = Principals.system!()
    {:ok, member} = Principals.create_principal(%{role: "member"})
    %{principal: member.id}
  end

  test "spec-10 §16.1 the cost does not grow with how much is outstanding", %{
    principal: principal
  } do
    outstanding!(1..2, principal)
    few = costs(principal)

    outstanding!(3..30, principal)

    assert costs(principal) == few
  end

  defp outstanding!(numbers, principal) do
    for number <- numbers do
      episodes =
        for episode <- 1..2,
            do: placed!("shows", "Show #{number}/e#{episode}.mkv", "television_episode")

      series!("Show #{number}", episodes)

      [open, aside] =
        for episode <- episodes, do: found!(@kind, episode, %{"season" => 1}, :place)

      picture!("books", "An Author/Plan #{number}.jpg")
      found!("position_taken", open |> file() |> place_beside!(), %{}, :place)
      1 = Findings.set_aside({:findings, [aside.id]}, principal)
    end
  end

  defp file(finding), do: Repo.get!(Pluteus.Ingest.Acquisition, finding.acquisition_id)

  defp place_beside!(%{root: root, inbox_path: path}), do: lying!(root, path <> ".txt")

  defp costs(principal) do
    [%{key: key} | _rest] = Findings.groups(@kind, @anyone)

    [_one | _more] = Findings.groups_set_aside(@anyone)

    for {act, work} <- [
          overview: fn -> Findings.overview(@anyone) end,
          groups: fn -> Findings.groups(@kind, @anyone) end,
          group: fn -> Findings.group(@kind, key, @anyone) end,
          groups_set_aside: fn -> Findings.groups_set_aside(@anyone) end,
          page: fn -> Findings.page(@kind, key) end,
          search: fn -> Findings.search("Show", @anyone) end,
          ids: fn -> Findings.ids({:kind, @kind}) end,
          counts: fn -> Findings.counts() end,
          set_aside: fn -> Findings.set_aside({:kind, "category_undecided"}, principal) end,
          reopen: fn -> Findings.reopen({:kind, "category_undecided"}, principal) end,
          try_again: fn -> Findings.try_again({:kind, "position_taken"}, principal) end
        ],
        do: {act, length(queries_during(work))}
  end
end
