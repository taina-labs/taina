defmodule TainaWeb.SaudeTest do
  use ExUnit.Case, async: true

  alias TainaWeb.Saude

  describe "summary_line/1" do
    test ":ok quando o disco tem espaco e o backup terminou bem" do
      resumo =
        Saude.summary_line(%{
          storage: %{used_bytes: 50, quota_bytes: 100},
          backup: {:ok, %{at: DateTime.utc_now(), bytes: 100}}
        })

      assert resumo == %{state: :ok, line: "Backup em dia"}
    end

    test ":problem com \"Último backup falhou\" mesmo sem cota definida" do
      resumo =
        Saude.summary_line(%{
          storage: %{used_bytes: 9_000, quota_bytes: nil},
          backup: {:error, :unreadable}
        })

      # Sem limite em bytes o disco por si so nunca chama atencao; o backup
      # e quem fala. Backup ilegivel fala "falhou".
      assert resumo == %{state: :problem, line: "Último backup falhou"}
    end

    test "handles every Backup.status/0 state" do
      statuses = [
        {%{state: :ok, at: DateTime.utc_now(), bytes: 100}, :ok, "Backup em dia"},
        {%{state: :disabled, at: nil, bytes: nil}, :attention, "Backup desativado"},
        {%{state: :not_configured, at: nil, bytes: nil}, :attention, "Nenhum backup ainda"},
        {%{state: :none, at: nil, bytes: nil}, :attention, "Nenhum backup ainda"},
        {%{state: :unreadable, at: nil, bytes: nil}, :problem, "Último backup falhou"}
      ]

      for {backup, state, line} <- statuses do
        assert Saude.summary_line(%{
                 storage: %{used_bytes: 10, quota_bytes: 100},
                 backup: backup
               }) == %{state: state, line: line}
      end
    end

    test ":attention com \"Nenhum backup ainda\" quando nunca houve backup" do
      # Caixa nova (`:none`/`:no_dir`): atencao pelo estado, mas a frase e
      # honesta; "Último backup falhou" seria mentira.
      for reason <- [:none, :no_dir] do
        resumo =
          Saude.summary_line(%{
            storage: %{used_bytes: 10, quota_bytes: 100},
            backup: {:error, reason}
          })

        assert resumo == %{state: :attention, line: "Nenhum backup ainda"}
      end
    end

    test ":attention com \"Disco quase cheio\" em 90% da cota" do
      resumo =
        Saude.summary_line(%{
          storage: %{used_bytes: 90, quota_bytes: 100},
          backup: {:ok, %{at: DateTime.utc_now(), bytes: 100}}
        })

      # O disco fala antes do backup, mesmo com backup em dia.
      assert resumo == %{state: :attention, line: "Disco quase cheio"}
    end

    test "disco físico quase cheio fala antes do backup" do
      resumo =
        Saude.summary_line(%{
          storage: %{
            used_bytes: 0,
            quota_bytes: nil,
            disk_total_bytes: 100,
            disk_free_bytes: 10
          },
          backup: {:error, :unreadable}
        })

      assert resumo == %{state: :attention, line: "Disco quase cheio"}
    end

    test ":problem com \"Último backup falhou\" em {:error, _}" do
      resumo =
        Saude.summary_line(%{
          storage: %{used_bytes: 10, quota_bytes: 100},
          backup: {:error, :unreadable}
        })

      assert resumo == %{state: :problem, line: "Último backup falhou"}
    end
  end

  describe "disk_attention?/1" do
    test "verdadeiro no limite de 90% e acima, falso abaixo" do
      assert Saude.disk_attention?(%{used_bytes: 90, quota_bytes: 100})
      assert Saude.disk_attention?(%{used_bytes: 99, quota_bytes: 100})
      refute Saude.disk_attention?(%{used_bytes: 89, quota_bytes: 100})
    end

    test "sem dados físicos, cota nil (disco inteiro) ou zerada não chama atenção" do
      refute Saude.disk_attention?(%{used_bytes: 900, quota_bytes: nil})
      refute Saude.disk_attention?(%{used_bytes: 900, quota_bytes: 0})
    end

    test "disco físico chama atenção com 10% ou menos livre, mesmo sem cota" do
      assert Saude.disk_attention?(%{
               used_bytes: 0,
               quota_bytes: nil,
               disk_total_bytes: 100,
               disk_free_bytes: 10
             })

      assert Saude.disk_attention?(%{
               used_bytes: 0,
               quota_bytes: 1_000,
               disk_total_bytes: 100,
               disk_free_bytes: 9
             })

      refute Saude.disk_attention?(%{
               used_bytes: 0,
               quota_bytes: nil,
               disk_total_bytes: 100,
               disk_free_bytes: 11
             })
    end

    test "dados físicos inválidos não chamam atenção por si só" do
      for stats <- [
            %{used_bytes: 0, quota_bytes: nil, disk_total_bytes: 0, disk_free_bytes: 0},
            %{used_bytes: 0, quota_bytes: nil, disk_total_bytes: 100, disk_free_bytes: -1},
            %{used_bytes: 0, quota_bytes: nil, disk_total_bytes: 100, disk_free_bytes: 10.0},
            %{used_bytes: 0, quota_bytes: nil, disk_total_bytes: 100.0, disk_free_bytes: 10}
          ] do
        refute Saude.disk_attention?(stats)
      end
    end
  end

  describe "backup_attention?/1" do
    test "{:error, _} chama atencao; :none e {:ok, _} nao" do
      assert Saude.backup_attention?({:error, :no_dir})
      assert Saude.backup_attention?({:error, :unreadable})
      refute Saude.backup_attention?(:none)
      refute Saude.backup_attention?({:ok, %{at: DateTime.utc_now(), bytes: 1}})
    end
  end
end
