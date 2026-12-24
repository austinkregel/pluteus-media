defmodule Pluteus.Browser do
  @moduledoc "A browser driven over WebDriver, for checking what the interface renders."

  @driver "chromedriver"
  @port 9515
  @host "http://127.0.0.1:#{@port}"
  @webdriver_enter_key "\uE007"

  @typedoc "A running browser and the session open on it."
  @type t :: %{session: String.t(), driver: port()}

  @doc "Starts a browser and opens a URL under a session cookie, on a declared surface."
  @spec open(String.t(), keyword()) :: t()
  def open(url, options \\ []) do
    width = Keyword.get(options, :width, 1280)
    height = Keyword.get(options, :height, 900)
    session = Keyword.get(options, :session)
    surface = Keyword.get(options, :surface, "near")

    browser = start(width, height)
    viewport(browser, width, height)
    %URI{} = uri = URI.parse(url)

    go(browser, "#{uri.scheme}://#{uri.host}#{port_of(uri)}/auth/signed-out")

    if surface, do: cookie(browser, "pluteus_surface", surface)
    if session, do: cookie(browser, PluteusWeb.Session.cookie(), session)

    go(browser, url)
    drawn!(browser, width, height)

    browser
  end

  defp viewport(%{session: session}, width, height) do
    request(:post, "/session/#{session}/goog/cdp/execute", %{
      cmd: "Emulation.setDeviceMetricsOverride",
      params: %{width: width, height: height, deviceScaleFactor: 1, mobile: false}
    })
  end

  defp drawn!(browser, width, height) do
    case evaluate(browser, "return [window.innerWidth, window.innerHeight]") do
      [^width, ^height] ->
        :ok

      [drawn_width, drawn_height] ->
        close(browser)

        raise "a #{width}×#{height} viewport was asked for and the browser drew " <>
                "#{drawn_width}×#{drawn_height}"
    end
  end

  @doc "Closes the session and stops the driver."
  @spec close(t()) :: :ok
  def close(%{session: session, driver: driver}) do
    _ = request(:delete, "/session/#{session}", nil)

    if Port.info(driver), do: Port.close(driver)

    :ok
  end

  @doc "Loads a URL and waits for the document to be ready and any LiveView on it to have joined."
  @spec go(t(), String.t()) :: :ok
  def go(%{session: session} = browser, url) do
    request(:post, "/session/#{session}/url", %{url: url})
    await(browser, "return document.readyState === 'complete'")

    await(browser, """
    if (!document.querySelector("[data-phx-main]")) return true;
    if (!window.liveSocket) return false;
    return !!(window.liveSocket.main && window.liveSocket.main.isConnected());
    """)

    :ok
  end

  @doc "What the page is drawn as, as PNG bytes."
  @spec picture(t()) :: binary()
  def picture(%{session: session}) do
    request(:get, "/session/#{session}/screenshot", nil)
    |> Base.decode64!(ignore: :whitespace)
  end

  @doc "The document as it stands now."
  @spec document(t()) :: String.t()
  def document(%{session: session}), do: request(:get, "/session/#{session}/source", nil)

  @doc "Evaluates JavaScript in the page and answers with what it returned."
  @spec evaluate(t(), String.t(), [term()]) :: term()
  def evaluate(%{session: session}, script, arguments \\ []) do
    request(:post, "/session/#{session}/execute/sync", %{script: script, args: arguments})
  end

  @doc "Runs a script at the start of every document the session loads from now on."
  @spec on_every_document(t(), String.t()) :: :ok
  def on_every_document(%{session: session}, script) do
    request(:post, "/session/#{session}/goog/cdp/execute", %{
      cmd: "Page.addScriptToEvaluateOnNewDocument",
      params: %{source: script}
    })

    :ok
  end

  @doc "Has the page answer media queries as a person's system would, for the features given."
  @spec emulate_media(t(), %{String.t() => String.t()}) :: :ok
  def emulate_media(%{session: session}, features) do
    request(:post, "/session/#{session}/goog/cdp/execute", %{
      cmd: "Emulation.setEmulatedMedia",
      params: %{features: Enum.map(features, fn {name, value} -> %{name: name, value: value} end)}
    })

    :ok
  end

  @doc "Clicks the first element a CSS selector names."
  @spec click(t(), String.t()) :: :ok
  def click(%{session: session} = browser, selector) do
    id = element(browser, selector)
    request(:post, "/session/#{session}/element/#{id}/click", %{})
    :ok
  end

  @doc "Presses Enter on the first element a CSS selector names, as a keyboard does."
  @spec press(t(), String.t()) :: :ok
  def press(browser, selector), do: type(browser, selector, @webdriver_enter_key)

  @doc "Types text into the first element a CSS selector names, as a keyboard does, focusing it first."
  @spec type(t(), String.t(), String.t()) :: :ok
  def type(%{session: session} = browser, selector, text) do
    id = element(browser, selector)
    request(:post, "/session/#{session}/element/#{id}/value", %{text: text})
    :ok
  end

  @doc "Moves focus to the first element a CSS selector names, as a keyboard would."
  @spec focus(t(), String.t()) :: :ok
  def focus(browser, selector) do
    evaluate(browser, "document.querySelector(arguments[0]).focus()", [selector])
    :ok
  end

  @doc "What the document is focusing, as `{tag, id}`."
  @spec focused(t()) :: {String.t(), String.t()}
  def focused(browser) do
    [tag, id] =
      evaluate(browser, """
      const a = document.activeElement;
      return [a ? a.tagName.toLowerCase() : 'none', a ? (a.id || '') : ''];
      """)

    {tag, id}
  end

  @doc "Whether a CSS selector matches anything."
  @spec showing?(t(), String.t()) :: boolean()
  def showing?(browser, selector) do
    evaluate(browser, "return document.querySelector(arguments[0]) !== null", [selector])
  end

  @doc "The box a selector's element occupies, in CSS pixels."
  @spec box(t(), String.t()) :: %{String.t() => number()}
  def box(browser, selector) do
    evaluate(
      browser,
      """
      const e = document.querySelector(arguments[0]);
      if (!e) return null;
      const r = e.getBoundingClientRect();
      return {x: r.x, y: r.y, width: r.width, height: r.height};
      """,
      [selector]
    )
  end

  @doc "Waits until a script returns something truthy, or raises saying what it was waiting for."
  @spec await(t(), String.t(), pos_integer()) :: :ok
  def await(browser, script, within \\ 10_000) do
    deadline = System.monotonic_time(:millisecond) + within

    waiting(browser, script, deadline, script)
  end

  @doc "Waits until a CSS selector matches."
  @spec await_element(t(), String.t(), pos_integer()) :: :ok
  def await_element(browser, selector, within \\ 10_000) do
    deadline = System.monotonic_time(:millisecond) + within

    waiting(
      browser,
      "return document.querySelector(arguments[0]) !== null",
      deadline,
      "the element #{selector}",
      [selector]
    )
  end

  @doc "Whatever the page logged, without the live-reload frame's messages."
  @spec console(t()) :: [String.t()]
  def console(%{session: session}) do
    types = request(:get, "/session/#{session}/se/log/types", nil)

    unless is_list(types) and "browser" in types do
      raise "#{@driver} offers no browser log for this session, though it was asked for " <>
              "one: it answered #{inspect(types)}"
    end

    Enum.reject(logged(session), &echoed?/1)
  end

  defp echoed?(message), do: String.contains?(message, "/phoenix/live_reload/frame")

  @doc "Which transport the live socket settled on, or nil where no socket was opened."
  @spec transport(t()) :: String.t() | nil
  def transport(browser) do
    evaluate(browser, """
    if (!window.liveSocket) return null;
    const t = window.liveSocket.socket.transport;
    return t && t.name ? t.name : (window.liveSocket.socket.transportName || null);
    """)
  end

  defp start(width, height) do
    driver =
      Port.open({:spawn_executable, System.find_executable(@driver)}, [
        :binary,
        :exit_status,
        args: ["--port=#{@port}", "--silent"]
      ])

    ready(driver, System.monotonic_time(:millisecond) + 10_000)

    %{session: session(width, height), driver: driver}
  end

  defp ready(driver, deadline) do
    if System.monotonic_time(:millisecond) > deadline do
      Port.close(driver)
      raise "#{@driver} did not answer on port #{@port} within ten seconds"
    end

    case :httpc.request(:get, {~c"#{@host}/status", []}, [{:timeout, 500}], []) do
      {:ok, {{_version, 200, _reason}, _headers, _body}} ->
        :ok

      _not_yet ->
        Process.sleep(100)
        ready(driver, deadline)
    end
  end

  defp session(width, height) do
    body = %{
      capabilities: %{
        alwaysMatch: %{
          "browserName" => "chrome",
          "goog:chromeOptions" => %{
            "binary" => System.find_executable("chromium"),
            "args" => [
              "--headless=new",
              "--no-sandbox",
              "--disable-gpu",
              "--hide-scrollbars",
              "--force-device-scale-factor=1",
              "--window-size=#{width},#{height}"
            ]
          },
          "goog:loggingPrefs" => %{"browser" => "ALL"}
        }
      }
    }

    request(:post, "/session", body)["sessionId"]
  end

  defp element(%{session: session}, selector) do
    found =
      request(:post, "/session/#{session}/element", %{
        using: "css selector",
        value: selector
      })

    case Map.values(found) do
      [id | _rest] -> id
      [] -> raise "no element answered the selector #{selector}"
    end
  end

  defp logged(session) do
    request(:post, "/session/#{session}/se/log", %{type: "browser"})
    |> Enum.map(& &1["message"])
  end

  defp waiting(browser, script, deadline, what, arguments \\ []) do
    cond do
      evaluate(browser, script, arguments) ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        raise "waited ten seconds for #{what} and it never came"

      true ->
        Process.sleep(50)
        waiting(browser, script, deadline, what, arguments)
    end
  end

  defp port_of(%URI{port: nil}), do: ""
  defp port_of(%URI{scheme: "http", port: 80}), do: ""
  defp port_of(%URI{scheme: "https", port: 443}), do: ""
  defp port_of(%URI{port: port}), do: ":#{port}"

  defp cookie(%{session: session}, name, value) do
    request(:post, "/session/#{session}/cookie", %{
      cookie: %{name: name, value: value, path: "/"}
    })
  end

  defp request(method, path, body) do
    url = ~c"#{@host}#{path}"
    encoded = body && Jason.encode!(body)

    arguments =
      case method do
        :get -> {url, []}
        :delete -> {url, []}
        :post -> {url, [], ~c"application/json", encoded}
      end

    case :httpc.request(method, arguments, [{:timeout, 60_000}], body_format: :binary) do
      {:ok, {{_version, status, _reason}, _headers, answered}} when status in 200..299 ->
        Jason.decode!(answered)["value"]

      {:ok, {{_version, _status, _reason}, _headers, answered}} ->
        raise "#{@driver} refused #{method} #{path}: #{refusal(answered)}"

      {:error, reason} ->
        raise "#{@driver} could not be reached for #{method} #{path}: #{inspect(reason)}"
    end
  end

  defp refusal(answered) do
    case Jason.decode(answered) do
      {:ok, %{"value" => %{"message" => message}}} -> message
      _unreadable -> answered
    end
  end
end
