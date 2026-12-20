defmodule Taina.Ybira.VideoMedia do
  @moduledoc """
  Fronteira fina para extrair um quadro de video e medir a duracao.

  A implementacao real usa `ffmpeg` e `ffprobe`. Em caixas sem essas
  ferramentas, ou em testes, o adaptador configurado responde com
  `{:error, :ffmpeg_unavailable}` e o worker de renditions registra a falha
  sem derrubar o upload.
  """

  alias Taina.Ybira.VideoMedia.FFmpeg

  @type path :: Path.t()

  @callback extract_frame(video_path :: path(), output_path :: path()) :: :ok | {:error, term()}
  @callback probe_duration(video_path :: path()) :: {:ok, float()} | {:error, term()}

  @spec extract_frame(path(), path()) :: :ok | {:error, term()}
  def extract_frame(video_path, output_path), do: adapter().extract_frame(video_path, output_path)

  @spec probe_duration(path()) :: {:ok, float()} | {:error, term()}
  def probe_duration(video_path), do: adapter().probe_duration(video_path)

  @spec adapter() :: module()
  def adapter, do: Application.get_env(:taina, :video_media_adapter, FFmpeg)
end
