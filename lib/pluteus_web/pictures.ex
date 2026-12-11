defmodule PluteusWeb.Pictures do
  @moduledoc """
  The picture a surface shows for each of many holdings, with the state it is in
  ([spec-10] §11.2, §11.6, §5.2).

  A surface knows what it is showing before the browser asks for anything, so it says
  which of three things each picture is: held, and drawn; being made, under the marker
  for *not yet examined*; or one a tool tried to make and could not, under the marker for
  *attempted, failed*. A browser left to find out for itself sees a 202 or a 204 as an
  image that did not load, and the difference between "not yet" and "never" is lost.

  A subject a profile does not apply to has no picture at all, which is not an absence:
  a holding with no picture is drawn as its glyph and nothing more.

  Every picture being made is asked for here, since a surface that does not send the
  browser to fetch it is the only thing that knows it is wanted. The job's uniqueness
  keeps a page asking again from making it twice, and one a tool could not make is not
  asked for (`Pluteus.Presentation.ask/3`).
  """

  alias Pluteus.Presentation
  alias Pluteus.Presentation.Registry
  alias PluteusWeb.Native

  @typedoc """
  What to draw: the address of the artefact and its state.
  """
  @type t :: %{subject: Ecto.UUID.t(), at: String.t(), state: Presentation.state()}

  @doc """
  The picture of each subject at one profile, keyed as given: nil for a key with no
  subject or one the profile does not apply to.
  """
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

  @doc """
  The picture each holding is itself, for a surface where the holding is the picture: a
  moving image by its key frame (§11.3), anything else by its own image at the profile
  named.
  """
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

  @doc """
  The subjects these pictures are of, so a surface can tell whether a picture made
  anywhere is one of its own.
  """
  @spec subjects(%{term() => t() | nil}) :: MapSet.t(Ecto.UUID.t())
  def subjects(pictures) do
    for {_key, %{subject: subject}} <- pictures, into: MapSet.new(), do: subject
  end

  defp at(subject, profile),
    do: "/#{Native.paths()[:manifestation]}/#{subject}/presentation/#{profile}"
end
