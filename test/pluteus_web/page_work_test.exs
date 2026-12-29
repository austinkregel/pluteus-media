defmodule PluteusWeb.PageWorkTest do
  @moduledoc "How the rows a page has the database read grow with the library."

  use PluteusWeb.ConnCase, async: false

  alias Pluteus.Catalog
  alias Pluteus.Catalog.Measurement
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Credits
  alias Pluteus.Ingest.Place
  alias Pluteus.Repo

  @moduletag timeout: 180_000

  @pages [
    "/everything",
    "/everything?category=album",
    "/everything?category=album&decade=1900",
    "/recently-added",
    "/search?q=letter"
  ]

  @smaller 80
  @growth 4
  @slack 1.3
  @repeated_for_each_row 20

  setup %{conn: conn} do
    for plan <- ~w(enable_seqscan enable_bitmapscan), do: Repo.query!("SET LOCAL #{plan} = off")

    %{conn: conn |> signed_in_as(a_subject()) |> on_a_surface()}
  end

  test "in a library four times the size, a page reads at most four times the rows, " <>
         "and what it asks once for each listed row reads no more than before",
       %{conn: conn} do
    holdings(1..@smaller)
    smaller = Map.new(@pages, &{&1, work_of(conn, &1)})

    holdings((@smaller + 1)..(@smaller * @growth))
    larger = Map.new(@pages, &{&1, work_of(conn, &1)})

    for page <- @pages do
      before = total(smaller[page])
      now = total(larger[page])

      assert now <= before * @growth * @slack,
             "#{page} read #{before} rows over #{@smaller} holdings and #{now} over " <>
               "#{@smaller * @growth}, most of them in\n#{heaviest(larger[page])}"

      for {query, readings} <- larger[page], length(readings) >= @repeated_for_each_row do
        assert mean(readings) <= mean(Map.fetch!(smaller[page], query)) * @slack + 1,
               "#{page} asked this #{length(readings)} times, reading " <>
                 "#{mean(Map.fetch!(smaller[page], query))} rows each over #{@smaller} holdings " <>
                 "and #{mean(readings)} over #{@smaller * @growth}\n#{query}"
      end
    end
  end

  defp work_of(conn, page) do
    Repo.query!("ANALYZE")

    page
    |> asked_by(conn)
    |> Enum.filter(fn {query, _params} -> query =~ ~r/\A(SELECT|WITH)\b/ end)
    |> Enum.group_by(&elem(&1, 0), fn {query, params} -> rows_read(query, params) end)
  end

  defp asked_by(page, conn) do
    handler = "page-work-#{System.unique_integer([:positive])}"
    collector = self()

    :telemetry.attach(
      handler,
      [:pluteus, :repo, :query],
      fn _event, _measurements, asked, _config ->
        send(collector, {handler, asked.query, asked.params})
      end,
      nil
    )

    assert conn |> get(page) |> html_response(200)
    :telemetry.detach(handler)

    drain(handler, [])
  end

  defp drain(handler, seen) do
    receive do
      {^handler, query, params} -> drain(handler, [{query, params} | seen])
    after
      0 -> Enum.reverse(seen)
    end
  end

  defp rows_read(query, params) do
    %{rows: [[[%{"Plan" => plan}]]]} =
      Repo.query!("EXPLAIN (ANALYZE, TIMING OFF, FORMAT JSON) " <> query, params)

    rows_of(plan)
  end

  defp rows_of(node) do
    each =
      node["Actual Rows"] + Map.get(node, "Rows Removed by Filter", 0) +
        Map.get(node, "Rows Removed by Join Filter", 0) +
        Map.get(node, "Rows Removed by Index Recheck", 0)

    each * node["Actual Loops"] +
      (node |> Map.get("Plans", []) |> Enum.map(&rows_of/1) |> Enum.sum())
  end

  defp total(work), do: work |> Map.values() |> List.flatten() |> Enum.sum()

  defp mean(readings), do: Enum.sum(readings) / length(readings)

  defp heaviest(work) do
    {query, _readings} = Enum.max_by(work, fn {_query, readings} -> Enum.sum(readings) end)
    query
  end

  defp holdings(numbers) do
    for number <- numbers do
      name = "Letter #{number}"
      {:ok, %{work: work, manifestation: edition}} = Catalog.create_work(name)

      {:ok, _} =
        Catalog.categorize(work.id, Place.category_scheme(), category(number), :automatic)

      Credits.record({:work, work.id}, :artist, [{"Artist #{number}", nil}])
      issued(edition.id, 1900 + rem(number, 100))
      held(edition.id, name)
    end
  end

  defp category(number), do: Enum.at(~w(album film photograph document), rem(number, 4))

  defp issued(edition_id, year) do
    {:ok, %{res: span}} =
      Catalog.create_named_res(:time_span, %{nomen_string: "#{year}", provenance: :automatic})

    {:ok, _} =
      Catalog.associate(
        edition_id,
        span.id,
        "time-of-publication-or-manufacture",
        :automatic
      )
  end

  defp held(edition_id, name) do
    location = "library:library/#{name}.flac"
    {:ok, %{digital_item: item}} = Catalog.create_digital_item(edition_id, name)

    {:ok, %{asset: asset}} =
      Catalog.create_asset(
        item.id,
        %{
          location: location,
          essence: :lossless,
          verification_interval_seconds: 90 * 86_400,
          roles: [%{role_class: :acquired, role: "original-scan"}],
          measurement: %Measurement{
            location: location,
            size: 1_000,
            digest: nil,
            digest_algorithm: nil,
            format: "fmt/279"
          }
        },
        name
      )

    Repo.insert!(%Acquisition{
      id: asset.id,
      root: "library",
      inbox_path: "#{name}.flac",
      inbox_directory: ".",
      location: location,
      state: :placed,
      size: 1_000,
      sample: "sample #{name}",
      mtime: 1,
      format: "fmt/279",
      essence: :lossless,
      media_class: :audio,
      container_tags: %{},
      digital_item_id: item.id,
      missing_since: DateTime.utc_now()
    })
  end
end
