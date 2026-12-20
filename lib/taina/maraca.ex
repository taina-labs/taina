defmodule Taina.Maraca do
  @moduledoc """
  Public facade for the product-level Maraca flows built on the Ypy kernel.
  Authentication, invitations, devices, members, access, and local events
  are implemented in focused modules under `Taina.Maraca`.
  """

  alias Taina.Maraca.Access
  alias Taina.Maraca.Auth
  alias Taina.Maraca.Devices
  alias Taina.Maraca.Events
  alias Taina.Maraca.Invites
  alias Taina.Maraca.Members

  @type ava :: Ypy.Maraca.Ava.t()
  @type changeset :: Ecto.Changeset.t()
  @type opts :: keyword()
  @type scope :: Ypy.Scope.t()
  @type text :: String.t()

  @doc """
  O aceite do convite: username, display_name e senha; a conta ativa. Token
  expirado ou conta desativada recusam. O papel
  vai no registro do mural para o aceite de zelador ser legivel na cadeia.
  """
  defdelegate accept_invite(token, attrs), to: Invites

  @doc "Resolve nomes de arquivos e pastas ligados a pedidos e concessoes da tela de acesso."
  defdelegate access_resource_names(scope, requests, grants), to: Access

  @doc "Indica se a conta esta ativa."
  defdelegate activated?(ava), to: Members

  @doc "Aprova o pedido pendente e cria a concessao correspondente."
  defdelegate aprovar(scope, pedido), to: Access

  @doc "Login por username e senha, com rate limit de forca bruta (fluxo do produto)."
  defdelegate authenticate(username, password, tekoa), to: Auth

  @doc """
  Pode `ava` agir sobre o recurso? A leitura segue a regra das duas zonas do
  kernel (praca OU dono OU concessao, RFC_003 D2); escrever e apagar sao do
  dono (a concessao do kernel e sempre de leitura).
  """
  defdelegate authorize?(ava, action, tipo, rkey), to: Access

  @doc """
  Cria a Tekoa e o zelador dela, com a chave que assina a cadeia. A trava de
  uma-Tekoa-por-box e do banco (indice unico `single_tekoa_enforcement`,
  RFC_006 D11); a checagem adiantada evita o erro feio, e fica na mesma
  transacao para duas inicializacoes concorrentes nao passarem ambas.

  O `domain` (a identidade `did:web` da Tekoa) vem nos attrs quando quem
  instala declara o endereco da caixa; sem ele, o default do spike vale
  (`tekoa.local`) ate o wizard de setup coletar o endereco.
  """
  defdelegate bootstrap(tekoa_attrs, zelador_attrs), to: Members

  @doc "A caixa ja tem Tekoa? Consulta de sistema: roda antes de haver contexto."
  defdelegate bootstrapped?(), to: Members

  @spec can_read?(scope(), text(), text()) :: boolean()
  @doc """
  A regra de leitura sobre um recurso resolvido pelo rkey, delegada ao kernel
  (`Ypy.Ybira.readable?/4`): casa alheia sem concessao nao passa, e o zelador
  nao tem atalho.
  """
  defdelegate can_read?(scope, tipo, rkey), to: Access

  @doc "Abre a propria casa para um leitor (kernel: `Ypy.Maraca.conceder/6`)."
  defdelegate conceder(scope, tipo, rkey, leitor), to: Access

  @doc """
  As concessoes ainda em pe que o morador concedeu (com o leitor): as da
  secao "Ja liberados". Revogadas saem da tela (o rito delas fica registrado
  na cadeia; o kernel lista de todos os status).
  """
  defdelegate concessoes_concedidas(scope), to: Access

  @doc false
  defdelegate count_members(scope), to: Members

  @doc """
  Cria um token de dispositivo para quem esta agindo: o irmao mobile da sessao
  Phoenix. O segredo cru (`tnd_` mais 32 caracteres) volta uma unica vez, para
  o cliente guardar; no banco fica so o hash. Sem evento no mural: entrar no
  proprio celular e higiene de conta, como trocar a senha.
  """
  defdelegate create_device_token(scope, name), to: Devices

  @doc false
  defdelegate create_session(ava), to: Auth

  @doc "Desativar e fluxo do produto: o kernel guarda o substantivo, aqui o rito."
  defdelegate deactivate_member(scope, member_public_id), to: Members

  @doc false
  defdelegate destroy_session(conn), to: Auth

  @doc "Um morador pelo id publico, dentro da Tekoa."
  defdelegate get_member(scope, member_public_id), to: Members

  @doc "Um pedido de acesso pelo id publico, dentro da Tekoa."
  defdelegate get_pedido(scope, pedido_public_id), to: Access

  @doc false
  defdelegate get_session_user(session), to: Auth

  @doc "A Tekoa da caixa (una por construcao, RFC_006 D11)."
  defdelegate get_tekoa(), to: Members

  @doc "Um convite pendente cujo token ja passou da validade."
  defdelegate invite_expired?(ava), to: Invites

  @doc """
  Status de um convite pelo token cru, sem consumir nada: `:ok` quando o link
  ainda vale (conta pendente, nao expirada, nao desativada); `:invalid` caso
  contrario. Espelha as condicoes de `accept_invite/2` para a tela de aceite
  mostrar o beco sem saida antes de a pessoa preencher o formulario inteiro.
  """
  defdelegate invite_status(token), to: Invites

  @doc "O evento mais recente de backup concluido ou falhado no mural da comunidade."
  defdelegate latest_backup_event(scope), to: Events

  @doc """
  Os dispositivos de quem esta agindo, do mais recente para o mais antigo. A
  listagem e da propria pessoa: a zeladora revoga o dispositivo de outra, mas
  nao ve a lista dela.
  """
  defdelegate list_devices(scope), to: Devices

  @doc "Os convites coletivos nao revogados da Tekoa, do mais recente para o mais antigo."
  defdelegate list_group_invites(scope), to: Invites

  @doc false
  defdelegate list_members(scope), to: Members

  @doc """
  Pedidos feitos por `scope.ava` ja decididos (aprovados ou recusados), para a
  secao "Ja decididos" da tela de Pedidos nao deixar o pedido sumir sem
  explicacao (RFC_003: sem resultado silencioso). Ordena pela ultima decisao.
  """
  defdelegate list_my_recent_decisions(scope), to: Access

  @doc """
  Os pedidos que `scope.ava` recusou na propria casa, para a secao decidida
  da tela de Pedidos mostrar a recusa ao dono tambem ("Marina teve o acesso
  recusado", board). Os aprovados nao entram aqui: eles ja aparecem como
  concessao (`concessoes_concedidas/1`), e repetir seria contar duas vezes.
  """
  defdelegate list_owner_recent_refusals(scope), to: Access

  @doc """
  O zelador gera o link de redefinicao de um morador: o token cru volta para
  o chamador montar a URL (a entrega e o canal sao do produto).
  """
  defdelegate mint_reset_link(scope, member), to: Auth

  @doc "O papel de morador, sem dever de zeladoria."
  defdelegate morador?(ava), to: Members

  @doc "Resolve os nomes sociais dos atores presentes em uma pagina do mural."
  defdelegate mural_actor_names(scope, public_ids), to: Events

  @doc "Nega o pedido pendente. Nada muda de visibilidade, o pedido registra."
  defdelegate negar(scope, pedido), to: Access

  @doc """
  Os pedidos ainda sem decisao que o morador fez (com o dono de quem espera).
  Os ja decididos saem daqui para a secao "Ja decididos" da tela de Pedidos
  (`list_my_recent_decisions/1`) e nao voltam como pendentes: o kernel lista de
  todos os status, o produto separa as secoes da tela.
  """
  defdelegate pedidos_enviados(scope), to: Access

  @doc "Os pedidos pendentes que o morador recebeu como dono (com quem pediu)."
  defdelegate pedidos_recebidos(scope), to: Access

  @doc """
  O pedido de acesso (kernel: `Ypy.Maraca.pedir_acesso/5`) mais a notificacao
  do produto: o dono ouve no PubSub para a tela dele acender o aviso.
  """
  defdelegate pedir_acesso(scope, tipo, rkey, motivo), to: Access

  @doc "Reativa a conta de um morador, desde que a pessoa que chama seja zeladora."
  defdelegate reactivate_member(scope, member_public_id), to: Members

  @doc "Revoga a concessao ativa no kernel."
  defdelegate revogar(scope, concessao), to: Access

  @doc false
  defdelegate subscribe_to_my_events(ava), to: Events

  @doc "Atualiza o nome de exibicao da propria conta."
  defdelegate update_display_name(scope, display_name), to: Members

  @doc """
  A troca de papel e verbo do kernel (`Ypy.Maraca.mudar_papel/5`): guarda de
  zelador, protecao da ultima zeladoria e a entrada na cadeia sao dela.
  """
  defdelegate update_member_role(scope, member_public_id, papel), to: Members

  @spec update_password(scope(), text(), text()) ::
          {:ok, ava()}
          | {:error, :invalid_credentials | :rate_limited | changeset()}
  @doc """
  A troca da propria senha (self-service): confere a senha atual pelo mesmo
  caminho do login (bcrypt, com o MESMO rate limit de forca bruta) e grava a
  nova pelo changeset do kernel, que valida, hashea e queima qualquer link de
  reset pendente. Nao revoga aparelhos: quem sabe qual aparelho fez a chamada
  (o endpoint da API) que cuide dos outros, com `revoke_other_devices/2`.
  """
  defdelegate update_password(scope, current_password, new_password), to: Auth

  @doc false
  defdelegate update_tekoa_quota(scope, quota_bytes), to: Members

  @doc "Revoga um convite coletivo. Revogar de novo devolve o mesmo convite, sem novo evento."
  defdelegate revoke_group_invite(scope, convite_public_id), to: Invites

  @doc false
  defdelegate revoke_invite(scope, member_public_id), to: Invites

  @doc """
  Revoga um dispositivo pela propria pessoa ou pela zeladora. A operacao e
  idempotente e uma revogacao repetida devolve o mesmo dispositivo.
  """
  defdelegate revoke_device(scope, device_public_id), to: Devices

  @doc """
  Resolve o segredo cru de um dispositivo no contexto da requisicao. A conta e
  revalidada em cada chamada, entao uma conta desativada nao resolve o token.
  """
  defdelegate resolve_device_token(token), to: Devices

  @doc """
  Consulta um link de redefinicao sem consumi-lo. Retorna :ok enquanto o link
  vale e :invalid quando expirou ou nao existe.
  """
  defdelegate reset_status(token), to: Auth

  @doc """
  Redefine a senha usando o token. Uma senha invalida retorna o changeset; um
  token ausente ou expirado retorna {:error, :invalid_token}.
  """
  defdelegate reset_password(reset_token, new_password), to: Auth

  @doc "Registra um ato do sistema sem atribuir um morador como ator."
  defdelegate record_system_event(type, payload), to: Events

  @doc """
  Registra um ato do produto na cadeia da Tekoa. Falhas de gravacao sao registradas
  em log e nao desfazem o ato que ja aconteceu.
  """
  defdelegate record_event(scope, type, payload), to: Events

  @doc "O papel de quem cuida da maquina, sem autoridade sobre os dados."
  defdelegate zelador?(ava), to: Members

  @doc """
  O convite (fluxo do produto): um Ava pendente com token hasheado; o token
  cru volta pro chamador montar o link/QR. O registro do mural vai para a
  cadeia depois do commit: a escrita do ledger e consequencia, e nao pode
  derrubar o convite.
  """
  def invite_user(zelador, tekoa, opts \\ []), do: Invites.invite_user(zelador, tekoa, opts)

  @doc """
  O convite coletivo (multiuso): um token hasheado com um teto de usos. O
  token cru volta pro chamador montar o link/QR. O registro do mural vai para
  a cadeia depois do commit: a escrita do ledger e consequencia, e nao pode
  derrubar o convite.
  """
  def create_group_invite(zelador, tekoa, opts \\ []), do: Invites.create_group_invite(zelador, tekoa, opts)

  @doc """
  A projecao legivel do mural: as entradas da cadeia, da mais recente para a
  mais antiga, com paginacao por offset. O `payload` de cada entrada traz o
  que a frase precisa (o ator vem em `"actor"`).
  """
  def list_events(scope, opts \\ []), do: Events.list_events(scope, opts)

  @spec revoke_other_devices(scope(), opts()) :: :ok
  @doc """
  Trocou a senha, derrubou os aparelhos: revoga os tokens de dispositivo de
  quem esta agindo, menos o da chamada (`except:`) -- web e shell nao tem
  aparelho de chamada, entao chamam com `except: nil`, que derruba todos.
  Best-effort, como o logout: um aparelho que sumiu da mesa (expurgo, corrida
  concorrente) nao derruba a troca de senha, o token dele ja nao vale nada.
  """
  def revoke_other_devices(scope, opts \\ []), do: Devices.revoke_other_devices(scope, opts)
end
