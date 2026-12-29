defmodule Pluteus.Catalog.CreditsInForceTest do
  @moduledoc "Which credits are in force where several sources name one role."

  use Pluteus.DataCase, async: true

  alias Pluteus.Catalog
  alias Pluteus.Catalog.Credit

  setup do
    {:ok, %{work: work, expression: expression}} = Catalog.create_work("Kind of Blue")
    %{work: work.id, expression: expression.id}
  end

  test "a person's credit replaces what was read and what was seeded, in its own role", %{
    work: work
  } do
    credit!(%{work_id: work, role: :artist, provenance: :seeded, name: "Seeded"})
    credit!(%{work_id: work, role: :artist, provenance: :automatic, name: "Read"})
    credit!(%{work_id: work, role: :artist, provenance: :local, name: "Said"})
    credit!(%{work_id: work, role: :author, provenance: :seeded, name: "Author"})

    assert in_force() == ["Author", "Said"]
  end

  test "a credit read replaces a seeded one", %{work: work} do
    credit!(%{work_id: work, role: :artist, provenance: :seeded, name: "Seeded"})
    credit!(%{work_id: work, role: :artist, provenance: :automatic, name: "Read"})

    assert in_force() == ["Read"]
  end

  test "every credit of the ranking source is in force", %{work: work} do
    credit!(%{work_id: work, role: :artist, provenance: :local, name: "First"})
    credit!(%{work_id: work, role: :artist, provenance: :local, name: "Second", position: 2})

    assert in_force() == ["First", "Second"]
  end

  test "an expression's credits are replaced by its own and not by its work's", %{
    work: work,
    expression: expression
  } do
    credit!(%{expression_id: expression, role: :narrator, provenance: :seeded, name: "Seeded"})
    credit!(%{work_id: work, role: :narrator, provenance: :local, name: "Of the work"})

    assert in_force() == ["Of the work", "Seeded"]

    credit!(%{expression_id: expression, role: :narrator, provenance: :local, name: "Said"})

    assert in_force() == ["Of the work", "Said"]
  end

  test "another work's credits replace nothing", %{work: work} do
    {:ok, %{work: other}} = Catalog.create_work("Sketches of Spain")
    credit!(%{work_id: work, role: :artist, provenance: :seeded, name: "Seeded"})
    credit!(%{work_id: other.id, role: :artist, provenance: :local, name: "Said"})

    assert in_force() == ["Said", "Seeded"]
  end

  defp in_force, do: Credit.in_force() |> Repo.all() |> Enum.map(& &1.name) |> Enum.sort()

  defp credit!(attrs) do
    %Credit{} |> Credit.changeset(Map.put_new(attrs, :position, 1)) |> Repo.insert!()
  end
end
