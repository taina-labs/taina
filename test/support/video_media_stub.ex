defmodule Taina.Test.VideoMediaStub do
  @moduledoc false

  @behaviour Taina.Ybira.VideoMedia

  @impl true
  def extract_frame(video_path, output_path) do
    stub(:extract_frame, [video_path, output_path])
  end

  @impl true
  def probe_duration(video_path) do
    stub(:probe_duration, [video_path])
  end

  defp stub(kind, args) do
    case Application.get_env(:taina, :video_media_stub_fun) do
      fun when is_function(fun, 2) -> fun.(kind, args)
      _other -> {:error, :ffmpeg_unavailable}
    end
  end
end
