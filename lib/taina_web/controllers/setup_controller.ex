defmodule TainaWeb.SetupController do
  @moduledoc """
  Passo final do wizard de primeiro boot: o `SetupLive` coleta os dados nos
  três passos e o submit final chega aqui como POST tradicional, `bootstrap/2`
  + login na mesma requisição (LiveView não escreve cookie).

  O limite de armazenamento vem do passo 3 (spec 11.3): "inteiro" deixa a
  cota sem limite (`storage_quota_bytes: nil`, o disco inteiro) e "limite"
  traz um número de GB, validado como inteiro positivo e dentro do tamanho do
  disco; escolha inválida volta ao passo 3 com o aviso do campo. O antigo
  padrão "cota = espaço livre do disco" foi embora: quem quiser limite
  diferente ajusta depois em /armazenamento.
  """

  use TainaWeb, :controller

  alias Taina.Maraca
  alias TainaWeb.Disk
  alias TainaWeb.Quota

  def create(conn, %{"setup" => params}) do
    case Quota.parse_quota(params, Disk.total_bytes()) do
      {:ok, storage_quota_bytes} ->
        tekoa_attrs = %{name: params["community_name"], storage_quota_bytes: storage_quota_bytes}

        zelador_attrs = %{
          username: params["username"],
          display_name: params["display_name"],
          password: params["password"]
        }

        case Maraca.bootstrap(tekoa_attrs, zelador_attrs) do
          {:ok, %{ava: ava}} ->
            conn
            |> TainaWeb.Auth.log_in(ava)
            |> put_flash(:info, gettext("Sua nuvem está pronta. Boas-vindas!"))
            |> redirect(to: ~p"/")

          {:error, :already_bootstrapped} ->
            redirect(conn, to: ~p"/login")

          {:error, _changeset} ->
            conn
            |> put_flash(:error, gettext("Não foi possível criar a comunidade. Revise os dados e tente de novo."))
            |> redirect(to: ~p"/setup")
        end

      {:error, message} ->
        conn
        |> put_flash(:error, message)
        |> redirect(to: ~p"/setup?passo=3")
    end
  end

  # POST sem o mapa "setup" (form adulterado, bot): pede revisao dos dados em
  # vez de estourar FunctionClauseError (500).
  def create(conn, _params) do
    conn
    |> put_flash(:error, gettext("Não foi possível criar a comunidade. Revise os dados e tente de novo."))
    |> redirect(to: ~p"/setup")
  end
end
