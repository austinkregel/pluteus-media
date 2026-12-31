defmodule PluteusWeb.Performance.Reading do
  @moduledoc "The recorded figures as the performance pages lay them out: rows, tiles, a timeline and histograms."

  alias PluteusWeb.Performance
  alias PluteusWeb.Performance.Figures
  alias PluteusWeb.Performance.Sql

  @kinds [:page, :app, :job, :background]

  @minute 60
  @strides Enum.map([5, 10, 15, 30, 60, 120, 240, 480, 1_440], &(&1 * @minute))
  @labels Enum.map([15, 30, 60, 120, 180, 360, 720, 1_440, 2_880], &(&1 * @minute))
  @fewest_bars 12

  @heights Enum.map([1, 2, 5, 10, 20, 50, 100, 200, 500], &(&1 * 1_000)) ++
             Enum.map(
               [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1_800, 3_600],
               &(&1 * 1_000_000)
             )

  @least_doubling 10
  @doublings 18
  @most_bins 12

  @default_limit_ms 15_000

  @doc "Every kind of work as a row."
  @spec works() :: [map()]
  def works do
    works = Performance.works()
    all = Enum.sum_by(works, & &1.cost.database)

    for %{key: {kind, _name} = key, cost: cost} <- works do
      cost
      |> row(all)
      |> Map.merge(%{key: key, kind: kind, name: Figures.name(key)})
    end
  end

  @doc "What a kind of work or a step cost, as a row beside all the database time there was."
  @spec row(Performance.cost(), non_neg_integer()) :: map()
  def row(cost, all) do
    Map.merge(cost, %{
      queries: cost.runs && round(cost.run_queries / cost.runs),
      all: all,
      parts: parts(cost)
    })
  end

  defp parts(%{runs: nil}), do: []

  defp parts(%{split: split} = cost) do
    asked = split.running + split.decoding + split.waiting
    whole = max(cost.total, asked)

    apart(split, whole, cost.typical) ++
      [%{part: :other, took: portion(whole - asked, whole, cost.typical), of: cost.typical}]
  end

  @doc "How an average run of a query divides."
  @spec average_parts(Performance.statement()) :: [map()]
  def average_parts(statement), do: apart(statement.split, statement.total, average(statement))

  defp apart(split, whole, scale) do
    for part <- [:running, :decoding, :waiting],
        do: %{part: part, took: portion(split[part], whole, scale), of: scale}
  end

  defp portion(_part, 0, _scale), do: 0
  defp portion(part, whole, scale), do: round(part / whole * scale)

  @doc "Database time across every kind of work."
  @spec database() :: non_neg_integer()
  def database, do: Enum.sum_by(Performance.works(), & &1.cost.database)

  @doc "Every query as a row, named by what runs it."
  @spec queries() :: [map()]
  def queries do
    by = Enum.group_by(Performance.askings(), & &1.statement)
    statements = Performance.statements()
    all = Enum.sum_by(statements, & &1.total)
    lines = lines(statements)

    for statement <- statements do
      askings = Map.get(by, statement.id, [])

      names =
        askings
        |> Enum.group_by(& &1.work, & &1.total)
        |> Enum.sort_by(fn {_work, totals} -> Enum.sum(totals) end, :desc)
        |> Enum.map(fn {work, _totals} -> Figures.name(work) end)

      statement |> placed(lines) |> Map.merge(%{by: names, all: all})
    end
  end

  @doc "The queries one kind of work runs, as rows beside all the time they took in it."
  @spec queries_of(Performance.work_key(), Performance.cost()) :: [map()]
  def queries_of(key, cost) do
    lines = lines(Performance.statements())
    askings = Performance.asked_by(key)
    all = Enum.sum_by(askings, & &1.total)

    for {id, askings} <- Enum.group_by(askings, & &1.statement),
        statement = Performance.statement_of(id) do
      runs = Enum.sum_by(askings, & &1.runs)
      total = Enum.sum_by(askings, & &1.total)

      statement
      |> placed(lines)
      |> Map.merge(%{
        runs: runs,
        per_run: cost.runs && Float.round(runs / cost.runs, 1),
        repeated: Enum.sum_by(askings, & &1.repeated),
        average: round(total / runs),
        slowest: askings |> Enum.map(& &1.slowest) |> Enum.max(),
        rows: round(Enum.sum_by(askings, & &1.rows) / runs),
        database: total,
        all: all
      })
    end
  end

  @doc "One query as a row, or nil where none is recorded."
  @spec query(String.t()) :: map() | nil
  def query(id) do
    statements = Performance.statements()

    with %{} = statement <- Enum.find(statements, &(&1.id == id)) do
      statement
      |> placed(lines(statements))
      |> Map.merge(%{
        all: Enum.sum_by(statements, & &1.total),
        spread: Performance.spread_of(id),
        parts: average_parts(statement),
        statement: statement
      })
    end
  end

  @doc "What runs one query, costliest first."
  @spec asked_for(String.t()) :: [map()]
  def asked_for(id) do
    askings = Performance.asking(id)
    all = Enum.sum_by(askings, & &1.total)

    askings
    |> Enum.map(fn asking ->
      Map.merge(asking, %{
        name: Figures.name(asking.work),
        average: round(asking.total / asking.runs),
        database: asking.total,
        all: all
      })
    end)
    |> Enum.sort_by(& &1.database, :desc)
  end

  @doc "Where each query of a run is, by its identifier: its line, and which of the line's queries it is."
  @spec places([String.t()]) :: %{String.t() => map()}
  def places(ids) do
    lines = lines(Performance.statements())

    for id <- ids, statement = Performance.statement_of(id), into: %{} do
      {id, Map.take(placed(statement, lines), [:at, :which])}
    end
  end

  defp lines(statements) do
    statements
    |> Enum.reject(&(&1.at == nil))
    |> Enum.group_by(& &1.at)
    |> Map.new(fn {at, on_it} -> {at, Enum.sort_by(on_it, & &1.id)} end)
  end

  defp placed(statement, lines) do
    on_it = Map.get(lines, statement.at, [])
    others = for other <- on_it, other.id != statement.id, do: other.sql

    %{
      id: statement.id,
      at: statement.at,
      which: which(statement, on_it),
      excerpt: Sql.excerpt(statement.sql, others),
      sql: statement.sql,
      runs: statement.runs,
      failed: statement.failed,
      average: average(statement),
      slowest: statement.slowest,
      rows: round(statement.rows / statement.runs),
      database: statement.total
    }
  end

  defp which(statement, [_one, _two | _more] = on_it),
    do: {Enum.find_index(on_it, &(&1.id == statement.id)) + 1, length(on_it)}

  defp which(_statement, _alone), do: nil

  defp average(statement), do: round(statement.total / statement.runs)

  @doc "The rows a search finds, in the order asked for, those without a figure last."
  @spec chosen([map()], String.t(), atom(), :asc | :desc, (map() -> String.t())) :: [map()]
  def chosen(rows, find, by, direction, text) do
    sought = String.downcase(find)
    found = Enum.filter(rows, &(text.(&1) |> String.downcase() |> String.contains?(sought)))
    {stated, unstated} = Enum.split_with(found, &(Map.fetch!(&1, by) != nil))

    Enum.sort_by(stated, &sortable(Map.fetch!(&1, by)), direction) ++ unstated
  end

  defp sortable(text) when is_binary(text), do: String.downcase(text)
  defp sortable(figure), do: figure

  @doc "The four figures the overview leads with, each nil where nothing is recorded for it."
  @spec tiles([map()]) :: map()
  def tiles(works) do
    %{
      slowest_page: works |> Enum.filter(&(&1.kind == :page and &1.slowest)) |> most(:slowest),
      slowest_query: Performance.statements() |> most(:slowest) |> with_limit(),
      repeats:
        Performance.askings()
        |> Enum.group_by(&{&1.work, &1.statement}, & &1.repeated_time)
        |> Enum.map(fn {{work, statement}, spent} ->
          %{work: work, statement: Performance.statement_of(statement), spent: Enum.sum(spent)}
        end)
        |> Enum.filter(&(&1.spent > 0))
        |> most(:spent),
      failed: Enum.sum_by(works, & &1.failed),
      last_failed: works |> Enum.filter(& &1.failed_at) |> most(:failed_at)
    }
  end

  defp most([], _by), do: nil
  defp most(rows, by), do: Enum.max_by(rows, &Map.fetch!(&1, by))

  defp with_limit(nil), do: nil

  defp with_limit(statement) do
    limit = Keyword.get(statement.repo.config(), :timeout, @default_limit_ms)
    Map.put(statement, :limit, if(is_integer(limit), do: limit * 1_000))
  end

  @doc "Database time since recording began, in no more bars than asked for, with its axis and the scans under it."
  @spec timeline(integer(), integer(), pos_integer(), pos_integer()) :: map()
  def timeline(since, now, most_bars, most_labels) do
    kept_from = now - Performance.days_kept() * 86_400_000
    from = div(max(since, kept_from), 1_000)
    until = div(now, 1_000)
    stride = Enum.find(@strides, List.last(@strides), &(bars(from, until, &1) <= most_bars))
    first = floored(from, stride)
    count = max(bars(from, until, stride), @fewest_bars)
    held = strided(stride)

    bars =
      for index <- 0..(count - 1) do
        began = first + index * stride
        kinds = Map.get(held, began, %{})

        %{
          began: began * 1_000,
          kinds: kinds,
          whole: kinds |> Map.values() |> Enum.sum(),
          scan?: scanning?(began * 1_000, (began + stride) * 1_000 - 1)
        }
      end

    whole = count * stride

    %{
      stride: stride,
      bars: bars,
      totals: for(kind <- @kinds, do: {kind, Enum.sum_by(bars, &Map.get(&1.kinds, kind, 0))}),
      axis: axis(bars |> Enum.map(& &1.whole) |> Enum.max(), @heights),
      labels: labels(first, whole, most_labels),
      scans: scans(first, whole, now),
      cut?: since < kept_from
    }
  end

  defp floored(second, stride), do: div(second, stride) * stride

  defp bars(from, until, stride),
    do: div(floored(until, stride) - floored(from, stride), stride) + 1

  defp strided(stride) do
    Enum.reduce(Performance.timeline(), %{}, fn {began, kinds}, all ->
      kinds = kinds |> Enum.group_by(&series/1, &elem(&1, 1)) |> Map.new(&summed/1)

      Map.update(all, floored(began, stride), kinds, &together(&1, kinds))
    end)
  end

  defp together(some, more), do: Map.merge(some, more, fn _kind, a, b -> a + b end)

  defp series({:request, _took}), do: :page
  defp series({kind, _took}), do: kind

  defp summed({kind, times}), do: {kind, Enum.sum(times)}

  @doc "An axis up to the largest of some counts."
  @spec counts_axis(non_neg_integer()) :: %{top: pos_integer(), marks: [non_neg_integer()]}
  def counts_axis(most), do: axis(most, counts())

  @doc "An axis up to the longest of some times in microseconds."
  @spec times_axis(non_neg_integer()) :: %{top: pos_integer(), marks: [non_neg_integer()]}
  def times_axis(most), do: axis(most, @heights)

  defp axis(most, steps) do
    step = Enum.find(steps, List.last(steps), &(most / &1 <= 3))
    count = max(ceil(most / step), 1)
    %{top: step * count, marks: for(index <- 0..count, do: step * index)}
  end

  defp labels(first, whole, most) do
    apart = Enum.find(@labels, List.last(@labels), &(whole / &1 <= most))

    for second <- first..(first + whole)//(5 * @minute),
        at = Figures.local(second * 1_000),
        on_the?(at, apart) do
      %{
        at: Float.round((second - first) / whole * 100, 2),
        said: if(apart < 86_400, do: Calendar.strftime(at, "%H:%M"), else: day(at))
      }
    end
  end

  defp on_the?(at, apart) when apart <= 86_400 do
    {seconds, _micro} = at |> NaiveDateTime.to_time() |> Time.to_seconds_after_midnight()
    rem(seconds, apart) == 0
  end

  defp on_the?(at, apart) do
    on_the?(at, 86_400) and
      rem(Date.to_gregorian_days(NaiveDateTime.to_date(at)), div(apart, 86_400)) == 0
  end

  defp day(at), do: "#{at.day} #{Calendar.strftime(at, "%b")}"

  defp scans(first, whole, now) do
    from = first * 1_000
    length = whole * 1_000

    for {began, ended} <- Enum.sort(Performance.scans()), (ended || now) >= from do
      left = max(began - from, 0) / length * 100

      %{
        left: Float.round(left, 2),
        width: Float.round(((ended || now) - from) / length * 100 - left, 2)
      }
    end
  end

  @doc "Whether a library scan ran during a run."
  @spec during_scan?(Performance.run()) :: boolean()
  def during_scan?(run) do
    scanning?(run.began_at, run.began_at + div(run.took, 1_000))
  end

  defp scanning?(from, to) do
    Enum.any?(Performance.scans(), fn {began, ended} ->
      began <= to and (ended == nil or ended >= from)
    end)
  end

  @doc "How many runs fell in each doubling from a millisecond to four minutes, against the fullest."
  @spec small_histogram(Performance.spread()) :: [%{runs: non_neg_integer(), height: float()}]
  def small_histogram(spread) do
    held =
      Enum.reduce(spread, %{}, fn {slot, runs}, all ->
        doubling = slot |> div(4) |> max(@least_doubling) |> min(@least_doubling + @doublings - 1)
        Map.update(all, doubling, runs, &(&1 + runs))
      end)

    fullest = held |> Map.values() |> Enum.max()

    for doubling <- @least_doubling..(@least_doubling + @doublings - 1) do
      runs = Map.get(held, doubling, 0)
      %{runs: runs, height: Float.round(runs / fullest * 100, 1)}
    end
  end

  @doc "How many runs took how long, in at most a dozen bars, and where along them a time falls."
  @spec histogram(Performance.spread(), number()) :: map()
  def histogram(spread, marked) do
    {least, most} = spread |> Map.keys() |> Enum.min_max()
    size = Enum.find([1, 2, 4, 8, 16], &(div(most, &1) - div(least, &1) < @most_bins))
    first = div(least, size)
    last = div(most, size)

    bars =
      for bin <- first..last do
        {from, _} = Performance.bounds(bin * size)
        {_, until} = Performance.bounds(bin * size + size - 1)
        runs = Enum.sum(for slot <- (bin * size)..(bin * size + size - 1), do: spread[slot] || 0)
        %{from: from, until: until, middle: :math.sqrt(from * until), runs: runs}
      end

    place = :math.log2(max(marked, 1)) * 4 / size - first

    %{
      bars: bars,
      marked: Float.round(place / length(bars) * 100, 2),
      axis: axis(bars |> Enum.map(& &1.runs) |> Enum.max(), counts())
    }
  end

  defp counts, do: for(tens <- 0..8, step <- [1, 2, 5], do: step * Integer.pow(10, tens))

  @doc "The ticks along a run's length."
  @spec ticks(pos_integer()) :: [%{at: float(), took: non_neg_integer()}]
  def ticks(took) do
    step = Enum.find(@heights, List.last(@heights), &(took / &1 <= 4))
    for tick <- 0..trunc(took)//step, do: %{at: Float.round(tick / took * 100, 2), took: tick}
  end
end
