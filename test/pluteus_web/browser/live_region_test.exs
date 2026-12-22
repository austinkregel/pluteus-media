defmodule PluteusWeb.Browser.LiveRegionTest do
  @moduledoc "Live regions in a playing transport carry no position, buffer state or progress value."

  use PluteusWeb.BrowserCase

  @live """
  const live = (node) => {
    for (let e = node && node.nodeType === 1 ? node : node && node.parentElement;
         e && e !== document.documentElement;
         e = e.parentElement) {
      const politeness = e.getAttribute("aria-live");
      if (politeness && politeness !== "off") return e;
      if (["status", "alert", "log", "marquee"].includes(e.getAttribute("role"))) return e;
    }
    return null;
  };
  const named = (e) => e ? (e.id ? "#" + e.id : e.tagName.toLowerCase()) : null;
  """

  setup do
    %{release: a_release!()}
  end

  describe "43. No live region contains a position, a buffer state or a progress value" do
    test "§17.7 no value a person scrubs or watches sits inside any live region",
         %{release: release} do
      browser = playing!(release)

      %{"regions" => regions, "carriers" => carriers, "inside" => inside} =
        Browser.evaluate(browser, """
        #{@live}
        const regions = [...document.querySelectorAll("*")].filter((e) => live(e) === e);
        const carriers = [...document.querySelectorAll(
          "input[type=range], progress, meter, [aria-valuenow], [aria-valuetext], " +
          "[role=slider], [role=progressbar], [role=meter], [role=timer], #transport-elapsed"
        )];
        return {
          regions: regions.map(named),
          carriers: carriers.map(named),
          inside: carriers.filter((c) => live(c)).map((c) => named(c) + " in " + named(live(c)))
        };
        """)

      assert regions != [], "no live region was rendered, so this asserts nothing"
      assert carriers != [], "no value carrier was rendered, so this asserts nothing"

      assert inside == [],
             "a value is rendered inside a live region, which would announce it as it " <>
               "changed: #{inspect(inside)}"
    end

    test "nothing that changes while it plays changes inside a live region",
         %{release: release} do
      browser = playing!(release)

      Browser.evaluate(browser, """
      #{@live}
      window.__changed = [];
      new MutationObserver((records) => records.forEach((r) => {
        window.__changed.push({at: named(r.target.nodeType === 1 ? r.target : r.target.parentElement),
                               region: named(live(r.target))});
      })).observe(document.body, {subtree: true, childList: true, characterData: true,
                                  attributes: true});
      window.__from = document.querySelector("#transport-medium").currentTime;
      return true;
      """)

      Process.sleep(2_500)

      %{"changed" => changed, "advanced" => advanced} =
        Browser.evaluate(browser, """
        return {changed: window.__changed,
                advanced: document.querySelector("#transport-medium").currentTime - window.__from};
        """)

      assert advanced > 1.0, "playback advanced #{advanced}s, so nothing was watched ticking"
      assert changed != [], "nothing on the page changed while it played"

      in_regions = changed |> Enum.filter(& &1["region"]) |> Enum.uniq()

      assert in_regions == [],
             "these changed inside a live region while it played: #{inspect(in_regions)}"
    end

    test "nothing focusable on a playing transport is without an id", %{release: release} do
      browser = playing!(release)

      Browser.click(browser, "#transport-queue-toggle")
      Browser.await(browser, ~s|return !!document.querySelector("#transport-queue li button")|)

      found = unidentified(browser)

      assert found == [],
             "#{length(found)} focusable element(s) carry no id:\n" <>
               Enum.map_join(found, "\n", &"  #{&1}")
    end
  end
end
