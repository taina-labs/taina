defmodule TainaWeb.UploadLiveTest do
  # async: false because setup changes the shared :storage_root application config.
  use TainaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Taina.Fixtures

  alias Taina.Config
  alias Taina.Repo
  alias Taina.Scope
  alias Taina.Ybira
  alias Taina.Ybira.Upload
  alias Taina.Ybira.Uploads
  alias Taina.Ybira.Workers.Ingest

  @notification_window_ms 650

  setup do
    storage_root = Path.join(System.tmp_dir!(), "taina_upload_live_#{Ecto.UUID.generate()}")
    previous_storage_root = Application.get_env(:taina, :storage_root)
    Application.put_env(:taina, :storage_root, storage_root)

    on_exit(fn ->
      Application.put_env(:taina, :storage_root, previous_storage_root)
      File.rm_rf!(storage_root)
    end)

    tekoa = tekoa_fixture()
    ava = active_ava_fixture(tekoa)
    %{scope: Scope.new(ava, tekoa), ava: ava, tekoa: tekoa}
  end

  test "renders the XHR upload controls and home destination", %{conn: conn, ava: ava} do
    {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/enviar")
    manager = upload_manager(lv)

    assert has_element?(manager, "#upload-manager-root[phx-hook='UploadQueueHook']")
    assert has_element?(manager, "#upload-manager-root[data-upload-url='/uploads']")
    assert has_element?(manager, "#upload-manager-root[data-max-concurrent='3']")

    assert has_element?(
             manager,
             "#upload-manager-root[data-max-file-size='#{Config.max_blob_size()}']"
           )

    assert has_element?(manager, "#upload-manager-full:not([hidden])")
    assert has_element?(manager, "#dropzone[data-upload-dropzone]")

    assert has_element?(
             manager,
             "#dropzone input[type='file'][multiple][data-upload-queue-input='files']"
           )

    assert has_element?(
             manager,
             "input[type='file'][multiple][webkitdirectory][data-upload-queue-input='folders']"
           )

    assert has_element?(
             manager,
             "input[type='file'][accept='image/*'][capture='environment'][data-upload-queue-input='camera']"
           )

    assert has_element?(manager, ".type-body-sm", "Destino: sua casa")
    assert render(manager) =~ "Arraste arquivos ou toque para escolher"
  end

  test "labels the selected destination folder", %{conn: conn, scope: scope, ava: ava} do
    {:ok, folder} = Ybira.create_folder(scope, %{name: "Atas"})
    path = ~p"/documentos/enviar?#{[pasta: folder.rkey]}"
    {:ok, lv, _html} = conn |> log_in(ava) |> live(path)
    manager = upload_manager(lv)

    assert has_element?(manager, ".type-body-sm", "Destino: pasta Atas")
    assert has_element?(lv, ".page-header__back-label", "Atas")
  end

  test "shows progress, pending and failed items and forwards queue actions", %{
    conn: conn,
    ava: ava
  } do
    {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/enviar")
    manager = upload_manager(lv)

    render_hook(manager, "upload_queue_state", %{
      active: [
        %{
          id: "active-one",
          name: "foto.jpg",
          size: 1_000,
          loaded: 500,
          total: 1_000,
          percent: 50
        }
      ],
      pending: [%{id: "pending-one", name: "ata.txt", size: 120}],
      failed: [
        %{
          id: "failed-one",
          name: "video.mov",
          code: "network_error",
          message: "Falha de conexão durante o envio. Tente novamente."
        }
      ],
      quota_error: false
    })

    assert has_element?(
             manager,
             "#upload-active-active-one .progress[role='progressbar'][aria-valuenow='50']"
           )

    assert has_element?(manager, "#upload-active-active-one", "foto.jpg")
    assert has_element?(manager, "#upload-pending-pending-one", "Na fila")

    assert has_element?(
             manager,
             "#upload-failed-failed-one",
             "Falha de conexão durante o envio."
           )

    assert has_element?(
             manager,
             "button[phx-click='cancel_upload'][phx-value-id='active-one']",
             "Cancelar"
           )

    assert has_element?(
             manager,
             "button[phx-click='dismiss_failed'][phx-value-id='failed-one']",
             "Dispensar"
           )

    render_click(manager, "cancel_upload", %{"id" => "active-one"})
    assert_push_event(manager, "upload_queue_cancel", %{id: "active-one"})

    render_click(manager, "dismiss_failed", %{"id" => "failed-one"})
    assert_push_event(manager, "upload_queue_dismiss_failed", %{id: "failed-one"})

    render_click(manager, "clear_failed", %{})
    assert_push_event(manager, "upload_queue_clear_failed", %{})
  end

  test "shows the quota error and storage link from queue state", %{conn: conn, ava: ava} do
    {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/enviar")
    manager = upload_manager(lv)

    render_hook(manager, "upload_queue_state", %{
      active: [],
      pending: [],
      failed: [],
      quota_error: true
    })

    assert has_element?(manager, ".error-card[role='alert']")
    assert has_element?(manager, ".error-card", "O espaço da comunidade acabou.")
    assert has_element?(manager, ~S(.error-card a[href="/armazenamento"]), "Ver espaço")
  end

  test "shows durable Oban upload updates received through PubSub", %{
    conn: conn,
    scope: scope,
    ava: ava
  } do
    {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/enviar")
    manager = upload_manager(lv)
    upload = stage_upload(scope, "memoria.txt", "memória da comunidade")

    render(manager)
    assert has_element?(manager, "#upload-durable-#{upload.public_id}", "Na fila")

    assert :ok = perform_ingest(upload)
    render(manager)

    assert has_element?(manager, "#upload-durable-#{upload.public_id}", "Concluído")
    refute has_element?(lv, "#flash-info")
    refute has_element?(lv, "#flash-error")
  end

  test "completed upload offers the open link and post-upload document shortcut", %{
    conn: conn,
    scope: scope,
    ava: ava
  } do
    upload = complete_upload(scope, "relato.txt", "relato da comunidade")

    {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/enviar")
    manager = upload_manager(lv)

    assert has_element?(
             manager,
             ~s(#upload-durable-#{upload.public_id} a[href="/documentos/#{upload.file.rkey}"]),
             "Abrir"
           )

    assert has_element?(manager, "#upload-complete-actions", "Ver em Documentos")
    refute has_element?(manager, "#upload-complete-actions", "Ver na Galeria")
  end

  test "completed media upload offers the gallery shortcut", %{
    conn: conn,
    scope: scope,
    ava: ava
  } do
    _upload = complete_image_upload(scope, "foto.jpg")

    {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/enviar")
    manager = upload_manager(lv)

    assert has_element?(manager, "#upload-complete-actions", "Ver em Documentos")

    assert has_element?(
             manager,
             ~S(#upload-complete-actions a[href="/galeria"]),
             "Ver na Galeria"
           )
  end

  test "completed casa uploads offer publish to praca", %{
    conn: conn,
    scope: scope,
    ava: ava
  } do
    _first = complete_upload(scope, "um.txt", "um")
    _second = complete_upload(scope, "dois.txt", "dois")

    {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/enviar")
    manager = upload_manager(lv)

    assert has_element?(manager, "#upload-publish-all", "Publicar 2 na praça")

    manager |> element("#upload-publish-all") |> render_click()

    assert has_element?(manager, "#confirm-publish-uploads")

    assert has_element?(
             manager,
             "#confirm-publish-uploads .dialog__title",
             "Publicar 2 arquivos na praça?"
           )

    assert has_element?(manager, "#confirm-publish-uploads button", "Deixar na casa")
    assert has_element?(manager, "#confirm-publish-uploads button", "Publicar")
  end

  test "cancelling post-upload publish leaves files in casa", %{
    conn: conn,
    scope: scope,
    ava: ava
  } do
    upload = complete_upload(scope, "relato.txt", "relato")

    {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/enviar")
    manager = upload_manager(lv)

    manager |> element("#upload-publish-all") |> render_click()
    manager |> element("#confirm-publish-uploads button", "Deixar na casa") |> render_click()

    refute has_element?(manager, "#confirm-publish-uploads")
    assert has_element?(manager, "#upload-publish-all")
    assert {:ok, %{zona: :casa}} = Ybira.get_file(scope, upload.file.rkey)
  end

  test "confirming post-upload publish moves completed uploads to praca", %{
    conn: conn,
    scope: scope,
    ava: ava
  } do
    first = complete_upload(scope, "um.txt", "um")
    second = complete_upload(scope, "dois.txt", "dois")

    {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/enviar")
    manager = upload_manager(lv)

    manager |> element("#upload-publish-all") |> render_click()

    manager
    |> element("#confirm-publish-uploads button[phx-click=confirm_publish_uploads]")
    |> render_click()

    assert has_element?(
             manager,
             "#upload-publish-feedback",
             "2 arquivos publicados na praça."
           )

    assert has_element?(manager, "#upload-durable-#{first.public_id}", "Concluído, na praça")
    assert has_element?(manager, "#upload-durable-#{second.public_id}", "Concluído, na praça")
    refute has_element?(manager, "#upload-publish-all")

    assert {:ok, %{zona: :praca}} = Ybira.get_file(scope, first.file.rkey)
    assert {:ok, %{zona: :praca}} = Ybira.get_file(scope, second.file.rkey)
  end

  test "post-upload shortcuts open the destination folder", %{
    conn: conn,
    scope: scope,
    ava: ava
  } do
    {:ok, folder} = Ybira.create_folder(scope, %{name: "Atas"})
    _upload = complete_upload(scope, "ata.txt", "ata da comunidade")
    path = ~p"/documentos/enviar?#{[pasta: folder.rkey]}"

    {:ok, lv, _html} = conn |> log_in(ava) |> live(path)
    manager = upload_manager(lv)

    assert has_element?(
             manager,
             ~s(#upload-complete-actions a[href="/documentos/pasta/#{folder.rkey}"]),
             "Abrir pasta"
           )
  end

  test "post-upload shortcuts stay hidden while any transfer is active", %{
    conn: conn,
    scope: scope,
    ava: ava
  } do
    _completed = complete_upload(scope, "pronto.txt", "pronto")
    queued = stage_upload(scope, "na-fila.txt", "ainda na fila")

    {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/enviar")
    manager = upload_manager(lv)

    refute has_element?(manager, "#upload-complete-actions")

    render_hook(manager, "upload_queue_state", %{
      active: [
        %{
          id: "active-one",
          name: "foto.jpg",
          size: 1_000,
          loaded: 500,
          total: 1_000,
          percent: 50
        }
      ],
      pending: [],
      failed: [],
      quota_error: false
    })

    refute has_element?(manager, "#upload-complete-actions")

    render_hook(manager, "upload_queue_state", %{
      active: [],
      pending: [%{id: "pending-one", name: "ata.txt", size: 120}],
      failed: [],
      quota_error: false
    })

    refute has_element?(manager, "#upload-complete-actions")

    assert :ok = perform_ingest(queued)
    render(manager)

    render_hook(manager, "upload_queue_state", %{
      active: [],
      pending: [],
      failed: [],
      quota_error: false
    })

    assert has_element?(manager, "#upload-complete-actions", "Ver em Documentos")
  end

  test "keeps the outer manager mounted and shows its pill only during background work", %{
    conn: conn,
    scope: scope,
    ava: ava
  } do
    {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos")
    manager = upload_manager(lv)

    assert manager.module == TainaWeb.UploadManagerLive
    assert has_element?(lv, "#upload-manager.upload-manager-host:not([hidden])")
    assert has_element?(manager, "#upload-manager-root")
    refute has_element?(manager, "#upload-manager-pill")

    render_hook(manager, "upload_queue_state", %{
      active: [
        %{
          id: "background-one",
          name: "atas.pdf",
          size: 100,
          loaded: 48,
          total: 100,
          percent: 48
        }
      ],
      pending: [],
      failed: [],
      quota_error: false
    })

    assert has_element?(manager, "#upload-manager-pill", "Enviando 1 arquivo, 48%")

    assert has_element?(
             manager,
             ~S(#upload-manager-pill a.upload-pill__trigger[href="/documentos/enviar"]),
             "Ver"
           )

    assert has_element?(manager, "#upload-manager-pill a.upload-pill__trigger .upload-pill__dot")

    render_hook(manager, "upload_queue_state", %{
      active: [],
      pending: [],
      failed: [],
      quota_error: false
    })

    refute has_element?(manager, "#upload-manager-pill")

    upload = stage_upload(scope, "relato.txt", "relato")
    render(manager)

    assert has_element?(manager, "#upload-manager-pill", "Guardando na casa (1)...")
    assert :ok = perform_ingest(upload)
    render(manager)

    refute has_element?(manager, "#upload-manager-pill")
  end

  test "accepts float progress percent from the client queue", %{conn: conn, ava: ava} do
    {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/enviar")
    manager = upload_manager(lv)

    render_hook(manager, "upload_queue_state", %{
      active: [
        %{
          id: "float-one",
          name: "foto.jpg",
          size: 1_000,
          loaded: 485,
          total: 1_000,
          percent: 48.5
        }
      ],
      pending: [],
      failed: [],
      quota_error: false
    })

    assert has_element?(
             manager,
             "#upload-active-float-one .progress[role='progressbar'][aria-valuenow='49']"
           )
  end

  test "clears the pill and reloads durable truth when the client queue drains", %{
    conn: conn,
    scope: scope,
    ava: ava
  } do
    {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos")
    manager = upload_manager(lv)

    upload = stage_upload(scope, "relato.txt", "relato")
    render(manager)
    assert has_element?(manager, "#upload-manager-pill", "Guardando na casa (1)...")

    # Terminal durable state without a PubSub notification: the stale pill only
    # clears if the client-to-empty transition reloads server truth.
    assert {:ok, _failed} =
             upload
             |> Ecto.Changeset.change(state: :failed, error_code: :storage_quota_exceeded)
             |> Repo.update()

    render(manager)
    assert has_element?(manager, "#upload-manager-pill")

    render_hook(manager, "upload_queue_state", %{
      active: [
        %{
          id: "background-one",
          name: "atas.pdf",
          size: 100,
          loaded: 10,
          total: 100,
          percent: 10
        }
      ],
      pending: [],
      failed: [],
      quota_error: false
    })

    assert has_element?(manager, "#upload-manager-pill", "Enviando 1 arquivo")

    render_hook(manager, "upload_queue_state", %{
      active: [],
      pending: [],
      failed: [],
      quota_error: false
    })

    refute has_element?(manager, "#upload-manager-pill")
    assert has_element?(manager, "#upload-durable-#{upload.public_id}", "Falhou")
    assert has_element?(manager, "details.upload-error-details summary", "Ver detalhes")
    assert has_element?(manager, ".upload-error-details__code", "storage_quota_exceeded")

    assert has_element?(
             manager,
             ".upload-error-details__hint",
             "Limite de armazenamento da comunidade atingido."
           )

    assert has_element?(manager, ".upload-error-details__ref", "Ref: #{upload.public_id}")

    assert has_element?(
             manager,
             "button[phx-hook='Clipboard'][data-copy='#{upload.public_id}']",
             "Copiar"
           )
  end

  test "renders two-tier error details for client failures", %{conn: conn, ava: ava} do
    {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/enviar")
    manager = upload_manager(lv)

    render_hook(manager, "upload_queue_state", %{
      active: [],
      pending: [],
      failed: [
        %{
          id: "failed-http",
          name: "video.mov",
          code: "database_busy",
          message: "O servidor estava ocupado ao registrar o envio. Tente novamente.",
          http_status: 503,
          detail: "Banco ocupado ou indisponivel durante o registro (database_error).",
          request_id: "req-client-1"
        }
      ],
      quota_error: false
    })

    assert has_element?(
             manager,
             "#upload-failed-failed-http",
             "O servidor estava ocupado ao registrar o envio. Tente novamente."
           )

    assert has_element?(manager, "details.upload-error-details summary", "Ver detalhes")
    assert has_element?(manager, ".upload-error-details__code", "HTTP 503 / database_busy")

    assert has_element?(
             manager,
             ".upload-error-details__hint",
             "Banco ocupado ou indisponivel durante o registro (database_error)."
           )

    assert has_element?(manager, ".upload-error-details__ref", "Ref: req-client-1")

    assert has_element?(
             manager,
             "button[phx-hook='Clipboard'][data-copy='req-client-1']",
             "Copiar"
           )
  end

  test "keeps the manager mounted and visible on the send screen", %{conn: conn, ava: ava} do
    {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/enviar")
    manager = upload_manager(lv)

    assert has_element?(manager, "#upload-manager-full:not([hidden])")
    refute has_element?(manager, "#upload-manager-pill")
    assert manager.pid == upload_manager(lv).pid
  end

  test "return_to outside the app falls back to Casa", %{conn: conn, ava: ava} do
    path = "/documentos/enviar?return_to=" <> URI.encode_www_form("https://example.com/fora")
    {:ok, lv, _html} = conn |> log_in(ava) |> live(path)

    assert has_element?(lv, ~S(.page-header__back[href="/documentos"]))
    refute render(lv) =~ "example.com"
  end

  test "terminal upload notifications remain grouped on other screens", %{
    conn: conn,
    scope: scope,
    ava: ava
  } do
    completed = complete_upload(scope, "foto.txt", "foto da comunidade")
    failed = fail_upload(scope, "arquivo.bin", <<0x4D, 0x5A, 0x90, 0x00, "invalid">>)
    {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/")

    send(lv.pid, {:ybira_upload, completed.public_id, :completed})
    send(lv.pid, {:ybira_upload, failed.public_id, :failed})
    await_notification_window()
    render(lv)

    assert has_element?(lv, "#flash-error", "1 arquivo enviado")
    assert has_element?(lv, "#flash-error", "1 envio falhou")
    refute has_element?(lv, "#flash-info")
  end

  defp upload_manager(lv) do
    assert manager = find_live_child(lv, "upload-manager")
    manager
  end

  defp perform_ingest(upload) do
    Ingest.perform(%Oban.Job{
      id: upload.oban_job_id,
      args: %{"upload_id" => upload.public_id},
      attempt: 1,
      max_attempts: 3
    })
  end

  defp stage_upload(scope, filename, contents) do
    path = tmp_upload_fixture(contents, filename)

    assert {:ok, upload} =
             Uploads.stage_and_enqueue(scope, path, %{
               filename: filename,
               size: byte_size(contents)
             })

    upload
  end

  defp complete_upload(scope, filename, contents) do
    upload = stage_upload(scope, filename, contents)
    assert :ok = perform_ingest(upload)
    durable_upload(scope, upload.public_id)
  end

  defp complete_image_upload(scope, filename) do
    path = tmp_image_fixture(filename: filename)
    size = File.stat!(path).size

    assert {:ok, upload} =
             Uploads.stage_and_enqueue(scope, path, %{filename: filename, size: size})

    assert :ok = perform_ingest(upload)
    durable_upload(scope, upload.public_id)
  end

  defp fail_upload(scope, filename, contents) do
    upload = stage_upload(scope, filename, contents)
    assert {:cancel, :invalid_mime} = perform_ingest(upload)
    durable_upload(scope, upload.public_id)
  end

  defp durable_upload(scope, public_id) do
    assert {:ok, uploads} = Uploads.list(scope)
    assert %Upload{} = upload = Enum.find(uploads, &(&1.public_id == public_id))
    upload
  end

  defp await_notification_window do
    reference = make_ref()

    Process.send_after(
      self(),
      {:notification_window_elapsed, reference},
      @notification_window_ms + 50
    )

    assert_receive {:notification_window_elapsed, ^reference}, 1_000
  end
end
