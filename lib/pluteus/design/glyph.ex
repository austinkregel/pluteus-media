defmodule Pluteus.Design.Glyph do
  @moduledoc "The geometry a drawn glyph is built from, on the grids of the design language."

  @atoms %{24 => 0.375, 20 => 0.25, 16 => 0.25}

  @doc "The radius atom for a grid."
  @spec atom(pos_integer()) :: float()
  def atom(box), do: Map.fetch!(@atoms, box)

  @doc "Snaps a radius to its grid's atom."
  @spec snap(number(), pos_integer()) :: float()
  def snap(radius, box) do
    atom = atom(box)

    (radius / atom) |> Float.round() |> Kernel.*(atom) |> Float.round(4)
  end

  @doc "A rounded rectangle, clockwise, or counter-clockwise as a hole."
  @spec rect(number(), number(), number(), number(), number(), pos_integer(), keyword()) ::
          String.t()
  def rect(x, y, width, height, radius, box, opts \\ []) do
    r = radius |> snap(box) |> min(min(width, height) / 2)

    if opts[:reverse] do
      join([
        move(x + r, y),
        arc(r, 0, x, y + r),
        line(x, y + height - r),
        arc(r, 0, x + r, y + height),
        line(x + width - r, y + height),
        arc(r, 0, x + width, y + height - r),
        line(x + width, y + r),
        arc(r, 0, x + width - r, y),
        "Z"
      ])
    else
      join([
        move(x + r, y),
        line(x + width - r, y),
        arc(r, 1, x + width, y + r),
        line(x + width, y + height - r),
        arc(r, 1, x + width - r, y + height),
        line(x + r, y + height),
        arc(r, 1, x, y + height - r),
        line(x, y + r),
        arc(r, 1, x + r, y),
        "Z"
      ])
    end
  end

  @doc "A circle, clockwise, or counter-clockwise as a hole."
  @spec circle(number(), number(), number(), pos_integer(), keyword()) :: String.t()
  def circle(cx, cy, radius, box, opts \\ []) do
    r = snap(radius, box)
    sweep = if opts[:reverse], do: 0, else: 1

    join([
      move(cx - r, cy),
      arc(r, sweep, cx + r, cy),
      arc(r, sweep, cx - r, cy),
      "Z"
    ])
  end

  @doc "A bar of thickness between two points, as a closed stadium."
  @spec bar(number(), number(), number(), number(), number(), pos_integer(), keyword()) ::
          String.t()
  def bar(x1, y1, x2, y2, thickness, box, opts \\ []) do
    half = thickness / 2

    cond do
      y1 == y2 -> rect(min(x1, x2), y1 - half, abs(x2 - x1), thickness, half, box, opts)
      x1 == x2 -> rect(x1 - half, min(y1, y2), thickness, abs(y2 - y1), half, box, opts)
      true -> stadium(x1, y1, x2, y2, half, box, opts)
    end
  end

  defp stadium(x1, y1, x2, y2, half, box, opts) do
    r = snap(half, box)
    {ux, uy} = unit(x2 - x1, y2 - y1)
    {nx, ny} = {-uy * r, ux * r}

    corners = [
      {x1 - nx, y1 - ny},
      {x2 - nx, y2 - ny},
      {x2 + nx, y2 + ny},
      {x1 + nx, y1 + ny}
    ]

    [{ax, ay}, {bx, by}, {cx, cy}, {dx, dy}] =
      if opts[:reverse], do: Enum.reverse(corners), else: corners

    sweep = if opts[:reverse], do: 0, else: 1

    join([
      move(ax, ay),
      line(bx, by),
      arc(r, sweep, cx, cy),
      line(dx, dy),
      arc(r, sweep, ax, ay),
      "Z"
    ])
  end

  @doc "A dot: a zero-length segment that a round cap renders as a dot."
  @spec dot(number(), number()) :: String.t()
  def dot(x, y), do: join([move(x, y), "h.008v.008h-.008Z"])

  @doc "The ribbon form of a closed outline: an outer shape and an inner shape."
  @spec ribbon(String.t(), String.t()) :: String.t()
  def ribbon(outer, inner), do: outer <> " " <> inner

  @doc "A rounded rectangle inset by by, as the inner edge of a ribbon."
  @spec inset(number(), number(), number(), number(), number(), number(), pos_integer()) ::
          String.t()
  def inset(x, y, width, height, radius, by, box) do
    rect(
      x + by,
      y + by,
      width - 2 * by,
      height - 2 * by,
      max(snap(radius, box) - by, atom(box)),
      box,
      reverse: true
    )
  end

  @doc "A closed polygon whose every vertex carries an authored arc."
  @spec polygon([{number(), number(), number()}], pos_integer(), keyword()) :: String.t()
  def polygon(points, box, opts \\ []) do
    points = if opts[:reverse], do: Enum.reverse(points), else: points
    count = length(points)

    segments =
      for {{x, y, radius}, index} <- Enum.with_index(points) do
        {px, py, _} = Enum.at(points, rem(index - 1 + count, count))
        {nx, ny, _} = Enum.at(points, rem(index + 1, count))

        {ux, uy} = unit(x - px, y - py)
        {vx, vy} = unit(nx - x, ny - y)
        r = snap(radius, box)

        deviation = :math.atan2(ux * vy - uy * vx, ux * vx + uy * vy)
        back = r * :math.tan(abs(deviation) / 2)
        sweep = if ux * vy - uy * vx > 0, do: 1, else: 0

        {{x - ux * back, y - uy * back}, r, sweep, {x + vx * back, y + vy * back}}
      end

    [{{fx, fy}, first_r, first_sweep, {f2x, f2y}} | rest] = segments

    body =
      Enum.map_join(rest, "", fn {{ax, ay}, r, sweep, {bx, by}} ->
        line(ax, ay) <> arc(r, sweep, bx, by)
      end)

    join([move(fx, fy), arc(first_r, first_sweep, f2x, f2y), body, line(fx, fy), "Z"])
  end

  @doc "A sheet with one folded corner, at the top right."
  @spec sheet(
          number(),
          number(),
          number(),
          number(),
          number(),
          number(),
          pos_integer(),
          keyword()
        ) ::
          String.t()
  def sheet(x, y, width, height, radius, fold, box, opts \\ []) do
    a = atom(box)

    polygon(
      [
        {x, y, radius},
        {x + width - fold, y, a},
        {x + width, y + fold, a},
        {x + width, y + height, radius},
        {x, y + height, radius}
      ],
      box,
      opts
    )
  end

  @doc "A sheet's ribbon form: the silhouette and the silhouette inset."
  @spec sheet_ribbon(
          number(),
          number(),
          number(),
          number(),
          number(),
          number(),
          number(),
          pos_integer()
        ) :: String.t()
  def sheet_ribbon(x, y, width, height, radius, fold, by, box) do
    ribbon(
      sheet(x, y, width, height, radius, fold, box),
      sheet(
        x + by,
        y + by,
        width - 2 * by,
        height - 2 * by,
        max(snap(radius, box) - by, atom(box)),
        fold - (2 - :math.sqrt(2)) * by,
        box,
        reverse: true
      )
    )
  end

  @doc "A directional cross: a plus of arm half-length arm and half-thickness thickness."
  @spec plus(number(), number(), number(), number(), pos_integer(), keyword()) :: String.t()
  def plus(cx, cy, arm, thickness, box, opts \\ []) do
    t = thickness
    a = atom(box)

    polygon(
      [
        {cx - t, cy - arm, a},
        {cx + t, cy - arm, a},
        {cx + t, cy - t, a},
        {cx + arm, cy - t, a},
        {cx + arm, cy + t, a},
        {cx + t, cy + t, a},
        {cx + t, cy + arm, a},
        {cx - t, cy + arm, a},
        {cx - t, cy + t, a},
        {cx - arm, cy + t, a},
        {cx - arm, cy - t, a},
        {cx - t, cy - t, a}
      ],
      box,
      opts
    )
  end

  @doc "An arc of a circle, as an open stroked path."
  @spec arc_between(number(), number(), number(), number(), number()) :: String.t()
  def arc_between(cx, cy, r, from, to) do
    {x1, y1} = {cx + r * :math.cos(from), cy + r * :math.sin(from)}
    {x2, y2} = {cx + r * :math.cos(to), cy + r * :math.sin(to)}
    large = if abs(to - from) > :math.pi(), do: 1, else: 0

    join([move(x1, y1), "A#{n(r)} #{n(r)} 0 #{large} 1 #{n(x2)} #{n(y2)}"])
  end

  @doc "An arc given thickness, as a closed region between two radii."
  @spec wave(number(), number(), number(), number(), number(), number(), keyword()) ::
          String.t()
  def wave(cx, cy, r, thickness, from, to, opts \\ []) do
    outer = r + thickness / 2
    inner = r - thickness / 2
    cap = thickness / 2
    at = fn radius, angle -> {cx + radius * :math.cos(angle), cy + radius * :math.sin(angle)} end

    {ox1, oy1} = at.(outer, from)
    {ox2, oy2} = at.(outer, to)
    {ix1, iy1} = at.(inner, to)
    {ix2, iy2} = at.(inner, from)

    large = if abs(to - from) > :math.pi(), do: 1, else: 0

    if opts[:reverse] do
      join([
        move(ox1, oy1),
        "A#{n(cap)} #{n(cap)} 0 0 0 #{n(ix2)} #{n(iy2)}",
        "A#{n(inner)} #{n(inner)} 0 #{large} 1 #{n(ix1)} #{n(iy1)}",
        "A#{n(cap)} #{n(cap)} 0 0 0 #{n(ox2)} #{n(oy2)}",
        "A#{n(outer)} #{n(outer)} 0 #{large} 0 #{n(ox1)} #{n(oy1)}",
        "Z"
      ])
    else
      join([
        move(ox1, oy1),
        "A#{n(outer)} #{n(outer)} 0 #{large} 1 #{n(ox2)} #{n(oy2)}",
        "A#{n(cap)} #{n(cap)} 0 0 1 #{n(ix1)} #{n(iy1)}",
        "A#{n(inner)} #{n(inner)} 0 #{large} 0 #{n(ix2)} #{n(iy2)}",
        "A#{n(cap)} #{n(cap)} 0 0 1 #{n(ox1)} #{n(oy1)}",
        "Z"
      ])
    end
  end

  defp move(x, y), do: "M#{n(x)} #{n(y)}"
  defp line(x, y), do: "L#{n(x)} #{n(y)}"
  defp arc(r, sweep, x, y), do: "A#{n(r)} #{n(r)} 0 0 #{sweep} #{n(x)} #{n(y)}"

  defp join(parts), do: Enum.join(parts)

  defp unit(dx, dy) do
    length = :math.sqrt(dx * dx + dy * dy)

    if length == 0.0,
      do: raise(ArgumentError, "a polygon has two vertices in the same place"),
      else: {dx / length, dy / length}
  end

  defp n(value) do
    rounded = Float.round(value * 1.0, 4)

    if rounded == Float.round(rounded, 0),
      do: rounded |> trunc() |> Integer.to_string(),
      else: rounded |> Float.to_string() |> String.replace_prefix("0.", ".")
  end
end
