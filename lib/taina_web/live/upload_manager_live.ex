defmodule TainaWeb.UploadManagerLive do
  @moduledoc """
  Stable upload owner for the authenticated LiveView session.

  Browser transfers stay in the mounted UploadQueueHook. This LiveView mirrors
  client queue state and durable Ybira uploads for the transfer list and
  background progress pill.
  """

  use TainaWeb, :live_view

  alias Taina.Config
  alias Taina.Maraca
  alias Taina.Scope
  alias Taina.Ybira
  alias Taina.Ybira.Upload
  alias Taina.Ybira.Uploads
  alias TainaWeb.CoreComponents
  alias TainaWeb.Layouts

  @max_queue_items 100

  @impl true
  def mount(_params, %{"upload_manager_id" => <<_first::utf8, _rest::binary>> = manager_id} = session, socket) do
    case Maraca.get_session_user(session) do
      {:ok, ava} ->
        scope = Scope.for_ava(ava)

        route_context =
          session["route_context"]
          |> normalize_route_context()
          |> resolve_route_context(scope)

        if connected?(socket) do
          Uploads.subscribe(scope)
          Phoenix.PubSub.subscribe(Taina.PubSub, Layouts.upload_manager_topic(manager_id))
        end

        socket =
          socket
          |> assign(:client_active, [])
          |> assign(:client_failed, [])
          |> assign(:client_pending, [])
          |> assign(:confirm_publish_uploads?, false)
          |> assign(:current_scope, scope)
          |> assign(:durable_uploads, [])
          |> assign(:max_file_size, Config.max_blob_size())
          |> assign(:publish_feedback, nil)
          |> assign(:quota_error?, false)
          |> assign(:reconcile_timer, nil)
          |> assign(:route_context, route_context)
          |> assign(:uploads_load_error?, false)
          |> assign(:visible?, session["visible?"] == true)

        {:ok, reload_durable_uploads(socket), layout: false}

      {:error, :not_authenticated} ->
        {:ok, redirect(socket, to: "/login"), layout: false}
    end
  end

  def mount(_params, _session, socket) do
    {:ok, redirect(socket, to: "/login"), layout: false}
  end

  defp normalize_route_context(%{"folder_rkey" => folder_rkey} = context)
       when is_nil(folder_rkey) or is_binary(folder_rkey) do
    %{
      folder_rkey: folder_rkey,
      return_to: safe_return_to(Map.get(context, "return_to"))
    }
  end

  defp normalize_route_context(%{folder_rkey: folder_rkey} = context)
       when is_nil(folder_rkey) or is_binary(folder_rkey) do
    %{
      folder_rkey: folder_rkey,
      return_to: safe_return_to(Map.get(context, :return_to))
    }
  end

  defp normalize_route_context(_context), do: %{folder_rkey: nil, return_to: nil}

  defp safe_return_to(return_to) when is_binary(return_to), do: return_to
  defp safe_return_to(_return_to), do: nil

  defp resolve_route_context(%{folder_rkey: nil} = context, _scope), do: Map.put(context, :folder_name, nil)

  defp resolve_route_context(%{folder_rkey: folder_rkey} = context, scope) do
    case Ybira.get_folder(scope, folder_rkey) do
      {:ok, folder} -> Map.put(context, :folder_name, folder.nome)
      {:error, _reason} -> Map.put(context, :folder_name, nil)
    end
  end

  defp normalize_queue_state(%{} = params) do
    %{
      active: normalize_items(param(params, :active), &normalize_active_item/1),
      pending: normalize_items(param(params, :pending), &normalize_pending_item/1),
      failed: normalize_items(param(params, :failed), &normalize_failed_item/1),
      quota_error?: param(params, :quota_error) == true
    }
  end

  defp normalize_queue_state(_params) do
    %{active: [], pending: [], failed: [], quota_error?: false}
  end

  defp normalize_items(items, normalize_item) when is_list(items) do
    items
    |> Enum.take(@max_queue_items)
    |> Enum.flat_map(fn item ->
      case normalize_item.(item) do
        {:ok, normalized} -> [normalized]
        :error -> []
      end
    end)
    |> Enum.uniq_by(& &1.id)
  end

  defp normalize_items(_items, _normalize_item), do: []

  defp normalize_active_item(%{} = item) do
    id = param(item, :id)
    name = param(item, :name)
    size = param(item, :size)
    loaded = param(item, :loaded)
    total = param(item, :total)
    percent = param(item, :percent)

    if valid_text?(id, 128) and valid_text?(name, 512) and non_negative_integer?(size) and
         non_negative_integer?(loaded) and non_negative_integer?(total) and
         valid_percent?(percent) do
      loaded = min(loaded, total)
      percent = percent |> round() |> min(100)

      {:ok, %{id: id, name: name, size: size, loaded: loaded, total: total, percent: percent}}
    else
      :error
    end
  end

  defp normalize_active_item(_item), do: :error

  defp normalize_pending_item(%{} = item) do
    id = param(item, :id)
    name = param(item, :name)
    size = param(item, :size)

    if valid_text?(id, 128) and valid_text?(name, 512) and non_negative_integer?(size) do
      {:ok, %{id: id, name: name, size: size}}
    else
      :error
    end
  end

  defp normalize_pending_item(_item), do: :error

  defp normalize_failed_item(%{} = item) do
    id = param(item, :id)
    name = param(item, :name)
    code = param(item, :code)
    message = param(item, :message)
    http_status = optional_http_status(param(item, :http_status))
    detail = optional_text(param(item, :detail), 512)
    request_id = optional_text(param(item, :request_id), 128)

    if valid_text?(id, 128) and valid_text?(name, 512) and valid_text?(code, 80) and
         valid_text?(message, 512) do
      {:ok,
       %{
         id: id,
         name: name,
         code: code,
         message: message,
         http_status: http_status,
         detail: detail,
         request_id: request_id
       }}
    else
      :error
    end
  end

  defp normalize_failed_item(_item), do: :error

  defp param(params, key), do: Map.get(params, Atom.to_string(key), Map.get(params, key))

  defp valid_text?(value, max_bytes) do
    is_binary(value) and byte_size(value) in 1..max_bytes
  end

  defp non_negative_integer?(value), do: is_integer(value) and value >= 0
  defp valid_percent?(value), do: is_number(value) and value >= 0
  defp optional_http_status(status) when is_integer(status) and status >= 100 and status <= 599, do: status
  defp optional_http_status(_status), do: nil

  defp optional_text(value, max_bytes) when is_binary(value) and byte_size(value) >= 1 and byte_size(value) <= max_bytes,
    do: value

  defp optional_text(_value, _max_bytes), do: nil

  @impl true
  def handle_event("upload_queue_state", params, socket) do
    state = normalize_queue_state(params)

    was_client_busy =
      socket.assigns.client_active != [] or socket.assigns.client_pending != []

    socket =
      socket
      |> assign(:client_active, state.active)
      |> assign(:client_failed, state.failed)
      |> assign(:client_pending, state.pending)
      |> assign(:quota_error?, state.quota_error?)

    socket =
      if state.active != [] or state.pending != [] do
        socket
        |> assign(:publish_feedback, nil)
        |> assign(:confirm_publish_uploads?, false)
      else
        socket
      end

    socket =
      if was_client_busy and state.active == [] and state.pending == [] do
        reload_durable_uploads(socket)
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_event("copied", _params, socket), do: {:noreply, socket}
  def handle_event("copy_failed", _params, socket), do: {:noreply, socket}

  def handle_event("cancel_upload", %{"id" => id}, socket) when is_binary(id) do
    {:noreply, push_event(socket, "upload_queue_cancel", %{id: id})}
  end

  def handle_event("cancel_upload", _params, socket), do: {:noreply, socket}

  def handle_event("dismiss_failed", %{"id" => id}, socket) when is_binary(id) do
    {:noreply, push_event(socket, "upload_queue_dismiss_failed", %{id: id})}
  end

  def handle_event("dismiss_failed", _params, socket), do: {:noreply, socket}

  def handle_event("clear_failed", _params, socket) do
    {:noreply, push_event(socket, "upload_queue_clear_failed", %{})}
  end

  def handle_event("ask_publish_uploads", _params, socket) do
    if publishable_uploads(socket.assigns.durable_uploads) == [] do
      {:noreply, socket}
    else
      {:noreply, assign(socket, :confirm_publish_uploads?, true)}
    end
  end

  def handle_event("cancel_publish_uploads", _params, socket) do
    {:noreply, assign(socket, :confirm_publish_uploads?, false)}
  end

  def handle_event("confirm_publish_uploads", _params, socket) do
    scope = socket.assigns.current_scope

    {published, failed} =
      socket.assigns.durable_uploads
      |> publishable_uploads()
      |> Enum.reduce({0, 0}, fn %Upload{file: %{rkey: rkey}}, {ok_count, err_count} ->
        case Ybira.publicar_file(scope, rkey) do
          {:ok, _file} -> {ok_count + 1, err_count}
          {:error, _reason} -> {ok_count, err_count + 1}
        end
      end)

    socket =
      socket
      |> assign(:confirm_publish_uploads?, false)
      |> assign(:publish_feedback, publish_feedback_message(published, failed))
      |> reload_durable_uploads()

    {:noreply, socket}
  end

  @impl true
  def handle_info({:upload_manager_route_context, context}, socket) do
    route_context =
      context
      |> normalize_route_context()
      |> resolve_route_context(socket.assigns.current_scope)

    socket =
      socket
      |> assign(:confirm_publish_uploads?, false)
      |> assign(:publish_feedback, nil)
      |> assign(:quota_error?, false)
      |> assign(:route_context, route_context)

    {:noreply, push_visibility_event(socket)}
  end

  def handle_info({:upload_manager_visibility, visible?}, socket) when is_boolean(visible?) do
    socket = assign(socket, :visible?, visible?)
    {:noreply, push_visibility_event(socket)}
  end

  def handle_info({:ybira_upload, _public_id, _state}, socket) do
    {:noreply, reload_durable_uploads(socket)}
  end

  def handle_info(:reconcile_durable_uploads, socket) do
    socket =
      socket
      |> cancel_reconciliation()
      |> assign(:reconcile_timer, nil)

    {:noreply, reload_durable_uploads(socket)}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  defp push_visibility_event(socket) do
    push_event(socket, "upload_manager_visibility", %{
      visible: socket.assigns.visible?,
      folder_rkey: socket.assigns.route_context.folder_rkey
    })
  end

  defp reload_durable_uploads(socket) do
    socket =
      case Uploads.list(socket.assigns.current_scope) do
        {:ok, uploads} ->
          socket
          |> assign(:durable_uploads, uploads)
          |> assign(:uploads_load_error?, false)

        {:error, _reason} ->
          socket
          |> assign(:durable_uploads, [])
          |> assign(:uploads_load_error?, true)
      end

    schedule_reconciliation(socket)
  end

  defp schedule_reconciliation(socket) do
    socket = cancel_reconciliation(socket)

    if connected?(socket) and active_durable_uploads(socket.assigns.durable_uploads) != [] do
      timer = Process.send_after(self(), :reconcile_durable_uploads, 5_000)
      assign(socket, :reconcile_timer, timer)
    else
      assign(socket, :reconcile_timer, nil)
    end
  end

  defp cancel_reconciliation(socket) do
    case socket.assigns[:reconcile_timer] do
      timer when is_reference(timer) -> Process.cancel_timer(timer)
      _missing -> :ok
    end

    socket
  end

  defp publishable_uploads(uploads) do
    Enum.filter(uploads, fn
      %Upload{state: :completed, file: %{rkey: rkey, zona: :casa}} when is_binary(rkey) -> true
      _other -> false
    end)
  end

  defp publish_feedback_message(0, 0), do: nil

  defp publish_feedback_message(succeeded, 0) do
    {:info,
     ngettext("1 arquivo publicado na praça.", "%{count} arquivos publicados na praça.", succeeded, count: succeeded)}
  end

  defp publish_feedback_message(0, _failed) do
    {:error, gettext("Não foi possível publicar na praça.")}
  end

  defp publish_feedback_message(succeeded, failed) do
    success =
      ngettext("1 arquivo publicado na praça", "%{count} arquivos publicados na praça", succeeded, count: succeeded)

    {:error, gettext("%{success}; %{count} não puderam ser concluídos.", success: success, count: failed)}
  end

  defp publish_feedback_class({:info, _message}), do: "type-body-sm text-success mt-3"
  defp publish_feedback_class({:error, _message}), do: "type-body-sm text-error mt-3"

  defp render_state(assigns) do
    active_durable_uploads = active_durable_uploads(assigns.durable_uploads)
    completed_uploads = Enum.filter(assigns.durable_uploads, &(&1.state == :completed))
    publishable_count = assigns.durable_uploads |> publishable_uploads() |> length()

    active_count = length(assigns.client_active)
    pending_count = length(assigns.client_pending)
    durable_count = length(active_durable_uploads)

    show_post_upload_shortcuts? =
      assigns.client_active == [] and assigns.client_pending == [] and
        active_durable_uploads == [] and completed_uploads != []

    assigns
    |> assign(:active_durable_uploads, active_durable_uploads)
    |> assign(:has_background_activity?, active_count + pending_count + durable_count > 0)
    |> assign(:has_completed_media?, Enum.any?(completed_uploads, &media_upload?/1))
    |> assign(
      :has_transfer_activity?,
      active_count + pending_count + length(assigns.client_failed) > 0 or
        assigns.durable_uploads != []
    )
    |> assign(:publishable_count, publishable_count)
    |> assign(:show_post_upload_shortcuts?, show_post_upload_shortcuts?)
  end

  defp active_durable_uploads(uploads) do
    Enum.filter(uploads, &(&1.state in [:queued, :processing]))
  end

  defp media_upload?(%Upload{file: %{mime: mime}}) when is_binary(mime) do
    String.starts_with?(mime, "image/") or String.starts_with?(mime, "video/")
  end

  defp media_upload?(_upload), do: false

  defp completed_file_path(%Upload{state: :completed, file: %{rkey: rkey}}) when is_binary(rkey) do
    ~p"/documentos/#{rkey}"
  end

  defp completed_file_path(_upload), do: nil

  defp destination_label(%{folder_name: name}) when is_binary(name) do
    gettext("Destino: pasta %{name}", name: name)
  end

  defp destination_label(_route_context), do: gettext("Destino: sua casa")

  defp durable_state_text(%Upload{state: :queued}), do: gettext("Na fila")
  defp durable_state_text(%Upload{state: :processing}), do: gettext("Guardando na casa")
  defp durable_state_text(%Upload{state: :completed, file: %{zona: :praca}}), do: gettext("Concluído, na praça")

  defp durable_state_text(%Upload{state: :completed}), do: gettext("Concluído")
  defp durable_state_text(%Upload{state: :failed}), do: gettext("Falhou")

  defp durable_error_text(%Upload{error_code: code}), do: upload_error(code)

  defp upload_error(:storage_quota_exceeded),
    do: gettext("O espaço da comunidade acabou. Peça a quem cuida da nuvem para liberar.")

  defp upload_error(:blob_too_large), do: gettext("O arquivo passa do limite por arquivo.")

  defp upload_error(reason) when reason in [:mime_not_allowed, :invalid_mime],
    do: gettext("Não aceitamos este tipo de arquivo. Use imagens, PDFs, texto, áudio, vídeo ou ZIP.")

  defp upload_error(:folder_unavailable),
    do: gettext("A pasta original não está mais disponível. Envie o arquivo de novo.")

  defp upload_error(reason) when reason in [:staging_missing, :staging_invalid, :staging_failed],
    do: gettext("O arquivo não pôde ser guardado. Envie-o de novo.")

  defp upload_error(_reason), do: gettext("O envio falhou. Tente novamente.")

  defp durable_error_detail(%Upload{} = upload) do
    %{
      code: durable_error_code(upload.error_code),
      detail: durable_error_hint(upload.error_code),
      reference: upload.public_id
    }
  end

  defp durable_error_code(nil), do: "upload_failed"
  defp durable_error_code(code) when is_atom(code), do: Atom.to_string(code)
  defp durable_error_code(_code), do: "upload_failed"

  defp durable_error_hint(:storage_quota_exceeded), do: "Limite de armazenamento da comunidade atingido."

  defp durable_error_hint(:blob_too_large), do: "Arquivo maior que o limite configurado por arquivo."

  defp durable_error_hint(:owner_inactive), do: "Conta desativada no momento do envio."
  defp durable_error_hint(:invalid_mime), do: "Tipo de arquivo recusado na validacao do servidor."
  defp durable_error_hint(:folder_unavailable), do: "Pasta de destino indisponivel ou removida."
  defp durable_error_hint(:staging_missing), do: "Arquivo temporario nao encontrado no disco."
  defp durable_error_hint(:staging_invalid), do: "Arquivo temporario invalido ou alterado."

  defp durable_error_hint(:processing_failed), do: "Processamento interno falhou durante a gravacao."

  defp durable_error_hint(:upload_conflict), do: "Ja existe um envio em conflito para este arquivo."
  defp durable_error_hint(_code), do: "Envio interrompido antes da conclusao."

  defp client_error_code(%{http_status: status, code: code}) when is_integer(status), do: "HTTP #{status} / #{code}"

  defp client_error_code(%{code: code}), do: code

  defp client_error_reference(%{request_id: request_id}) when is_binary(request_id), do: request_id

  defp client_error_reference(%{id: id}), do: id

  defp safe_dom_key(value) when is_binary(value), do: String.replace(value, ~r/[^a-zA-Z0-9_-]/, "-")

  defp safe_dom_key(_value), do: "unknown"

  defp upload_error_details(assigns) do
    ~H"""
    <details class="upload-error-details">
      <summary class="upload-error-details__summary">{gettext("Ver detalhes")}</summary>
      <div class="upload-error-details__body">
        <p class="upload-error-details__code">{@code}</p>
        <p :if={is_binary(@detail)} class="upload-error-details__hint">{@detail}</p>
        <div :if={is_binary(@reference)} class="upload-error-details__reference">
          <span class="upload-error-details__ref">
            {gettext("Ref: %{reference}", reference: @reference)}
          </span>
          <.button
            id={@id}
            kind="ghost"
            size="sm"
            class="upload-error-details__copy"
            phx-hook="Clipboard"
            data-copy={@reference}
            aria-label={gettext("Copiar referencia do erro")}
          >
            {gettext("Copiar")}
          </.button>
        </div>
      </div>
    </details>
    """
  end

  defp durable_error_details(assigns) do
    details = durable_error_detail(assigns.upload)

    assigns =
      assigns
      |> assign(:code, details.code)
      |> assign(:detail, details.detail)
      |> assign(:reference, details.reference)

    ~H"""
    <.upload_error_details
      id={"upload-error-copy-durable-#{@reference}"}
      code={@code}
      detail={@detail}
      reference={@reference}
    />
    """
  end

  defp pill_text(active, _pending, _durable) when active != [] do
    count = length(active)
    percent = overall_percent(active)

    ngettext(
      "Enviando %{count} arquivo, %{percent}%",
      "Enviando %{count} arquivos, %{percent}%",
      count,
      count: count,
      percent: percent
    )
  end

  defp pill_text(_active, pending, _durable) when pending != [] do
    count = length(pending)

    ngettext("%{count} arquivo na fila", "%{count} arquivos na fila", count, count: count)
  end

  defp pill_text(_active, _pending, durable) do
    count = length(durable)
    gettext("Guardando na casa (%{count})...", count: count)
  end

  defp overall_percent(active) do
    total = Enum.reduce(active, 0, &(&1.total + &2))
    loaded = Enum.reduce(active, 0, &(&1.loaded + &2))

    if total == 0, do: 0, else: div(loaded * 100, total)
  end

  @impl true
  def render(assigns) do
    assigns = render_state(assigns)

    ~H"""
    <div
      id="upload-manager-root"
      phx-hook="UploadQueueHook"
      data-upload-url={~p"/uploads"}
      data-folder-rkey={@route_context.folder_rkey || ""}
      data-max-concurrent="3"
      data-max-file-size={@max_file_size}
    >
      <div id="upload-manager-full" hidden={not @visible?}>
        <main
          id="upload-manager-main-content"
          class="shell__content measure-md mx-auto"
        >
          <p class="type-body-sm text-secondary mb-3">{destination_label(@route_context)}</p>

          <div class="upload-picker">
            <label
              id="dropzone"
              class="dropzone w-full"
              data-upload-dropzone
            >
              <.icon name="upload" size={28} />
              <span class="dropzone__title dropzone__title--idle">
                {gettext("Arraste arquivos ou toque para escolher")}
              </span>
              <span class="dropzone__title dropzone__title--drag">
                {gettext("Solte para enviar")}
              </span>
              <span class="dropzone__hint">
                {gettext("Até %{max} por arquivo",
                  max: CoreComponents.format_bytes(@max_file_size)
                )}
              </span>
              <input type="file" multiple data-upload-queue-input="files" class="sr-only" />
            </label>

            <div class="row gap-3 mt-3">
              <label class="button button--secondary button--sm hide-mobile upload-picker__action">
                <.icon name="folder" size={20} />
                {gettext("Enviar pasta")}
                <input
                  type="file"
                  multiple
                  webkitdirectory
                  data-upload-queue-input="folders"
                  class="sr-only"
                />
              </label>

              <label class="button button--secondary button--sm hide-desktop upload-picker__action">
                <.icon name="image" size={20} />
                {gettext("Tirar foto")}
                <input
                  type="file"
                  accept="image/*"
                  capture="environment"
                  data-upload-queue-input="camera"
                  class="sr-only"
                />
              </label>
            </div>
          </div>

          <div :if={@quota_error?} class="error-card mt-4" role="alert">
            <div class="error-card__head">
              <.icon name="alert" size={20} class="error-card__icon" />
              <p class="error-card__title">
                {gettext("O espaço da comunidade acabou. Peça a quem cuida da nuvem para liberar.")}
              </p>
            </div>
            <div class="error-card__actions">
              <.button kind="secondary" size="sm" navigate={~p"/armazenamento"}>
                {gettext("Ver espaço")}
              </.button>
            </div>
          </div>

          <p :if={@uploads_load_error?} class="field__error mt-4" role="status">
            {gettext("Não foi possível carregar os envios recentes.")}
          </p>

          <section
            :if={@has_transfer_activity?}
            id="upload-transfers"
            class="mt-6"
            aria-label={gettext("Envios")}
          >
            <ul class="list">
              <li
                :for={item <- @client_active}
                id={"upload-active-#{item.id}"}
                class="list-row"
              >
                <.service_square mark="neutral" />
                <div class="list-row__body col gap-1">
                  <p class="list-row__title">{item.name}</p>
                  <div class="row gap-2">
                    <div class="flex-1">
                      <.progress
                        value={item.percent}
                        label={gettext("Progresso de %{name}", name: item.name)}
                      />
                    </div>
                    <span class="type-body-sm text-secondary">
                      {gettext("%{percent}%", percent: item.percent)}
                    </span>
                  </div>
                </div>
                <div class="list-row__actions">
                  <.button
                    kind="ghost"
                    size="sm"
                    aria-label={gettext("Cancelar o envio de %{name}", name: item.name)}
                    phx-click="cancel_upload"
                    phx-value-id={item.id}
                  >
                    {gettext("Cancelar")}
                  </.button>
                </div>
              </li>

              <li
                :for={item <- @client_pending}
                id={"upload-pending-#{item.id}"}
                class="list-row"
              >
                <.service_square mark="neutral" />
                <div class="list-row__body">
                  <p class="list-row__title">{item.name}</p>
                  <p class="list-row__meta">{gettext("Na fila")}</p>
                </div>
                <div class="list-row__actions">
                  <.button
                    kind="ghost"
                    size="sm"
                    aria-label={gettext("Cancelar o envio de %{name}", name: item.name)}
                    phx-click="cancel_upload"
                    phx-value-id={item.id}
                  >
                    {gettext("Cancelar")}
                  </.button>
                </div>
              </li>

              <li
                :for={item <- @client_failed}
                id={"upload-failed-#{item.id}"}
                class="list-row"
              >
                <.service_square mark="neutral" />
                <div class="list-row__body">
                  <p class="list-row__title">{item.name}</p>
                  <p class="list-row__meta list-row__meta--wrap text-error">{item.message}</p>
                  <.upload_error_details
                    id={"upload-error-copy-client-#{safe_dom_key(item.id)}"}
                    code={client_error_code(item)}
                    detail={item.detail}
                    reference={client_error_reference(item)}
                  />
                </div>
                <div class="list-row__actions">
                  <.button
                    kind="ghost"
                    size="sm"
                    aria-label={gettext("Dispensar falha de %{name}", name: item.name)}
                    phx-click="dismiss_failed"
                    phx-value-id={item.id}
                  >
                    {gettext("Dispensar")}
                  </.button>
                </div>
              </li>

              <li
                :for={upload <- @durable_uploads}
                id={"upload-durable-#{upload.public_id}"}
                class="list-row"
              >
                <.service_square mark="neutral" />
                <div class="list-row__body">
                  <p class="list-row__title">{upload.filename}</p>
                  <p class={["list-row__meta", durable_state_class(upload)]}>
                    {durable_state_text(upload)}
                  </p>
                  <p
                    :if={upload.state == :failed}
                    class="list-row__meta list-row__meta--wrap text-error"
                  >
                    {durable_error_text(upload)}
                  </p>
                  <.durable_error_details
                    :if={upload.state == :failed}
                    upload={upload}
                  />
                </div>
                <div :if={file_path = completed_file_path(upload)} class="list-row__actions">
                  <.button
                    kind="ghost"
                    size="sm"
                    navigate={file_path}
                    aria-label={gettext("Abrir %{name}", name: upload.filename)}
                  >
                    {gettext("Abrir")}
                  </.button>
                </div>
              </li>
            </ul>

            <div
              :if={@show_post_upload_shortcuts?}
              id="upload-complete-actions"
              class="upload-complete-actions mt-4"
              role="region"
              aria-label={gettext("Próximos passos")}
            >
              <.button
                :if={@route_context.folder_rkey}
                kind="primary"
                size="sm"
                navigate={~p"/documentos/pasta/#{@route_context.folder_rkey}"}
              >
                {gettext("Abrir pasta")}
              </.button>
              <.button
                kind={if(@route_context.folder_rkey, do: "secondary", else: "primary")}
                size="sm"
                navigate={~p"/documentos"}
              >
                {gettext("Ver em Documentos")}
              </.button>
              <.button
                :if={@publishable_count > 0}
                id="upload-publish-all"
                kind="secondary"
                size="sm"
                icon="share"
                phx-click="ask_publish_uploads"
              >
                {ngettext("Publicar na praça", "Publicar %{count} na praça", @publishable_count,
                  count: @publishable_count
                )}
              </.button>
              <.button
                :if={@has_completed_media?}
                kind="secondary"
                size="sm"
                navigate={~p"/galeria"}
              >
                {gettext("Ver na Galeria")}
              </.button>
            </div>

            <p
              :if={@publish_feedback}
              id="upload-publish-feedback"
              role="status"
              class={publish_feedback_class(@publish_feedback)}
            >
              {elem(@publish_feedback, 1)}
            </p>

            <.button
              :if={@client_failed != []}
              kind="ghost"
              size="sm"
              class="mt-3"
              phx-click="clear_failed"
            >
              {gettext("Limpar falhas")}
            </.button>
          </section>
        </main>

        <.dialog
          id="confirm-publish-uploads"
          show={@confirm_publish_uploads? and @publishable_count > 0}
          kind="confirm"
          title={
            ngettext(
              "Publicar 1 arquivo na praça?",
              "Publicar %{count} arquivos na praça?",
              @publishable_count,
              count: @publishable_count
            )
          }
          body={
            gettext(
              "Todos os moradores vão poder ver e baixar estes arquivos. Você pode voltar para a casa depois."
            )
          }
          cancel_label={gettext("Deixar na casa")}
          confirm_label={gettext("Publicar")}
          on_confirm="confirm_publish_uploads"
          on_cancel={JS.push("cancel_publish_uploads")}
        />
      </div>

      <aside
        :if={not @visible? and @has_background_activity?}
        id="upload-manager-pill"
        class="upload-pill"
        role="status"
        aria-live="polite"
      >
        <.link navigate={~p"/documentos/enviar"} class="upload-pill__trigger">
          <span class="upload-pill__dot" aria-hidden="true" />
          <span class="upload-pill__text">
            {pill_text(@client_active, @client_pending, @active_durable_uploads)}
          </span>
          <span class="upload-pill__link">{gettext("Ver")}</span>
        </.link>
      </aside>
    </div>
    """
  end

  defp durable_state_class(%Upload{state: :completed}), do: "text-success"
  defp durable_state_class(%Upload{state: :failed}), do: "text-error"
  defp durable_state_class(_upload), do: "text-secondary"
end
