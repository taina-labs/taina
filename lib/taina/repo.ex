defmodule Taina.Repo do
  @moduledoc """
  Repositório principal do Tainá.

  Este módulo estende o `Ecto.Repo` padrão com o contexto de Tekoa no nível
  da aplicação: toda query de dado de Tekoa precisa rodar dentro de
  `with_tekoa/2` (ou declarar `skip_tekoa_id: true`). O SQLite não tem
  Row-Level Security, então o isolamento por comunidade é promessa da camada
  de aplicação, verificada pelo guard `prepare_query/3`.
  """

  use Ecto.Repo,
    otp_app: :taina,
    adapter: Ecto.Adapters.SQLite3

  @tekoa_context_key :taina_current_tekoa_id

  # Tabelas de infraestrutura (sem dado de Tekoa) que rodam fora de qualquer
  # Tekoa por natureza, hoje, a fila do Oban. O guard isenta SÓ estas:
  # qualquer outra tabela é tratada como dado de Tekoa e exige contexto. Assim,
  # esquecer de isentar uma nova tabela de infra causa um erro barulhento,
  # nunca um vazamento silencioso.
  @infra_table_prefixes ~W(oban_)

  @doc """
  Busca uma entidade por ID e retorna `{:ok, entity}` ou `{:error, :not_found}`.

  Esta é uma versão conveniente de `Repo.get/2` que retorna uma tupla tagged,
  facilitando o uso com `with` e pattern matching no Elixir.

  ## Parâmetros

    * `schema` - Módulo do schema Ecto (ex: `Taina.Maraca.Ava`)
    * `id` - ID da entidade (inteiro ou string, dependendo do schema)

  ## Retorno

    * `{:ok, entity}` - Se a entidade foi encontrada
    * `{:error, :not_found}` - Se não existe entidade com esse ID

  ## Exemplos

      # Sucesso ao encontrar
      iex> Repo.fetch(Ava, 1)
      {:ok, %Ava{id: 1, username: "maria"}}

      # Falha ao não encontrar
      iex> Repo.fetch(Ava, 999999)
      {:error, :not_found}

      # Uso com `with` para encadear operações
      iex> with {:ok, ava} <- Repo.fetch(Ava, ava_id),
      ...>      {:ok, file} <- Repo.fetch(File, file_id) do
      ...>   {:ok, file}
      ...> end

  ## Notas

  Se executada fora do contexto de uma Tekoa, levanta exceção (guard do
  `prepare_query/3`), a menos que a chamada passe `skip_tekoa_id: true`.
  """
  def fetch(schema, id, opts \\ []) do
    case get(schema, id, opts) do
      nil -> {:error, :not_found}
      entity -> {:ok, entity}
    end
  end

  @doc """
  Executa uma função como operação de sistema, fora do contexto de Tekoa.

  No Postgres esta função definia a válvula `app.bypass_rls` das políticas
  RLS. No SQLite não existe RLS e o contexto é só da aplicação: a função abre
  uma transação e roda o callback dentro dela (contrato de `Repo.transact/1`:
  `{:error, _}` desfaz), o que mantém atômicos os bootstrap e jobs que cruzam
  Tekoas. O que importa no contrato do sistema: o callback roda sem contexto
  de Tekoa (as queries declaram `skip_tekoa_id: true`), e a função se recusa
  a rodar aninhada dentro de `with_tekoa/2`.

  Use nas mesmas operações que hoje declaram `skip_tekoa_id: true`:
  bootstrap de autenticação, resolução de sessão pré-contexto, jobs e
  tarefas administrativas que cruzam Tekoas. Nenhuma trilha movida por
  pedido de usuário deve passar por aqui: o caminho normal continua sendo
  `with_tekoa/2` com o contexto da comunidade.

  Nunca chame `with_system/1` dentro de `with_tekoa/2`. Chamar assim levanta
  erro.

  ## Exemplos

      # Bootstrap: saber se já existe comunidade, fora de contexto
      iex> Repo.with_system(fn -> {:ok, Repo.exists?(Tekoa, skip_tekoa_id: true)} end)
      {:ok, true}

      # Job de sistema que cruza todas as Tekoas
      iex> Repo.with_system(fn -> {:ok, Repo.all(Taina.Ybira.File, skip_tekoa_id: true)} end)
      {:ok, [%File{}, %File{}]}
  """
  def with_system(cb) do
    if in_tekoa_context?() do
      raise """
      `with_system/1` dentro de `with_tekoa/2`: operações de sistema devem \
      rodar fora do contexto de Tekoa.
      """
    end

    transact(fn -> cb.() end)
  end

  @doc """
  Executa uma função de leitura como operação de sistema, fora do contexto de
  Tekoa.

  Mesmo contrato de `with_system/1`, mas abre a transação em `mode: :deferred`:
  leituras concorrentes não precisam da trava de escrita do SQLite. Use apenas
  em caminhos de leitura puros, como bootstrap de autenticação e resolução de
  sessão pré-contexto. Escritas continuam em `with_system/1`.

  Nunca chame `with_system_read/1` dentro de `with_tekoa/2`. Chamar assim
  levanta erro.
  """
  def with_system_read(cb) do
    if in_tekoa_context?() do
      raise """
      `with_system_read/1` dentro de `with_tekoa/2`: operações de sistema devem \
      rodar fora do contexto de Tekoa.
      """
    end

    transact(fn -> cb.() end, mode: :deferred)
  end

  @doc """
  Executa uma função dentro do contexto de uma Tekoa específica.

  Esta função aplica o contexto de Tekoa na camada da aplicação. Ela:
  1. Marca o processo atual com o contexto da Tekoa (verificado por `prepare_query/3`)
  2. Abre uma transação e executa o callback dentro dela

  O callback deve retornar `{:ok, valor}` ou `{:error, motivo}` (contrato de
  `Repo.transact/2`): `{:error, _}` desfaz a transação.

  ## Isolamento na camada de aplicação

  O SQLite não tem Row-Level Security: quem garante o filtro por comunidade
  é o próprio contexto. Queries de domínio recebem o `Scope` e filtram por
  `tekoa_id`. O guard `prepare_query/3` é a rede de segurança: sem contexto,
  a query levanta erro em vez de devolver dado de qualquer comunidade.

  ## Parâmetros

    * `tekoa_public_id` - **`public_id`** da Tekoa
    * `cb` - Função callback que será executada dentro do contexto da Tekoa

  ## Exemplos

      # Listar arquivos de uma comunidade específica
      iex> Repo.with_tekoa(tekoa.public_id, fn ->
      ...>   Repo.all(Ybira.File)
      ...> end)
      {:ok, [%File{}, %File{}]}  # Apenas arquivos da tekoa especificada

  ## Segurança

  Queries executadas fora de `with_tekoa/2` levantam exceção
  (via `prepare_query/3`), a menos que recebam a opção `skip_tekoa_id: true`,
  reservada para operações de sistema (bootstrap de autenticação, lookups
  pré-contexto, jobs administrativos).
  """
  def with_tekoa(tekoa_public_id, cb) do
    with_tekoa_context(tekoa_public_id, fn -> transact(fn -> cb.() end) end)
  end

  @doc """
  Executa uma função de leitura dentro do contexto de uma Tekoa específica.

  Mesmo contrato de `with_tekoa/2`, mas abre a transação em `mode: :deferred`:
  o contexto e o guard continuam ativos, e leituras concorrentes não precisam
  da trava de escrita do SQLite. Use apenas em caminhos de leitura puros.
  Escritas continuam em `with_tekoa/2`.
  """
  def with_tekoa_read(tekoa_public_id, cb) do
    with_tekoa_context(tekoa_public_id, fn -> transact(fn -> cb.() end, mode: :deferred) end)
  end

  @doc """
  Executes a callback within the Tekoa identified by a scope.
  """
  @type scope :: Ypy.Scope.t()

  @spec with_scope(scope(), (-> term())) :: {:ok, term()} | {:error, term()}
  def with_scope(%Ypy.Scope{} = scope, fun) when is_function(fun, 0), do: with_tekoa(scope.tekoa.public_id, fun)

  @doc """
  Executes a read-only callback within the Tekoa identified by a scope.

  Same contract as `with_scope/2`, but opens the transaction in `mode: :deferred`
  so concurrent reads do not take the SQLite write lock. Use only for pure
  reads.
  """
  @spec with_scope_read(scope(), (-> term())) :: {:ok, term()} | {:error, term()}
  def with_scope_read(%Ypy.Scope{} = scope, fun) when is_function(fun, 0) do
    with_tekoa_read(scope.tekoa.public_id, fun)
  end

  @doc """
  Executes a callback with the Tekoa query guard enabled, without opening a
  transaction. Use this only when the operation owns its transaction boundary,
  such as retrying a complete database commit. The previous process context is
  restored after the callback returns or raises.
  """
  def with_tekoa_context(tekoa_public_id, cb) when is_function(cb, 0) do
    public_id = to_string(tekoa_public_id)
    previous = Process.put(@tekoa_context_key, public_id)

    try do
      cb.()
    after
      if is_nil(previous) do
        Process.delete(@tekoa_context_key)
      else
        Process.put(@tekoa_context_key, previous)
      end
    end
  end

  @doc """
  Rede de segurança do isolamento multi-tenant.

  Toda query (`all`, `one`, `get*`, `update_all`, `delete_all`, preloads)
  precisa rodar dentro de `with_tekoa/2` ou declarar explicitamente
  `skip_tekoa_id: true`. Sem isso, levanta exceção em vez de retornar dados
  vazios silenciosamente: esquecer o contexto vira erro de desenvolvimento,
  não vazamento ou comportamento fantasma em produção.

  A única isenção automática são as tabelas de infraestrutura listadas em
  `@infra_table_prefixes` (a fila do Oban): elas não guardam dado de Tekoa.
  Tudo o mais raiseia por padrão, o lado seguro.

  Inserts/updates/deletes de structs não passam por este callback; para eles
  a proteção é o escopo no nível da aplicação (toda função de domínio recebe
  o `Scope` e filtra por `tekoa_id`).
  """
  @impl true
  def prepare_query(_operation, query, opts) do
    cond do
      Keyword.get(opts, :skip_tekoa_id) || Keyword.get(opts, :schema_migration) ->
        {query, opts}

      in_tekoa_context?() ->
        {query, opts}

      infra_query?(query) ->
        {query, opts}

      true ->
        raise """
        query executada fora do contexto de Tekoa: #{inspect(query)}

        Envolva a operação em `Taina.Repo.with_tekoa/2` ou, se esta é uma \
        operação de sistema (bootstrap de auth, migração, job administrativo), \
        passe a opção `skip_tekoa_id: true` explicitamente.
        """
    end
  end

  # Espelho exato da chave que `with_tekoa/2` põe no dicionário do processo:
  # se está aqui (não nil), estamos dentro de um contexto de Tekoa, e é o que
  # `with_system/1` usa para se recusar aninhado.
  defp in_tekoa_context?, do: is_binary(Process.get(@tekoa_context_key))

  # Isenta apenas tabelas de infraestrutura, identificadas pelo nome (ex.:
  # `oban_jobs`, `oban_peers`). Lê só o nome da tabela na cláusula `from`, sem
  # introspecção de schema, e, no que não reconhecer, raiseia (lado seguro).
  defp infra_query?(%Ecto.Query{from: %{source: {table, _schema}}}) when is_binary(table) do
    String.starts_with?(table, @infra_table_prefixes)
  end

  defp infra_query?(_query), do: false
end
