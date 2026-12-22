defmodule PluteusWeb.PlatformEventsTest do
  @moduledoc "Platform events visible to every member, and consumption events visible to none but their principal."

  use PluteusWeb.ConnCase, async: true

  alias Pluteus.Catalog
  alias Pluteus.Events
  alias Pluteus.Events.PlatformEvent
  alias Pluteus.Events.Registry
  alias Pluteus.PlatformEvents
  alias Pluteus.Principals
  alias Pluteus.Repo

  setup do
    {:ok, ada} = Principals.create_principal(%{role: "member"})
    {:ok, bo} = Principals.create_principal(%{role: "member"})

    ada_subject = a_subject("ada")
    bo_subject = a_subject("bo")
    {:ok, _} = Principals.bind_identity(ada.id, issuer(), ada_subject)
    {:ok, _} = Principals.bind_identity(bo.id, issuer(), bo_subject)

    %{ada: ada, bo: bo, ada_subject: ada_subject, bo_subject: bo_subject}
  end

  describe "spec-01 §11.2 41. A platform event is observable by every member, the System principal's included" do
    test "two members are answered the same events, one of them the System principal's",
         %{conn: conn, ada: ada, ada_subject: ada_subject, bo_subject: bo_subject} do
      {:ok, %{work: work}} = Catalog.create_work("Kind of Blue")
      system = Principals.system!()

      {:ok, _} = PlatformEvents.record("placed", {:res, work.id}, system.id)
      {:ok, _} = PlatformEvents.record("corrected", {:res, work.id}, ada.id)

      for subject <- [ada_subject, bo_subject] do
        body =
          conn |> through_proxy(subject) |> get("/platform-events") |> json_response(200)

        events = body["platform_events"]

        assert Enum.sort(Enum.map(events, & &1["type"])) == ["corrected", "placed"]
        assert system.id in Enum.map(events, & &1["recorded_by"])
        assert Enum.all?(events, &(&1["subject"] == %{"kind" => "res", "id" => work.id}))
      end
    end

    test "the answer does not depend on who asks", %{conn: conn} = context do
      {:ok, %{work: work}} = Catalog.create_work("Kind of Blue")
      {:ok, _} = PlatformEvents.record("verified", {:res, work.id}, Principals.system!().id)

      answer = fn subject ->
        conn |> through_proxy(subject) |> get("/platform-events") |> json_response(200)
      end

      assert answer.(context.ada_subject) == answer.(context.bo_subject)
    end

    test "an app password does not reach it", %{conn: conn, ada_subject: ada_subject} do
      %{"app_password" => password} =
        conn
        |> through_proxy(ada_subject)
        |> post("/devices", %{"label" => "a television"})
        |> json_response(201)

      assert conn
             |> via_proxy()
             |> get("/platform-events", %{"apiKey" => password})
             |> response(401)
    end
  end

  describe "spec-01 §11.2 41, the other half. One principal's consumption is not observable by another" do
    test "a play by one member is in neither member's platform events",
         %{conn: conn, ada: ada, ada_subject: ada_subject, bo_subject: bo_subject} do
      {:ok, %{work: work}} = Catalog.create_work("Kind of Blue")
      {:ok, _} = Events.record(ada.id, work.id, "played")

      for subject <- [ada_subject, bo_subject] do
        body = conn |> through_proxy(subject) |> get("/platform-events") |> json_response(200)
        assert body["platform_events"] == []
      end
    end

    test "and is not in the other member's own events", %{ada: ada, bo: bo} do
      {:ok, %{work: work}} = Catalog.create_work("Kind of Blue")
      {:ok, _} = Events.record(ada.id, work.id, "played")

      assert Events.for_principal(bo.id) == []
      assert [%{type: "played"}] = Events.for_principal(ada.id)
    end
  end

  describe "§11.3's platform types, and which of them this deployment records" do
    test "§11.2 a member correcting a category produces a household-visible event",
         %{conn: conn, ada: ada, ada_subject: ada_subject, bo_subject: bo_subject} do
      {:ok, %{work: work}} = Catalog.create_work("Kind of Blue")

      conn
      |> through_proxy(ada_subject)
      |> post("/works/#{work.id}/categories", %{"scheme" => "genre", "value" => "Jazz"})
      |> json_response(201)

      body = conn |> through_proxy(bo_subject) |> get("/platform-events") |> json_response(200)

      assert [%{"type" => "corrected", "subject" => subject, "recorded_by" => by}] =
               body["platform_events"]

      assert subject == %{"kind" => "res", "id" => work.id}
      assert by == ada.id
    end

    test "spec-05 §8 the types this deployment records, and the two it does not" do
      recorded = ~w(acquired placed normalized verified corrected)

      assert Registry.types(:platform) -- recorded == ~w(matched)
    end
  end

  describe "42. No platform event carries, or can be combined into, what anyone consumed" do
    test "§11.2 §6.4 the table has no column that could scope a row to a principal" do
      assert PlatformEvent.__schema__(:fields) == [
               :id,
               :type,
               :res_id,
               :acquisition_id,
               :recorded_by,
               :occurred_at,
               :inserted_at,
               :updated_at
             ]

      refute :principal_id in PlatformEvent.__schema__(:fields)
    end

    test "the module answers without being told who is asking" do
      exported = Pluteus.PlatformEvents.__info__(:functions) |> Enum.sort()

      assert exported == [
               about: 1,
               about_acquisition: 1,
               all: 0,
               all: 1,
               record: 3,
               record: 4
             ]
    end

    test "§11.1 an event is about exactly one subject, never both and never neither" do
      {:ok, %{work: work}} = Catalog.create_work("Kind of Blue")
      system = Principals.system!()

      assert {:error, changeset} = PlatformEvents.record("placed", {:res, nil}, system.id)
      assert Keyword.has_key?(changeset.errors, :res_id)

      assert_raise Postgrex.Error, ~r/one_subject/, fn ->
        Repo.query!(
          """
          INSERT INTO platform_events
            (id, type, res_id, acquisition_id, recorded_by, occurred_at, inserted_at, updated_at)
          VALUES ($1, 'placed', $2, $3, $4, now(), now(), now())
          """,
          [
            Ecto.UUID.dump!(UUIDv7.generate()),
            Ecto.UUID.dump!(work.id),
            Ecto.UUID.dump!(UUIDv7.generate()),
            Ecto.UUID.dump!(system.id)
          ]
        )
      end
    end

    test "a platform event about the very res a principal played still names no consumer",
         %{conn: conn, ada: ada, ada_subject: ada_subject, bo_subject: bo_subject} do
      {:ok, %{manifestation: manifestation}} = Catalog.create_work("Kind of Blue")

      {:ok, _} =
        PlatformEvents.record("placed", {:res, manifestation.id}, Principals.system!().id)

      {:ok, _} = Events.record(ada.id, manifestation.id, "played")

      body = conn |> through_proxy(bo_subject) |> get("/platform-events") |> json_response(200)

      assert [placed] = body["platform_events"]
      assert placed["subject"] == %{"kind" => "res", "id" => manifestation.id}

      assert placed["recorded_by"] == Principals.system!().id
      assert Map.keys(placed) == ~w(id occurred_at recorded_by subject type)

      assert conn |> through_proxy(ada_subject) |> get("/platform-events") |> json_response(200) ==
               body
    end
  end
end
