# The module name follows the public adapter API.
# credo:disable-for-next-line OptimumCredo.Check.Readability.ModulePathMismatch
defmodule Taina.Ybira.VideoMedia.FFmpeg do
  @moduledoc false

  @behaviour Taina.Ybira.VideoMedia

  @first_seek "00:00:01"
  @fallback_seek "00:00:00"

  @impl true
  def extract_frame(video_path, output_path) do
    case System.find_executable("ffmpeg") do
      nil -> {:error, :ffmpeg_unavailable}
      ffmpeg -> extract_frame_with(ffmpeg, video_path, output_path)
    end
  end

  @impl true
  def probe_duration(video_path) do
    case System.find_executable("ffprobe") do
      nil ->
        {:error, :ffmpeg_unavailable}

      ffprobe ->
        {output, status} =
          system_cmd(
            ffprobe,
            [
              "-v",
              "error",
              "-show_entries",
              "format=duration",
              "-of",
              "default=noprint_wrappers=1:nokey=1",
              video_path
            ]
          )

        case status do
          0 -> parse_duration(output)
          _other -> {:error, {:ffprobe_failed, output}}
        end
    end
  end

  @doc false
  def parse_duration(raw) when is_binary(raw) do
    case raw |> String.trim() |> Float.parse() do
      {duration, ""} when duration >= 0.0 -> {:ok, duration}
      _other -> {:error, :invalid_duration}
    end
  end

  def parse_duration(_raw), do: {:error, :invalid_duration}

  defp extract_frame_with(ffmpeg, video_path, output_path) do
    case run_extract(ffmpeg, video_path, output_path, @first_seek) do
      :ok -> :ok
      {:error, _output} -> retry_extract(ffmpeg, video_path, output_path)
    end
  end

  defp retry_extract(ffmpeg, video_path, output_path) do
    case run_extract(ffmpeg, video_path, output_path, @fallback_seek) do
      :ok -> :ok
      {:error, output} -> {:error, {:ffmpeg_failed, output}}
    end
  end

  defp run_extract(ffmpeg, video_path, output_path, seek) do
    {output, status} =
      system_cmd(
        ffmpeg,
        [
          "-hide_banner",
          "-loglevel",
          "error",
          "-ss",
          seek,
          "-i",
          video_path,
          "-frames:v",
          "1",
          "-q:v",
          "2",
          "-y",
          output_path
        ]
      )

    if status == 0 and output_present?(output_path), do: :ok, else: {:error, output}
  end

  defp output_present?(path) do
    case File.stat(path) do
      {:ok, %File.Stat{size: size}} -> size > 0
      _other -> false
    end
  end

  defp system_cmd(executable, args) do
    # The executable is resolved with System.find_executable/1 and the
    # arguments are a list, so no shell is involved.
    # credo:disable-for-next-line OeditusCredo.Check.Security.OSCommandInjection
    System.cmd(executable, args, stderr_to_stdout: true)
  end
end
