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

  @type storage_stats :: %{
          required(:used_bytes) => integer(),
          required(:quota_bytes) => integer() | nil,
          optional(:disk_total_bytes) => integer() | nil,
          optional(:disk_free_bytes) => integer() | nil
        }
  @type summary :: %{state: :ok | :attention | :problem, line: String.t()}

  @doc "O status do backup pede atencao quando nao esta em dia."
  @spec backup_attention?(term()) :: boolean()
  def backup_attention?({:error, _reason}), do: true
  def backup_attention?(%{state: state}) when state in [:disabled, :not_configured, :none, :unreadable], do: true
  def backup_attention?(_backup), do: false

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
  A linha de resumo da Saúde, copiada das telas Penpot:

    * em dia: "Backup em dia"
    * backup desativado: "Backup desativado"
    * atenção (disco): "Disco quase cheio"
    * problema (backup ilegível): "Último backup falhou"
    * atenção (backup não configurado ou inexistente): "Nenhum backup ainda"

  O disco fala primeiro (é o fato mais apertado da caixa); o backup, depois.
  Aceita o mapa de blocos do hub: `%{storage: stats, backup: backup}`.
  """
  @spec summary_line(%{storage: storage_stats(), backup: term()}) :: summary()
  def summary_line(%{storage: storage, backup: backup}) do
    case {disk_attention?(storage), backup_verdict_state(backup)} do
      {true, _backup_state} -> %{state: :attention, line: gettext("Disco quase cheio")}
      {false, :attention} -> %{state: :attention, line: backup_line(backup)}
      {false, :problem} -> %{state: :problem, line: backup_line(backup)}
      {false, :ok} -> %{state: :ok, line: gettext("Backup em dia")}
    end
  end

  # Caixa nova (reason :none/:no_dir) nunca teve backup: dizer que "falhou"
  # seria mentira (honestidade, RFC_003). Esse estado não está num board do
  # Penpot (os boards sempre mostram um backup existindo), então a frase é a
  # que o `SaudeLive` já dizia nesse caso.
  defp backup_line(%{state: :disabled}), do: gettext("Backup desativado")
  defp backup_line(%{state: state}) when state in [:none, :not_configured], do: gettext("Nenhum backup ainda")
  defp backup_line(%{state: :unreadable}), do: gettext("Último backup falhou")
  defp backup_line({:error, reason}) when reason in [:none, :no_dir], do: gettext("Nenhum backup ainda")
  defp backup_line(_backup), do: gettext("Último backup falhou")

  defp backup_verdict_state(%{state: :disabled}), do: :attention
  defp backup_verdict_state(%{state: state}) when state in [:none, :not_configured], do: :attention
  defp backup_verdict_state(%{state: :unreadable}), do: :problem
  defp backup_verdict_state({:error, reason}) when reason in [:none, :no_dir], do: :attention
  defp backup_verdict_state({:error, _reason}), do: :problem
  defp backup_verdict_state(_backup), do: :ok

  defp quota_attention?(%{used_bytes: used, quota_bytes: quota})
       when is_integer(used) and is_integer(quota) and quota > 0, do: used * 100 >= quota * @disk_warning_percent

  defp quota_attention?(_stats), do: false

  defp physical_disk_attention?(%{disk_total_bytes: total, disk_free_bytes: free})
       when is_integer(total) and total > 0 and is_integer(free) and free >= 0,
       do: free * 100 <= total * (100 - @disk_warning_percent)

  defp physical_disk_attention?(_stats), do: false
end
