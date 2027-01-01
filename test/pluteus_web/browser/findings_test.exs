defmodule PluteusWeb.Browser.FindingsTest do
  @moduledoc "The findings and one kind of them in a browser: width, focus, announcements, colour and direction."

  use PluteusWeb.BrowserCase

  import Pluteus.FindingFixtures

  alias Pluteus.Actor
  alias Pluteus.Assets
  alias Pluteus.Catalog.Profile
  alias Pluteus.Dedup
  alias Pluteus.Findings
  alias Pluteus.HeldTwiceFixtures
  alias Pluteus.Ingest.SayKind
  alias Pluteus.Ingest.UndecidedPicture
  alias Pluteus.IngestFixtures
  alias Pluteus.Principals
  alias Pluteus.Storage.Mount

  @taken "position_taken"
  @undecided "category_undecided"
  @long "The Lantern-Keeper’s Second Winter at Llanfairpwllgwyngyllgogerychwyrndrobwll (Remastered)"

  @cut_off """
  const shell = document.querySelector("#shell");
  const drawn = [...shell.querySelectorAll("*")].filter((e) => {
    const r = e.getBoundingClientRect();
    return r.width > 0 && r.height > 0 && getComputedStyle(e).visibility !== "hidden" &&
      !e.closest(".sr-only");
  });
  return {
    drawn: drawn.length,
    cut: drawn
      .filter((e) => {
        const r = e.getBoundingClientRect();
        return r.right > window.innerWidth + 0.5 || r.left < -0.5;
      })
      .map((e) => (e.id || e.tagName) + " in " + (e.closest("[id]") || {}).id)
  };
  """

  setup %{principal: principal} do
    _system = Principals.system!()
    books = mounted!("books")
    Actor.as(principal.id, fn -> everything!(principal.id) end)

    key = fn kind -> kind |> Findings.groups(%Profile{}) |> hd() |> Map.fetch!(:key) end
    %{taken: key.(@taken), undecided: key.(@undecided), books: books}
  end

  for {name, path} <- [
        {"what is open", "/findings"},
        {"what is set aside", "/findings/set-aside"},
        {"what is cleared", "/findings/cleared"},
        {"what a search found", "/findings?find=lantern"},
        {"one kind and a group of it", "/findings/kinds/category_undecided"},
        {"one finding", "/findings/kinds/position_taken?finding="}
      ] do
    test "§4.2. §17.7 #{name} is whole at 320 CSS pixels, with an id on all that takes focus" do
      browser = open!(at(unquote(path)), width: 320, height: 640)

      %{"drawn" => drawn, "cut" => cut} = Browser.evaluate(browser, @cut_off)
      assert drawn > 0, "nothing was drawn, so this asserts nothing"
      assert cut == [], "cut off at 320px: #{inspect(cut)}"
      assert unidentified(browser) == []

      assert Browser.evaluate(browser, """
             const ids = [...document.querySelectorAll("[id]")].map((e) => e.id);
             return ids.filter((id, at) => ids.indexOf(id) !== at);
             """) == []
    end
  end

  test "A.4.2 a tick and a button are a finger's size where density is comfortable", context do
    browser =
      open!("/findings/kinds/#{@taken}?group=#{context.taken}", width: 320, height: 640)

    Browser.evaluate(
      browser,
      ~s|document.documentElement.dataset.density = "comfortable"; return true;|
    )

    for selector <- ["#kind-set_aside", "#kind-files label"] do
      %{"width" => width, "height" => height} = Browser.box(browser, selector)
      assert width >= 44 and height >= 44, "#{selector} is #{width} by #{height}"
    end
  end

  test "§17.7 by keyboard a file is unticked, the rest set aside, and focus and the outcome reach the person",
       context do
    browser = open!("/findings/kinds/#{@taken}?group=#{context.taken}")

    "#" <> first =
      Browser.evaluate(
        browser,
        ~s|return "#" + document.querySelector("#kind-files input[type=checkbox]").id|
      )

    Browser.type(browser, "##{first}", " ")

    Browser.await(
      browser,
      ~s|return document.querySelector("#kind-set_aside").textContent.includes("Set aside 2")|
    )

    assert {"input", ^first} = Browser.focused(browser)
    Browser.press(browser, "#kind-set_aside")
    Browser.await_element(browser, "#last-decided")

    assert announced(browser) == "2 set aside"

    refute Browser.evaluate(browser, ~s|return document.querySelector("##{first}").checked|)

    {tag, id} = Browser.focused(browser)
    refute tag == "body", "focus fell to the document after the files were set aside"
    refute id == ""
  end

  test "§17.7 a group set aside from its row leaves, and focus moves on", context do
    browser = open!("/findings")
    row = "#findings-group-#{@taken}-#{context.taken}"

    Browser.press(browser, "#{row}-act")
    Browser.await(browser, ~s|return !document.querySelector("#{row}")|)

    assert announced(browser) == "3 set aside"
    {tag, id} = Browser.focused(browser)
    refute tag == "body", "focus fell to the document after the group was set aside"
    refute id == ""
  end

  test "§17.7 Enter on a tick or a kind starts nothing", context do
    browser = open!("/findings/kinds/#{@undecided}?group=#{context.undecided}")

    Browser.press(browser, "#kind-files input[type=checkbox]")
    Browser.press(browser, "#say-photograph")
    Browser.await_element(browser, "#say-photograph")

    assert Browser.evaluate(browser, "return window.location.pathname") ==
             "/findings/kinds/#{@undecided}"

    refute Browser.showing?(browser, "#last-decided")
    assert [%{kind: "scan"}] = SayKind.runs(5)
  end

  test "a file unticked stays so when the connection is lost and found again", context do
    browser = open!("/findings/kinds/#{@taken}?group=#{context.taken}")
    Browser.click(browser, "#kind-files input[type=checkbox]")

    chosen = ~s|document.querySelector("#kind-set_aside").textContent.includes("Set aside 2")|
    Browser.await(browser, "return #{chosen}")

    Browser.evaluate(browser, "window.liveSocket.disconnect(); return true;")
    Browser.await(browser, "return !window.liveSocket.main.isConnected()")
    Browser.evaluate(browser, "window.liveSocket.connect(); return true;")
    Browser.await(browser, "return window.liveSocket.main.isConnected() && #{chosen}")

    refute Browser.evaluate(
             browser,
             ~s|return document.querySelector("#kind-files input[type=checkbox]").checked|
           )
  end

  test "choosing a group brings its files into view", context do
    for number <- 1..12,
        do: found!(@taken, lying!("music", "Folder #{number}/1.flac"), %{}, :place)

    browser = open!("/findings/kinds/#{@taken}", width: 390, height: 640)
    Browser.click(browser, "#kind-group-#{context.taken}-link")
    Browser.await_element(browser, "#kind-group")

    Browser.await(browser, """
    const top = document.querySelector("#kind-group").getBoundingClientRect().top;
    return top >= 0 && top < window.innerHeight;
    """)
  end

  test "a picture of no decided kind is drawn from its own bytes", %{
    principal: principal,
    books: books
  } do
    file = Path.join(books, "envelope.jpg")
    File.write!(file, IngestFixtures.media!(:jpeg))

    finding =
      Actor.as(principal.id, fn ->
        recorded = lying!("books", "envelope.jpg")
        %File.Stat{size: size, mtime: mtime} = File.stat!(file, time: :posix)

        recorded
        |> Ecto.Changeset.change(size: size, mtime: mtime)
        |> Pluteus.Repo.update!()
        |> then(
          &found!(@undecided, &1, %{"format" => "fmt/43", "media_class" => "image"}, :identify)
        )
      end)

    assert {:ok, %{media_type: "image/jpeg"}} = UndecidedPicture.fetch(finding.id)
    browser = open!("/findings/kinds/#{@undecided}?finding=#{finding.id}")

    Browser.await(browser, """
    const drawn = document.querySelector("#finding-picture");
    return drawn && drawn.complete && drawn.naturalWidth > 0;
    """)
  end

  test "A.2.6 the group chosen is told apart under forced colours", context do
    browser = open!("/findings/kinds/#{@taken}?group=#{context.taken}")
    Browser.emulate_media(browser, %{"forced-colors" => "active"})

    assert Browser.evaluate(browser, """
           const link = document.querySelector("#kind-groups a[aria-current]");
           const mark = getComputedStyle(link, "::before");
           return parseFloat(mark.width) > 0 &&
             mark.backgroundColor !== getComputedStyle(document.body).backgroundColor;
           """)
  end

  test "A.2.7 the list shown is marked by more than its edge under forced colours" do
    browser = open!("/findings/set-aside")
    Browser.emulate_media(browser, %{"forced-colors" => "active"})

    assert Browser.evaluate(browser, """
           return [...document.querySelectorAll("[id^=findings-tab-]")].map((tab) =>
             [...tab.querySelectorAll("svg")].some((glyph) => glyph.getClientRects().length > 0));
           """) == [false, true, false]
  end

  test "§7. the rail's row holds counts in the tens of thousands" do
    browser = open!("/findings")

    for said <- ["1,234 damaged", "12,345 damaged", "12,345 to decide"] do
      %{"past" => past, "below" => below} =
        Browser.evaluate(browser, """
        const row = document.querySelector("#rail-findings");
        const count = document.querySelector("#rail-findings-count");
        count.lastChild.textContent = "#{said}";
        const [outer, inner] = [row, count].map((e) => e.getBoundingClientRect());
        return {
          past: inner.right - outer.right + parseFloat(getComputedStyle(row).paddingRight),
          below: inner.bottom - outer.bottom
        };
        """)

      assert past < 0.5, "#{said} runs #{past} px past its row"
      assert below <= 0, "#{said} runs #{below} px below its row"
    end
  end

  for {name, path} <- [{"on its own page", "/findings"}, {"on another page", "/people"}] do
    test "A.2.7 §17.9 what the rail says of the findings is read under forced colours #{name}" do
      browser = open!(unquote(path))
      Browser.emulate_media(browser, %{"forced-colors" => "active"})

      %{"said" => said, "words" => words, "mark" => mark} =
        Browser.evaluate(browser, """
        const ink = document.createElement("canvas").getContext("2d", {willReadFrequently: true});
        const light = (colour) => {
          ink.clearRect(0, 0, 1, 1);
          ink.fillStyle = colour;
          ink.fillRect(0, 0, 1, 1);
          const [r, g, b] = [...ink.getImageData(0, 0, 1, 1).data].slice(0, 3).map((c) => {
            const part = c / 255;
            return part <= 0.04045 ? part / 12.92 : ((part + 0.055) / 1.055) ** 2.4;
          });
          return 0.2126 * r + 0.7152 * g + 0.0722 * b;
        };
        const clear = (colour) => colour.endsWith(", 0)") && colour.startsWith("rgba");
        const behind = (e) => {
          const colour = getComputedStyle(e).backgroundColor;
          return clear(colour) ? behind(e.parentElement) : colour;
        };
        const apart = (one, other) => {
          const [low, high] = [light(one), light(other)].sort((a, b) => a - b);
          return (high + 0.05) / (low + 0.05);
        };
        const count = document.querySelector("#rail-findings-count");
        const ground = behind(count.parentElement);
        const glyph = count.querySelector("svg");
        const mark = getComputedStyle(glyph || count.querySelector("[aria-hidden]"));
        return {
          said: count.textContent.trim(),
          words: apart(getComputedStyle(count).color, ground),
          mark: apart(glyph ? mark.color : mark.backgroundColor, ground)
        };
        """)

      assert said == "1 damaged"
      assert words >= 4.5, "the words stand #{words} to 1 from their ground"
      assert mark >= 3, "the mark stands #{mark} to 1 from its ground"
    end
  end

  test "§7. In a right-to-left document a row's name keeps to the side its line starts on",
       context do
    browser = open!("/findings")
    Browser.evaluate(browser, ~s|document.documentElement.dir = "rtl"; return true;|)
    row = "#findings-group-#{@taken}-#{context.taken}"

    assert Browser.evaluate(browser, """
           const row = document.querySelector("#{row}").getBoundingClientRect();
           const name = document.querySelector("#{row}-link bdi").getBoundingClientRect();
           return row.right - name.right < name.left - row.left;
           """)
  end

  defp at("/findings/kinds/position_taken?finding=" = path) do
    [%{id: id} | _rest] =
      for f <- Pluteus.Ingest.open_findings(), f.kind == @taken, do: f

    path <> id
  end

  defp at(path), do: path

  defp announced(browser) do
    Browser.evaluate(
      browser,
      ~s|return document.querySelector("#shell-announcement").textContent.trim()|
    )
  end

  defp everything!(principal) do
    for number <- 1..3,
        do: found!(@taken, lying!("music", "#{@long}/#{number}. #{@long}.flac"), %{}, :place)

    [picture | _rest] = for name <- ~w(a b c), do: picture!("books", "#{@long}/#{name}.jpg")
    {:ok, _run} = SayKind.start(principal, "scan", [picture.id])

    for {act, folder} <- [set_aside: "Lantern Bay", try_again: "Lantern Moor"] do
      found = found!(@taken, lying!("music", "#{folder} #{@long}/1.flac"), %{}, :place)
      1 = apply(Findings, act, [{:findings, [found.id]}, principal])
    end

    found!("text_is_not_utf8", lying!("books", "An Author/Notes.txt"), %{}, :normalize)

    held =
      for copy <- 1..2 do
        HeldTwiceFixtures.held!(@long, "film", "films/#{@long}/#{copy}.mkv", bytes: "film")
      end

    {:ok, _} = Assets.record_verification(hd(held).asset, :mismatched)
    Dedup.detect()
  end

  defp mounted!(name) do
    configured = Application.fetch_env!(:pluteus, Pluteus.Library)
    path = Path.join(System.tmp_dir!(), "pluteus-#{name}-#{System.unique_integer([:positive])}")
    sentinel = Path.join(path, Mount.sentinel())
    File.mkdir_p!(Path.dirname(sentinel))
    File.write!(sentinel, "")

    on_exit(fn ->
      Application.put_env(:pluteus, Pluteus.Library, configured)
      File.rm_rf!(path)
    end)

    root = %{name: name, path: path, verification_interval_seconds: 86_400}
    Application.put_env(:pluteus, Pluteus.Library, Keyword.put(configured, :roots, [root]))
    path
  end
end
