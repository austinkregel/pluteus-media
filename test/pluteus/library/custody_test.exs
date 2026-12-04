defmodule Pluteus.Library.CustodyTest do
  @moduledoc """
  What the deployment does not do to a file in a library root, whatever happens to the
  holding it realizes ([spec-01] §14.3, [spec-03] §4.3, [spec-04] §4.7).
  """

  use Pluteus.DataCase, async: true

  alias Pluteus.Assets
  alias Pluteus.Catalog
  alias Pluteus.Ingest.Place
  alias Pluteus.Library
  alias Pluteus.Lifecycle
  alias Pluteus.Principals
  alias Pluteus.Storage
  alias Pluteus.Storage.Mount
  alias Pluteus.StorageFixtures

  setup do
    {:ok, principal} = Principals.create_principal(%{role: "member"})
    %{principal: principal}
  end

  # A recording the household's own tools filed into the test root, catalogued where it
  # lies, as adoption would leave it.
  defp in_the_library!(name) do
    root = Library.root!("library")

    sentinel = Path.join(root.path, Mount.sentinel())
    File.mkdir_p!(Path.dirname(sentinel))
    File.write!(sentinel, "")

    relative = "#{System.unique_integer([:positive])}/#{name}.png"
    file = Path.join(root.path, relative)
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, StorageFixtures.png(name))
    on_exit(fn -> File.rm_rf!(Path.dirname(file)) end)

    {:ok, %{work: work, manifestation: edition}} =
      Catalog.create_work(%{nomen_string: name, provenance: :automatic})

    {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), "scan", :automatic)
    {:ok, %{digital_item: item}} = Catalog.create_digital_item(edition.id, name)

    {:ok, %{asset: asset}} =
      Catalog.create_asset(
        item.id,
        %{
          location: Storage.library_location("library", relative),
          essence: :lossless,
          verification_interval_seconds: root.verification_interval_seconds,
          roles: [%{role_class: :acquired, role: "original-scan"}]
        },
        "#{name}.png"
      )

    %{work: work, item: item, asset: asset, file: file, bytes: File.read!(file)}
  end

  test "purging a holding whose file is in a library root removes its record and not the file",
       %{principal: principal} do
    letter = in_the_library!("A letter")

    {:ok, recycling} = Lifecycle.recycle(letter.work.id, principal.id)
    assert {:ok, %{bytes_not_removed: []}} = Lifecycle.purge(recycling, DateTime.utc_now())

    assert {:purged, _res, _tombstone} = Lifecycle.state(letter.asset.id)
    assert File.read!(letter.file) == letter.bytes
  end

  test "an original in a library root is never discarded for a recompression",
       %{principal: principal} do
    letter = in_the_library!("A scanned letter")

    {:ok, %{asset: recompression}} =
      Catalog.create_asset(
        letter.item.id,
        %{
          location: StorageFixtures.stored!("recompressed.png", letter.bytes),
          essence: :lossless,
          verification_interval_seconds: 86_400,
          roles: [%{role_class: :normalized, role: "standardized-master"}]
        },
        "A scanned letter.png"
      )

    rebuilt = StorageFixtures.stored!("rebuilt.png", letter.bytes)

    assert {:error, :original_in_a_library_root} =
             Assets.discard_original(letter.asset.id, recompression.id, rebuilt, principal.id)

    assert {:live, _res} = Lifecycle.state(letter.asset.id)
    assert Assets.role_classes_of(recompression.id) == [:normalized]
    assert File.read!(letter.file) == letter.bytes
  end
end
