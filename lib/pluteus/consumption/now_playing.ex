defmodule Pluteus.Consumption.NowPlaying do
  @moduledoc """
  What a principal is playing now on one of its devices. State, not history: it is
  replaced as the client moves on, and is never an event (spec-07 §6.5).

  A player that reports its timeline has a `state`, with the position and rate it last
  reported, and `updated_at` is when. Between reports the position is worked out from
  those. One that says only what it plays has none of the three.

  `listened_ms` is how much of the recording has played in this session, which a seek does
  not add to, and `counted` is whether the session has been recorded as a play.
  """

  use Ecto.Schema

  alias Pluteus.Continuity.Registry

  @primary_key false
  schema "now_playing" do
    field :principal_id, UUIDv7, primary_key: true
    field :device_id, UUIDv7, primary_key: true
    field :res_id, UUIDv7
    field :started_at, :utc_datetime_usec
    field :state, Ecto.Enum, values: [:starting, :playing, :paused]
    field :position_ms, :integer
    field :playback_rate, :float
    field :listened_ms, :integer, default: 0
    field :counted, :boolean, default: false

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @doc """
  How far into the recording the session is at `now`, or nil where its player reports no
  timeline. It moves only while the player is playing, and never past the end of a
  recording `duration_ms` long; nil is a length nobody knows.
  """
  @spec position_ms(t(), DateTime.t(), non_neg_integer() | nil) :: non_neg_integer() | nil
  def position_ms(%__MODULE__{state: nil}, _now, _duration_ms), do: nil

  def position_ms(%__MODULE__{state: :playing} = session, now, duration_ms) do
    since = max(DateTime.diff(now, session.updated_at, :millisecond), 0)
    reached = session.position_ms + round(since * session.playback_rate)

    if duration_ms, do: max(min(reached, duration_ms), session.position_ms), else: reached
  end

  def position_ms(%__MODULE__{position_ms: position}, _now, _duration_ms), do: position

  @doc """
  How much of the recording has played in the session by `now`.
  """
  @spec listened_ms(t(), DateTime.t(), non_neg_integer() | nil) :: non_neg_integer()
  def listened_ms(%__MODULE__{state: nil, listened_ms: listened}, _now, _duration_ms),
    do: listened

  def listened_ms(%__MODULE__{} = session, now, duration_ms),
    do: session.listened_ms + position_ms(session, now, duration_ms) - session.position_ms

  @doc """
  Whether the session is over at `now`: nothing was heard of it for the registry's period
  after the recording, played on from the last report, would have ended. A recording of
  unknown length has no such moment, and its session stands until another takes its place.
  """
  @spec over?(t(), DateTime.t(), non_neg_integer() | nil) :: boolean()
  def over?(%__MODULE__{}, _now, nil), do: false

  def over?(%__MODULE__{} = session, now, duration_ms) do
    remaining = max(duration_ms - (session.position_ms || 0), 0) / (session.playback_rate || 1.0)
    since = DateTime.diff(now, session.updated_at, :millisecond)

    since > remaining + Registry.session_silence_ms()
  end

  @doc """
  Whether listening to `listened_ms` of a recording counts as playing it.
  """
  @spec play?(non_neg_integer(), non_neg_integer() | nil) :: boolean()
  def play?(listened_ms, duration_ms) do
    %{"proportion" => proportion, "milliseconds" => enough} = Registry.counts_as_a_play()
    listened_ms >= enough or (duration_ms != nil and listened_ms >= proportion * duration_ms)
  end
end
