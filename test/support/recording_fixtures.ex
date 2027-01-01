defmodule Pluteus.RecordingFixtures do
  @moduledoc "Recordings in a library root without bytes, and what playing them through found."

  import Pluteus.FindingFixtures, only: [found!: 4]
  import Pluteus.HeldTwiceFixtures, only: [track!: 5]

  alias Pluteus.Catalog
  alias Pluteus.Catalog.Credit
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Finding
  alias Pluteus.Repo

  @size 3_000_000

  @typedoc "A damaged recording: its finding, and what it is held as."
  @type damaged :: %{finding: Finding.t(), held: Pluteus.HeldTwiceFixtures.held()}

  @doc "A track of an album that plays for less than its file states."
  @spec cut_short!(map(), pos_integer(), String.t(), String.t(), {integer(), integer()}) ::
          damaged()
  def cut_short!(album, number, title, path, {plays, stated}) do
    damaged!(album, number, title, path, "recording_cut_short", %{
      "decoded_ms" => plays,
      "stated_ms" => stated,
      "said" => "[error] Invalid data found"
    })
  end

  @doc "A track of an album whose file holds a part never written."
  @spec partly_unwritten!(map(), pos_integer(), String.t(), String.t(), integer(), map()) ::
          damaged()
  def partly_unwritten!(album, number, title, path, plays, bytes \\ %{}) do
    damaged!(album, number, title, path, "recording_partly_unwritten", %{
      "decoded_ms" => plays,
      "bytes" => unwritten(bytes)
    })
  end

  @doc "A track of an album whose sound starts where no player looks."
  @spec misplaced!(map(), pos_integer(), String.t(), String.t(), integer()) :: damaged()
  def misplaced!(album, number, title, path, sound) do
    damaged!(album, number, title, path, "recording_sound_misplaced", %{
      "decoded_ms" => 0,
      "stated_ms" => sound,
      "sound_ms" => sound,
      "sound_from" => 16_777_316
    })
  end

  @doc "A track of an album with what playing it through found."
  @spec damaged!(map(), pos_integer(), String.t(), String.t(), String.t(), map()) :: damaged()
  def damaged!(album, number, title, path, kind, detail) do
    held = track!(album, number, title, path, bytes: path)
    file = Repo.get!(Acquisition, held.asset)
    file |> Acquisition.played_changeset(detail["decoded_ms"]) |> Repo.update!()

    %{held: held, finding: found!(kind, file, detail, :play)}
  end

  @doc "What the bytes of a file with a part never written show."
  @spec unwritten(map()) :: map()
  def unwritten(bytes \\ %{}) do
    Map.merge(
      %{
        "size" => @size,
        "empty" => 2_000_000,
        "data_from" => 0,
        "data_to" => 1_000_000,
        "begins" => "fffb9064",
        "format" => "MPEG 1/2 Audio Layer 3"
      },
      bytes
    )
  end

  @doc "Credits a work to an artist, in a role."
  @spec credited!(Ecto.UUID.t(), atom(), String.t()) :: Ecto.UUID.t()
  def credited!(work, role, name) do
    {:ok, %{res: agent}} = Catalog.create_named_res(:artist, name)

    %Credit{}
    |> Credit.changeset(%{
      work_id: work,
      role: role,
      position: 1,
      name: name,
      agent_id: agent.id,
      agent_kind: :artist,
      provenance: :automatic
    })
    |> Repo.insert!()

    agent.id
  end
end
