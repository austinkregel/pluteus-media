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

  @doc "The five doors, for the principal asking, given how many holdings record no date and no kind."
  @spec for_principal(Ecto.UUID.t(), %{
          undated: non_neg_integer(),
          unkinded: non_neg_integer()
        }) :: [door()]
  def for_principal(principal_id, %{undated: undated, unkinded: unkinded}) do
    [
      %{bucket: "not_looked_at", count: nil, any?: Repo.exists?(unexamined(principal_id))},
      counted("unverified", Repo.one(unverified())),
      counted("no_date_recorded", undated),
      counted("no_kind_recorded", unkinded),
      counted("needs_a_decision", Repo.one(undecided()))
    ]
  end

  defp counted(bucket, count), do: %{bucket: bucket, count: count, any?: count > 0}

  defp unexamined(principal_id) do
    from [work: w] in Entries.base(), where: w.id not in subquery(Entries.looked_at(principal_id))
  end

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
