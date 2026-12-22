defmodule Pluteus.Browse.Unfinished do
  @moduledoc "The gateway's Unfinished band: five doors into work the household has not finished."

  import Ecto.Query

  alias Pluteus.Assets
  alias Pluteus.Browse.Entries
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Repo

  @typedoc "A door: what it is, and how many holdings are behind it or that there are some."
  @type door :: %{bucket: String.t(), count: non_neg_integer() | nil, any?: boolean()}

  @doc "The five doors, for the principal asking."
  @spec for_principal(Ecto.UUID.t()) :: [door()]
  def for_principal(principal_id) do
    figures =
      Repo.one(
        from [work: w] in Entries.base(),
          select: %{
            unverified: subquery(unverified()),
            undated: filter(count(w.id), w.id not in subquery(Entries.dated_works())),
            unkinded: filter(count(w.id), not exists(Entries.records_a_kind())),
            unexamined:
              filter(count(w.id), w.id not in subquery(Entries.looked_at(principal_id))),
            undecided: subquery(undecided())
          }
      )

    [
      %{bucket: "nothing_you_have_looked_at", count: nil, any?: figures.unexamined > 0},
      counted("unverified", figures.unverified),
      counted("no_date_recorded", figures.undated),
      counted("no_kind_recorded", figures.unkinded),
      counted("needs_a_decision", figures.undecided)
    ]
  end

  defp counted(bucket, count), do: %{bucket: bucket, count: count, any?: count > 0}

  defp unverified do
    overdue = from a in Assets.unverified_query(), select: a.digital_item_id

    from i in DigitalItem,
      where: i.id in subquery(overdue),
      select: count(i.id, :distinct)
  end

  defp undecided do
    from c in Candidate, where: is_nil(c.decision), select: count(c.left_id)
  end
end
