defmodule Pluteus.Findings.Causes do
  @moduledoc "The cause of each finding, read in the database by the grouping its kind has."

  import Ecto.Query

  alias Pluteus.Findings.Registry
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.Registry, as: IngestRegistry
  alias Pluteus.Storage

  defmacrop extension(path) do
    quote do
      fragment("lower(substring(? from '[^/][.]([^./]+)$'))", unquote(path))
    end
  end

  defmacrop stem(path) do
    quote do
      fragment("normalize(regexp_replace(?, '([^/])[.][^./]*$', '\\1'))", unquote(path))
    end
  end

  defmacrop filed_among(root, directories) do
    quote do
      fragment("lower(translate(?, '-_', '  ')) = ANY(?)", unquote(root), ^unquote(directories))
    end
  end

  defmacrop caused(l, cause, value, within, series \\ nil) do
    quote do
      %{
        id: unquote(l).id,
        kind: unquote(l).kind,
        season: fragment("? ->> 'season'", unquote(l).detail),
        recorded_at: unquote(l).recorded_at,
        set_aside_at: unquote(l).set_aside_at,
        set_aside_by: unquote(l).set_aside_by,
        inbox: unquote(l).inbox,
        root: unquote(l).root,
        path: unquote(l).path,
        cause: fragment("?::text", unquote(cause)),
        value: fragment("?::text", unquote(value)),
        within: fragment("?::text", unquote(within)),
        series: fragment("?::text", unquote(series))
      }
    end
  end

  @doc "Every finding of the kinds in a state, each with its cause, its group's key and where its file is."
  @spec of([String.t(), ...], Finding.state()) :: Ecto.Query.t()
  def of(kinds, state) do
    [first | rest] =
      for {rule, grouped} <- Registry.groupings(kinds) do
        from(f in Finding, where: f.kind in ^grouped)
        |> located(state)
        |> by(rule)
      end

    branches = Enum.reduce(rest, first, fn branch, union -> union_all(union, ^branch) end)

    read =
      from c in subquery(branches),
        select_merge: %{
          cause: fragment("CASE WHEN ? IS NULL THEN 'unread' ELSE ? END", c.value, c.cause),
          within: fragment("CASE WHEN ? IS NULL THEN ? ELSE ? END", c.value, c.root, c.within)
        }

    from c in subquery(read),
      select_merge: %{
        key: fragment("md5(jsonb_build_array(?, ?, ?)::text)", c.cause, c.value, c.within),
        folder:
          fragment(
            "coalesce(?, '') || ':' || CASE WHEN strpos(?, '/') = 0 THEN '.' ELSE regexp_replace(?, '/[^/]*$', '') END",
            c.root,
            c.path,
            c.path
          ),
        place: fragment("coalesce(?, '') || '/' || coalesce(?, '')", c.root, c.path)
      }
  end

  @doc "Findings in a state, each with the library, path and item of the file it is about."
  @spec located(Ecto.Queryable.t(), Finding.state()) :: Ecto.Query.t()
  def located(findings, state) do
    from f in Finding.in_state(findings, state),
      left_join: a in Acquisition,
      on: a.id == f.acquisition_id,
      left_lateral_join:
        c in fragment(
          """
          (SELECT held.id, held.root, held.inbox_path, held.digital_item_id
           FROM (SELECT a.id, a.root, a.inbox_path, a.digital_item_id, a.state
                 FROM acquisitions a WHERE a.digital_item_id = ?
                 UNION ALL
                 SELECT a.id, a.root, a.inbox_path, a.digital_item_id, a.state
                 FROM acquisitions a WHERE a.id = ? OR a.digital_item_id = ?
                 UNION ALL
                 SELECT a.id, a.root, a.inbox_path, a.digital_item_id, a.state
                 FROM digital_items d JOIN acquisitions a ON a.digital_item_id = d.id
                 WHERE d.manifestation_id =
                   coalesce((SELECT t.target_id FROM addresses t WHERE t.id = ?), ?)) held
           WHERE ? IS NULL
           ORDER BY held.state = 'placed' DESC, held.id
           LIMIT 1)
          """,
          f.digital_item_id,
          f.input_id,
          f.input_id,
          f.input_id,
          f.input_id,
          f.acquisition_id
        ),
      on: true,
      select: %{
        id: f.id,
        kind: f.kind,
        stage: f.stage,
        detail: f.detail,
        corpus: f.corpus,
        recorded_at: f.recorded_at,
        set_aside_at: f.set_aside_at,
        set_aside_by: f.set_aside_by,
        item: type(fragment("coalesce(?, ?)", a.digital_item_id, c.digital_item_id), Ecto.UUID),
        inbox:
          fragment(
            "coalesce(?, ?) IS NOT NULL AND coalesce(?, ?) IS NULL",
            a.id,
            c.id,
            a.root,
            c.root
          ),
        root:
          fragment(
            "coalesce(?, ?, CASE WHEN ? LIKE ? THEN split_part(?, ':', 2) END)",
            a.root,
            c.root,
            f.location,
            ^Storage.library_pattern(),
            f.location
          ),
        path:
          fragment(
            "coalesce(?, ?, CASE WHEN ? LIKE ? THEN substring(? from '^[^:]*:[^:]*:(.*)$') END)",
            a.inbox_path,
            c.inbox_path,
            f.location,
            ^Storage.library_pattern(),
            f.location
          )
      }
  end

  defp by(located, %{"by" => "format"} = rule) do
    formed =
      from l in subquery(located),
        select_merge: %{
          format:
            fragment(
              "coalesce(?::jsonb ->> (? ->> 'format'), ? ->> 'format_name', ? #>> '{bytes,format}')",
              ^IngestRegistry.format_names(),
              l.detail,
              l.detail,
              l.detail
            )
        }

    of_format(formed, rule["pictures_of"])
  end

  defp by(located, %{"by" => "extension"}) do
    from l in subquery(located),
      select: caused(l, "extension", extension(l.path), l.root)
  end

  defp by(located, %{"by" => "folder", "depth" => depth}) do
    foldered =
      from l in subquery(located),
        select_merge: %{
          top:
            fragment(
              "nullif(array_to_string((string_to_array(?, '/'))[1:least(?::int, array_length(string_to_array(?, '/'), 1) - 1)], '/'), '')",
              l.path,
              ^depth,
              l.path
            )
        }

    from l in subquery(foldered),
      select:
        caused(
          l,
          fragment(
            "CASE WHEN ? IS NOT NULL THEN 'folder' WHEN ? THEN 'inbox' ELSE 'library' END",
            l.top,
            l.inbox
          ),
          fragment("coalesce(?, CASE WHEN ? THEN 'inbox' ELSE ? END)", l.top, l.inbox, l.root),
          l.root
        )
  end

  defp by(located, %{"by" => "library"}) do
    from l in subquery(located),
      select:
        caused(
          l,
          fragment("CASE WHEN ? THEN 'inbox' ELSE 'library' END", l.inbox),
          fragment("CASE WHEN ? THEN 'inbox' ELSE ? END", l.inbox, l.root),
          l.root
        )
  end

  defp by(located, %{"by" => "series"}) do
    from l in subquery(located),
      left_lateral_join:
        s in fragment(
          """
          (SELECT p.whole_id::text AS id
           FROM digital_items d JOIN manifestation_parts p ON p.part_id = d.manifestation_id
           WHERE d.id = ?
           ORDER BY p.whole_id
           LIMIT 1)
          """,
          l.item
        ),
      on: true,
      select:
        caused(l, "series", fragment("coalesce(? ->> 'series', ?)", l.detail, s.id), nil, s.id)
  end

  defp by(located, %{"by" => "scheme"}) do
    from l in subquery(located),
      select: caused(l, "scheme", fragment("? ->> 'scheme'", l.detail), nil)
  end

  defp by(located, %{"by" => "joined"}) do
    from l in subquery(located),
      select:
        caused(
          l,
          "joined",
          fragment(
            "?::jsonb ->> (? #>> '{identifier,scheme}')",
            ^Registry.joined_by_scheme(),
            l.detail
          ),
          nil
        )
  end

  defp by(located, %{"by" => "stage"}) do
    from l in subquery(located), select: caused(l, "stage", l.stage, nil)
  end

  defp by(located, %{"by" => "corpus"}) do
    from l in subquery(located), select: caused(l, "corpus", l.corpus, nil)
  end

  defp by(located, %{"by" => "kind"}) do
    from l in subquery(located), select: caused(l, "kind", l.kind, nil)
  end

  defp of_format(formed, nil) do
    from l in subquery(formed),
      select:
        caused(
          l,
          fragment("CASE WHEN ? IS NULL THEN 'extension' ELSE 'format' END", l.format),
          fragment("coalesce(?, ?)", l.format, extension(l.path)),
          l.root
        )
  end

  defp of_format(formed, rule) do
    %{"media_class" => media_class, "categories" => categories, "filed_by_class" => filed_by} =
      rule

    directories = Enum.flat_map(categories, &IngestRegistry.directories_filing(filed_by, &1))

    book =
      from a in Acquisition,
        where: a.state == :placed and a.category in ^categories,
        where:
          fragment("coalesce(?, '')", a.root) ==
            fragment("coalesce(?, '')", parent_as(:picture).root),
        where: stem(a.inbox_path) == stem(parent_as(:picture).path),
        where: fragment("? ->> 'media_class'", parent_as(:picture).detail) == ^media_class,
        limit: 1,
        select: %{id: a.id}

    pictured =
      from l in subquery(formed),
        as: :picture,
        left_lateral_join: b in subquery(book),
        on: true,
        select_merge: %{
          picture:
            fragment(
              "CASE WHEN ? IS NOT NULL THEN 'picture_of_a_book' WHEN ? ->> 'media_class' = ? AND ? THEN 'picture_of_no_book' END",
              b.id,
              l.detail,
              ^media_class,
              filed_among(l.root, directories)
            )
        }

    from l in subquery(pictured),
      select:
        caused(
          l,
          fragment(
            "coalesce(?, CASE WHEN ? IS NULL THEN 'extension' ELSE 'format' END)",
            l.picture,
            l.format
          ),
          fragment("coalesce(?, ?, ?)", l.picture, l.format, extension(l.path)),
          l.root
        )
  end
end
