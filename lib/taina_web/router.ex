defmodule TainaWeb.Router do
  use TainaWeb, :router

  import Phoenix.LiveView.Router
  import TainaWeb.API.Auth
  import TainaWeb.Auth

  @api_v1_path "/api/v1"
  @file_id_path "/files/:id"
  @folder_id_path "/folders/:id"

  pipeline :api do
    plug :accepts, ["json"]
  end

  # A API v1 (RFC_005): Bearer de dispositivo, nunca cookie. O `fetch_api_scope`
  # nao barra ninguem; `:api_v1_auth` e `:api_v1_zelador` sao os portoes.
  #
  # Sem `:accepts` de proposito: o tipo da resposta e por rota e esta no
  # contrato (JSON, webp, bytes). Negociar por `Accept` fazia um cliente que
  # pedia `image/webp` levar 406 em toda rota, cortado antes do controller e
  # com `code: internal_error` no envelope.
  pipeline :api_v1 do
    plug :fetch_api_scope
  end

  pipeline :api_v1_auth do
    plug :require_api_auth
  end

  pipeline :api_v1_zelador do
    plug :require_api_zelador
  end

  pipeline :authenticated do
    plug :fetch_session
  end

  pipeline :authenticated_post do
    plug :fetch_session
    plug :protect_from_forgery
  end

  pipeline :web_upload do
    plug :fetch_session
    plug :protect_from_forgery
    plug :fetch_current_scope
    plug :require_authenticated_json
  end

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {TainaWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_current_scope
  end

  pipeline :zelador do
    plug :require_zelador
  end

  scope "/", TainaWeb do
    pipe_through :api

    get "/health", HealthController, :show
  end

  scope "/", TainaWeb do
    pipe_through :web_upload

    post "/uploads", UploadController, :create
  end

  # Superficie v1 (RFC_005 secao 9). Fatia 1: a vertical minima do app
  # (login, navegar, subir, ver). As fatias 2 e 3 entram nos mesmos escopos.
  scope @api_v1_path, TainaWeb.API do
    pipe_through :api_v1

    get "/instance", InstanceController, :show
    post "/session", SessionController, :create

    # O app (Okena) resolve o deep link nativamente: status e consumo do convite
    # e da redefinicao de senha, sem passar pela web.
    get "/invites/:token", InviteController, :show
    post "/invites/:token/accept", InviteController, :accept
    get "/password-resets/:token", PasswordController, :show
    post "/password-resets/:token", PasswordController, :update
  end

  scope @api_v1_path, TainaWeb.API do
    pipe_through [:api_v1, :api_v1_auth]

    delete "/session", SessionController, :delete
    get "/me", MeController, :show

    get "/folders", FolderController, :index
    post "/folders", FolderController, :create
    get @folder_id_path, FolderController, :show
    patch @folder_id_path, FolderController, :update
    post "/folders/:id/move", FolderController, :move
    delete @folder_id_path, FolderController, :delete
    get "/contents", FolderController, :contents

    post "/files", FileController, :create
    get "/files/manifest", FileController, :manifest
    get "/files/by-hash/:sha256", FileController, :by_hash
    post "/files/batch", FileController, :batch
    get @file_id_path, FileController, :show
    patch @file_id_path, FileController, :update
    post "/files/:id/move", FileController, :move
    delete @file_id_path, FileController, :delete
    get "/files/:id/download", FileController, :download
    get "/files/:id/thumbnail/:size", FileController, :thumbnail
    get "/files/:id/access-target", AccessController, :show
    post "/files/:id/access-request", AccessController, :create

    get "/recent", FileController, :recent
    get "/trash", TrashController, :index
    post "/trash/:file_id/restore", TrashController, :restore
    get "/photos", PhotoController, :index
    get "/photos/timeline", PhotoController, :timeline

    # As duas pontas do espelho de concessoes (contrato review 0.1.0, C3/C4):
    # ver as proprias e revogar as que sao suas.
    get "/grants", GrantController, :index
    delete "/grants/:public_id", GrantController, :revoke

    # A troca da propria senha (contrato review 0.1.0, C5): o app chama por
    # aqui; a web tem o equivalente na Conta.
    post "/session/password", SessionController, :update_password

    get "/devices", DeviceController, :index
    delete "/devices/:id", DeviceController, :delete
    get "/members", MemberController, :index

    get "/access-requests", AccessRequestController, :index
    get "/my-requests", AccessRequestController, :mine
    post "/access-requests/:id/approve", AccessRequestController, :approve
    post "/access-requests/:id/deny", AccessRequestController, :deny

    get "/mural", MuralController, :index
    get "/storage", StorageController, :show
    get "/saude", SaudeController, :show
  end

  scope @api_v1_path, TainaWeb.API do
    pipe_through [:api_v1, :api_v1_auth, :api_v1_zelador]

    post "/members", MemberController, :create
    patch "/members/:id", MemberController, :update
    delete "/members/:id", MemberController, :delete
    post "/members/:id/reactivate", MemberController, :reactivate
    delete "/members/:id/invite", MemberController, :revoke_invite
    post "/members/:id/reset-link", MemberController, :reset_link

    patch "/storage/quota", StorageController, :update_quota
    post "/saude/backup", SaudeController, :backup
  end

  scope "/", TainaWeb do
    pipe_through :authenticated

    get "/files/trash/:rkey", FileController, :trash_download
    get "/files/folder/:rkey/zip", FileController, :folder_zip
    get "/files/:rkey", FileController, :download
    get "/files/:rkey/thumbnail/:size", FileController, :thumbnail
  end

  scope "/", TainaWeb do
    pipe_through :authenticated_post

    post "/files/batch-download", FileController, :batch_download
  end

  scope "/", TainaWeb do
    pipe_through :browser

    live_session :public,
      on_mount: [{TainaWeb.Auth, :mount_current_scope}, {TainaWeb.Hooks, :connection}] do
      live "/setup", SetupLive
      live "/login", LoginLive
      # Curto antes de /convite/:token: o caminho sem token não pode ser
      # engolido pelo segmento variável.
      live "/convite", InviteCodeLive
      live "/convite/:token", InviteAcceptLive
      live "/redefinir/:token", ResetPasswordLive
    end

    post "/setup", SetupController, :create
    post "/login", SessionController, :create
    post "/convite/:token", InviteController, :accept
    post "/redefinir/:token", PasswordController, :update
    delete "/logout", SessionController, :delete
  end

  scope "/", TainaWeb do
    pipe_through :browser

    live_session :authenticated,
      session: {TainaWeb.Layouts, :authenticated_session, []},
      layout: {TainaWeb.Layouts, :authenticated},
      on_mount: [
        {TainaWeb.Auth, :require_authenticated},
        {TainaWeb.Hooks, :shell},
        {TainaWeb.Layouts, :upload_manager}
      ] do
      live "/", HomeLive

      # Os caminhos especificos (/casa, /lixeira, /enviar, /pasta/:id) vem
      # antes de /:id, que e o pegatudo do preview de arquivo.
      live "/documentos", FilesLive, :casa
      live "/documentos/praca", FilesLive, :praca
      live "/documentos/casa", FilesLive, :casa
      live "/documentos/pasta/:folder_id", FilesLive, :folder
      live "/documentos/lixeira", TrashLive
      live "/documentos/lixeira/:id", TrashPreviewLive
      live "/documentos/enviar", UploadLive
      live "/documentos/:id", FilePreviewLive

      live "/galeria", GalleryLive, :grid
      live "/galeria/linha-do-tempo", GalleryLive, :timeline
      live "/galeria/:id", GalleryLive, :viewer

      live "/moradores", MembersLive
      live "/moradores/convidar", InviteLive
      live "/armazenamento", StorageLive
      live "/mural", MuralLive
      live "/saude", SaudeLive
      live "/conta", AccountLive
      live "/conta/pedidos", AccessRequestsLive
    end
  end
end
