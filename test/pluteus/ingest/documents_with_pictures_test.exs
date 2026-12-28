defmodule Pluteus.Ingest.DocumentsWithPicturesTest do
  @moduledoc "Documents a probe mistakes for video, and sound whose channels it did not count."

  use Pluteus.DataCase, async: true

  import Pluteus.IngestFixtures

  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Identify
  alias Pluteus.Ingest.Probe

  setup do
    %{inbox: inbox!()}
  end

  describe "spec-04 §5.1 a format known to hold no streams is not probed" do
    test "a PDF holding a picture is a document", %{inbox: inbox} do
      path = drop!(inbox, "books/A Book.pdf", illustrated_pdf())

      assert {:ok, %{"format" => %{"format_name" => "mjpeg"}}} = Probe.probe_file(path)

      assert {:ok, %{media_class: :text, probe: nil, streams: []}} =
               Identify.identify(%Acquisition{inbox_path: "books/A Book.pdf"}, path)
    end

    test "a subtitle beside a film still has its stream", %{inbox: inbox} do
      subtitle = "1\n00:00:00,000 --> 00:00:01,000\nHello.\n"
      path = drop!(inbox, "films/A Film.srt", subtitle)

      assert {:ok, %{media_class: :companion, streams: [%{"kind" => "subtitle"}]}} =
               Identify.identify(%Acquisition{inbox_path: "films/A Film.srt"}, path)
    end
  end

  test "spec-04 §5.1 no channels counted is channels unstated" do
    sound = &%{"codec_type" => "audio", "codec_name" => "mp2", "channels" => &1}

    assert [%{"channels" => nil}, %{"channels" => 2}] =
             Identify.streams(%{"streams" => [sound.(0), sound.(2)]})
  end

  defp illustrated_pdf do
    "%PDF-1.4\n1 0 obj<<>>stream\n" <> media!(:jpeg) <> "\nendstream endobj\n%%EOF\n"
  end
end
