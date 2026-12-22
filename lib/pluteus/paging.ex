defmodule Pluteus.Paging do
  @moduledoc "A holding's pages, as the surface that turns them reads them."

  alias Pluteus.Presentation
  alias Pluteus.Presentation.Geometry
  alias Pluteus.Presentation.Registry

  @typedoc "One graded width of a page: its profile, its width and its aspect ratio."
  @type width :: %{
          profile: String.t(),
          width: pos_integer(),
          aspect_ratio: float()
        }

  @typedoc "A page as the surface draws it: its widths held, or the state of its absence."
  @type opened ::
          {:shown, [width()]}
          | {:absent, String.t()}
          | {:absent, String.t(), Pluteus.Ingest.Finding.t()}

  @doc "Every width of one page that is held, narrowest first, or the state of its absence."
  @spec open(Ecto.UUID.t(), non_neg_integer()) :: opened()
  def open(subject_id, page) do
    case held(subject_id, page) do
      [] -> absent(subject_id, page, Presentation.absence(subject_id, widths(), page))
      widths -> {:shown, widths}
    end
  end

  defp absent(subject_id, page, "attempted_failed" = state),
    do: {:absent, state, Presentation.failure(subject_id, widths(), page)}

  defp absent(_subject_id, _page, state), do: {:absent, state}

  @doc "Asks for the widths of one page that are not held yet."
  @spec ask(Ecto.UUID.t(), non_neg_integer()) ::
          :held | :queued | :nothing_to_generate | :attempted_failed
  def ask(subject_id, page) do
    made = Presentation.for_ordinal(subject_id, page)

    case Enum.reject(Registry.image_profiles(), &Map.has_key?(made, name!(&1))) do
      [] -> :held
      missing -> asked(subject_id, page, missing)
    end
  end

  @doc "The shape to reserve a page's box at."
  @spec reserve(opened(), String.t() | nil) :: float() | nil
  def reserve({:shown, [%{aspect_ratio: aspect_ratio} | _rest]}, _category), do: aspect_ratio
  def reserve({:absent, _state}, category), do: Geometry.reserve(nil, category)
  def reserve({:absent, _state, _why}, category), do: Geometry.reserve(nil, category)

  defp asked(subject_id, page, missing) do
    if Presentation.failed?(subject_id, widths(), page) do
      :attempted_failed
    else
      answers = for profile <- missing, do: Presentation.ask(subject_id, name!(profile), page)

      if :queued in answers, do: :queued, else: :nothing_to_generate
    end
  end

  defp held(subject_id, page) do
    made = Presentation.for_ordinal(subject_id, page)

    Registry.image_profiles()
    |> Enum.map(&made[name!(&1)])
    |> Enum.reject(&is_nil/1)
    |> Enum.map(
      &%{
        profile: &1.profile,
        width: &1.width,
        aspect_ratio: Geometry.ratio(&1.width, &1.height)
      }
    )
    |> Enum.uniq_by(& &1.width)
  end

  defp widths, do: Enum.map(Registry.image_profiles(), &name!(&1))

  defp name!(profile), do: Map.fetch!(profile, "name")
end
