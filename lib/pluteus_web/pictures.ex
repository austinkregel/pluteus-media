defmodule PluteusWeb.Pictures do
  @moduledoc "The picture a surface shows for each of many holdings, with its state."

  alias Pluteus.Presentation
  alias Pluteus.Presentation.Registry
  alias PluteusWeb.Native

  @typedoc "A picture to draw: the artefact's address and its state."
  @type t :: %{subject: Ecto.UUID.t(), at: String.t(), state: Presentation.state()}

  @doc "The picture of each subject at one profile, keyed as given; nil where there is none."
  @spec of([{term(), Ecto.UUID.t() | nil}], String.t()) :: %{term() => t() | nil}
  def of(entries, profile_name) do
    {:ok, profile} = Registry.profile(profile_name)
    subjects = entries |> Enum.map(&elem(&1, 1)) |> Enum.reject(&is_nil/1) |> Enum.uniq()
    applicable = Presentation.applicable(subjects, profile)
    shown = Enum.filter(subjects, &MapSet.member?(applicable, &1))
    states = Presentation.states(shown, profile_name)

    for {subject, {:absent, "not_yet_examined"}} <- states,
        do: Presentation.ask(subject, profile_name)

    Map.new(entries, fn {key, subject} ->
      case states[subject] do
        nil -> {key, nil}
        state -> {key, %{subject: subject, at: at(subject, profile_name), state: state}}
      end
    end)
  end

  @doc "The picture each holding is itself, at its key frame or its own profile."
  @spec of_holdings([{term(), Ecto.UUID.t() | nil}], String.t()) :: %{term() => t() | nil}
  def of_holdings(entries, profile_name) do
    key_frame = Registry.key_frame()

    framed =
      entries
      |> Enum.map(&elem(&1, 1))
      |> Enum.reject(&is_nil/1)
      |> Presentation.applicable(key_frame)

    {moving, still} = Enum.split_with(entries, fn {_key, id} -> MapSet.member?(framed, id) end)

    Map.merge(of(still, profile_name), of(moving, Map.fetch!(key_frame, "name")))
  end

  @doc "The subjects these pictures are of."
  @spec subjects(%{term() => t() | nil}) :: MapSet.t(Ecto.UUID.t())
  def subjects(pictures) do
    for {_key, %{subject: subject}} <- pictures, into: MapSet.new(), do: subject
  end

  defp at(subject, profile),
    do: "/#{Native.paths()[:manifestation]}/#{subject}/presentation/#{profile}"
end
