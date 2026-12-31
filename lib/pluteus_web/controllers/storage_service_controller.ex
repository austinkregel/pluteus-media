defmodule PluteusWeb.StorageServiceController do
  @moduledoc "What a storage service asks, sends and reports, identified by its key."

  use PluteusWeb, :controller

  alias Pluteus.StorageServices
  alias PluteusWeb.Problem

  @protocol 2
  @wait_seconds 60
  @most_leases 1_000
  @part_bytes 16 * 1024 * 1024
  @longest_said 500

  plug :keyed
  plug :admitted when action != :join

  def join(conn, %{"protocol" => @protocol} = params) do
    with {:ok, stopped} <- stopped(params),
         said = params |> Map.take(["name", "version", "roots"]) |> Map.merge(stopped),
         {:ok, service} <- StorageServices.join(conn.assigns.key, said) do
      json(conn, %{"standing" => StorageServices.standing(service)})
    else
      {:invalid, detail} -> invalid(conn, detail)
      {:error, :revoked} -> revoked(conn)
      {:error, :too_many_waiting} -> too_many(conn)
      {:error, %Ecto.Changeset{} = changeset} -> invalid(conn, said_wrong(changeset))
    end
  end

  def join(conn, _params), do: another_protocol(conn)

  defp stopped(%{"stopped" => %{"at" => at, "because" => because}})
       when is_binary(at) and is_binary(because),
       do: {:ok, %{"stopped_at" => at, "stopped_because" => because}}

  defp stopped(%{"stopped" => _not_a_stop}),
    do: {:invalid, "a stop states when it was, and because of what"}

  defp stopped(_never_stopped), do: {:ok, %{}}

  def claim(conn, %{"protocol" => @protocol, "roots" => roots}) when is_list(roots) do
    case StorageServices.claim(conn.assigns.service, roots) do
      {:ok, files} ->
        json(conn, %{
          "lease_seconds" => StorageServices.lease_seconds(),
          "wait_seconds" => @wait_seconds,
          "work" => Enum.map(files, &work/1)
        })

      {:error, changeset} ->
        invalid(conn, said_wrong(changeset))
    end
  end

  def claim(conn, %{"protocol" => @protocol}),
    do: invalid(conn, "a claim names the roots served")

  def claim(conn, _params), do: another_protocol(conn)

  def extend(conn, %{"leases" => leases})
      when is_list(leases) and length(leases) <= @most_leases do
    if Enum.all?(leases, &uuid?/1),
      do: json(conn, %{"held" => StorageServices.extend(conn.assigns.service, leases)}),
      else: invalid(conn, "a lease is an identifier")
  end

  def extend(conn, _params), do: invalid(conn, "leases is not a list of leases")

  def part(conn, %{"lease" => lease, "offset" => offset}) do
    with true <- uuid?(lease) || {:invalid, "a lease is an identifier"},
         {:ok, offset} <- offset(offset),
         {:ok, bytes, conn} <- part_of(conn),
         :ok <- as_digested(conn, bytes),
         :ok <- StorageServices.take_part(conn.assigns.service, lease, offset, bytes) do
      json(conn, %{"recorded" => true})
    else
      {:invalid, detail} ->
        invalid(conn, detail)

      {:error, :lease_not_held} ->
        not_held(conn)

      {:error, :out_of_place} ->
        invalid(conn, "a part begins where the bytes held end, or before")

      {:error, :too_long} ->
        too_long(conn, "more was sent than the file holds")

      {:more, _bytes, conn} ->
        too_long(conn, "a part is at most #{@part_bytes} bytes")
    end
  end

  defp offset(said) do
    case Integer.parse(said) do
      {offset, ""} when offset >= 0 -> {:ok, offset}
      _not_an_offset -> {:invalid, "an offset is a count of bytes"}
    end
  end

  defp part_of(conn) do
    case get_req_header(conn, "content-type") do
      ["application/octet-stream"] -> read_body(conn, length: @part_bytes)
      _another -> {:invalid, "a part is application/octet-stream"}
    end
  end

  defp as_digested(conn, bytes) do
    digest = Base.encode64(:crypto.hash(:sha256, bytes))

    if get_req_header(conn, "content-digest") == ["sha-256=:#{digest}:"],
      do: :ok,
      else: {:invalid, "the part is not the one its digest is of"}
  end

  def report(conn, %{"lease" => lease} = params) do
    with true <- uuid?(lease) || {:invalid, "a lease is an identifier"},
         {:ok, report} <- reported(params) do
      case StorageServices.report(conn.assigns.service, lease, report) do
        :recorded -> json(conn, %{"recorded" => true})
        {:not_recorded, why} -> json(conn, %{"recorded" => false, "because" => why})
        {:error, :lease_not_held} -> not_held(conn)
        {:error, :another_kind} -> invalid(conn, "the lease is of another kind of work")
      end
    else
      {:invalid, detail} -> invalid(conn, detail)
    end
  end

  defp work(%{kind: :digest} = file), do: described(file)
  defp work(%{kind: :audio} = file), do: file |> described() |> Map.put("send", file.send)

  defp described(file) do
    %{
      "kind" => file.kind,
      "lease" => file.lease,
      "root" => file.root,
      "path" => file.path,
      "size" => file.size,
      "mtime" => file.mtime
    }
  end

  defp reported(%{"outcome" => "read"} = read) do
    %{"size" => size, "mtime" => mtime, "sample" => sample, "digest" => digest} =
      Map.merge(%{"size" => nil, "mtime" => nil, "sample" => nil, "digest" => nil}, read)

    if is_integer(size) and is_integer(mtime) and sha256?(sample) and sha256?(digest),
      do: {:ok, {:read, %{size: size, mtime: mtime, sample: sample, digest: digest}}},
      else: {:invalid, "a reading states a size, an mtime, a sample and a digest"}
  end

  defp reported(%{"outcome" => "sent", "size" => size, "mtime" => mtime, "sent" => sent})
       when is_integer(size) and is_integer(mtime) and is_integer(sent) and sent > 0,
       do: {:ok, {:sent, %{size: size, mtime: mtime, sent: sent}}}

  defp reported(%{"outcome" => "sent"}),
    do: {:invalid, "sound sent states a size, an mtime and how much was sent"}

  defp reported(%{"outcome" => "unsendable", "error" => error}) when is_binary(error) do
    if error =~ ~r/\A[[:print:]]{1,#{@longest_said}}\z/u,
      do: {:ok, {:unsendable, error}},
      else: {:invalid, "error is not a line of at most #{@longest_said} characters"}
  end

  defp reported(%{"outcome" => "changed"}), do: {:ok, :changed}
  defp reported(%{"outcome" => "missing"}), do: {:ok, :missing}

  defp reported(%{"outcome" => "unreadable", "error" => error}) when is_binary(error) do
    if error =~ ~r/\A[A-Z0-9_]{1,40}\z/,
      do: {:ok, {:unreadable, error}},
      else: {:invalid, "error is not the name of an error"}
  end

  defp reported(_report), do: {:invalid, "the outcome is not one that is reported"}

  defp sha256?(value), do: is_binary(value) and value =~ ~r/\A[0-9a-f]{64}\z/

  defp uuid?(value), do: is_binary(value) and match?({:ok, ^value}, Ecto.UUID.cast(value))

  defp keyed(conn, _opts) do
    with ["Bearer " <> key] <- get_req_header(conn, "authorization"),
         {:ok, <<_key::binary-size(32)>>} <- Base.url_decode64(key, padding: false) do
      assign(conn, :key, key)
    else
      _no_key -> conn |> refuse(401, "unauthenticated", "no key is presented") |> halt()
    end
  end

  defp admitted(conn, _opts) do
    case StorageServices.admit(conn.assigns.key) do
      {:ok, service} -> assign(conn, :service, service)
      {:error, :revoked} -> conn |> revoked() |> halt()
      {:error, _waiting_or_unknown} -> conn |> not_approved() |> halt()
    end
  end

  defp revoked(conn), do: refuse(conn, 403, "revoked", "this storage service is revoked")

  defp not_approved(conn),
    do: refuse(conn, 403, "not-approved", "this storage service is not approved")

  defp too_many(conn),
    do: refuse(conn, 429, "too-many-waiting", "too many storage services wait for approval")

  defp not_held(conn), do: refuse(conn, 409, "lease-not-held", "no such lease is held")

  defp too_long(conn, detail), do: refuse(conn, 413, "too-long", detail)

  defp another_protocol(conn), do: invalid(conn, "not protocol #{@protocol}")

  defp invalid(conn, detail), do: refuse(conn, 400, "invalid-request", detail)

  defp said_wrong(changeset) do
    Enum.map_join(changeset.errors, "; ", fn {field, {message, _opts}} ->
      "#{field} #{message}"
    end)
  end

  defp refuse(conn, status, type, detail),
    do: Problem.send(conn, status, %{type: Problem.type(type), title: type, detail: detail})
end
