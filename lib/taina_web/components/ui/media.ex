defmodule TainaWeb.UI.Media do
  @moduledoc """
  Mídia do design system (Penpot, "01 - Componentes"), um `function
  component` por linha da tabela (docs/web-revamp-spec.md, 4.1):

  | Nome | Board id |
  | --- | --- |
  | Viewer | 3fd18cd2-90f8-80f3-8008-d5c33aeff2fa |
  | Dropzone | 3fd18cd2-90f8-80f3-8008-d5c43451b694 |

  O `upload_row` do spec (2.1) NÃO é um componente: é a composição
  `<.list_row kind="upload">` (UI.Content) que as telas de upload montam com
  `:leading`/`:actions`. Importado pelas telas via `html_helpers`.
  """

  use Phoenix.Component
  use Gettext, backend: TainaWeb.Gettext

  use Phoenix.VerifiedRoutes,
    endpoint: TainaWeb.Endpoint,
    router: TainaWeb.Router,
    statics: ~W(assets fonts icons robots.txt favicon.ico openapi.yaml)

  import TainaWeb.CoreComponents, only: [format_bytes: 1]

  # ---------- Viewer ----------

  import TainaWeb.Icons
  import TainaWeb.UI.Actions, only: [icon_button: 1, button: 1]
  import TainaWeb.UI.Content, only: [progress: 1]

  @doc """
  Visualizador fullscreen (Penpot: Viewer, 3fd18cd2-90f8-80f3-8008-d5c33aeff2fa):
  canvas escuro sem bordas, cabeçalho flutuante com data, hora, zona e
  contador, faixa de miniaturas e barra de ações ao alcance do polegar.
  `ViewerNav` cuida de teclado, swipe, zoom e arrasto; o servidor decide os
  eventos `prev`/`next`/`close`.

  A gaveta de detalhes e o slot opcional `:actions` são controlados pela
  tela. Sem ações, a doca mostra só a faixa de miniaturas.

  Os caminhos (arquivo, thumb `md`, link do FullSwap) são construídos pela
  tela com `~p`/`url` - nada de URL mágica aqui.

      <.viewer
        :if={@current}
        file={@current}
        photo_ids={@photo_ids}
        zona={@current.zona}
        link={url(~p"/files/\#{@current.rkey}")}
        src={~p"/files/\#{@current.rkey}"}
        src_md={~p"/files/\#{@current.rkey}/thumbnail/md"}
        metadata={@viewer_meta}
        info_open={@viewer_info_open}
        details_href={~p"/documentos/\#{@current.rkey}"}
      >
        <:actions>
          <button type="button">Baixar</button>
        </:actions>
      </.viewer>
  """
  attr :file, :any, required: true, doc: "arquivo Ybira da foto atual (nome, mime, tamanho, inserted_at)"
  attr :photo_ids, :list, default: [], doc: "rkeys da sequência atual (grade ou linha inteira)"
  attr :zona, :atom, required: true, values: [:casa, :praca]
  attr :link, :string, required: true, doc: "URL absoluta do arquivo original (FullSwap)"
  attr :src, :string, required: true, doc: "URL do original (vídeo)"
  attr :src_md, :string, required: true, doc: "URL da rendição md (viewer carrega ela primeiro)"
  attr :metadata, :map, default: %{}, doc: "metadados da foto ou vídeo (width, height, duration_seconds)"
  attr :info_open, :boolean, default: false, doc: "abre a gaveta de detalhes do item"
  attr :details_href, :string, default: nil, doc: "caminho para abrir o item em Documentos"

  attr :direction, :string,
    default: nil,
    values: [nil, "next", "prev"],
    doc: "direcao da navegacao para animar a entrada do slide"

  attr :rest, :global
  slot :actions, doc: "ações na barra inferior do visualizador"

  def viewer(assigns) do
    timestamp = viewer_timestamp(assigns.file)
    index = viewer_index(assigns.photo_ids, assigns.file)
    total = length(assigns.photo_ids)
    direction_class = viewer_direction_class(assigns.direction)

    assigns =
      assigns
      |> assign(:date_label, format_viewer_date(timestamp))
      |> assign(:details_date, format_viewer_datetime(timestamp))
      |> assign(:dimensions, format_dimensions(assigns.metadata))
      |> assign(:direction_class, direction_class)
      |> assign(
        :duration,
        if(video?(assigns.file),
          do: format_duration(Map.get(assigns.metadata, "duration_seconds"))
        )
      )
      |> assign(:has_filmstrip, Enum.count_until(assigns.photo_ids, 2) > 1)
      |> assign(:has_next, index < total)
      |> assign(:has_prev, index > 1)
      |> assign(:index, index)
      |> assign(:is_video, video?(assigns.file))
      |> assign(:time_label, format_viewer_time(timestamp))
      |> assign(:total, total)
      |> assign(:zona_label, viewer_zona(assigns.zona))
      |> assign(:zona_title, viewer_zona_title(assigns.zona))

    ~H"""
    <div
      id="viewer"
      class={["viewer", @info_open && "viewer--info-open"]}
      role="dialog"
      aria-modal="true"
      aria-label={gettext("Visualizador de fotos")}
      data-rkey={@file.rkey}
      data-has-prev={to_string(@has_prev)}
      data-has-next={to_string(@has_next)}
      phx-hook="ViewerNav"
      {@rest}
    >
      <header class="viewer__header">
        <.icon_button
          name="chevron-left"
          label={gettext("Voltar")}
          id="viewer-close"
          phx-click="close"
        />
        <div class="viewer__meta">
          <span class="viewer__date truncate">{@date_label}</span>
          <span class="viewer__submeta">
            <span :if={@time_label != ""}>{@time_label}</span>
            <span class={["viewer__zone", "viewer__zone--#{@zona}"]}>{@zona_label}</span>
          </span>
        </div>
        <span :if={@total > 0} class="viewer__counter">
          {gettext("%{index} de %{total}", index: @index, total: @total)}
        </span>
      </header>

      <div class={["viewer__stage", @is_video && "viewer__stage--video"]}>
        <div id={"viewer-slide-#{@file.rkey}"} class={["viewer__slide", @direction_class]}>
          <video :if={@is_video} controls preload="metadata" playsinline src={@src}></video>
          <img
            :if={!@is_video}
            id="viewer-full-swap"
            class="viewer__media"
            phx-hook="FullSwap"
            src={@src_md}
            data-full={full_swap?(@file) && @link}
            alt={@file.nome}
            draggable="false"
          />
        </div>
        <button
          :if={@has_filmstrip}
          type="button"
          class="viewer__nav viewer__nav--prev"
          phx-click="prev"
          aria-label={gettext("Foto anterior")}
        >
          <.icon name="chevron-left" size={28} />
        </button>
        <button
          :if={@has_filmstrip}
          type="button"
          class="viewer__nav viewer__nav--next"
          phx-click="next"
          aria-label={gettext("Próxima foto")}
        >
          <.icon name="chevron-right" size={28} />
        </button>
      </div>

      <div :if={@has_filmstrip or @actions != []} class="viewer__dock">
        <nav
          :if={@has_filmstrip}
          id="viewer-filmstrip"
          class="viewer__filmstrip"
          aria-label={gettext("Miniaturas da galeria")}
        >
          <.link
            :for={rkey <- @photo_ids}
            patch={~p"/galeria/#{rkey}"}
            class={["viewer__thumb", rkey == @file.rkey && "viewer__thumb--active"]}
            aria-current={if rkey == @file.rkey, do: "true"}
            aria-label={gettext("Abrir item")}
          >
            <img src={~p"/files/#{rkey}/thumbnail/sm"} alt="" loading="lazy" draggable="false" />
          </.link>
        </nav>
        <div :if={@actions != []} class="viewer__actions">
          {render_slot(@actions)}
        </div>
      </div>

      <div
        :if={@info_open}
        class="viewer__drawer-scrim"
        phx-click="close_viewer_info"
        aria-hidden="true"
      >
      </div>

      <aside
        :if={@info_open}
        id="viewer-details"
        class="viewer__drawer"
        aria-label={gettext("Detalhes do arquivo")}
      >
        <div class="viewer__drawer-head">
          <h2 class="viewer__drawer-title type-h3 truncate">{@file.nome}</h2>
          <.icon_button
            id="viewer-info-close"
            name="close"
            label={gettext("Fechar detalhes")}
            phx-click="close_viewer_info"
          />
        </div>

        <dl class="viewer__details-list">
          <div class="viewer__detail-row">
            <dt>{gettext("Data")}</dt>
            <dd>{@details_date}</dd>
          </div>
          <div class="viewer__detail-row">
            <dt>{gettext("Onde")}</dt>
            <dd>{@zona_title}</dd>
          </div>
          <div class="viewer__detail-row">
            <dt>{gettext("Tamanho")}</dt>
            <dd>{format_bytes(@file.tamanho)}</dd>
          </div>
          <div :if={@dimensions} class="viewer__detail-row">
            <dt>{gettext("Dimensões")}</dt>
            <dd>{@dimensions}</dd>
          </div>
          <div :if={@duration} class="viewer__detail-row">
            <dt>{gettext("Duração")}</dt>
            <dd>{@duration}</dd>
          </div>
        </dl>

        <div :if={@details_href} class="viewer__drawer-foot">
          <.button id="viewer-open-documents" kind="secondary" size="md" navigate={@details_href}>
            {gettext("Abrir em Documentos")}
          </.button>
        </div>
      </aside>
    </div>
    """
  end

  defp viewer_timestamp(file), do: Map.get(file, :effective_at) || Map.get(file, :inserted_at)

  defp format_viewer_date(%{day: day, month: month, year: year}) do
    gettext("%{day} de %{month} de %{year}", day: day, month: month_name(month), year: year)
  end

  defp format_viewer_date(_timestamp), do: ""

  defp format_viewer_datetime(timestamp) do
    date = format_viewer_date(timestamp)
    time = format_viewer_time(timestamp)

    if date != "" and time != "" do
      "#{date}, #{time}"
    else
      date
    end
  end

  defp format_viewer_time(%{hour: hour, minute: minute}) when is_integer(hour) and is_integer(minute) do
    "#{pad_two(hour)}:#{pad_two(minute)}"
  end

  defp format_viewer_time(_timestamp), do: ""

  defp format_dimensions(%{} = metadata) do
    width = Map.get(metadata, "width")
    height = Map.get(metadata, "height")

    if is_integer(width) and width > 0 and is_integer(height) and height > 0 do
      "#{width} x #{height}"
    end
  end

  defp format_dimensions(_metadata), do: nil

  defp format_duration(seconds) when is_number(seconds) and seconds >= 0 do
    total = trunc(Float.round(seconds / 1))
    hours = div(total, 3600)
    minutes = div(rem(total, 3600), 60)
    secs = rem(total, 60)

    if hours > 0 do
      "#{hours}:#{pad_two(minutes)}:#{pad_two(secs)}"
    else
      "#{minutes}:#{pad_two(secs)}"
    end
  end

  defp format_duration(_seconds), do: nil

  defp pad_two(value), do: String.pad_leading(Integer.to_string(value), 2, "0")

  defp month_name(1), do: gettext("janeiro")
  defp month_name(2), do: gettext("fevereiro")
  defp month_name(3), do: gettext("março")
  defp month_name(4), do: gettext("abril")
  defp month_name(5), do: gettext("maio")
  defp month_name(6), do: gettext("junho")
  defp month_name(7), do: gettext("julho")
  defp month_name(8), do: gettext("agosto")
  defp month_name(9), do: gettext("setembro")
  defp month_name(10), do: gettext("outubro")
  defp month_name(11), do: gettext("novembro")
  defp month_name(12), do: gettext("dezembro")

  defp viewer_zona(:praca), do: gettext("na praça")
  defp viewer_zona(:casa), do: gettext("na casa")

  defp viewer_zona_title(:praca), do: gettext("Na praça")
  defp viewer_zona_title(:casa), do: gettext("Na casa")

  defp viewer_index(ids, %{rkey: id}), do: (Enum.find_index(ids, &(&1 == id)) || 0) + 1

  defp viewer_direction_class("next"), do: "viewer__slide--next"
  defp viewer_direction_class("prev"), do: "viewer__slide--prev"
  defp viewer_direction_class(_direction), do: nil

  # Troca progressiva: o `md` carrega primeiro e o original entra por baixo
  # (hook `FullSwap`), só quando o tamanho cabe no orçamento do Pi; arquivo
  # demais trava a caixa por causa de um preview.
  @full_swap_cap_bytes 20 * 1024 * 1024

  defp done_bytes(%{client_size: size, progress: pct}), do: div(size * pct, 100)
  defp done_bytes(_entry), do: 0

  # A fila tem a entrada corrente (auto_upload consome quando termina);
  # primeiro empurrão visível.
  defp entry(upload) do
    case upload.entries do
      [entry | _] -> entry
      _ -> nil
    end
  end

  # Copy do board Ver espaço (cota) e Tentar de novo (rede).
  defp error_help("error-cota"), do: gettext("O espaço da comunidade acabou. Peça a quem cuida da nuvem para liberar.")

  defp error_help("error-rede"), do: gettext("A conexão caiu no meio do envio. O arquivo não saiu da sua casa.")

  defp error_help(_state), do: nil

  defp full_swap?(%{tamanho: bytes}), do: bytes <= @full_swap_cap_bytes

  defp video?(%{mime: mime}), do: String.starts_with?(mime, "video/")

  # ---------- Dropzone ----------

  @doc """
  Caixa de envio (Penpot: Dropzone, State idle/drag/uploading/error-cota/
  error-rede, 3fd18cd2-90f8-80f3-8008-d5c43451b694). Estado idle é o <label>
  tocável (input `sr-only`, drop por `phx-drop-target`); o realce de arrasto
  é o modificador `--drag`, trocado pelo hook `DragClass`; os demais estados
  são estados de tela (nada de máquina aqui), o picker continua no DOM
  (sr-only) em todos os estados. "X de Y" do uploading é o
  arquivo corrente (o `client_size` dele e a % já do LiveView), não a fila
  inteira.

  A tela decide:
      <.dropzone id="dropzone" upload={@uploads.files} state={dropzone_state(@uploads)} class="w-full" />

  Erros (cota/rede) entram com os ganchos prontos:
      <.dropzone state="error-cota" error_href={~p"/armazenamento"} />
      <.dropzone state="error-rede" retry="retry" />
  """
  attr :upload, :any, required: true, doc: "o campo do LiveView (@uploads.files)"

  attr :state, :string,
    default: "idle",
    values: ~W(idle drag uploading error-cota error-rede),
    doc: "State do Penpot; `drag` é a classe trocada pelo hook DragClass"

  attr :error_href, :string, default: nil, doc: "destino do Ver espaço (state error-cota)"
  attr :retry, :any, default: nil, doc: "evento/JS do Tentar de novo (state error-rede)"
  attr :picker, :boolean, default: true, doc: "mantém o input do envio ativo na caixa"
  attr :finalizing, :boolean, default: false, doc: "indica que a transferência terminou e o handoff está em andamento"
  attr :rest, :global

  def dropzone(%{state: "idle"} = assigns) do
    ~H"""
    <label class="dropzone" phx-drop-target={@upload.ref} phx-hook="DragClass" {@rest}>
      <.icon name="upload" size={28} />
      <span class="dropzone__title dropzone__title--idle">{gettext("Toque para escolher")}</span>
      <span class="dropzone__title dropzone__title--drag">{gettext("Solte para enviar")}</span>
      <span class="dropzone__hint">
        {gettext("Ou arraste os arquivos. Vai para a casa: só entra quem você deixar.")}
      </span>
      <span class="dropzone__cta">{gettext("Escolher arquivos")}</span>
      <.live_file_input upload={@upload} class="sr-only" />
    </label>
    """
  end

  def dropzone(%{state: "uploading"} = assigns) do
    assigns =
      assigns
      |> assign(:entry, entry(assigns.upload))
      |> assign(
        :progress_label,
        if(assigns.finalizing,
          do: gettext("Guardando %{name}", name: entry(assigns.upload).client_name),
          else: gettext("Enviando %{name}", name: entry(assigns.upload).client_name)
        )
      )

    ~H"""
    <div class={["dropzone", "dropzone--uploading"]} {@rest}>
      <p class="dropzone__title">
        {@progress_label}
      </p>
      <p class="dropzone__percent">{@entry.progress}%</p>
      <.progress value={@entry.progress} label={@progress_label} />
      <p class="dropzone__help">
        {gettext("Guardando na casa. %{done} de %{total}",
          done: format_bytes(done_bytes(@entry)),
          total: format_bytes(@entry.client_size)
        )}
      </p>
      <.live_file_input :if={@picker} upload={@upload} class="sr-only" />
    </div>
    """
  end

  def dropzone(%{state: state} = assigns) when state in ~W(error-cota error-rede) do
    ~H"""
    <div class={["dropzone", "dropzone--#{@state}"]} {@rest}>
      <.icon name="close" size={24} />
      <p class="dropzone__title">{gettext("Não deu para enviar")}</p>
      <p class="dropzone__help">{error_help(@state)}</p>
      <.button :if={@error_href} kind="secondary" size="md" navigate={@error_href}>
        {gettext("Ver espaço")}
      </.button>
      <.button :if={@retry} kind="secondary" size="md" phx-click={@retry}>
        {gettext("Tentar de novo")}
      </.button>
    </div>
    """
  end
end
