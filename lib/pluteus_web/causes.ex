defmodule PluteusWeb.Causes do
  @moduledoc "Why a job failed, in words, from the error it recorded."

  alias PluteusWeb.Performance.Figures

  @type cause :: %{said: String.t(), detail: String.t() | nil}

  @reasons %{
    ":econnrefused" => "Connection refused",
    ":nxdomain" => "Name not found",
    ":ehostunreach" => "Host unreachable",
    ":enetunreach" => "Network unreachable",
    ":timeout" => "Timed out"
  }

  @connection ~r/\{:to_address, \{~c"([^"]+)", (\d+)\}\}.*\[:inet6?\], (.+?)\}\]/
  @answered ~r/\A\{(?::unexpected, )?(\d{3}), (.*)\}\z/
  @returned ~r/\A\*\* \(Oban\.PerformError\) \S+ failed with \{:(?:error|cancel|discard), (.*)\}\z/
  @timed_out ~r/\A\*\* \(Oban\.TimeoutError\) \S+ timed out after (\d+)ms\z/
  @raised ~r/\A\*\* \(([\w.]+)\) (.+)\z/

  @doc "The cause the first line of an error states, that line where it is none known, or that there is no error."
  @spec of(String.t() | nil) :: cause()
  def of(nil), do: %{said: "No error recorded", detail: nil}

  def of(error) do
    [line | _trace] = String.split(error, "\n", parts: 2)

    cond do
      found = Regex.run(@connection, line, capture: :all_but_first) -> unreachable(found)
      found = Regex.run(@returned, line, capture: :all_but_first) -> returned(hd(found))
      found = Regex.run(@timed_out, line, capture: :all_but_first) -> timed_out(hd(found))
      found = Regex.run(@raised, line, capture: :all_but_first) -> raised(found)
      true -> %{said: line, detail: nil}
    end
  end

  @doc "A cause on one line."
  @spec said(cause()) :: String.t()
  def said(%{said: said, detail: nil}), do: said
  def said(%{said: said, detail: detail}), do: "#{said} · #{detail}"

  defp unreachable([host, port, reason]),
    do: %{said: "#{host}:#{port} unreachable", detail: Map.get(@reasons, reason, reason)}

  defp returned(":no_musicbrainz_contact_configured"),
    do: %{said: "No MusicBrainz contact", detail: "MUSICBRAINZ_CONTACT not set"}

  defp returned(":timeout"), do: %{said: "Timed out", detail: nil}

  defp returned(reason) do
    case Regex.run(@answered, reason, capture: :all_but_first) do
      [status, body] -> %{said: "Answered #{status}", detail: body}
      nil -> %{said: reason, detail: nil}
    end
  end

  defp timed_out(milliseconds) do
    after_time = milliseconds |> String.to_integer() |> Kernel.*(1_000) |> Figures.time()
    %{said: "Timed out after #{after_time}", detail: nil}
  end

  defp raised([error, message]), do: %{said: message, detail: error}
end
