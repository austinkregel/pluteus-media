defmodule PluteusWeb.Settings do
  @moduledoc "A preference as the control its domain asks for."

  use PluteusWeb, :html

  alias Pluteus.Design.Faces
  alias Pluteus.Languages
  alias Pluteus.Preferences.Registry, as: Preferences

  @reading ~w(reading_face reading_size reading_line_height reading_measure
              reading_letter_spacing reading_word_spacing reading_alignment
              reading_hyphenation reading_theme)

  @captions ~w(caption_face caption_size caption_ground caption_edge)

  @doc "The keys a surface offers, in the order it offers them."
  @spec keys(:reading | :captions) :: [String.t()]
  def keys(:reading), do: offered("reading_", @reading)
  def keys(:captions), do: offered("caption_", @captions)

  @doc "Every key any surface may set."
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

  @doc "One preference, as the control its domain asks for."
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
            "group inline-flex items-center gap-1 min-h-control-height rounded-md px-3 text-body-sm",
            "border-[length:var(--sys-border-width-component)]",
            "bg-fill-subtle text-on-surface-muted hover:bg-fill-subtle-strong",
            "border-border-component hover:border-border-component-strong",
            "aria-pressed:border-border-strong",
            "aria-pressed:bg-fill-subtle-strong aria-pressed:text-on-surface-strong"
          ]}
        >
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
          class="min-h-control-height min-w-0 grow accent-fill-solid"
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
          "min-h-control-height w-full rounded-md bg-fill-subtle px-3 text-body-sm",
          "border-[length:var(--sys-border-width-component)] border-border-component",
          "text-on-surface-strong hover:border-border-component-strong"
        ]}
      >
        {Phoenix.HTML.Form.options_for_select(@options, @value)}
      </select>
    </form>
    """
  end

  defp languages(held, any) do
    listed = Enum.map(Languages.all(), &{&1.name, &1.tag})

    if held == any or List.keymember?(listed, held, 1),
      do: listed,
      else: [{Languages.name(held), held} | listed]
  end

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
        "flex min-h-control-height min-w-control-height shrink-0 items-center justify-center rounded-md",
        "text-on-surface-strong hover:bg-fill-subtle-strong",
        "disabled:text-on-surface-muted disabled:hover:bg-transparent"
      ]}
    >
      <.icon name={if @direction == "less", do: "hero-minus-mini", else: "hero-plus-mini"} />
    </button>
    """
  end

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

  @doc "The label of a key, without its group's prefix."
  @spec label(String.t(), String.t()) :: String.t()
  def label(key, prefix) do
    said = key |> String.replace_prefix(prefix, "") |> String.replace("_", " ")

    String.replace(said, ~r/^./, &String.upcase(&1))
  end

  defp said("foreign_audio"), do: "Foreign audio"
  defp said(value), do: String.replace(value, ~r/^./, &String.upcase(&1))

  defp quantity(value, "percent", _face), do: "#{value} per cent"
  defp quantity(value, "ratio", _face), do: "#{value}"

  defp quantity(value, "em", _face) do
    if Decimal.equal?(decimal(value), Decimal.new(0)), do: "None", else: "#{value} em"
  end

  defp quantity(value, "ch", face) when is_binary(face) do
    {measure, ""} = Float.parse(value)
    "About #{Faces.prose_characters(measure, face)} characters"
  end
end
