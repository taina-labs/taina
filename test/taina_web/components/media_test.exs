defmodule TainaWeb.UI.MediaTest do
  @moduledoc """
  Testes dos componentes de mídia (Wave 1c): viewer (markup movido da
  Galeria, comportamento preservado) e dropzone nos 5 estados do Penpot.
  """

  use ExUnit.Case, async: true
  use Phoenix.Component

  import Phoenix.LiveViewTest
  import TainaWeb.UI.Media

  alias Phoenix.LiveView.UploadConfig

  defp viewer_component(assigns) do
    ~H"""
    <.viewer
      file={@file}
      photo_ids={@photo_ids}
      zona={@zona}
      link="/files/abc"
      src="/files/abc"
      src_md="/files/abc/thumbnail/md"
      metadata={@metadata}
      info_open={@info_open}
      details_href={@details_href}
      direction={@direction}
    />
    """
  end

  defp viewer_with_actions_component(assigns) do
    ~H"""
    <.viewer
      file={@file}
      photo_ids={@photo_ids}
      zona={@zona}
      link="/files/abc"
      src="/files/abc"
      src_md="/files/abc/thumbnail/md"
      metadata={@metadata}
      info_open={@info_open}
      details_href={@details_href}
      direction={@direction}
    >
      <:actions>
        <button id="test-viewer-action" type="button">Baixar</button>
      </:actions>
    </.viewer>
    """
  end

  defp dropzone_component(assigns) do
    ~H"""
    <.dropzone
      upload={@upload}
      state={@state}
      error_href={@error_href}
      retry={@retry}
      finalizing={@finalizing}
    />
    """
  end

  defp build_upload(entries) do
    :files
    |> UploadConfig.build("phx-ref-1",
      accept: :any,
      max_entries: 10,
      max_file_size: 2_000_000_000,
      auto_upload: true,
      progress: fn _name, _entry, socket -> {:noreply, socket} end
    )
    |> struct!(entries: entries)
  end

  defp build_entry(name, size, progress, ref \\ "phx-e1") do
    %Phoenix.LiveView.UploadEntry{
      ref: ref,
      client_name: name,
      client_size: size,
      client_type: "image/jpeg",
      progress: progress
    }
  end

  @viewer_file %{
    rkey: "abc",
    nome: "trilha-da-praia.jpg",
    mime: "image/jpeg",
    tamanho: 1_000,
    hash: "sha256-aaaa",
    inserted_at: ~N[2026-10-04 00:00:00]
  }

  defp viewer_html(opts \\ []) do
    assigns =
      Enum.into(opts, %{
        file: @viewer_file,
        photo_ids: ["bcd", "abc"],
        zona: :casa,
        link: "/files/abc",
        src: "/files/abc",
        src_md: "/files/abc/thumbnail/md",
        metadata: %{},
        info_open: false,
        details_href: nil,
        direction: nil
      })

    render_component(&viewer_component/1, assigns)
  end

  defp dropzone_html(state, opts \\ []) do
    assigns =
      Enum.into(opts, %{
        upload: build_upload([]),
        state: state,
        error_href: nil,
        retry: nil,
        finalizing: false
      })

    render_component(&dropzone_component/1, assigns)
  end

  # ---------- Viewer ----------

  test "viewer: dialog fullscreen com ViewerNav, data, hora, zona e contador" do
    html = viewer_html()

    assert html =~ ~S(id="viewer")
    assert html =~ ~S(role="dialog")
    assert html =~ ~S(aria-modal="true")
    assert html =~ ~S(aria-label="Visualizador de fotos")
    assert html =~ ~S(phx-hook="ViewerNav")
    assert html =~ ~S(data-rkey="abc")
    assert html =~ "trilha-da-praia.jpg"
    assert html =~ "4 de outubro de 2026"
    assert html =~ "00:00"
    assert html =~ "na casa"
    assert html =~ "2 de 2"
  end

  test "viewer: id do painel preservado" do
    assert viewer_html() =~ ~S(id="viewer")
  end

  test "viewer: Voltar no cabeçalho, sem barra de ações" do
    html = viewer_html()

    assert html =~ ~S(aria-label="Voltar")
    assert html =~ ~S(phx-click="close")
    assert html =~ ~S(id="viewer-close")

    # o board não tem ações no visualizador: elas moram em /documentos/:id
    refute html =~ "viewer__actions"
  end

  test "viewer: cabeçalho traz a zona da praça" do
    html = viewer_html(zona: :praca)

    assert html =~ ~S(class="viewer__zone viewer__zone--praca")
    assert html =~ "na praça"
  end

  test "viewer: slot :actions rende as ações na doca inferior" do
    assigns = %{
      file: @viewer_file,
      photo_ids: ["bcd", "abc"],
      zona: :casa,
      metadata: %{},
      info_open: false,
      details_href: nil,
      direction: nil
    }

    html = render_component(&viewer_with_actions_component/1, assigns)

    assert html =~ ~S(class="viewer__dock")
    assert html =~ ~S(class="viewer__actions")
    assert html =~ ~S(id="test-viewer-action")
    assert html =~ "Baixar"
  end

  test "viewer: filmstrip aparece só com mais de uma foto" do
    solo = viewer_html(photo_ids: ["abc"])

    refute solo =~ ~S(id="viewer-filmstrip")

    par = viewer_html()

    assert par =~ ~S(id="viewer-filmstrip")
    assert par =~ "viewer__thumb--active"
    assert par =~ ~S(aria-current="true")
    assert par =~ ~S(href="/galeria/abc")
    assert par =~ ~S(href="/galeria/bcd")
  end

  test "viewer: gaveta de detalhes fechada por padrão" do
    refute viewer_html() =~ ~S(id="viewer-details")
  end

  test "viewer: gaveta de detalhes traz data, zona, tamanho e dimensões" do
    html =
      viewer_html(
        zona: :praca,
        info_open: true,
        details_href: "/documentos/abc",
        metadata: %{"width" => 1920, "height" => 1080}
      )

    assert html =~ "viewer--info-open"
    assert html =~ ~S(id="viewer-details")
    assert html =~ "trilha-da-praia.jpg"
    assert html =~ "4 de outubro de 2026, 00:00"
    assert html =~ "Na praça"
    assert html =~ "1000 B"
    assert html =~ "1920 x 1080"
    assert html =~ ~S(id="viewer-info-close")
    assert html =~ ~S(id="viewer-open-documents")
    assert html =~ ~S(href="/documentos/abc")
    assert html =~ "Abrir em Documentos"
  end

  test "viewer: gaveta de detalhes mostra a duração do vídeo" do
    video = Map.put(@viewer_file, :mime, "video/mp4")
    html = viewer_html(file: video, info_open: true, metadata: %{"duration_seconds" => 83.4})

    assert html =~ "Duração"
    assert html =~ "1:23"
  end

  test "viewer: full swap só dentro do techo do Pi; sem troca de imagem fora" do
    html = viewer_html()

    # 1_000 bytes cabem: troca entra
    assert html =~ ~S(id="viewer-full-swap")
    assert html =~ ~S(phx-hook="FullSwap")
    assert html =~ ~S(src="/files/abc/thumbnail/md")
    assert html =~ ~S(data-full="/files/abc")

    grande = Map.put(@viewer_file, :tamanho, 30 * 1024 * 1024)
    html = viewer_html(file: grande)

    assert html =~ ~S(src="/files/abc/thumbnail/md")
  end

  test "viewer: vídeo troca img por video tag" do
    video = Map.put(@viewer_file, :mime, "video/mp4")
    html = viewer_html(file: video)

    assert html =~ "<video"
    assert html =~ "viewer__stage--video"
    refute html =~ "viewer-full-swap"
  end

  test "viewer: navegação escondida com uma foto só, setas com duas" do
    solo = viewer_html(photo_ids: ["abc"])

    refute solo =~ "viewer__nav"

    par = viewer_html()

    assert par =~ "viewer__nav--prev"
    assert par =~ "viewer__nav--next"
  end

  test "viewer: slide tem id, classe e limites de navegacao" do
    html = viewer_html()

    assert html =~ ~S(id="viewer-slide-abc")
    assert html =~ ~r/class="viewer__slide(?:\s|")/
    assert html =~ ~S(data-has-prev="true")
    assert html =~ ~S(data-has-next="false")
  end

  test "viewer: direcao adiciona a classe de entrada do slide" do
    assert viewer_html(direction: "next") =~ ~S(class="viewer__slide viewer__slide--next")
    assert viewer_html(direction: "prev") =~ ~S(class="viewer__slide viewer__slide--prev")
  end

  # ---------- Dropzone ----------

  test "dropzone idle: label de arrasto com convites do board e CTA" do
    html = dropzone_html("idle")

    assert html =~ "<label"
    assert html =~ "phx-drop-target"
    assert html =~ "Toque para escolher"
    assert html =~ "Solte para enviar"
    assert html =~ "Ou arraste os arquivos. Vai para a casa: só entra quem você deixar."
    assert html =~ "Escolher arquivos"
    assert html =~ "dropzone__title"
    assert html =~ "dropzone__cta"
  end

  test "dropzone uploading: Enviando com nome, %, progresso e Guardando na casa" do
    upload =
      build_upload([build_entry("trilha-da-praia.jpg", 6_500_000, 64)])

    html = dropzone_html("uploading", upload: upload)

    assert html =~ "Enviando trilha-da-praia.jpg"
    assert html =~ "64%"
    assert html =~ "Guardando na casa. "
    assert html =~ "4,0 MB de 6,2 MB"
    assert html =~ "progress"
  end

  test "dropzone finalizing: Guardando is shown instead of Enviando" do
    upload =
      build_upload([build_entry("trilha-da-praia.jpg", 6_500_000, 100)])

    html = dropzone_html("uploading", upload: upload, finalizing: true)

    assert html =~ "Guardando trilha-da-praia.jpg"
    refute html =~ "Enviando trilha-da-praia.jpg"
    assert html =~ "Guardando na casa."
  end

  test "dropzone error-cota: título, copy do Ver espaço e link de armazenamento" do
    html = dropzone_html("error-cota", error_href: "/armazenamento")

    assert html =~ "Não deu para enviar"
    assert html =~ "O espaço da comunidade acabou. Peça a quem cuida da nuvem para liberar."
    assert html =~ "Ver espaço"
    assert html =~ ~S(href="/armazenamento")
    assert html =~ "dropzone--error-cota"
  end

  test "dropzone error-rede: copy do Tentar de novo com evento" do
    html = dropzone_html("error-rede", retry: "retry")

    assert html =~ "Não deu para enviar"
    assert html =~ "A conexão caiu no meio do envio. O arquivo não saiu da sua casa."
    assert html =~ "Tentar de novo"
    assert html =~ "phx-click=\"retry\""
    assert html =~ "dropzone--error-rede"
  end

  test "dropzone error-rede: só com retry, sem link de espaço" do
    html = dropzone_html("error-rede", retry: "retry")
    assert html =~ "Tentar de novo"
    refute html =~ "Ver espaço"
    refute html =~ "href=\"/armazenamento\""
  end

  test "dropzone: o gatilho de arrastra fica no idle pelo phx-hook" do
    assert dropzone_html("idle") =~ "phx-hook=\"DragClass\""
  end

  test "dropzone erro de cota: sem gatilho, sem ação" do
    html = dropzone_html("error-cota")

    assert html =~ "dropzone--error-cota"
    refute html =~ "Ver espaço"
    refute html =~ "Tentar de novo"
  end
end
