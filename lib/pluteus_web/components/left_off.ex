defmodule PluteusWeb.LeftOff do
  @moduledoc """
  The lines of a Continue row ([spec-10] §13.4): which member of the holding it goes back
  to, then how far into it the principal is, in the medium's own unit, and on which device.
  A next member not begun says that it is next, and how many before it cannot be played.
  """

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
    <span id={"#{@id}-reached"} class="break-words text-body-sm text-on-surface-muted">
      {reached(@entry, @device_id)}
    </span>
    """
  end

  defp which(%{place: place, name: name}, holding) do
    [place && placed(place, noun(holding)), name && Words.isolated(name)]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp placed({:numbered, nil, number}, noun), do: "#{String.capitalize(noun)} #{number}"
  defp placed({:numbered, season, number}, noun), do: "Season #{season}, #{noun} #{number}"
  defp placed({:of, at, count}, noun), do: "#{String.capitalize(noun)} #{at} of #{count}"

  # What one member of the holding is called. A category that names no members is carried in
  # parts.
  defp noun(nil), do: "part"

  defp noun(category) do
    case Surfaces.category_icon(category) do
      %{members: nil} -> "part"
      %{members: members} -> String.trim_trailing(members, "s")
    end
  end

  defp reached(%{position: nil, missing: 0}, _device_id), do: "Next after the one you finished"

  defp reached(%{position: nil, missing: missing}, _device_id),
    do: "Next after the one you finished. #{NextMember.passed_over(missing)}"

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
