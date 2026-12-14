defmodule PluteusWeb.Settings do
  @moduledoc """
  A preference as a control, drawn from the domain §20 gives its key.

  Every bound, every value and every step is the registry's: a control that offered a
  size the registry does not admit would be offering a setting nobody could hold, and
  one that chose its own increment would be settling how many settings there are.

  A named set is offered as a group of choices and a quantity as a slider, because a
  quantity's domain is a range and buttons standing for chosen points on it would be a
  handful of values the registry never named. The slider carries its value in words
  beside it, since a number on a track says nothing about what it is a number of, and a
  step either way as a button of its own, by the registry's step: §17.5 gives a range a
  path that is not dragging, and a pointer that cannot hold and slide is one that
  presses.

  What each surface offers is the surface's own — a reader offers how it reads and a
  player offers how a caption is drawn — and the key a control carries is the only thing
  the event needs, so one handler answers all of them.
  """

  use PluteusWeb, :html

  alias Pluteus.Design.Faces
  alias Pluteus.Languages
  alias Pluteus.Preferences.Registry, as: Preferences

  # Face, then the three that decide how much of a line a person takes in at once, then
  # the two that space what is inside it, then how a line ends, then the theme. A person
  # changing the face wants the size next, and the leading and measure are what they
  # judge together.
  @reading ~w(reading_face reading_size reading_line_height reading_measure
              reading_letter_spacing reading_word_spacing reading_alignment
              reading_hyphenation reading_theme)

  # §17.4's caption presentation. The ground comes before the edge because the edge is
  # what compensates for removing the ground.
  @captions ~w(caption_face caption_size caption_ground caption_edge)

  @doc """
  The keys a surface offers, in the order it offers them.

  The set is the registry's: a key it carries under a group's prefix and this order
  omits raises, rather than being a preference a person holds and no surface offers.
  """
  @spec keys(:reading | :captions) :: [String.t()]
  def keys(:reading), do: offered("reading_", @reading)
  def keys(:captions), do: offered("caption_", @captions)

  @doc """
  Every key any surface may set, which is what an event is answered against.
  """
  @spec settable() :: [String.t()]
  def settable,
    do: keys(:reading) ++ keys(:captions) ++ ~w(subtitle_visibility subtitle_language)

  defp offered(prefix, order) do
    case Enum.filter(Preferences.keys(), &String.starts_with?(&1, prefix)) -- order do
      [] ->
        order

      unoffered ->
        raise "the registry carries #{Enum.join(unoffered, ", ")}, which nothing offers"
    end
  end

  @doc """
  One preference, as the control its domain asks for.
  """
  attr :key, :string, required: true
  attr :value, :string, required: true
  attr :prefix, :string, default: ""

  attr :face, :string,
    default: nil,
    doc: "the reading face a measure is counted in, for a key measured in `ch`"

  def control(assigns) do
    assigns
    |> assign(:label, label(assigns.key, assigns.prefix))
    |> assign(:domain, Preferences.domain(assigns.key))
    |> drawn()
  end

  defp drawn(%{domain: %{"kind" => "one_of"}} = assigns) do
    ~H"""
    <fieldset class="flex flex-col gap-1">
      <legend class="text-caption text-on-surface-muted">{@label}</legend>
      <div class="flex flex-wrap gap-2">
        <button
          :for={value <- @domain["values"]}
          type="button"
          id={"preference-#{@key}-#{value}"}
          phx-click="prefer"
          phx-value-key={@key}
          value={value}
          aria-pressed={to_string(@value == value)}
          class={[
            "group inline-flex items-center gap-1 min-h-target-touch rounded-md px-3 text-body-sm",
            "border-[length:var(--sys-border-width-component)]",
            "bg-fill-subtle text-on-surface-muted hover:bg-fill-subtle-strong",
            "border-border-component hover:border-border-component-strong",
            "aria-pressed:border-border-strong",
            "aria-pressed:bg-fill-subtle-strong aria-pressed:text-on-surface-strong"
          ]}
        >
          <%!-- A.8.3: a fill and an ink are colour, and under forced colours they are the
                system's for every option alike, so the chosen one carries a glyph. --%>
          <.icon name="hero-check-circle-micro" class="hidden shrink-0 group-aria-pressed:block" />
          {said(value)}
        </button>
      </div>
    </fieldset>
    """
  end

  defp drawn(%{domain: %{"kind" => "number"}} = assigns) do
    assigns =
      assign(assigns,
        said: quantity(assigns.value, assigns.domain["unit"], assigns.face),
        less: stepped(assigns.key, assigns.value, :less),
        more: stepped(assigns.key, assigns.value, :more)
      )

    ~H"""
    <div class="flex flex-col gap-1">
      <label for={"preference-#{@key}"} class="text-caption text-on-surface-muted">
        {@label}
      </label>
      <form phx-change="prefer" class="flex items-center gap-2">
        <input type="hidden" name="key" value={@key} />
        <.step key={@key} label={@label} to={@less} direction="less" />
        <input
          type="range"
          id={"preference-#{@key}"}
          name="value"
          min={@domain["minimum"]}
          max={@domain["maximum"]}
          step={Preferences.step(@key)}
          value={@value}
          phx-debounce="200"
          aria-valuetext={@said}
          class="min-h-target-touch min-w-0 grow accent-fill-solid"
        />
        <.step key={@key} label={@label} to={@more} direction="more" />
      </form>
      <span id={"preference-#{@key}-said"} class="text-caption text-on-surface-muted">
        {@said}
      </span>
    </div>
    """
  end

  defp drawn(%{domain: %{"kind" => "language_range", "reserved" => any}} = assigns) do
    assigns = assign(assigns, :options, [{"Any", any} | languages(assigns.value, any)])

    ~H"""
    <form id={"preference-#{@key}-form"} phx-change="prefer" class="flex flex-col gap-1">
      <input type="hidden" name="key" value={@key} />
      <label for={"preference-#{@key}"} class="text-caption text-on-surface-muted">
        {@label}
      </label>
      <select
        id={"preference-#{@key}"}
        name="value"
        class={[
          "min-h-target-touch w-full rounded-md bg-fill-subtle px-3 text-body-sm",
          "border-[length:var(--sys-border-width-component)] border-border-component",
          "text-on-surface-strong hover:border-border-component-strong"
        ]}
      >
        {Phoenix.HTML.Form.options_for_select(@options, @value)}
      </select>
    </form>
    """
  end

  # A range the list does not hold, such as one naming a region, is offered as itself while
  # it is the one held.
  defp languages(held, any) do
    listed = Enum.map(Languages.all(), &{&1.name, &1.tag})

    if held == any or List.keymember?(listed, held, 1),
      do: listed,
      else: [{Languages.name(held), held} | listed]
  end

  # One step of the registry's either way, to the bound and no further: at the bound the
  # button has nowhere to go and says so by being unavailable.
  attr :key, :string, required: true
  attr :label, :string, required: true
  attr :to, :any, required: true
  attr :direction, :string, required: true

  defp step(assigns) do
    ~H"""
    <button
      type="button"
      id={"preference-#{@key}-#{@direction}"}
      phx-click="prefer"
      phx-value-key={@key}
      value={@to}
      disabled={is_nil(@to)}
      aria-label={"#{@label}: #{if @direction == "less", do: "less", else: "more"}"}
      class={[
        "flex min-h-target-touch min-w-target-touch shrink-0 items-center justify-center rounded-md",
        "text-on-surface-strong hover:bg-fill-subtle-strong",
        "disabled:text-on-surface-muted disabled:hover:bg-transparent"
      ]}
    >
      <.icon name={if @direction == "less", do: "hero-minus-mini", else: "hero-plus-mini"} />
    </button>
    """
  end

  # The value a step reaches, counted in decimals so a step of 0.05 lands on 1.6 rather
  # than on a float a hair beside it; nil past the bound.
  defp stepped(key, value, direction) do
    %{"minimum" => low, "maximum" => high} = Preferences.domain(key)
    step = key |> Preferences.step() |> decimal()
    current = decimal(value)

    reached =
      case direction do
        :less -> Decimal.sub(current, step)
        :more -> Decimal.add(current, step)
      end

    if Decimal.lt?(reached, decimal(low)) or Decimal.gt?(reached, decimal(high)),
      do: nil,
      else: reached |> Decimal.normalize() |> Decimal.to_string(:normal)
  end

  defp decimal(number) when is_binary(number), do: Decimal.new(number)
  defp decimal(number) when is_integer(number), do: Decimal.new(number)
  defp decimal(number) when is_float(number), do: Decimal.from_float(number)

  # The key, less the prefix that says which kind of thing it governs. The registry names
  # the properties and this is that name said in the household's words, so a property
  # added there is offered under its own name rather than one typed here.
  @doc """
  What a key is called where its group is already named.
  """
  @spec label(String.t(), String.t()) :: String.t()
  def label(key, prefix) do
    said = key |> String.replace_prefix(prefix, "") |> String.replace("_", " ")

    String.replace(said, ~r/^./, &String.upcase(&1))
  end

  defp said("interface"), do: "Follow"
  defp said("foreign_audio"), do: "Foreign audio"
  defp said(value), do: String.replace(value, ~r/^./, &String.upcase(&1))

  # A unit as a reader would say it rather than as the registry keys it, because the
  # figure is read out by a screen reader and `ratio` is not a word about lines.
  #
  # A measure is said as what it is and as what it holds: A.3.4 sets it in `ch`, and a
  # `ch` is not a character, so the count of prose characters in the face chosen is said
  # beside it rather than the figure being passed off as one.
  defp quantity(value, "percent", _face), do: "#{value} per cent"
  defp quantity(value, "ratio", _face), do: "#{value} times the size"
  defp quantity(value, "em", _face), do: "#{value} em"

  defp quantity(value, "ch", face) when is_binary(face) do
    {measure, ""} = Float.parse(value)
    "#{value} ch, about #{Faces.prose_characters(measure, face)} characters of prose"
  end
end
