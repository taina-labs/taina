defmodule TainaWeb.SaudeLive do
  @moduledoc """
  Saúde da comunidade (RFC_003 seção 6, camada 2): o estado da caixa em
  quatro linhas de status, ícone e palavra juntos, nunca só cor.

  Boards do Penpot (docs/web-revamp-spec.md 6.4): morador
  cc1037dc-e8ab-80cc-8008-d5e1a7913c2f, zelador cc1037dc-e8ab-80cc-8008-d5e1ab4909e2,
  atenção cc1037dc-e8ab-80cc-8008-d5e1b8c51263 e Web
  cc1037dc-e8ab-80cc-8008-d5eaeec2de68. O board `atenção` cobre também o
  problema: disco quase cheio é atenção (âmbar), backup que falhou é problema
  (vermelho), e a caixa segue no ar: ninguém perdeu arquivo.

  Não é a tela de limite (essa é o `StorageLive`): aqui são vereditos do
  presente, sem gráfico, sem histórico, sem exportação. Quem não cuida da
  máquina lê quem cuida (pelo nome, do Moradores); quando algo pede atenção,
  a saída é falar com quem cuida; quem cuida lê a própria parte e ganha o
  passo "Fazer backup agora" quando o destino está configurado. A verificação
  de atualizações é opt-in e desligada por padrão (soberana, RFC_003 D6, ver
  `Taina.Nhaman.Update`): o mount decide só o estado barato (desligada, ou
  "verificando") e, quando conectado, uma `Task` busca a resposta e entra por
  `handle_info`.
  """

  use TainaWeb, :live_view

  alias Taina.Maraca
  alias Taina.Nhaman.Backup
  alias Taina.Nhaman.Update
  alias Taina.Ybira
  alias TainaWeb.Disk
  alias TainaWeb.Layouts
  alias TainaWeb.Saude

  @attention_state "attention"
  @unknown_state "unknown"

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    # Estado barato do mount: desligada usa o status direto (sem rede);
    # ligada, o GET fica para a Task (abaixo), com "verificando" no lugar.
    update_status = if Update.enabled?(), do: checking_status(), else: Update.status()

    socket =
      socket
      |> assign(:load_error, false)
      |> assign(:page_title, gettext("Saúde da comunidade"))
      |> assign(:update_status, update_status)
      |> assign_painel(scope)

    {:ok,
     if connected?(socket) and Update.enabled?() do
       me = self()
       Task.start(fn -> send(me, {:update_status, Update.status()}) end)
       socket
     else
       socket
     end}
  end

  # Resposta do GET opt-in: troca a linha "verificando" pelo resultado de
  # verdade, sem reconsultar o banco (o resto do painel fica como está).
  @impl true
  def handle_info({:update_status, status}, socket) do
    painel = socket.assigns.painel && %{socket.assigns.painel | update_status: status}

    {:noreply,
     socket
     |> assign(:painel, painel)
     |> assign(:update_status, status)}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_event("run_backup", _params, socket) do
    if Maraca.zelador?(socket.assigns.current_scope.ava) and Backup.enabled?() do
      # Dispara o mesmo worker do backup agendado: a fila cuida do trabalho
      # pesado (pg_dump + tar.gz) fora do request, e a fila já é o caminho de
      # produção de `Taina.Nhaman.Backup.run/1`.
      case Oban.insert(Taina.Nhaman.Workers.Backup.new(%{})) do
        {:ok, _job} ->
          :ok = Maraca.record_event(socket.assigns.current_scope, :backup_scheduled, %{})
          socket = assign_painel(socket, socket.assigns.current_scope)
          {:noreply, put_flash(socket, :info, gettext("Backup a caminho. Volte daqui a pouco para conferir."))}

        {:error, _reason} ->
          {:noreply, put_flash(socket, :error, gettext("Não foi possível agendar o backup agora."))}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("retry", _params, socket) do
    {:noreply, assign_painel(socket, socket.assigns.current_scope)}
  end

  # Carrega os fatos que vêm do banco (disco, moradores) mais o backup e o
  # estado da verificação, sem derrubar a tela: se falharem, o cartão de erro
  # assume o lugar (sem flash duplicado).
  defp assign_painel(socket, scope) do
    with {:ok, stats} <- Ybira.storage_stats(scope),
         {:ok, members} <- Maraca.list_members(scope) do
      stats = Disk.enrich_stats(stats)
      latest_backup_event = latest_backup_event(scope)
      jobs = Ybira.pending_job_counts()
      active_members_count = Enum.count(members, &active_member?/1)

      socket
      |> assign(:load_error, false)
      |> assign(:painel, %{
        stats: stats,
        backup: Backup.status(),
        latest_backup_event: latest_backup_event,
        jobs: jobs,
        update_status: socket.assigns.update_status,
        zelador?: Maraca.zelador?(scope.ava),
        zeladores: zelador_names(members),
        active_members_count: active_members_count
      })
    else
      _error ->
        socket
        |> assign(:load_error, true)
        |> assign(:painel, nil)
    end
  end

  defp active_member?(%{activated_at: activated_at, deactivated_at: deactivated_at}) do
    not is_nil(activated_at) and is_nil(deactivated_at)
  end

  defp latest_backup_event(scope) do
    case Maraca.latest_backup_event(scope) do
      {:ok, event} -> event
      _error -> nil
    end
  end

  # --- core puro: dados -> dados ---

  # As quatro linhas do board, na ordem: backup, espaço, atualização e a
  # O botão do backup (board zelador): só para quem cuida da máquina e só
  # quando o destino está configurado - botão que não funciona é beco sem
  # saída.
  defp backup_button?(painel), do: Map.get(painel, :zelador?, false) == true and Backup.enabled?()

  # O modelo do corpo: nil (a carga falhou) não desenha nada além do cartão
  # de erro; senão, as linhas, a rotina, os atalhos e o rodapé, decididos de
  # uma vez (spec 1.3: qual estado renderizar é decisão pura do dado).
  defp body_model(nil), do: nil

  defp body_model(painel) do
    stats = painel |> Map.get(:stats) |> stats_map()
    backup = Map.get(painel, :backup)
    latest_backup_event = Map.get(painel, :latest_backup_event)
    jobs = Map.get(painel, :jobs, %{})
    update_status = Map.get(painel, :update_status, %{})
    rows = saude_rows(stats, backup, latest_backup_event, update_status, jobs)

    %{
      backup_button: backup_button?(painel),
      backup_rows: backup_rows(backup),
      backup_running?: backup_running?(jobs),
      community_rows: community_rows(painel, stats),
      footer: care_footer(painel, rows),
      rows: rows
    }
  end

  defp stats_map(%{} = stats), do: stats
  defp stats_map(_stats), do: %{used_bytes: 0, quota_bytes: nil}

  # O rodapé do board: quem não cuida lê quem cuida, pelo nome (e o cuidado é
  # da máquina, não dos arquivos); quando algo pede atenção, a saída é falar
  # com quem cuida (e o alívio: ninguém perdeu arquivo); quem cuida lê a
  # própria parte.
  defp care_footer(%{zelador?: true}, _rows) do
    gettext("Você cuida da nuvem. O backup é a sua parte; os arquivos continuam de cada um.")
  end

  defp care_footer(%{zeladores: zeladores}, rows) do
    if Enum.any?(rows, &(&1.state != "ok")),
      do: gettext("Vale falar com quem cuida da nuvem. Ninguém perdeu arquivo."),
      else: care_names_line(zeladores)
  end

  # "Quem cuida da nuvem é a Ana" (board): sem o artigo, o nome serve para
  # qualquer pessoa.
  defp care_names_line([name]) do
    gettext("Quem cuida da nuvem é %{name}. Cuida da máquina, não dos arquivos.", name: name)
  end

  defp care_names_line([_first | _rest] = names) do
    gettext("Quem cuida da nuvem: %{names}. Cuidam da máquina, não dos arquivos.",
      names: list_in_portuguese(names)
    )
  end

  # A última zeladoria é guardada pelo kernel, mas a frase não vai quebrar se
  # um dia não houver nome para ler.
  defp care_names_line([]), do: gettext("Vale falar com quem cuida da nuvem. Ninguém perdeu arquivo.")

  defp checking_status, do: %{running: Update.running_version(), result: :checking}

  # As quatro linhas do board: backup, espaço, atualização e a caixa no ar.
  defp saude_rows(stats, backup, latest_backup_event, update_status, jobs) do
    [
      backup_row(backup, latest_backup_event, jobs),
      disk_row(stats),
      update_row(update_status),
      activity_row(jobs)
    ]
  end

  # O status da origem decide o veredito. Um arquivo antigo no destino nao
  # torna um backup desativado um backup em dia.
  defp backup_row(backup, latest_backup_event, jobs) do
    verdict =
      Saude.summary_line(%{
        storage: %{used_bytes: 0, quota_bytes: nil},
        backup: backup,
        latest_backup_event: latest_backup_event
      })

    %{
      state: backup_state(verdict.state),
      title: verdict.line,
      detail: backup_detail(backup, latest_backup_event, jobs)
    }
  end

  defp backup_state(:ok), do: "ok"
  defp backup_state(:attention), do: @attention_state
  defp backup_state(:problem), do: "problem"

  defp backup_detail(backup, latest_backup_event, jobs) do
    snapshot = archive_snapshot(backup)

    cond do
      backup_running?(jobs) -> running_backup_detail(snapshot)
      disabled_backup?(backup) -> disabled_backup_detail(snapshot)
      unreadable_backup?(backup) -> gettext("Não foi possível ler o diretório de backup agora.")
      Saude.recent_backup_failure?(backup, latest_backup_event) -> failed_backup_detail(snapshot)
      missing_backup?(backup) -> no_backup_yet_detail()
      overdue_backup?(backup) -> overdue_backup_detail(snapshot)
      true -> saved_backup_detail(snapshot)
    end
  end

  defp running_backup_detail({nil, _bytes}), do: gettext("Backup em andamento agora.")

  defp running_backup_detail({at, bytes}) do
    gettext("Backup em andamento agora. Última cópia %{when} às %{clock}, %{size}.",
      when: relative_time(at),
      clock: TainaWeb.Time.local_clock(at),
      size: format_bytes(bytes)
    )
  end

  defp disabled_backup_detail({nil, _bytes}) do
    gettext("O backup automático está desligado na configuração da caixa.")
  end

  defp disabled_backup_detail({at, bytes}) do
    gettext("Desligado na configuração. Última cópia salva %{when}, %{size}.",
      when: relative_time(at),
      size: format_bytes(bytes)
    )
  end

  defp failed_backup_detail({nil, _bytes}) do
    gettext("A tentativa recente de backup não terminou.")
  end

  defp failed_backup_detail({at, bytes}) do
    gettext(
      "A tentativa recente falhou. A cópia anterior (%{when} às %{clock}, %{size}) continua salva.",
      when: relative_time(at),
      clock: TainaWeb.Time.local_clock(at),
      size: format_bytes(bytes)
    )
  end

  defp overdue_backup_detail({nil, _bytes}), do: no_backup_yet_detail()

  defp overdue_backup_detail({at, bytes}) do
    gettext("Última cópia %{when} às %{clock}, %{size}. O agendamento esperado não rodou.",
      when: relative_time(at),
      clock: TainaWeb.Time.local_clock(at),
      size: format_bytes(bytes)
    )
  end

  defp saved_backup_detail({nil, _bytes}), do: no_backup_yet_detail()

  defp saved_backup_detail({at, bytes}) do
    gettext("Última cópia %{when} às %{clock}, %{size}.",
      when: relative_time(at),
      clock: TainaWeb.Time.local_clock(at),
      size: format_bytes(bytes)
    )
  end

  defp no_backup_yet_detail, do: gettext("Nenhuma cópia salva até agora.")

  defp archive_snapshot(%{at: at} = backup), do: {at, Map.get(backup, :bytes)}
  defp archive_snapshot({:ok, %{at: at} = backup}), do: {at, Map.get(backup, :bytes)}
  defp archive_snapshot(_backup), do: {nil, nil}

  defp disabled_backup?(%{state: :disabled}), do: true
  defp disabled_backup?(_backup), do: false

  defp unreadable_backup?(%{state: :unreadable}), do: true
  defp unreadable_backup?({:error, reason}) when reason not in [:none, :no_dir], do: true
  defp unreadable_backup?(_backup), do: false

  defp missing_backup?(%{state: state}) when state in [:none, :not_configured], do: true
  defp missing_backup?({:error, reason}) when reason in [:none, :no_dir], do: true
  defp missing_backup?(_backup), do: false

  defp overdue_backup?(%{state: :ok, overdue?: true}), do: true
  defp overdue_backup?(_backup), do: false

  defp disk_row(stats) do
    %{
      state: if(Saude.disk_attention?(stats), do: @attention_state, else: "ok"),
      title: if(Saude.disk_attention?(stats), do: gettext("Disco quase cheio"), else: gettext("Espaço de sobra")),
      detail: disk_detail(stats)
    }
  end

  defp disk_detail(stats) do
    used = stat_integer(stats, :used_bytes)
    quota = Map.get(stats, :quota_bytes)
    disk_total = Map.get(stats, :disk_total_bytes)
    disk_free = Map.get(stats, :disk_free_bytes)

    cond do
      is_integer(quota) and quota > 0 ->
        free = max(quota - used, 0)
        base = quota_usage_text(used, quota, free)

        if low_physical_disk?(disk_total, disk_free) do
          base <> gettext(" Pouco espaço livre no disco físico (%{free} livres).", free: format_bytes(disk_free))
        else
          base
        end

      is_integer(disk_total) and disk_total > 0 and is_integer(disk_free) and disk_free > 0 ->
        gettext("%{used} na comunidade, %{free} livres no disco.",
          used: format_bytes(used),
          free: format_bytes(disk_free)
        )

      true ->
        gettext("%{used} usados pela comunidade.", used: format_bytes(used))
    end
  end

  defp quota_usage_text(used, quota, free) do
    gettext("%{used} de %{total} usados, %{free} livres.",
      used: format_bytes(used),
      total: format_bytes(quota),
      free: format_bytes(free)
    )
  end

  defp low_physical_disk?(total, free) when is_integer(total) and total > 0 and is_integer(free) and free >= 0 do
    free * 100 <= total * 10
  end

  defp low_physical_disk?(_total, _free), do: false

  # A verificação de atualização (opt-in, soberana): "em dia" é da caixa que
  # verificou e está na mais recente. Os outros estados dizem o que se sabe,
  # sem fingir - nem "em dia" quem desligou a verificação ou não conseguiu
  # verificar agora.
  defp update_row(update_status) do
    result = Map.get(update_status, :result)
    version = Map.get(update_status, :running)
    {state, title} = update_verdict(result)
    %{state: state, title: title, detail: update_detail(result, version)}
  end

  defp update_verdict(:up_to_date), do: {"ok", gettext("Atualizações em dia")}
  defp update_verdict({:update_available, _latest}), do: {@attention_state, gettext("Atualização disponível")}
  defp update_verdict(:checking), do: {@unknown_state, gettext("Verificando atualização")}
  defp update_verdict(:check_off), do: {@unknown_state, gettext("Verificação desligada")}
  defp update_verdict(_result), do: {@unknown_state, gettext("Verificação falhou")}

  defp update_detail(:up_to_date, version), do: gettext("Versão %{version} instalada.", version: version)

  defp update_detail({:update_available, latest}, version) do
    gettext("Versão %{version} instalada. Nova versão %{latest} disponível.", version: version, latest: latest)
  end

  defp update_detail(:check_off, version) do
    gettext("Versão %{version} instalada. A caixa não consulta a internet sozinha.", version: version)
  end

  defp update_detail(:checking, version), do: gettext("Versão %{version} instalada.", version: version)

  defp update_detail(_result, version) do
    gettext("Versão %{version} instalada. Não foi possível consultar agora.", version: version)
  end

  defp activity_row(jobs) do
    %{state: "ok", title: gettext("Tudo no ar"), detail: activity_detail(jobs)}
  end

  defp activity_detail(jobs) do
    active = active_jobs(jobs)

    case active do
      [] -> gettext("Nenhuma tarefa em andamento agora.")
      tasks -> gettext("Em andamento: %{tasks}.", tasks: list_in_portuguese(tasks))
    end
  end

  defp active_jobs(jobs) do
    backups = job_count(jobs, :backups)
    ingest = job_count(jobs, :ingest)
    renditions = job_count(jobs, :renditions)
    trash_purge = job_count(jobs, :trash_purge)

    Enum.reject(
      [
        if(backups > 0, do: gettext("backup em andamento")),
        if(ingest > 0, do: ngettext("processando 1 envio", "processando %{count} envios", ingest)),
        if(renditions > 0, do: ngettext("preparando 1 miniatura", "preparando %{count} miniaturas", renditions)),
        if(trash_purge > 0, do: gettext("limpando itens vencidos da lixeira"))
      ],
      &is_nil/1
    )
  end

  defp backup_running?(jobs), do: job_count(jobs, :backups) > 0

  defp job_count(jobs, key) do
    case Map.get(jobs, key, 0) do
      count when is_integer(count) and count > 0 -> count
      _count -> 0
    end
  end

  defp backup_rows(backup) do
    [
      %{title: gettext("Frequência"), meta: frequency_meta(backup)},
      %{title: gettext("Cópias guardadas"), meta: copies_meta(backup)},
      %{title: gettext("Onde fica"), meta: gettext("Cópia local nesta caixa, sem criptografia.")}
    ]
  end

  defp frequency_meta(%{state: :disabled}) do
    gettext("Desativado na configuração da caixa")
  end

  defp frequency_meta(%{} = backup) do
    case Map.get(backup, :schedule) do
      schedule when is_binary(schedule) ->
        frequency = Saude.format_schedule(schedule)
        next_at = Map.get(backup, :next_at)

        if match?(%DateTime{}, next_at) do
          gettext("%{schedule}, próximo %{next}",
            schedule: frequency,
            next: Saude.format_next_run(next_at)
          )
        else
          frequency
        end

      _schedule ->
        gettext("Configurado na caixa")
    end
  end

  defp frequency_meta(_backup), do: gettext("Configurado na caixa")

  defp copies_meta(backup) do
    count = copy_count(backup)
    total_bytes = copy_total_bytes(backup)
    retention = retention_text(backup)

    cond do
      count > 0 and is_binary(retention) ->
        copy_count_text(count, total_bytes) <> ". " <> retention <> "."

      count > 0 ->
        copy_count_text(count, total_bytes)

      is_binary(retention) ->
        gettext("Nenhuma cópia ainda") <> ". " <> retention <> "."

      true ->
        gettext("Nenhuma cópia ainda")
    end
  end

  defp copy_count(%{count: count}) when is_integer(count), do: count
  defp copy_count(%{at: nil}), do: 0
  defp copy_count(%{at: _at}), do: 1
  defp copy_count({:ok, %{at: nil}}), do: 0
  defp copy_count({:ok, %{at: _at}}), do: 1
  defp copy_count(_backup), do: 0

  defp copy_total_bytes(%{total_bytes: bytes}) when is_integer(bytes), do: bytes
  defp copy_total_bytes(%{bytes: bytes}) when is_integer(bytes), do: bytes
  defp copy_total_bytes({:ok, %{bytes: bytes}}) when is_integer(bytes), do: bytes
  defp copy_total_bytes(_backup), do: 0

  defp copy_count_text(count, total_bytes) do
    ngettext("1 cópia (%{size})", "%{count} cópias (%{size})", count, size: format_bytes(total_bytes))
  end

  defp retention_text(%{} = backup) do
    if Map.has_key?(backup, :keep_last) do
      keep = Map.get(backup, :keep_last, 0)
      days = Map.get(backup, :max_age_days, 0)
      Saude.format_retention(keep, days)
    end
  end

  defp retention_text(_backup), do: nil

  defp community_rows(painel, stats) do
    active_members_count = Map.get(painel, :active_members_count, 0)
    zeladores = Map.get(painel, :zeladores, [])

    [
      %{
        mark: "moradores",
        title: gettext("Moradores"),
        meta: members_meta(active_members_count, zeladores),
        path: ~p"/moradores"
      },
      %{
        mark: "nhaman",
        title: gettext("Armazenamento"),
        meta: storage_meta(stats),
        path: ~p"/armazenamento"
      },
      %{
        mark: "mural",
        title: gettext("Mural"),
        meta: gettext("Ver histórico de eventos e backups"),
        path: ~p"/mural"
      }
    ]
  end

  defp members_meta(0, _zeladores), do: gettext("Ver pessoas e quem cuida")

  defp members_meta(count, zeladores) when is_integer(count) and count > 0 do
    count_text = ngettext("1 pessoa na comunidade", "%{count} pessoas na comunidade", count)

    case zeladores do
      [] -> count_text
      names -> count_text <> ". " <> gettext("Quem cuida: %{names}.", names: list_in_portuguese(names))
    end
  end

  defp members_meta(_count, _zeladores), do: gettext("Ver pessoas e quem cuida")

  defp storage_meta(stats) do
    used = stat_integer(stats, :used_bytes)
    quota = Map.get(stats, :quota_bytes)

    if is_integer(quota) and quota > 0 do
      gettext("%{used} de %{total} usados", used: format_bytes(used), total: format_bytes(quota))
    else
      gettext("%{used} usados", used: format_bytes(used))
    end
  end

  defp stat_integer(stats, key) do
    case Map.get(stats, key) do
      value when is_integer(value) -> value
      _value -> 0
    end
  end

  # Quem cuida da máquina, pelo nome: só quem está ativo. Conta desativada
  # desativada está, não é gente cuidando da caixa agora.
  defp zelador_names(members) do
    for member <- members,
        member.papel == :zelador and is_nil(member.deactivated_at),
        do: person_name(member)
  end

  # --- shell imperativo: assign/render ---

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.page flash={@flash} title={@page_title} back={~p"/"}>
      <.saude_body load_error={@load_error} painel={@painel} />
    </Layouts.page>
    """
  end

  @doc """
  Corpo da Saúde: componente puro, recebe o resumo carregado e devolve HEEx.
  As linhas são `status_line` (estado pelo dado, nunca só cor, spec 1.7); o
  cartão de erro assume quando a nuvem não responde.
  """
  attr :load_error, :boolean, required: true
  attr :painel, :map, default: nil

  def saude_body(assigns) do
    assigns = assign(assigns, :saude, body_model(assigns.painel))

    ~H"""
    <div class="col gap-6">
      <.error_card
        :if={@load_error}
        title={gettext("Não conseguimos falar com a nuvem agora.")}
        retry_event="retry"
      />

      <div :if={@saude} class="col gap-4">
        <p class="type-overline text-muted">{gettext("ESTADO DA NUVEM")}</p>

        <div class="col">
          <div :for={{row, index} <- Enum.with_index(@saude.rows)}>
            <hr :if={index > 0} class="divider" />
            <.status_line state={row.state} title={row.title} detail={row.detail} />
          </div>
        </div>

        <section class="col gap-3">
          <p class="type-overline text-muted">{gettext("ROTINA DE BACKUP")}</p>

          <ul class="list">
            <.list_row
              :for={row <- @saude.backup_rows}
              title={row.title}
              meta={row.meta}
              meta_class="list-row__meta--wrap"
            />
          </ul>

          <.button
            :if={@saude.backup_button}
            kind="primary"
            class="self-start"
            loading={@saude.backup_running?}
            phx-click="run_backup"
          >
            {if @saude.backup_running?,
              do: gettext("Backup em andamento"),
              else: gettext("Fazer backup agora")}
          </.button>
        </section>

        <section class="col gap-3">
          <p class="type-overline text-muted">{gettext("DA CAIXA E DA COMUNIDADE")}</p>

          <ul class="list">
            <.list_row
              :for={row <- @saude.community_rows}
              kind="civic"
              trailing="chevron"
              title={row.title}
              meta={row.meta}
              navigate={row.path}
            >
              <:leading><.service_square mark={row.mark} /></:leading>
            </.list_row>
          </ul>
        </section>

        <p class="type-body-sm text-secondary">{@saude.footer}</p>
      </div>
    </div>
    """
  end
end
