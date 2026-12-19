defmodule TainaWeb.Saude do
  @moduledoc """
  A decisão de estado da Saúde, pura e única (docs/web-revamp-spec.md 6.1/6.4).

  O hub ("Da comunidade") e a pagina Saude compartilham a mesma resposta para
  "esta tudo em dia?": uma unica linha, `:ok`, `:attention` ou `:problem`,
  extraida do estado do disco e do backup. Aqui e o lugar do veredito; as telas
  so ligam o resultado. Os dados logicos vem de `Ybira.storage_stats/1`, os
  fisicos de `TainaWeb.Disk`, e o backup de `Taina.Nhaman.Backup.status/0`.

  Nenhuma consulta aqui: dados entram, frase sai. O limite compartilhado é o
  "acabando" do disco (90% da cota ou no máximo 10% de espaço físico livre).
  """

  use Gettext, backend: TainaWeb.Gettext

  # Limites de atenção do disco: 90% da cota ou no máximo 10% livre no disco.
  @disk_warning_percent 90

  @type backup_event ::
          %{
            required(:tipo) => text(),
            required(:inserted_at) => datetime() | NaiveDateTime.t()
          }
          | nil
  @type datetime :: DateTime.t()
  @type offset_hours :: integer()
  @type storage_stats :: %{
          required(:used_bytes) => integer(),
          required(:quota_bytes) => integer() | nil,
          optional(:disk_total_bytes) => integer() | nil,
          optional(:disk_free_bytes) => integer() | nil
        }
  @type summary :: %{state: :ok | :attention | :problem, line: text()}
  @type text :: String.t()

  @doc "O status do backup pede atencao quando nao esta em dia."
  @spec backup_attention?(term()) :: boolean()
  def backup_attention?({:error, _reason}), do: true
  def backup_attention?(%{state: :ok, overdue?: true}), do: true
  def backup_attention?(%{state: state}) when state in [:disabled, :not_configured, :none, :unreadable], do: true
  def backup_attention?(_backup), do: false

  @doc """
  A falha mais recente do mural aconteceu depois da ultima copia salva?

  Um evento antigo de falha nao contamina um backup que voltou a funcionar. Um
  backup desativado tambem nao vira problema: o estado dele e outro.
  """
  @spec recent_backup_failure?(term(), backup_event()) :: boolean()
  def recent_backup_failure?(%{state: :disabled}, _latest_backup_event), do: false
  def recent_backup_failure?(_backup, nil), do: false

  def recent_backup_failure?(backup, %{tipo: "backup_failed", inserted_at: failed_at}) do
    failed_at = maybe_event_datetime(failed_at)

    case backup_archive_at(backup) do
      nil -> true
      %DateTime{} = at -> DateTime.after?(failed_at, at)
      _other -> true
    end
  end

  def recent_backup_failure?(_backup, _latest_backup_event), do: false

  @doc """
  O disco está acabando? Chama atenção quando a cota está em 90% ou mais, ou
  quando resta no máximo 10% do disco físico. Sem dados físicos, mantém o
  comportamento anterior baseado apenas na cota.
  """
  @spec disk_attention?(storage_stats()) :: boolean()
  def disk_attention?(%{} = stats) do
    quota_attention?(stats) or physical_disk_attention?(stats)
  end

  def disk_attention?(_stats), do: false

  @doc """
  Traduz uma expressao cron de backup para uma frase curta em pt-BR.

  O deslocamento da comunidade e aplicado depois da leitura do cron: um
  agendamento as 4h UTC vira "Todo dia às 01:00" no fuso de Brasília. Expressoes
  que nao sejam diarias, semanais ou por hora ficam como agendamento
  personalizado, sem inventar uma leitura.
  """
  @spec format_schedule(text()) :: text()
  @spec format_schedule(text(), offset_hours()) :: text()
  def format_schedule(schedule, offset_hours \\ TainaWeb.Time.local_offset_hours())

  def format_schedule(schedule, offset_hours) when is_binary(schedule) do
    normalized = normalize_schedule(schedule)

    case String.split(normalized, ~r/\s+/, trim: true) do
      [min, hour, dom, mon, dow] -> format_cron(schedule, min, hour, dom, mon, dow, offset_hours)
      _other -> custom_schedule(schedule)
    end
  end

  @doc """
  Descreve quantas copias o backup guarda e por quanto tempo.
  """
  @spec format_retention(non_neg_integer(), non_neg_integer()) :: text()
  def format_retention(keep, days) when keep <= 0 and days <= 0, do: gettext("Sem limite de cópias")

  def format_retention(keep, 0) when keep > 0 do
    ngettext("Mantém a última cópia", "Mantém as últimas %{count} cópias", keep)
  end

  def format_retention(0, days) when days > 0 do
    ngettext("Mantém cópias do último dia", "Mantém cópias dos últimos %{count} dias", days)
  end

  def format_retention(keep, days) when keep > 0 and days > 0 do
    gettext("Mantém até %{keep} cópias (máximo %{days} dias)", keep: keep, days: days)
  end

  @doc """
  Diz quando sera a proxima copia, na data local da comunidade.

  Devolve `nil` quando nao ha proxima execucao conhecida.
  """
  @spec format_next_run(datetime() | nil) :: text() | nil
  @spec format_next_run(datetime() | nil, datetime()) :: text() | nil
  def format_next_run(next_at, now \\ DateTime.utc_now())

  def format_next_run(nil, _now), do: nil

  def format_next_run(%DateTime{} = next_at, %DateTime{} = now) do
    diff = Date.diff(TainaWeb.Time.local_date(next_at), TainaWeb.Time.local_date(now))
    clock = TainaWeb.Time.local_clock(next_at)

    case diff do
      0 ->
        gettext("hoje às %{clock}", clock: clock)

      1 ->
        gettext("amanhã às %{clock}", clock: clock)

      days when days > 1 ->
        gettext("em %{date} às %{clock}",
          date: Calendar.strftime(TainaWeb.Time.local_date(next_at), "%d/%m"),
          clock: clock
        )

      _past ->
        gettext("em breve")
    end
  end

  @doc """
  A linha de resumo da Saúde, copiada das telas Penpot:

    * em dia: "Backup em dia"
    * backup desativado: "Backup desativado"
    * atenção (disco): "Disco quase cheio"
    * problema (backup ilegível): "Último backup falhou"
    * atenção (backup não configurado ou inexistente): "Nenhum backup ainda"

  O disco fala primeiro (é o fato mais apertado da caixa); o backup, depois.
  Aceita o mapa de blocos do hub: `%{storage: stats, backup: backup}`, com o
  ultimo evento de backup quando a tela o tiver carregado.
  """
  @spec summary_line(%{
          required(:storage) => storage_stats(),
          required(:backup) => term(),
          optional(:latest_backup_event) => backup_event()
        }) :: summary()
  def summary_line(%{storage: storage, backup: backup} = input) do
    latest_backup_event = Map.get(input, :latest_backup_event)

    if disk_attention?(storage) do
      %{state: :attention, line: gettext("Disco quase cheio")}
    else
      {state, line} = backup_verdict(backup, latest_backup_event)
      %{state: state, line: line}
    end
  end

  # A ordem importa: o estado da origem fala antes do evento, e uma falha
  # recente so vira problema quando ela e posterior a ultima copia salva.
  defp backup_verdict(%{state: :disabled}, _latest_backup_event) do
    {:attention, gettext("Backup desativado")}
  end

  defp backup_verdict(%{state: :unreadable}, _latest_backup_event) do
    backup_failed_verdict()
  end

  defp backup_verdict({:error, reason}, _latest_backup_event) when reason not in [:none, :no_dir] do
    backup_failed_verdict()
  end

  defp backup_verdict(backup, latest_backup_event) do
    cond do
      recent_backup_failure?(backup, latest_backup_event) ->
        backup_failed_verdict()

      missing_backup?(backup) ->
        {:attention, gettext("Nenhum backup ainda")}

      overdue_backup?(backup) ->
        {:attention, gettext("Backup atrasado")}

      true ->
        {:ok, gettext("Backup em dia")}
    end
  end

  defp backup_failed_verdict, do: {:problem, gettext("Último backup falhou")}

  defp missing_backup?(%{state: state}) when state in [:none, :not_configured], do: true
  defp missing_backup?({:error, reason}) when reason in [:none, :no_dir], do: true
  defp missing_backup?(_backup), do: false

  defp overdue_backup?(%{state: :ok, overdue?: true}), do: true
  defp overdue_backup?(_backup), do: false

  defp backup_archive_at(%{at: at}), do: at
  defp backup_archive_at({:ok, %{at: at}}), do: at
  defp backup_archive_at(_backup), do: nil

  defp maybe_event_datetime(%DateTime{} = at), do: at
  defp maybe_event_datetime(%NaiveDateTime{} = at), do: DateTime.from_naive!(at, "Etc/UTC")

  defp normalize_schedule("@daily"), do: "0 0 * * *"
  defp normalize_schedule("@midnight"), do: "0 0 * * *"
  defp normalize_schedule("@hourly"), do: "0 * * * *"
  defp normalize_schedule("@weekly"), do: "0 0 * * 0"
  defp normalize_schedule(schedule), do: String.trim(schedule)

  defp format_cron(schedule, min, hour, "*", "*", "*", offset_hours) do
    case {cron_integer(min, 0, 59), cron_integer(hour, 0, 23), every_hours(hour)} do
      {min_number, nil, nil} when hour == "*" and is_integer(min_number) ->
        gettext("A cada hora")

      {min_number, nil, 1} when is_integer(min_number) ->
        gettext("A cada hora")

      {min_number, nil, step} when is_integer(min_number) and is_integer(step) ->
        gettext("A cada %{count} horas", count: step)

      {min_number, hour_number, nil} when is_integer(min_number) and is_integer(hour_number) ->
        gettext("Todo dia às %{clock}", clock: shifted_clock(min_number, hour_number, offset_hours))

      _other ->
        custom_schedule(schedule)
    end
  end

  defp format_cron(schedule, min, hour, "*", "*", dow, offset_hours) do
    case {cron_integer(dow, 0, 7), cron_integer(hour, 0, 23), cron_integer(min, 0, 59)} do
      {nil, _hour, _min} ->
        custom_schedule(schedule)

      {_dow, nil, _min} ->
        custom_schedule(schedule)

      {_dow, _hour, nil} ->
        custom_schedule(schedule)

      {dow_number, hour_number, min_number} ->
        total = hour_number * 60 + min_number + offset_hours * 60
        day_shift = Integer.floor_div(total, 1440)
        local = Integer.mod(total, 1440)
        local_dow = Integer.mod(rem(dow_number, 7) + day_shift, 7)

        weekday_clock(local_dow, format_clock(local))
    end
  end

  defp format_cron(schedule, _min, _hour, _dom, _mon, _dow, _offset_hours) do
    custom_schedule(schedule)
  end

  defp custom_schedule(schedule), do: gettext("Agendamento personalizado (%{schedule})", schedule: schedule)

  defp every_hours("*/" <> value), do: cron_integer(value, 1, 1_000_000)
  defp every_hours(_hour), do: nil

  defp shifted_clock(min, hour, offset_hours) do
    total = hour * 60 + min + offset_hours * 60
    format_clock(Integer.mod(total, 1440))
  end

  defp format_clock(minutes) do
    clock_part(Integer.floor_div(minutes, 60)) <> ":" <> clock_part(Integer.mod(minutes, 60))
  end

  defp clock_part(value), do: value |> Integer.to_string() |> String.pad_leading(2, "0")

  defp weekday_clock(0, clock), do: gettext("Todo domingo às %{clock}", clock: clock)
  defp weekday_clock(1, clock), do: gettext("Toda segunda-feira às %{clock}", clock: clock)
  defp weekday_clock(2, clock), do: gettext("Toda terça-feira às %{clock}", clock: clock)
  defp weekday_clock(3, clock), do: gettext("Toda quarta-feira às %{clock}", clock: clock)
  defp weekday_clock(4, clock), do: gettext("Toda quinta-feira às %{clock}", clock: clock)
  defp weekday_clock(5, clock), do: gettext("Toda sexta-feira às %{clock}", clock: clock)
  defp weekday_clock(6, clock), do: gettext("Todo sábado às %{clock}", clock: clock)

  defp cron_integer(value, min, max) do
    case Integer.parse(value) do
      {integer, ""} when integer >= min and integer <= max -> integer
      _other -> nil
    end
  end

  defp quota_attention?(%{used_bytes: used, quota_bytes: quota})
       when is_integer(used) and is_integer(quota) and quota > 0, do: used * 100 >= quota * @disk_warning_percent

  defp quota_attention?(_stats), do: false

  defp physical_disk_attention?(%{disk_total_bytes: total, disk_free_bytes: free})
       when is_integer(total) and total > 0 and is_integer(free) and free >= 0,
       do: free * 100 <= total * (100 - @disk_warning_percent)

  defp physical_disk_attention?(_stats), do: false
end
