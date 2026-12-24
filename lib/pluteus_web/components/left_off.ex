defmodule PluteusWeb.LeftOff do
  @moduledoc "The lines of a Continue row."

  use PluteusWeb, :html

  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.NextMember
  alias PluteusWeb.Surfaces.Medium
  alias PluteusWeb.Words

  attr :id, :string, required: true
  attr :entry, :map, required: true, doc: "from `Pluteus.Browse.Continue.describe/2`"
  attr :holding, :string, default: nil, doc: "the category of the holding the row lists"
  attr :device_id, :string, default: nil, doc: "the device this page is open on"

  def lines(assigns) do
    ~H"""
    <span
      :if={@entry.place || @entry.name}
      id={"#{@id}-member"}
      class="break-words text-body-sm text-on-surface-strong"
    >
      {which(@entry, @holding)}
    </span>
    <span class="flex min-w-0 flex-wrap items-center gap-x-3 gap-y-1">
      <span
        :if={fraction(@entry)}
        id={"#{@id}-bar"}
        aria-hidden="true"
        class="h-1 w-40 shrink-0 overflow-hidden rounded-full bg-fill-subtle-strong"
      >
        <span
          class="block h-1 rounded-full bg-on-surface-strong"
          style={"width: #{Float.round(fraction(@entry) * 100, 1)}%"}
        >
        </span>
      </span>
      <span
        id={"#{@id}-reached"}
        class="min-w-0 break-words text-body-sm tabular-nums text-on-surface-muted"
      >
        {reached(@entry, @device_id)}
      </span>
    </span>
    """
  end

  defp fraction(%{position: position, extent: extent})
       when is_integer(position) and is_integer(extent) and extent > 0,
       do: position / extent

  defp fraction(_entry), do: nil

  defp which(%{place: place, name: name}, holding) do
    [place && placed(place, noun(holding)), name && Words.isolated(name)]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp placed({:numbered, nil, number}, noun), do: "#{String.capitalize(noun)} #{number}"
  defp placed({:numbered, season, number}, noun), do: "Season #{season}, #{noun} #{number}"
  defp placed({:of, at, count}, noun), do: "#{String.capitalize(noun)} #{at} of #{count}"

  defp noun(nil), do: "part"

  defp noun(category) do
    case Surfaces.category_icon(category) do
      %{member: nil} -> "part"
      %{member: member} -> member
    end
  end

  defp reached(%{position: nil, missing: 0}, _device_id), do: "Next · not started"

  defp reached(%{position: nil, missing: missing}, _device_id),
    do: "Next · not started · #{NextMember.passed_over(missing)}"

  defp reached(%{position: position, unit: unit, extent: extent, device: device}, device_id),
    do: "#{measured(unit, position, extent)}, #{on(device, device_id)}"

  defp measured(:millisecond, position, nil), do: "#{Medium.clock(position)} in"

  defp measured(:millisecond, position, extent),
    do: "#{Medium.clock(position)} of #{Medium.clock(extent)}"

  defp measured(unit, position, nil), do: "#{counted(unit)} #{Words.figures(position)}"

  defp measured(unit, position, extent),
    do: "#{counted(unit)} #{Words.figures(position)} of #{Words.figures(extent)}"

  defp counted(:page), do: "Page"
  defp counted(:word), do: "Word"
  defp counted(:character), do: "Character"

  defp on(%{id: id}, id), do: "on this browser"
  defp on(%{label: label}, _another), do: "on #{Words.isolated(label)}"
end
