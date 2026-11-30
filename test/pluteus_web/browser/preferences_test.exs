defmodule PluteusWeb.Browser.PreferencesTest do
  @moduledoc """
  A preference pressed in a browser is the preference held ([spec-10] §14.5, §17.5).

  Asserted in a browser because that is where a button's own `value` and the value a
  control means to send can differ: a button with no value of its own sends the empty
  one, which a rendered page cannot show and a test sending the event by hand never
  meets.
  """

  use PluteusWeb.BrowserCase

  import Pluteus.IngestFixtures

  alias Pluteus.Catalog
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Normalize

  describe "§17.5. A quantity steps by a press, and a choice is made by one" do
    test "a step button moves its slider to the value it names" do
      film = placed!("home video/#{unique_prefix()}/duck.mkv", media!(:film))
      browser = open!("/works/#{film}/play")

      to =
        Browser.evaluate(browser, """
        return document.querySelector("#preference-caption_size-more").getAttribute("value");
        """)

      Browser.click(browser, "#preference-caption_size-more")

      Browser.await(
        browser,
        ~s|return document.querySelector("#preference-caption_size").value === "#{to}"|
      )
    end

    test "a choice pressed is the one held" do
      film = placed!("home video/#{unique_prefix()}/duck.mkv", media!(:film))
      browser = open!("/works/#{film}/play")

      Browser.click(browser, "#preference-subtitle_visibility-foreign_audio")

      Browser.await(
        browser,
        ~s|return document.querySelector("#preference-subtitle_visibility-foreign_audio").getAttribute("aria-pressed") === "true"|
      )
    end
  end

  defp placed!(path, bytes) do
    inbox = inbox!()
    drop!(inbox, path, bytes)

    [id] = inbox |> acquire_settled!() |> acquired()
    place_all!(inbox)
    Normalize.normalize_due()

    id |> Ingest.get_acquisition!() |> Map.fetch!(:digital_item_id) |> Catalog.work_of()
  end
end
