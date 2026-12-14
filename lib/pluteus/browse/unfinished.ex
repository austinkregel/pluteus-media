defmodule Pluteus.Browse.Unfinished do
  @moduledoc """
  The gateway's Unfinished band: five doors into work the household has not finished.
  Each door carries what it would open onto. Four count catalogue and derivation facts.
  The fifth counts nothing.

  ## The looked-at door has no number

  No surface may be composed from more than one principal's consumption. "How many
  holdings nobody here has looked at" is such a total, so it is not shown. The door
  answers, for the requesting principal's own looking, whether anything is behind it, and
  reports no figure.

  ## What the other four are

  *Unverified* is an integrity obligation falling due: an asset whose bytes have not been
  read back inside its own interval. Its predicate is `Pluteus.Assets.unverified_query/1`.

  *No date recorded* is a holding whose container stated no date its form fixed. The date
  stays unexamined until a person says otherwise.

  *No kind recorded* is a holding nothing has said the kind of. A holding without a kind
  carries no value any tile stands for, so it is in the total and in no tile's figure.

  *Needs a decision* is the open candidates: a pair something raised as possibly one
  thing, which only a member can settle.

  ## How the band is queried

  Four of the five count the same set, the holdings the catalog currently holds. That set
  is derived once for the band, and each figure counts under it as a condition.

  The pairs awaiting a decision are not holdings. They are counted in the same pass.
  """

  import Ecto.Query

  alias Pluteus.Assets
  alias Pluteus.Browse.Entries
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Repo

  @typedoc """
  A door: what it is, and either how many holdings are behind it or that there are some.
  A count of `nil` is not an unknown figure — it is a door that reports none.
  """
  @type door :: %{bucket: String.t(), count: non_neg_integer() | nil, any?: boolean()}

  @doc """
  The five doors, for the principal asking.
  """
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

  # The integrity obligation, counted over the holdings it falls due on rather than over the
  # assets, so a holding realized by several parts counts once.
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
