defmodule PluteusWeb.PageController do
  use PluteusWeb, :controller

  alias Pluteus.Design.Build
  alias Pluteus.Design.Glyphs
  alias Pluteus.Design.Tokens

  @doc "Sends the deployment's bare address to Home."
  def index(conn, _params), do: redirect(conn, to: ~p"/everything")

  @doc "Every colour role, type step, glyph and component of the design language."
  def home(conn, _params) do
    render(conn, :home,
      roles: roles(),
      ramp: ramp(),
      scale: scale(),
      glyphs: glyphs(),
      markers: markers()
    )
  end

  defp markers do
    for {state, contour, field, mark} <- Glyphs.markers() do
      {state, "state-#{state}-micro", contour, field, mark}
    end
  end

  defp glyphs do
    [
      {"scan", "hero-document-text"},
      {"audiobook", "hero-book-open"},
      {"comic-issue", nil},
      {"music-recording", nil},
      {"music-video", "hero-tv"},
      {"video-game", nil}
    ]
  end

  defp roles do
    Tokens.all()
    |> Map.keys()
    |> Enum.filter(&String.starts_with?(&1, "sys.color."))
    |> Enum.sort()
    |> Enum.group_by(&group/1, &leaf/1)
  end

  defp group(path) do
    path
    |> String.replace_prefix("sys.color.", "")
    |> String.split(".")
    |> Enum.drop(-1)
    |> Enum.join(".")
  end

  defp leaf(path) do
    {String.replace_prefix(path, "sys.color.", ""), Build.variable(path)}
  end

  defp ramp do
    for step <- ~w(01 02 03 04 05 06 07 08 09 10 11 12 ring) do
      {step, Build.variable("base.grey.#{step}")}
    end
  end

  defp scale do
    Tokens.all()
    |> Map.keys()
    |> Enum.filter(&String.starts_with?(&1, "sys.type."))
    |> Enum.reject(&String.starts_with?(&1, "sys.type.family"))
    |> Enum.sort_by(&Tokens.resolve!(&1)["value"], :desc)
    |> Enum.map(fn path ->
      name = String.replace_prefix(path, "sys.type.", "")
      value = Tokens.resolve!(path)

      {name, Build.variable(path), "#{value["value"]}#{value["unit"]}"}
    end)
  end
end
