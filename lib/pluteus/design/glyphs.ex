defmodule Pluteus.Design.Glyphs do
  @moduledoc """
  The drawn glyphs (Annex A.8.6 and A.8.7), at all three of A.8.2's grids.

  A.8.7's sixteen. Six carry a category: the glyph identifies the category within its
  broad class (A.2.6). The rest are commands and conditions the base set has no mark for.

  ## Each grid states its own geometry

  A.8.5 makes reduction a re-expression rather than a scaling, so no grid here is derived
  from another. Each says what it is; `Pluteus.Design.Glyph` draws it as A.8.4 requires.

  The 24 grid is stroked and the 20 and 16 grids are filled (A.8.1). A knockout is a
  subpath wound the other way, not a second overlapping shape.

  ## The two pairs A.8.6 says need most care

  *scan* against `document-text`: the scanner bar crossing **beyond** the sheet's edges
  separates them. *audiobook* against `book-open`: the arc rising **clear of** the book's
  outer edge separates them.

  Whether either pair still reads apart at 16 px is a judgement under A.8.5, not a
  measurement.
  """

  alias Pluteus.Design.Glyph

  @doc """
  The glyphs this module draws.
  """
  @spec names() :: [String.t()]
  def names do
    ~w(audiobook comic-issue music-recording music-video scan video-game) ++
      ~w(previous next back-10 forward-30 shuffle repeat-one) ++
      ~w(captions audio-description face-tag integrity-overdue) ++
      Enum.map(markers(), fn {state, _contour, _field, _mark} -> "state-#{state}" end)
  end

  @doc """
  A.8.8's absence markers: one per state of spec-10 §5.2 except *held*.

  Three channels carry them. A broken contour means no person has established the state
  (§5.2). A knocked-out field means the state is settled and will not change.

  The interior mark carries no meaning of its own. Marks separate the states that share a
  contour and a field (A.8.8).

  *Held* has no marker (A.8.8). *Not yet examined* has a mark of its own, and the state
  may never be left unset.
  """
  @spec markers() :: [{String.t(), :solid | :dashed, :outline | :knocked, atom()}]
  def markers do
    [
      {"not-held", :dashed, :outline, :horizontal},
      {"not-yet-examined", :dashed, :outline, :ring},
      {"attempted-failed", :dashed, :outline, :slash},
      {"unknown", :dashed, :outline, :vertical},
      {"sought-not-found", :solid, :outline, :ring},
      {"known-unknowable", :solid, :knocked, :slash},
      {"known-absent", :solid, :knocked, :horizontal}
    ]
  end

  @doc """
  One glyph's parts at one grid, each named. A part holds a list of paths.
  """
  @spec parts(String.t(), pos_integer()) :: keyword([String.t()])
  def parts(name, box), do: draw(name, box)

  @doc """
  One glyph's path markup at one grid, ready to sit inside an `svg` element.

  At 24 each shape is its own path. At the filled grids all shapes are in one path, so
  the winding composes.
  """
  @spec paths(String.t(), pos_integer()) :: String.t()
  def paths(name, box) do
    parts = parts(name, box)

    if box == 24 do
      for {part, shapes} <- parts, shape <- shapes, into: "" do
        ~s(<path #{outline_attributes(part)} d="#{shape}"/>)
      end
    else
      drawings = for {_part, shapes} <- parts, shape <- shapes, do: shape

      ~s(<path d="#{Enum.join(drawings, " ")}"/>)
    end
  end

  # An `inked` part is filled rather than stroked (A.8.8's knocked-out field).
  defp outline_attributes(:inked), do: ~s(fill="currentColor" stroke="none")
  defp outline_attributes(_part), do: ~s(stroke-linecap="round")

  # ## scan — a sheet with a folded corner, crossed by a scanner bar (A.8.6)
  #
  # The bar crosses beyond both edges of the sheet, which separates this from
  # `document-text`. It overhangs proportionally further at 16 than at 24.
  defp draw("scan", 24) do
    [
      sheet: [Glyph.sheet(6, 3, 12, 18, 1.5, 4.5, 24)],
      bar: [Glyph.bar(4.5, 13.5, 19.5, 13.5, 3, 24)]
    ]
  end

  # At the solid grids the sheet is filled and the bar is one reversed subpath across it.
  # Inside the sheet the winding cancels, leaving a stripe; beyond the sheet the subpath
  # is filled under the nonzero rule.
  defp draw("scan", 20) do
    [
      sheet: [Glyph.sheet(5, 2.5, 10, 15, 1.25, 3.75, 20)],
      bar: [Glyph.bar(2.5, 11.25, 17.5, 11.25, 2.5, 20, reverse: true)]
    ]
  end

  defp draw("scan", 16) do
    [
      sheet: [Glyph.sheet(4, 2, 8, 12, 1, 3, 16)],
      bar: [Glyph.bar(2, 9, 14, 9, 2, 16, reverse: true)]
    ]
  end

  # ## music-recording — a disk: a centre hole and one groove (A.8.6)
  #
  # A.8.6 draws this rather than taking `musical-note`.
  #
  # The groove is deleted at 16 (A.8.5). The centre hole is kept at every grid.
  defp draw("music-recording", 24) do
    [
      disk: [Glyph.circle(12, 12, 9, 24)],
      groove: [Glyph.circle(12, 12, 5.25, 24)],
      hole: [Glyph.circle(12, 12, 1.5, 24)]
    ]
  end

  defp draw("music-recording", 20) do
    [
      disk: [
        Enum.join(
          [
            Glyph.circle(10, 10, 7.5, 20),
            Glyph.circle(10, 10, 4.5, 20, reverse: true),
            Glyph.circle(10, 10, 3.5, 20),
            Glyph.circle(10, 10, 1.75, 20, reverse: true)
          ],
          " "
        )
      ]
    ]
  end

  defp draw("music-recording", 16) do
    [
      disk: [
        Glyph.ribbon(Glyph.circle(8, 8, 6, 16), Glyph.circle(8, 8, 1.5, 16, reverse: true))
      ]
    ]
  end

  # ## music-video — a screen with a disk at its centre (A.8.6)
  #
  # A disk with its centre hole, `music-recording`'s motif, on a screen with no stand,
  # which separates it from `tv`. At the filled grids the screen is filled and a ring
  # knocked out of it sets the disk apart. The disk and its hole grow as a share of the
  # box as the grid shrinks (A.8.5), so the hole stays open at 16.
  defp draw("music-video", 24) do
    [
      screen: [Glyph.rect(2.25, 3.75, 19.5, 16.5, 1.875, 24)],
      disk: [Glyph.circle(12, 12, 4.5, 24)],
      hole: [Glyph.circle(12, 12, 1.5, 24)]
    ]
  end

  defp draw("music-video", 20) do
    [
      screen: [
        Enum.join(
          [
            Glyph.rect(1.75, 3, 16.5, 14, 1.75, 20),
            Glyph.circle(10, 10, 5.5, 20, reverse: true),
            Glyph.circle(10, 10, 4, 20),
            Glyph.circle(10, 10, 1.5, 20, reverse: true)
          ],
          " "
        )
      ]
    ]
  end

  defp draw("music-video", 16) do
    [
      screen: [
        Enum.join(
          [
            Glyph.rect(1, 2, 14, 12, 1.5, 16),
            Glyph.circle(8, 8, 4.5, 16, reverse: true),
            Glyph.circle(8, 8, 3.25, 16),
            Glyph.circle(8, 8, 1.25, 16, reverse: true)
          ],
          " "
        )
      ]
    ]
  end

  # ## comic-issue — a page of unequal panels: one wide above, two below (A.8.6)
  #
  # A divider becomes knocked-out frames (A.8.5). At 24 the panels are outlines; at the
  # filled grids the panels are punched out of the page.
  defp draw("comic-issue", 24) do
    [
      panels: [
        Glyph.rect(3, 3, 18, 7.5, 1.5, 24),
        Glyph.rect(3, 12, 8.25, 9, 1.5, 24),
        Glyph.rect(12.75, 12, 8.25, 9, 1.5, 24)
      ]
    ]
  end

  defp draw("comic-issue", 20) do
    [
      page: [
        Enum.join(
          [
            Glyph.rect(2.5, 2.5, 15, 15, 1.5, 20),
            Glyph.rect(4, 4, 12, 5.25, 0.75, 20, reverse: true),
            Glyph.rect(4, 10.75, 5.25, 5.25, 0.75, 20, reverse: true),
            Glyph.rect(10.75, 10.75, 5.25, 5.25, 0.75, 20, reverse: true)
          ],
          " "
        )
      ]
    ]
  end

  defp draw("comic-issue", 16) do
    [
      page: [
        Enum.join(
          [
            Glyph.rect(2, 2, 12, 12, 1.25, 16),
            Glyph.rect(3.25, 3.25, 9.5, 4, 0.5, 16, reverse: true),
            Glyph.rect(3.25, 8.5, 4, 4.25, 0.5, 16, reverse: true),
            Glyph.rect(8.5, 8.5, 4.25, 4.25, 0.5, 16, reverse: true)
          ],
          " "
        )
      ]
    ]
  end

  # ## video-game — a gamepad: a body with a directional cross and two buttons (A.8.6)
  #
  # The cross is one polygon.
  defp draw("video-game", 24) do
    [
      body: [Glyph.rect(2.25, 7.5, 19.5, 9, 4.5, 24)],
      cross: [Glyph.plus(7.875, 12, 2.625, 0.75, 24)],
      buttons: [Glyph.circle(15.75, 10.5, 1.125, 24), Glyph.circle(18.375, 13.5, 1.125, 24)]
    ]
  end

  defp draw("video-game", 20) do
    [
      pad: [
        Enum.join(
          [
            Glyph.rect(1.75, 6.25, 16.5, 7.5, 3.75, 20),
            Glyph.plus(6.25, 10, 2.5, 0.75, 20, reverse: true),
            Glyph.circle(12.75, 8.5, 1, 20, reverse: true),
            Glyph.circle(15.5, 11.5, 1, 20, reverse: true)
          ],
          " "
        )
      ]
    ]
  end

  defp draw("video-game", 16) do
    [
      pad: [
        Enum.join(
          [
            Glyph.rect(1, 4.5, 14, 7, 3.5, 16),
            Glyph.plus(5, 8, 2.25, 0.75, 16, reverse: true),
            Glyph.circle(10.25, 6.75, 1, 16, reverse: true),
            Glyph.circle(12.5, 9.25, 1, 16, reverse: true)
          ],
          " "
        )
      ]
    ]
  end

  # ## audiobook — an open book with one sound arc rising clear of its outer edge (A.8.6)
  #
  # The arc sits outside the book's silhouette. At 16 the pages become one knocked-out
  # region and the arcs reduce from two to one (A.8.5).
  defp draw("audiobook", 24) do
    [
      book: [
        Glyph.rect(2.25, 6, 5.625, 12, 1.125, 24),
        Glyph.rect(8.625, 6, 5.625, 12, 1.125, 24)
      ],
      arcs: [
        Glyph.arc_between(14.25, 12, 3.375, -1.0472, 1.0472),
        Glyph.arc_between(14.25, 12, 6, -1.0472, 1.0472)
      ]
    ]
  end

  # At the solid grids the book is a filled silhouette with its gutter knocked out (A.8.2).
  defp draw("audiobook", 20) do
    [
      book: [
        Glyph.rect(1.5, 5, 10, 10, 1, 20),
        Glyph.rect(5.875, 5, 1.25, 10, 0.25, 20, reverse: true)
      ],
      arcs: [
        Glyph.wave(11.5, 10, 2.75, 1.5, -0.9599, 0.9599),
        Glyph.wave(11.5, 10, 5, 1.5, -0.9599, 0.9599)
      ]
    ]
  end

  defp draw("audiobook", 16) do
    [
      book: [
        Glyph.rect(1.5, 4, 7.5, 8, 0.75, 16),
        Glyph.rect(4.625, 4, 1.25, 8, 0.25, 16, reverse: true)
      ],
      arcs: [Glyph.wave(9.25, 8, 3, 1.5, -0.9599, 0.9599)]
    ]
  end

  # ## previous and next — a step, which is a different command from a scan (A.8.7)
  #
  # `backward` and `forward` in the base set are scans. A step moves by one; the bar
  # against the triangle's flat side marks where travel stops.
  defp draw("previous", 24) do
    [
      head: [Glyph.polygon([{7.5, 12, 1.125}, {19.5, 6, 0.75}, {19.5, 18, 0.75}], 24)],
      stop: [Glyph.bar(4.5, 6.75, 4.5, 17.25, 1.5, 24)]
    ]
  end

  defp draw("previous", 20) do
    [
      head: [Glyph.polygon([{6.25, 10, 1}, {16.25, 5, 0.5}, {16.25, 15, 0.5}], 20)],
      stop: [Glyph.bar(3.75, 5.75, 3.75, 14.25, 1.5, 20)]
    ]
  end

  defp draw("previous", 16) do
    [
      head: [Glyph.polygon([{5, 8, 0.75}, {13, 4, 0.5}, {13, 12, 0.5}], 16)],
      stop: [Glyph.bar(3, 4.75, 3, 11.25, 1.5, 16)]
    ]
  end

  defp draw("next", 24) do
    [
      head: [Glyph.polygon([{16.5, 12, 1.125}, {4.5, 18, 0.75}, {4.5, 6, 0.75}], 24)],
      stop: [Glyph.bar(19.5, 6.75, 19.5, 17.25, 1.5, 24)]
    ]
  end

  defp draw("next", 20) do
    [
      head: [Glyph.polygon([{13.75, 10, 1}, {3.75, 15, 0.5}, {3.75, 5, 0.5}], 20)],
      stop: [Glyph.bar(16.25, 5.75, 16.25, 14.25, 1.5, 20)]
    ]
  end

  defp draw("next", 16) do
    [
      head: [Glyph.polygon([{11, 8, 0.75}, {3, 12, 0.5}, {3, 4, 0.5}], 16)],
      stop: [Glyph.bar(13, 4.75, 13, 11.25, 1.5, 16)]
    ]
  end

  # ## back-10 and forward-30 — a seek by interval (A.8.7)
  #
  # Below 24 px the numeral is absent, and the interval appears in the label and the
  # accessible name (A.8.5).
  #
  # The numerals are strokes (A.8.4). A one is a bar, a zero a ring, a three two stacked
  # arcs.
  defp draw("back-10", 24) do
    [
      loop: [Glyph.arc_between(12, 12, 8.25, 5.236, 10.472)],
      head: [Glyph.polygon([{2.625, 4.5, 0.75}, {8.25, 1.875, 0.75}, {8.25, 7.125, 0.75}], 24)],
      interval: [
        Glyph.bar(10.125, 11.25, 10.125, 15.75, 1.5, 24),
        Glyph.circle(15.375, 13.5, 2.25, 24)
      ]
    ]
  end

  defp draw("back-10", 20) do
    [
      loop: [Glyph.wave(10, 10, 6.5, 2, 5.236, 10.472)],
      head: [Glyph.polygon([{2, 4, 0.5}, {7, 1.5, 0.5}, {7, 6.5, 0.5}], 20)]
    ]
  end

  defp draw("back-10", 16) do
    [
      loop: [Glyph.wave(8, 8, 5, 2, 5.236, 10.472)],
      head: [Glyph.polygon([{1.5, 3.25, 0.5}, {5.75, 1.25, 0.5}, {5.75, 5.25, 0.5}], 16)]
    ]
  end

  defp draw("forward-30", 24) do
    [
      loop: [Glyph.arc_between(12, 12, 8.25, 5.236, 10.472)],
      head: [Glyph.polygon([{21.375, 4.5, 0.75}, {15.75, 7.125, 0.75}, {15.75, 1.875, 0.75}], 24)],
      interval: [
        Glyph.arc_between(10.5, 11.625, 1.875, -1.885, 1.885),
        Glyph.arc_between(10.5, 15, 1.875, -1.885, 1.885),
        Glyph.circle(15.75, 13.5, 2.25, 24)
      ]
    ]
  end

  defp draw("forward-30", 20) do
    [
      loop: [Glyph.wave(10, 10, 6.5, 2, 5.236, 10.472)],
      head: [Glyph.polygon([{18, 4, 0.5}, {13, 6.5, 0.5}, {13, 1.5, 0.5}], 20)]
    ]
  end

  defp draw("forward-30", 16) do
    [
      loop: [Glyph.wave(8, 8, 5, 2, 5.236, 10.472)],
      head: [Glyph.polygon([{14.5, 3.25, 0.5}, {10.25, 5.25, 0.5}, {10.25, 1.25, 0.5}], 16)]
    ]
  end

  # ## shuffle — two paths that cross (A.8.7)
  #
  # `arrows-right-left` means swap. A shuffle is one path taking two routes: the two bars
  # cross, and both arrowheads point the same way.
  defp draw("shuffle", 24) do
    [
      paths: [
        Glyph.bar(3.75, 7.5, 16.5, 16.5, 1.5, 24),
        Glyph.bar(3.75, 16.5, 16.5, 7.5, 1.5, 24)
      ],
      heads: [
        Glyph.polygon([{20.25, 7.5, 0.75}, {15, 4.875, 0.75}, {15.75, 10.5, 0.75}], 24),
        Glyph.polygon([{20.25, 16.5, 0.75}, {15.75, 13.5, 0.75}, {15, 19.125, 0.75}], 24)
      ]
    ]
  end

  defp draw("shuffle", 20) do
    [
      paths: [
        Glyph.bar(3, 6.25, 13.5, 13.75, 1.5, 20),
        Glyph.bar(3, 13.75, 13.5, 6.25, 1.5, 20)
      ],
      heads: [
        Glyph.polygon([{17, 6.25, 0.5}, {12.75, 4, 0.5}, {13.25, 8.75, 0.5}], 20),
        Glyph.polygon([{17, 13.75, 0.5}, {13.25, 11.25, 0.5}, {12.75, 16, 0.5}], 20)
      ]
    ]
  end

  defp draw("shuffle", 16) do
    [
      paths: [
        Glyph.bar(2.5, 5, 10.5, 11, 1.5, 16),
        Glyph.bar(2.5, 11, 10.5, 5, 1.5, 16)
      ],
      heads: [
        Glyph.polygon([{13.5, 5, 0.5}, {10, 3.25, 0.5}, {10.5, 7, 0.5}], 16),
        Glyph.polygon([{13.5, 11, 0.5}, {10.5, 9, 0.5}, {10, 12.75, 0.5}], 16)
      ]
    ]
  end

  # ## repeat-one — a loop with a count (A.8.7)
  #
  # The rounded square is the base set's repeat-all; the numeral narrows it to one.
  defp draw("repeat-one", 24) do
    [
      loop: [Glyph.rect(4.5, 4.5, 15, 15, 3.75, 24)],
      head: [Glyph.polygon([{19.5, 2.25, 0.75}, {19.5, 6.75, 0.75}, {15.75, 4.5, 0.75}], 24)],
      count: [Glyph.bar(12, 9.75, 12, 14.25, 1.5, 24)]
    ]
  end

  defp draw("repeat-one", 20) do
    [
      loop: [
        Glyph.rect(3.75, 3.75, 12.5, 12.5, 3, 20),
        Glyph.rect(5.25, 5.25, 9.5, 9.5, 1.5, 20, reverse: true)
      ],
      head: [Glyph.polygon([{16.25, 1.75, 0.5}, {16.25, 5.75, 0.5}, {13, 3.75, 0.5}], 20)],
      count: [Glyph.bar(10, 7.75, 10, 12.25, 1.5, 20)]
    ]
  end

  defp draw("repeat-one", 16) do
    [
      loop: [
        Glyph.rect(3, 3, 10, 10, 2.5, 16),
        Glyph.rect(4.5, 4.5, 7, 7, 1.25, 16, reverse: true)
      ],
      head: [Glyph.polygon([{13, 1.25, 0.5}, {13, 4.75, 0.5}, {10.25, 3, 0.5}], 16)],
      count: [Glyph.bar(8, 6.25, 8, 9.75, 1.5, 16)]
    ]
  end

  # ## captions — CC in a field (A.8.7)
  #
  # A.8.7: "a C is the one letterform that survives 16: an open arc with no counter".
  # At the filled grids the letters are knocked out of the field.
  defp draw("captions", 24) do
    [
      field: [Glyph.rect(2.25, 5.25, 19.5, 13.5, 2.25, 24)],
      letters: [
        Glyph.arc_between(9, 12, 2.625, 0.7854, 5.4978),
        Glyph.arc_between(15.75, 12, 2.625, 0.7854, 5.4978)
      ]
    ]
  end

  defp draw("captions", 20) do
    [
      field: [Glyph.rect(1.75, 4.5, 16.5, 11, 2, 20)],
      letters: [
        Glyph.wave(7.25, 10, 2.25, 1.5, 0.7854, 5.4978, reverse: true),
        Glyph.wave(13, 10, 2.25, 1.5, 0.7854, 5.4978, reverse: true)
      ]
    ]
  end

  defp draw("captions", 16) do
    [
      field: [Glyph.rect(1, 3.5, 14, 9, 1.75, 16)],
      letters: [
        Glyph.wave(5.75, 8, 2, 1.5, 0.7854, 5.4978, reverse: true),
        Glyph.wave(10.5, 8, 2, 1.5, 0.7854, 5.4978, reverse: true)
      ]
    ]
  end

  # ## audio-description — sound coming off a point inside the picture (A.8.7)
  #
  # A.8.7: an A is two diagonals and a crossbar, so this is not letters. The arcs reduce
  # in count at 16 (A.8.5).
  defp draw("audio-description", 24) do
    [
      field: [Glyph.rect(2.25, 4.5, 19.5, 15, 1.875, 24)],
      point: [Glyph.circle(8.25, 12, 1.5, 24)],
      sound: [
        Glyph.arc_between(8.25, 12, 4.5, -1.0472, 1.0472),
        Glyph.arc_between(8.25, 12, 7.125, -1.0472, 1.0472)
      ]
    ]
  end

  defp draw("audio-description", 20) do
    [
      field: [
        Glyph.rect(1.75, 3.75, 16.5, 12.5, 1.75, 20),
        Glyph.circle(6.5, 10, 1.25, 20, reverse: true),
        Glyph.wave(6.5, 10, 3.75, 1.5, -1.0472, 1.0472, reverse: true),
        Glyph.wave(6.5, 10, 6.25, 1.5, -1.0472, 1.0472, reverse: true)
      ]
    ]
  end

  defp draw("audio-description", 16) do
    [
      field: [
        Glyph.rect(1, 3, 14, 10, 1.5, 16),
        Glyph.circle(5.25, 8, 1, 16, reverse: true),
        Glyph.wave(5.25, 8, 3.5, 1.5, -1.0472, 1.0472, reverse: true)
      ]
    ]
  end

  # ## face-tag — a person in a frame, not a point (A.8.7)
  #
  # The person is the glyph; the frame marks a region of a picture.
  defp draw("face-tag", 24) do
    [
      frame: [Glyph.rect(2.25, 2.25, 19.5, 19.5, 2.25, 24)],
      head: [Glyph.circle(12, 9.375, 2.625, 24)],
      shoulders: [Glyph.arc_between(12, 19.5, 4.875, 3.4034, 6.0214)]
    ]
  end

  defp draw("face-tag", 20) do
    [
      frame: [
        Glyph.rect(1.75, 1.75, 16.5, 16.5, 2, 20),
        Glyph.circle(10, 7.75, 2.25, 20, reverse: true),
        Glyph.wave(10, 16.25, 4.25, 1.5, 3.4034, 6.0214, reverse: true)
      ]
    ]
  end

  defp draw("face-tag", 16) do
    [
      frame: [
        Glyph.rect(1, 1, 14, 14, 1.75, 16),
        Glyph.circle(8, 6.25, 2, 16, reverse: true),
        Glyph.wave(8, 13.5, 3.75, 1.5, 3.4034, 6.0214, reverse: true)
      ]
    ]
  end

  # ## integrity-overdue — the state between checked and failed (A.8.7)
  #
  # A question mark does not survive as the interior mark, and A.8.5 names *pending* as the
  # more accurate word. The mark is an ellipsis of three marks: zero-length segments at 24
  # (A.8.4), knocked out of the shield at the filled grids.
  defp draw("integrity-overdue", 24) do
    [
      shield: [
        Glyph.polygon(
          [
            {12, 2.25, 1.125},
            {20.25, 5.25, 1.5},
            {20.25, 11.25, 0.375},
            {12, 21.375, 1.5},
            {3.75, 11.25, 0.375},
            {3.75, 5.25, 1.5}
          ],
          24
        )
      ],
      pending: [Glyph.dot(8.25, 10.5), Glyph.dot(12, 10.5), Glyph.dot(15.75, 10.5)]
    ]
  end

  defp draw("integrity-overdue", 20) do
    [
      shield: [
        Glyph.polygon(
          [
            {10, 1.75, 1},
            {16.75, 4.25, 1.25},
            {16.75, 9.25, 0.25},
            {10, 17.75, 1.25},
            {3.25, 9.25, 0.25},
            {3.25, 4.25, 1.25}
          ],
          20
        ),
        Glyph.circle(6.75, 8.5, 0.75, 20, reverse: true),
        Glyph.circle(10, 8.5, 0.75, 20, reverse: true),
        Glyph.circle(13.25, 8.5, 0.75, 20, reverse: true)
      ]
    ]
  end

  defp draw("integrity-overdue", 16) do
    [
      shield: [
        Glyph.polygon(
          [
            {8, 1.5, 0.75},
            {13.5, 3.5, 1},
            {13.5, 7.5, 0.25},
            {8, 14.25, 1},
            {2.5, 7.5, 0.25},
            {2.5, 3.5, 1}
          ],
          16
        ),
        Glyph.circle(5.25, 6.75, 0.75, 16, reverse: true),
        Glyph.circle(8, 6.75, 0.75, 16, reverse: true),
        Glyph.circle(10.75, 6.75, 0.75, 16, reverse: true)
      ]
    ]
  end

  # ## A.8.8's absence markers
  #
  # A badge carrying three channels.
  #
  # A knocked-out field is inked and its mark is the hole. On the outline grid that part is
  # filled and the rest is stroked.
  defp draw("state-" <> state, box) do
    {_state, contour, field, mark} =
      Enum.find(markers(), fn {name, _c, _f, _m} -> name == state end)

    {cx, cy, r} = badge(box)

    case field do
      :outline ->
        [contour: contour(contour, cx, cy, r, box), mark: [mark(mark, cx, cy, box, [])]]

      :knocked ->
        [
          inked: [
            Enum.join([Glyph.circle(cx, cy, r, box), mark(mark, cx, cy, box, reverse: true)], " ")
          ]
        ]
    end
  end

  # The badge, sized so its interior holds A.8.8's 8×8 mark clear of the contour.
  defp badge(24), do: {12, 12, 10.5}
  defp badge(20), do: {10, 10, 8.75}
  defp badge(16), do: {8, 8, 7}

  defp contour(:solid, cx, cy, r, 24), do: [Glyph.circle(cx, cy, r, 24)]

  defp contour(:solid, cx, cy, r, box) do
    [
      Glyph.ribbon(
        Glyph.circle(cx, cy, r, box),
        Glyph.circle(cx, cy, r - 1.5, box, reverse: true)
      )
    ]
  end

  # Four arcs of sixty degrees on a quarter pitch, drawn as arcs. A dash array has no
  # effect on a filled grid.
  defp contour(:dashed, cx, cy, r, box) do
    for segment <- 0..3 do
      from = segment * 1.5708 + 0.2618
      to = from + 1.0472

      if box == 24,
        do: Glyph.arc_between(cx, cy, r, from, to),
        else: Glyph.wave(cx, cy, r - 0.75, 1.5, from, to)
    end
  end

  # At 16 the ring's counter closes, so the ring is restated as a solid region (A.8.5).
  defp mark(:ring, cx, cy, 16, opts), do: Glyph.circle(cx, cy, 1, 16, opts)
  defp mark(:ring, cx, cy, 24, opts), do: Glyph.circle(cx, cy, mark_extent(24) / 2, 24, opts)

  defp mark(:ring, cx, cy, box, opts) do
    r = mark_extent(box) / 2

    Glyph.ribbon(
      Glyph.circle(cx, cy, r, box, opts),
      Glyph.circle(cx, cy, r - 1.5, box, reverse: !opts[:reverse])
    )
  end

  defp mark(:vertical, cx, cy, box, opts) do
    half = mark_extent(box) / 2
    Glyph.bar(cx, cy - half, cx, cy + half, mark_weight(box), box, opts)
  end

  defp mark(:horizontal, cx, cy, box, opts) do
    half = mark_extent(box) / 2
    Glyph.bar(cx - half, cy, cx + half, cy, mark_weight(box), box, opts)
  end

  defp mark(:slash, cx, cy, box, opts) do
    reach = mark_extent(box) / 2 * 0.7071
    Glyph.bar(cx - reach, cy + reach, cx + reach, cy - reach, mark_weight(box), box, opts)
  end

  defp mark_extent(24), do: 7.5
  defp mark_extent(20), do: 6.5
  defp mark_extent(16), do: 5.5

  defp mark_weight(24), do: 2.25
  defp mark_weight(20), do: 2
  defp mark_weight(16), do: 1.5
end
