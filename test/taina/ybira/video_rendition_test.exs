# Covered here because the adapter seam and rendition worker span modules.
# credo:disable-for-next-line OptimumCredo.Check.Readability.TestPathMismatch
defmodule Taina.Ybira.VideoRenditionTest do
  # async: false because each test swaps the global video media adapter function.
  use Taina.DataCase, async: false

  import Ecto.Query
  import Taina.Fixtures

  alias Taina.Repo
  alias Taina.ThumbnailOperator
  alias Taina.Ybira
  alias Taina.Ybira.RenditionStatus
  alias Taina.Ybira.VideoMedia.FFmpeg
  alias Ypy.Ybira.File, as: YbiraFile

  @moduletag capture_log: true
  @seconds_per_day 86_400

  setup do
    previous_stub = Application.get_env(:taina, :video_media_stub_fun)
    on_exit(fn -> restore_stub(previous_stub) end)

    %{scope: scope_fixture()}
  end

  test "video upload extracts a frame, metadata and thumbnails", %{scope: scope} do
    frame_source = tmp_image_fixture(width: 64, height: 36, filename: "frame.jpg")

    put_stub(fn
      :extract_frame, [_video_path, output_path] ->
        File.cp!(frame_source, output_path)
        :ok

      :probe_duration, [_video_path] ->
        {:ok, 83.4}
    end)

    {:ok, video} = Ybira.upload(scope, tmp_video_fixture("ferias.mp4"))
    {:ok, video} = Ybira.get_file(scope, video.rkey)
    metadata = metadata!(scope, video)

    assert metadata["width"] == 64
    assert metadata["height"] == 36
    assert metadata["duration_seconds"] == 83.4
    assert %{"sm" => sm, "md" => md} = metadata["thumbnails"]
    assert File.exists?(sm)
    assert File.exists?(md)
    assert RenditionStatus.status(scope, video) == :ready
  end

  test "video upload without ffmpeg records a calm failure", %{scope: scope} do
    put_stub(fn _kind, _args -> {:error, :ffmpeg_unavailable} end)

    {:ok, video} = Ybira.upload(scope, tmp_video_fixture("sem-ffmpeg.mp4"))
    {:ok, video} = Ybira.get_file(scope, video.rkey)
    metadata = metadata!(scope, video)

    assert metadata["rendition_error"] == ":ffmpeg_unavailable"
    refute Map.has_key?(metadata, "thumbnails")
    assert RenditionStatus.status(scope, video) == :unavailable
  end

  test "regenerate includes videos and recreates deleted video thumbnails", %{scope: scope} do
    frame_source = tmp_image_fixture(width: 64, height: 36, filename: "regen-frame.jpg")

    put_stub(fn
      :extract_frame, [_video_path, output_path] ->
        File.cp!(frame_source, output_path)
        :ok

      :probe_duration, [_video_path] ->
        {:ok, 12.0}
    end)

    {:ok, video} = Ybira.upload(scope, tmp_video_fixture("regen.mp4"))
    {:ok, video} = Ybira.get_file(scope, video.rkey)
    %{"sm" => sm, "md" => md} = metadata!(scope, video)["thumbnails"]

    File.rm!(sm)
    File.rm!(md)

    assert {:ok, [{_tekoa, counts}]} = ThumbnailOperator.regenerate(scope.tekoa.public_id)
    assert counts.rendered == 1
    assert File.exists?(sm)
    assert File.exists?(md)
  end

  test "purging a trashed video deletes its thumbnails", %{scope: scope} do
    frame_source = tmp_image_fixture(width: 64, height: 36, filename: "purge-frame.jpg")

    put_stub(fn
      :extract_frame, [_video_path, output_path] ->
        File.cp!(frame_source, output_path)
        :ok

      :probe_duration, [_video_path] ->
        {:ok, 5.0}
    end)

    {:ok, video} = Ybira.upload(scope, tmp_video_fixture("apagar.mp4"))
    {:ok, video} = Ybira.get_file(scope, video.rkey)
    %{"sm" => sm, "md" => md} = metadata!(scope, video)["thumbnails"]

    {:ok, _} = Ybira.delete_file(scope, video.rkey)
    backdate(video, DateTime.shift(DateTime.utc_now(), second: -31 * @seconds_per_day))

    assert {:ok, 1} = Ybira.purge_deleted_files(DateTime.shift(DateTime.utc_now(), second: -30 * @seconds_per_day))
    refute File.exists?(sm)
    refute File.exists?(md)
  end

  test "parse_duration parses valid floats and rejects invalid strings" do
    assert {:ok, 12.5} = FFmpeg.parse_duration("12.5\n")
    assert {:ok, duration} = FFmpeg.parse_duration("0")
    assert duration == 0.0
    assert {:error, :invalid_duration} = FFmpeg.parse_duration("abc")
    assert {:error, :invalid_duration} = FFmpeg.parse_duration("-1")
    assert {:error, :invalid_duration} = FFmpeg.parse_duration("1.5s")
  end

  defp metadata!(scope, file) do
    {:ok, metadata} = Ybira.photo_metadata(scope, file)
    metadata
  end

  defp put_stub(fun) do
    Application.put_env(:taina, :video_media_stub_fun, fun)
  end

  defp restore_stub(nil), do: Application.delete_env(:taina, :video_media_stub_fun)
  defp restore_stub(fun), do: Application.put_env(:taina, :video_media_stub_fun, fun)

  defp backdate(file, apagado_em) do
    Repo.update_all(
      from(f in YbiraFile, where: f.id == ^file.id),
      [set: [apagado_em: apagado_em]],
      skip_tekoa_id: true
    )
  end
end
