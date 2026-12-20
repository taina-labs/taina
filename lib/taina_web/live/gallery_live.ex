defmodule TainaWeb.GalleryLive do
  @moduledoc """
  Galeria (docs/web-revamp-spec.md 6.3; boards "Servico / Jaci" do Penpot:
  Grade padrão cc1037dc-e8ab-80cc-8008-d5e30853df7a, Grade vazio
  cc1037dc-e8ab-80cc-8008-d5e30c38d7b4, Grade carregando
  cc1037dc-e8ab-80cc-8008-d5e30ea0ed1f, Linha padrão
  cc1037dc-e8ab-80cc-8008-d5e3116dc761, Visualizador padrão
  cc1037dc-e8ab-80cc-8008-d5e315453160 e Visualizador erro
  cc1037dc-e8ab-80cc-8008-d5e315f7b931).

  As abas Grade e Linha do tempo são ROTAS (`/galeria` e
  `/galeria/linha-do-tempo`): a barra de abas vem da casca `service` (fixa no
  pé do celular, fileira sob o cabeçalho no desktop) e não há segmented. A
  zona casa/praca (RFC_003) segue viva na URL (`?zona=casa` / `?zona=praca`;
  sem parâmetro, o conjunto legível da comunidade), e os boards desenham uma
  barra calma de filtro por origem ("Todas", "Na casa", "Na praça") acima da
  grade e da linha do tempo. No conjunto inteiro, as fotos publicadas ganham
  um selo discreto "Praça" no canto do tile; os filtros casa/praça estreitam a
  leitura sem selo.

  A grade rola em página infinita (`phx-viewport-bottom` + cursor keyset do
  Jaci) com esqueleto `photo_grid` no lugar de spinner, e a linha do tempo
  agrupa por dia com o dia escrito ("4 de outubro", board). O FAB "Enviar"
  leva a `/documentos/enviar`: toda foto nasce na casa; no desktop o mesmo
  "Enviar" mora no cabeçalho (a troca é do CSS, os dois ficam no DOM).

  O visualizador é fullscreen (casco `viewer`) com navegação por teclado e
  swipe (hook `ViewerNav`) e troca do thumbnail `md` para o original em
  segundo plano (hook `FullSwap`). Quando a foto não abre, o casco vira o
  estado de erro do board "Visualizador / erro": cartão calmo com "Tentar de
  novo" e "Falar com quem cuida", e a frase honesta "Não conseguimos abrir
  esta foto".

  Thumbnails: `/files/:id/thumbnail/sm` (grade) e `md` (visualizador), o
  worker `Rendition` gera depois do upload; enquanto não há thumbnail, o
  controller responde 404 e o quadradinho fica com o fundo de superfície.
  Vídeo com quadro extraído usa a thumbnail e mostra a duração; sem quadro,
  o tile mantém o marcador de play.
  """

  use TainaWeb, :live_view

  alias Taina.Jaci
  alias Taina.Ybira
  alias TainaWeb.InternalPath
  alias TainaWeb.Layouts

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:counts, nil)
     |> assign(:current, nil)
     |> assign(:grid_error, false)
     |> assign(:grid_stale, true)
     |> assign(:grid_zona, nil)
     |> assign(:last_group, nil)
     |> assign(:last_tab, :grid)
     |> assign(:loaded, false)
     |> assign(:next_cursor, nil)
     |> assign(:page_title, gettext("Galeria"))
     |> assign(:photo_ids, [])
     |> assign(:timeline_cursor, nil)
     |> assign(:timeline_empty, true)
     |> assign(:timeline_error, false)
     |> assign(:timeline_stale, true)
     |> assign(:timeline_zona, nil)
     |> assign(:video_meta, %{})
     |> assign(:viewer_confirm, nil)
     |> assign(:viewer_dir, nil)
     |> assign(:viewer_error, false)
     |> assign(:viewer_info_open, false)
     |> assign(:viewer_meta, %{})
     |> assign(:viewer_rkey, nil)
     |> assign(:zona, :tudo)
     |> stream(:photos, [])
     |> stream_configure(:timeline_groups, dom_id: &timeline_dom_id/1)
     |> stream(:timeline_groups, [])}
  end

  @impl true
  def handle_params(params, uri, socket) do
    zona = parse_zona(params["zona"])
    return_to = InternalPath.from_uri(uri)

    case socket.assigns.live_action do
      :grid ->
        {:noreply,
         socket |> assign(:last_tab, :grid) |> assign(:return_to, return_to) |> assign(:zona, zona) |> ensure_grid()}

      :timeline ->
        {:noreply,
         socket
         |> assign(:last_tab, :timeline)
         |> assign(:return_to, return_to)
         |> assign(:zona, zona)
         |> ensure_timeline()}

      :viewer ->
        {:noreply, socket |> assign(:return_to, return_to) |> open_viewer(params["id"])}
    end
  end

  # Cada aba mantém seu cache de stream. No visualizador, só a aba de origem
  # fica montada, para preservar o scroll sem duplicar os dois fluxos no DOM.
  # Trocar de zona invalida o cache da aba e exige uma nova leitura.
  defp ensure_grid(%{assigns: %{grid_stale: false, grid_zona: zona, zona: zona}} = socket) do
    socket
    |> assign(:current, nil)
    |> assign(:timeline_stale, true)
    |> assign(:viewer_confirm, nil)
    |> assign(:viewer_dir, nil)
    |> assign(:viewer_info_open, false)
    |> assign(:viewer_meta, %{})
    |> assign(:viewer_rkey, nil)
  end

  defp ensure_grid(socket) do
    socket =
      socket
      |> assign(:timeline_stale, true)
      |> assign(:viewer_confirm, nil)
      |> assign(:viewer_dir, nil)
      |> assign(:viewer_info_open, false)
      |> assign(:viewer_meta, %{})
      |> assign(:viewer_rkey, nil)

    case Jaci.list_photos(socket.assigns.current_scope, zona: zona_filter(socket.assigns.zona)) do
      {:ok, %{items: photos, next_cursor: cursor}} ->
        video_meta = load_video_meta(socket.assigns.current_scope, photos)

        socket
        |> assign(:counts, media_count(socket))
        |> assign(:current, nil)
        |> assign(:grid_error, false)
        |> assign(:grid_stale, false)
        |> assign(:grid_zona, socket.assigns.zona)
        |> assign(:loaded, true)
        |> assign(:next_cursor, cursor)
        |> assign(:photo_ids, Enum.map(photos, & &1.rkey))
        |> assign(:video_meta, video_meta)
        |> stream(:photos, photos, reset: true)

      {:error, _reason} ->
        socket
        |> assign(:loaded, true)
        |> assign(:grid_error, true)
        |> Phoenix.LiveView.put_flash(:error, gettext("Não foi possível carregar as fotos agora."))
    end
  end

  defp ensure_timeline(%{assigns: %{timeline_stale: false, timeline_zona: zona, zona: zona}} = socket) do
    socket
    |> assign(:current, nil)
    |> assign(:grid_stale, true)
    |> assign(:viewer_confirm, nil)
    |> assign(:viewer_dir, nil)
    |> assign(:viewer_info_open, false)
    |> assign(:viewer_meta, %{})
    |> assign(:viewer_rkey, nil)
  end

  defp ensure_timeline(socket) do
    socket =
      socket
      |> assign(:grid_stale, true)
      |> assign(:viewer_confirm, nil)
      |> assign(:viewer_dir, nil)
      |> assign(:viewer_info_open, false)
      |> assign(:viewer_meta, %{})
      |> assign(:viewer_rkey, nil)

    case Jaci.timeline(socket.assigns.current_scope, zona: zona_filter(socket.assigns.zona)) do
      {:ok, %{groups: groups, next_cursor: cursor}} ->
        video_meta = load_video_meta(socket.assigns.current_scope, Enum.flat_map(groups, & &1.photos))

        socket
        |> assign(:counts, media_count(socket))
        |> assign(:current, nil)
        |> assign(:last_group, List.last(groups))
        |> assign(:photo_ids, timeline_photo_ids(groups))
        |> assign(:timeline_cursor, cursor)
        |> assign(:timeline_empty, groups == [])
        |> assign(:timeline_error, false)
        |> assign(:timeline_stale, false)
        |> assign(:timeline_zona, socket.assigns.zona)
        |> assign(:video_meta, video_meta)
        |> stream(:timeline_groups, groups, reset: true, dom_id: &timeline_dom_id/1)

      {:error, _reason} ->
        socket
        |> assign(:timeline_error, true)
        |> Phoenix.LiveView.put_flash(:error, gettext("Não foi possível carregar as fotos agora."))
    end
  end

  # Link direto para /galeria/:id (sem grade carregada): navega só esta foto.
  # Paginação pode partir um dia entre páginas; funde grupos adjacentes de
  # mesma data (ver `Taina.Jaci.Timeline.group_by_date/1`). Devolve o último
  # grupo do acumulado (tudo o que a fusão precisa guardar fora do stream) e
  # a página pronta para o stream: quando o dia se repete, o grupo fundido
  # entra com o mesmo id e atualiza o item no lugar, sem repetir o dia.
  # Página vazia (o filtro casa/praca pode esvaziar uma página inteira)
  # devolve a âncora intacta: o dia pode continuar na próxima página.
  defp extend_timeline(last_group, []), do: {last_group, []}

  defp extend_timeline(nil, new_groups), do: {List.last(new_groups), new_groups}

  defp extend_timeline(%{date: date} = last_group, [%{date: date} = first | rest]) do
    merged = %{first | photos: last_group.photos ++ first.photos}
    {List.last([merged | rest]), [merged | rest]}
  end

  defp extend_timeline(_last_group, new_groups), do: {List.last(new_groups), new_groups}

  defp gallery_path(:grid, :tudo), do: ~p"/galeria"
  defp gallery_path(:grid, :praca), do: ~p"/galeria?#{[zona: "praca"]}"
  defp gallery_path(:grid, :casa), do: ~p"/galeria?#{[zona: "casa"]}"
  defp gallery_path(:timeline, :tudo), do: ~p"/galeria/linha-do-tempo"
  defp gallery_path(:timeline, :praca), do: ~p"/galeria/linha-do-tempo?#{[zona: "praca"]}"
  defp gallery_path(:timeline, :casa), do: ~p"/galeria/linha-do-tempo?#{[zona: "casa"]}"

  # "38 fotos, 4 vídeos" (board): o retrato do conjunto, vírgula como
  # separador (spec 1.6). O total vem do agregado (`Jaci.count_media/2`),
  # então a linha não depende de a grade ter carregado todas as páginas.
  defp grade_count(%{counts: %{fotos: fotos, videos: videos}}) when fotos + videos > 0 do
    # Parte zerada da linha do total não existe ("2 fotos" sem "0 vídeos").
    foto_part = if fotos == 0, do: nil, else: ngettext("1 foto", "%{count} fotos", fotos)
    video_part = if videos == 0, do: nil, else: ngettext("1 vídeo", "%{count} vídeos", videos)

    [foto_part, video_part]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(", ")
  end

  defp grade_count(_pagina_incompleta_ou_vazia), do: nil

  # "4 de outubro" (board): o dia escrito por extenso. O strftime não sabe
  # pt-BR sem locale, então o mês vem do mapa nosso.
  defp group_title(date) do
    gettext("%{day} de %{month}", day: date.day, month: month_name(date.month))
  end

  defp maybe_assign_new_ids(%{assigns: %{photo_ids: []}} = socket, rkey) do
    assign(socket, :photo_ids, [rkey])
  end

  defp maybe_assign_new_ids(socket, _rkey), do: socket

  # O total do conjunto para a linha do board: agregado no banco, com o
  # mesmo filtro de zona da grade. Falha de agregado não derruba a tela: a
  # linha cala em vez de mentir.
  defp media_count(socket) do
    case Jaci.count_media(socket.assigns.current_scope, zona: zona_filter(socket.assigns.zona)) do
      {:ok, counts} -> counts
      {:error, _reason} -> nil
    end
  end

  defp month_name(1), do: gettext("janeiro")
  defp month_name(2), do: gettext("fevereiro")
  defp month_name(3), do: gettext("março")
  defp month_name(4), do: gettext("abril")
  defp month_name(5), do: gettext("maio")
  defp month_name(6), do: gettext("junho")
  defp month_name(7), do: gettext("julho")
  defp month_name(8), do: gettext("agosto")
  defp month_name(9), do: gettext("setembro")
  defp month_name(10), do: gettext("outubro")
  defp month_name(11), do: gettext("novembro")
  defp month_name(12), do: gettext("dezembro")

  defp viewer_direction(_photo_ids, nil, _next_rkey), do: nil
  defp viewer_direction(_photo_ids, same, same), do: nil

  defp viewer_direction(photo_ids, prev_rkey, next_rkey) do
    with prev_index when is_integer(prev_index) <- Enum.find_index(photo_ids, &(&1 == prev_rkey)),
         next_index when is_integer(next_index) <- Enum.find_index(photo_ids, &(&1 == next_rkey)) do
      cond do
        next_index > prev_index -> "next"
        next_index < prev_index -> "prev"
        true -> nil
      end
    else
      _not_found -> nil
    end
  end

  defp open_viewer(socket, rkey) do
    prev_rkey = if socket.assigns.current, do: socket.assigns.current.rkey
    dir = viewer_direction(socket.assigns.photo_ids, prev_rkey, rkey)

    socket =
      socket
      |> assign(:viewer_confirm, nil)
      |> assign(:viewer_rkey, rkey)

    case Ybira.get_file(socket.assigns.current_scope, rkey) do
      {:ok, file} ->
        metadata = load_viewer_meta(socket.assigns.current_scope, file)

        socket
        |> assign(:current, file)
        |> assign(:viewer_dir, dir)
        |> assign(:viewer_error, false)
        |> assign(:viewer_meta, metadata)
        |> maybe_assign_new_ids(rkey)

      # Casa de outra pessoa: a tela de preview é quem explica o "Pedir
      # acesso"; aqui só levamos a pessoa até lá.
      {:error, :forbidden} ->
        Phoenix.LiveView.push_navigate(socket, to: ~p"/documentos/#{rkey}")

      # O board "Visualizador / erro": o casco do visualizador fica de pé com
      # o cartão calmo. O flash + volta automática antigos escondiam o erro.
      {:error, _reason} ->
        socket
        |> assign(:current, nil)
        |> assign(:viewer_dir, nil)
        |> assign(:viewer_error, true)
        |> assign(:viewer_info_open, false)
        |> assign(:viewer_meta, %{})
    end
  end

  defp load_viewer_meta(scope, file) do
    case Ybira.photo_metadata(scope, file) do
      {:ok, %{} = metadata} -> metadata
      _error -> %{}
    end
  end

  # O dono do arquivo e quem pode publicar, voltar para a casa ou remover.
  # Compara o dono do registro com a Ava do scope, sem atalho de zelador.
  defp viewer_owner?(scope, file) do
    file != nil and scope != nil and scope.ava != nil and file.dono_id == scope.ava.id
  end

  # Tira a foto atual da trilha e escolhe a proxima na mesma sequencia: o
  # item que ocupou o mesmo indice, ou o ultimo quando a trilha encurtou.
  defp remove_and_next_rkey(photo_ids, rkey) do
    index = Enum.find_index(photo_ids, &(&1 == rkey))
    remaining = Enum.reject(photo_ids, &(&1 == rkey))

    if remaining == [] do
      {[], nil}
    else
      next_rkey = Enum.at(remaining, min(index || 0, length(remaining) - 1))
      {remaining, next_rkey}
    end
  end

  # Publicar/remover muda a trilha: segue para a proxima foto ou fecha para
  # a aba de origem. A grade e a linha do tempo ficam velhas de proposito e
  # recarregam quando a pessoa volta para elas.
  defp advance_or_close_viewer(socket, rkey) do
    {remaining, next_rkey} = remove_and_next_rkey(socket.assigns.photo_ids, rkey)

    socket =
      socket
      |> assign(:grid_stale, true)
      |> assign(:photo_ids, remaining)
      |> assign(:timeline_stale, true)
      |> assign(:viewer_confirm, nil)

    if is_binary(next_rkey) do
      Phoenix.LiveView.push_patch(socket, to: ~p"/galeria/#{next_rkey}")
    else
      Phoenix.LiveView.push_patch(socket, to: gallery_path(socket.assigns.last_tab, socket.assigns.zona))
    end
  end

  # Zona na URL, como em Arquivos; a diferenca e o default: Fotos e a galeria
  # da comunidade (o conjunto legivel inteiro), entao sem parametro a aba e
  # Tudo. ?zona=casa e ?zona=praca estreitam a leitura; a abertura do upload
  # nunca "some", porque Tudo inclui a casa.
  defp parse_zona("praca"), do: :praca
  defp parse_zona("casa"), do: :casa
  defp parse_zona(_tudo_default), do: :tudo

  # O estado vazio diz a verdade sobre o que está sendo lido: o board desenha
  # o conjunto inteiro; ?zona= segue filtrando na URL, então as palavras da
  # casa e da praça continuam para quem chega por elas.
  defp photo_empty_copy(:tudo),
    do:
      {gettext("Ainda não há fotos"), gettext("Quando alguém enviar uma foto, ela aparece aqui para toda a comunidade.")}

  defp photo_empty_copy(:casa),
    do:
      {gettext("Nenhuma foto sua ainda"),
       gettext("As fotos que você enviar ficam aqui, na sua casa. Publique na praça para todos verem.")}

  defp photo_empty_copy(:praca),
    do: {gettext("A praça está vazia"), gettext("As fotos publicadas para a comunidade aparecem aqui.")}

  # Grade/timeline e visualizador usam cascas diferentes (spec 6): a casca
  # `service` só fora do `:viewer` (título e abas na casca, sem `<h1>` na tela;
  # spec 1.5) e a `viewer` fullscreen no `:viewer`. Toda a tela é uma função
  # componente pura, os mesmos assigns que o socket fornece (spec 1.3).
  defp service_tab(:grid), do: "grid"
  defp service_tab(:timeline), do: "timeline"

  defp step(socket, delta) do
    ids = socket.assigns.photo_ids
    current_id = socket.assigns.current && socket.assigns.current.rkey

    with index when is_integer(index) <- current_id && Enum.find_index(ids, &(&1 == current_id)),
         next_index = index + delta,
         true <- next_index >= 0 and next_index < length(ids) do
      Phoenix.LiveView.push_patch(socket, to: ~p"/galeria/#{Enum.at(ids, next_index)}")
    else
      _out_of_range -> socket
    end
  end

  # Um id por dia: o stream atualiza o grupo fundido no lugar em vez de
  # empilhar uma seção nova com o mesmo dia.
  defp timeline_dom_id(group), do: "timeline-group-#{group.date}"

  defp timeline_photo_ids(groups) do
    for group <- groups, photo <- group.photos, do: photo.rkey
  end

  @impl true
  def handle_event("load_more", _params, socket) do
    zona = zona_filter(socket.assigns.zona)

    case {socket.assigns.live_action, socket.assigns.next_cursor, socket.assigns.timeline_cursor} do
      {:grid, cursor, _t} when is_binary(cursor) ->
        case Jaci.list_photos(socket.assigns.current_scope, after_cursor: cursor, zona: zona) do
          {:ok, %{items: photos, next_cursor: next_cursor}} ->
            video_meta = merge_video_meta(socket.assigns.video_meta, socket.assigns.current_scope, photos)

            {:noreply,
             socket
             |> assign(:next_cursor, next_cursor)
             |> assign(:photo_ids, socket.assigns.photo_ids ++ Enum.map(photos, & &1.rkey))
             |> assign(:video_meta, video_meta)
             |> stream(:photos, photos)}

          {:error, _reason} ->
            {:noreply, Phoenix.LiveView.put_flash(socket, :error, gettext("Não foi possível carregar mais fotos agora."))}
        end

      {:timeline, _g, cursor} when is_binary(cursor) ->
        case Jaci.timeline(socket.assigns.current_scope, after_cursor: cursor, zona: zona) do
          {:ok, %{groups: groups, next_cursor: next_cursor}} ->
            {last_group, stream_page} = extend_timeline(socket.assigns.last_group, groups)

            video_meta =
              merge_video_meta(
                socket.assigns.video_meta,
                socket.assigns.current_scope,
                Enum.flat_map(groups, & &1.photos)
              )

            {:noreply,
             socket
             |> assign(:last_group, last_group)
             |> assign(:photo_ids, socket.assigns.photo_ids ++ timeline_photo_ids(groups))
             |> assign(:timeline_cursor, next_cursor)
             |> assign(:video_meta, video_meta)
             |> stream(:timeline_groups, stream_page, dom_id: &timeline_dom_id/1)}

          {:error, _reason} ->
            {:noreply, Phoenix.LiveView.put_flash(socket, :error, gettext("Não foi possível carregar mais fotos agora."))}
        end

      _other ->
        {:noreply, socket}
    end
  end

  # Setas e Escape do visualizador: o hook ignora as teclas com um dialogo
  # ou menu aberto, entao aqui a navegacao e direta.
  def handle_event("prev", _params, socket) do
    {:noreply, socket |> assign(:viewer_confirm, nil) |> step(-1)}
  end

  def handle_event("next", _params, socket) do
    {:noreply, socket |> assign(:viewer_confirm, nil) |> step(+1)}
  end

  def handle_event("close", _params, socket) do
    socket =
      socket
      |> assign(:viewer_confirm, nil)
      |> assign(:viewer_dir, nil)
      |> assign(:viewer_info_open, false)
      |> assign(:viewer_rkey, nil)

    {:noreply, Phoenix.LiveView.push_patch(socket, to: gallery_path(socket.assigns.last_tab, socket.assigns.zona))}
  end

  def handle_event("close_viewer_confirm", _params, socket) do
    {:noreply, assign(socket, :viewer_confirm, nil)}
  end

  def handle_event("toggle_viewer_info", _params, socket) do
    {:noreply,
     socket
     |> assign(:viewer_confirm, nil)
     |> assign(:viewer_info_open, not socket.assigns.viewer_info_open)}
  end

  def handle_event("close_viewer_info", _params, socket) do
    {:noreply, assign(socket, :viewer_info_open, false)}
  end

  def handle_event("ask_viewer_publish", _params, socket) do
    if viewer_owner?(socket.assigns.current_scope, socket.assigns.current) and
         socket.assigns.current.zona == :casa do
      {:noreply,
       socket
       |> assign(:viewer_confirm, :publish)
       |> assign(:viewer_info_open, false)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("ask_viewer_delete", _params, socket) do
    if viewer_owner?(socket.assigns.current_scope, socket.assigns.current) do
      {:noreply,
       socket
       |> assign(:viewer_confirm, :delete)
       |> assign(:viewer_info_open, false)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("confirm_viewer_publish", _params, %{assigns: %{current: %{rkey: rkey} = current}} = socket) do
    if viewer_owner?(socket.assigns.current_scope, current) do
      case Ybira.publicar_file(socket.assigns.current_scope, rkey) do
        {:ok, updated} ->
          socket =
            socket
            |> assign(:grid_stale, true)
            |> assign(:timeline_stale, true)
            |> assign(:viewer_confirm, nil)
            |> Phoenix.LiveView.put_flash(:info, gettext("Publicado na praça."))

          after_viewer_zone_change(socket, updated, rkey, :casa)

        {:error, _reason} ->
          {:noreply,
           socket
           |> assign(:viewer_confirm, nil)
           |> Phoenix.LiveView.put_flash(:error, gettext("Não foi possível publicar na praça."))}
      end
    else
      {:noreply, assign(socket, :viewer_confirm, nil)}
    end
  end

  def handle_event("confirm_viewer_publish", _params, socket) do
    {:noreply, assign(socket, :viewer_confirm, nil)}
  end

  def handle_event("viewer_unpublish", _params, %{assigns: %{current: %{rkey: rkey} = current}} = socket) do
    if viewer_owner?(socket.assigns.current_scope, current) do
      case Ybira.tirar_file_da_praca(socket.assigns.current_scope, rkey) do
        {:ok, updated} ->
          socket =
            socket
            |> assign(:grid_stale, true)
            |> assign(:timeline_stale, true)
            |> assign(:viewer_confirm, nil)
            |> Phoenix.LiveView.put_flash(:info, gettext("Tirado da praça."))

          after_viewer_zone_change(socket, updated, rkey, :praca)

        {:error, _reason} ->
          {:noreply,
           socket
           |> assign(:viewer_confirm, nil)
           |> Phoenix.LiveView.put_flash(:error, gettext("Não foi possível tirar da praça."))}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("viewer_unpublish", _params, socket), do: {:noreply, socket}

  def handle_event("confirm_viewer_delete", _params, %{assigns: %{current: %{rkey: rkey} = current}} = socket) do
    if viewer_owner?(socket.assigns.current_scope, current) do
      case Ybira.delete_file(socket.assigns.current_scope, rkey) do
        {:ok, _file} ->
          socket = Phoenix.LiveView.put_flash(socket, :info, gettext("Arquivo movido para a lixeira."))
          {:noreply, advance_or_close_viewer(socket, rkey)}

        {:error, _reason} ->
          {:noreply,
           socket
           |> assign(:viewer_confirm, nil)
           |> Phoenix.LiveView.put_flash(:error, gettext("Não foi possível remover o arquivo."))}
      end
    else
      {:noreply, assign(socket, :viewer_confirm, nil)}
    end
  end

  def handle_event("confirm_viewer_delete", _params, socket) do
    {:noreply, assign(socket, :viewer_confirm, nil)}
  end

  def handle_event("retry", _params, socket) do
    case socket.assigns.live_action do
      :grid -> {:noreply, ensure_grid(socket)}
      :timeline -> {:noreply, ensure_timeline(socket)}
      # No estado de erro do visualizador, "Tentar de novo" é reabrir a foto.
      :viewer -> {:noreply, open_viewer(socket, socket.assigns.viewer_rkey)}
    end
  end

  # "Falar com quem cuida" (segunda saída do cartão de erro): a Saúde é a tela
  # que diz quem cuida da máquina. Web não abre conversa com ninguém.
  def handle_event("contact", _params, socket) do
    {:noreply, Phoenix.LiveView.push_navigate(socket, to: ~p"/saude")}
  end

  defp after_viewer_zone_change(%{assigns: %{zona: removed_zona}} = socket, _updated, rkey, removed_zona) do
    {:noreply, advance_or_close_viewer(socket, rkey)}
  end

  defp after_viewer_zone_change(socket, updated, _rkey, _removed_zona) do
    {:noreply, assign(socket, :current, updated)}
  end

  # --- zonas casa/praca (RFC_003 D1/D2) ---

  defp upload_path(return_to), do: ~p"/documentos/enviar?#{[return_to: return_to]}"

  defp video?(%{mime: mime}), do: String.starts_with?(mime, "video/")

  defp load_video_meta(scope, photos) do
    video_ids =
      for photo <- photos, video?(photo), do: photo.id

    video_ids = Enum.uniq(video_ids)

    load_video_meta_for_ids(scope, video_ids)
  end

  defp load_video_meta_for_ids(_scope, []), do: %{}

  defp load_video_meta_for_ids(scope, video_ids) do
    case Ybira.photos_metadata(scope, video_ids) do
      {:ok, metadata} ->
        Map.new(metadata, fn {file_id, meta} ->
          {file_id, %{thumb?: has_thumbnail?(meta), duration: format_duration(meta["duration_seconds"])}}
        end)

      {:error, _reason} ->
        %{}
    end
  end

  defp merge_video_meta(existing, scope, photos) do
    Map.merge(existing, load_video_meta(scope, photos))
  end

  defp has_thumbnail?(meta) do
    case get_in(meta, ["thumbnails", "sm"]) do
      path when is_binary(path) -> path != "" and File.exists?(path)
      _other -> false
    end
  end

  defp format_duration(seconds) when is_number(seconds) and seconds >= 0 do
    total = trunc(Float.round(seconds / 1))
    hours = div(total, 3600)
    minutes = div(rem(total, 3600), 60)
    secs = rem(total, 60)

    if hours > 0 do
      "#{hours}:#{pad_duration_part(minutes)}:#{pad_duration_part(secs)}"
    else
      "#{minutes}:#{pad_duration_part(secs)}"
    end
  end

  defp format_duration(_seconds), do: nil

  defp pad_duration_part(value), do: String.pad_leading(Integer.to_string(value), 2, "0")

  defp video_thumb?(video_meta, photo) do
    case Map.get(video_meta, photo.id) do
      %{thumb?: true} -> true
      _other -> false
    end
  end

  defp video_duration(video_meta, photo) do
    case Map.get(video_meta, photo.id) do
      %{duration: duration} -> duration
      _other -> nil
    end
  end

  attr :photo, :map, required: true
  attr :video_meta, :map, required: true

  defp media_tile_content(assigns) do
    assigns =
      assigns
      |> assign(:duration, video_duration(assigns.video_meta, assigns.photo))
      |> assign(:video, video?(assigns.photo))
      |> assign(:video_thumb, video_thumb?(assigns.video_meta, assigns.photo))

    ~H"""
    <img
      :if={@video_thumb}
      src={~p"/files/#{@photo.rkey}/thumbnail/sm"}
      alt={@photo.nome}
      loading="lazy"
    />
    <span :if={@video_thumb} class="photo-grid__video-badge" aria-hidden="true">
      <.icon name="play" size={12} />
      <span :if={@duration}>{@duration}</span>
    </span>
    <div :if={@video && !@video_thumb} class="photo-grid__video">
      <.icon name="play" size={28} />
      <span :if={@duration} class="photo-grid__video-badge" aria-hidden="true">{@duration}</span>
    </div>
    <img
      :if={!@video}
      src={~p"/files/#{@photo.rkey}/thumbnail/sm"}
      alt={@photo.nome}
      loading="lazy"
    />
    """
  end

  # "3 de 24" (board): a posição na trilha que a tela já carrega. Sem trilha
  # (link direto que falhou), a linha cala em vez de inventar "1 de 1".
  defp viewer_counter(ids, id) do
    case Enum.find_index(ids, &(&1 == id)) do
      nil -> nil
      index -> gettext("%{index} de %{total}", index: index + 1, total: length(ids))
    end
  end

  # A zona na consulta (Jaci filtra no SQL): o cursor caminha no conjunto
  # filtrado, e a aba de zona recebe paginas completas.
  defp zona_filter(:tudo), do: nil
  defp zona_filter(zona), do: zona

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :gallery, assigns)

    ~H"""
    <Layouts.service
      :if={@live_action != :viewer}
      flash={@flash}
      service="jaci"
      current={service_tab(@live_action)}
      title={@page_title}
      back={~p"/"}
    >
      <:actions>
        <.button kind="primary" size="md" class="hide-mobile" navigate={upload_path(@return_to)}>
          {gettext("Enviar")}
        </.button>
      </:actions>
      <:fab>
        <.fab label={gettext("Enviar")} navigate={upload_path(@return_to)} />
      </:fab>

      <.gallery_content g={@gallery} />
    </Layouts.service>

    <Layouts.viewer :if={@live_action == :viewer} flash={@flash}>
      <.gallery_content g={@gallery} />
    </Layouts.viewer>
    """
  end

  @doc """
  Corpo da Galeria: componente puro, recebe os assigns da tela e devolve HEEx.
  É aqui que cada estado dos boards escolhe a sua branch: grade, linha do
  tempo, visualizador e o visualizador de erro (spec 1.3).
  """
  attr :g, :map,
    required: true,
    doc: "assigns da tela"

  def gallery_content(assigns) do
    g =
      assigns.g
      |> Map.put_new(:return_to, ~p"/galeria")
      |> Map.put_new(:last_tab, :grid)
      |> Map.put_new(:video_meta, %{})
      |> Map.put_new(:viewer_confirm, nil)
      |> Map.put_new(:viewer_info_open, false)
      |> Map.put_new(:viewer_meta, %{})

    assigns =
      assigns
      |> assign(:g, g)
      |> assign(:grade_count, grade_count(g))
      |> assign(:viewer_counter, viewer_counter(g.photo_ids, g.viewer_rkey))

    ~H"""
    <div :if={@g.live_action == :grid or (@g.live_action == :viewer and @g.last_tab == :grid)} class="mt-4">
      <.gallery_zone_filter tab={:grid} zona={@g.zona} />

      <.skeleton :if={not @g.loaded} kind="photo_grid" count={12} />

      <p :if={@grade_count} class="type-caption text-muted mb-2">{@grade_count}</p>

      <div :if={@g.loaded} id="photo-grid" class="photo-grid" phx-update="stream">
        <.link
          :for={{dom_id, photo} <- @g.streams.photos}
          id={dom_id}
          patch={~p"/galeria/#{photo.rkey}"}
          class="photo-grid__item"
          aria-label={photo.nome}
        >
          <span
            :if={show_praca_badge?(@g.zona, photo)}
            class="photo-grid__zone-badge"
          >
            {gettext("Praça")}
          </span>
          <.media_tile_content photo={photo} video_meta={@g.video_meta} />
        </.link>
      </div>

      <div :if={@g.loaded && @g.next_cursor} id="grid-load-more" phx-viewport-bottom="load_more" class="mt-4">
        <.skeleton kind="photo_grid" count={6} />
      </div>

      <% {empty_title, empty_hint} = photo_empty_copy(@g.zona) %>

      <.empty_state
        :if={@g.loaded && @g.photo_ids == [] and not @g.grid_error}
        icon="image"
        title={empty_title}
        body={empty_hint}
      >
        <:action>
          <.button kind="primary" size="md" navigate={upload_path(@g.return_to)}>
            {gettext("Enviar uma foto")}
          </.button>
        </:action>
      </.empty_state>

      <.empty_state
        :if={@g.grid_error}
        icon="alert"
        title={gettext("Não foi possível carregar")}
        body={gettext("As fotos não responderam agora.")}
      >
        <:action>
          <.button kind="secondary" phx-click="retry">{gettext("Tentar de novo")}</.button>
        </:action>
      </.empty_state>
    </div>

    <div :if={@g.live_action == :timeline or (@g.live_action == :viewer and @g.last_tab == :timeline)} class="mt-4 col gap-5">
      <.gallery_zone_filter tab={:timeline} zona={@g.zona} />

      <div id="timeline-groups" phx-update="stream" class="col gap-5">
        <section :for={{dom_id, group} <- @g.streams.timeline_groups} id={dom_id}>
          <h2 class="type-h3 mb-2">
            {group_title(group.date)}
          </h2>
          <div class="photo-grid photo-grid--timeline">
            <.link
              :for={photo <- group.photos}
              patch={~p"/galeria/#{photo.rkey}"}
              class="photo-grid__item"
              aria-label={photo.nome}
            >
              <span
                :if={show_praca_badge?(@g.zona, photo)}
                class="photo-grid__zone-badge"
              >
                {gettext("Praça")}
              </span>
              <.media_tile_content photo={photo} video_meta={@g.video_meta} />
            </.link>
          </div>
        </section>
      </div>

      <div :if={@g.timeline_cursor} id="timeline-load-more" phx-viewport-bottom="load_more">
        <.skeleton kind="photo_grid" count={6} />
      </div>

      <% {empty_title, empty_hint} = photo_empty_copy(@g.zona) %>

      <.empty_state
        :if={@g.live_action == :timeline and @g.timeline_empty and not @g.timeline_error}
        icon="image"
        title={empty_title}
        body={empty_hint}
      >
        <:action>
          <.button kind="primary" size="md" navigate={upload_path(@g.return_to)}>
            {gettext("Enviar uma foto")}
          </.button>
        </:action>
      </.empty_state>

      <.empty_state
        :if={@g.live_action == :timeline and @g.timeline_error}
        icon="alert"
        title={gettext("Não foi possível carregar")}
        body={gettext("As fotos não responderam agora.")}
      >
        <:action>
          <.button kind="secondary" phx-click="retry">{gettext("Tentar de novo")}</.button>
        </:action>
      </.empty_state>
    </div>

    <.viewer
      :if={@g.current}
      file={@g.current}
      photo_ids={@g.photo_ids}
      zona={@g.current.zona}
      direction={Map.get(@g, :viewer_dir)}
      link={url(~p"/files/#{@g.current.rkey}")}
      src={~p"/files/#{@g.current.rkey}"}
      src_md={~p"/files/#{@g.current.rkey}/thumbnail/md"}
      metadata={@g.viewer_meta}
      info_open={@g.viewer_info_open}
      details_href={~p"/documentos/#{@g.current.rkey}"}
    >
      <:actions>
        <a
          id="viewer-download"
          href={~p"/files/#{@g.current.rkey}"}
          download={@g.current.nome}
          class="viewer__action"
        >
          <.icon name="download" size={20} /><span>{gettext("Baixar")}</span>
        </a>
        <button
          :if={viewer_owner?(@g.current_scope, @g.current) and @g.current.zona == :casa}
          id="viewer-publish"
          type="button"
          class="viewer__action"
          phx-click="ask_viewer_publish"
          aria-label={gettext("Publicar na praça")}
        >
          <.icon name="praca" size={20} /><span>{gettext("Praça")}</span>
        </button>
        <button
          :if={viewer_owner?(@g.current_scope, @g.current) and @g.current.zona == :praca}
          id="viewer-unpublish"
          type="button"
          class="viewer__action"
          phx-click="viewer_unpublish"
          aria-label={gettext("Voltar para a casa")}
        >
          <.icon name="casa" size={20} /><span>{gettext("Casa")}</span>
        </button>
        <button
          id="viewer-info-toggle"
          type="button"
          class={["viewer__action", @g.viewer_info_open && "viewer__action--active"]}
          phx-click="toggle_viewer_info"
          aria-label={gettext("Detalhes do arquivo")}
          aria-expanded={to_string(@g.viewer_info_open)}
        >
          <.icon name="info" size={20} /><span>{gettext("Info")}</span>
        </button>
        <button
          :if={viewer_owner?(@g.current_scope, @g.current)}
          id="viewer-delete"
          type="button"
          class="viewer__action viewer__action--danger"
          phx-click="ask_viewer_delete"
          aria-label={gettext("Remover")}
        >
          <.icon name="trash" size={20} /><span>{gettext("Remover")}</span>
        </button>
      </:actions>
    </.viewer>

    <.dialog
      id="viewer-confirm-publish"
      show={@g.current != nil and @g.viewer_confirm == :publish}
      kind="confirm"
      title={gettext("Publicar na praça?")}
      body={gettext("Todos os moradores vão poder ver e baixar este arquivo. Você pode voltar para a casa depois.")}
      cancel_label={gettext("Deixar na casa")}
      confirm_label={gettext("Publicar")}
      on_confirm="confirm_viewer_publish"
      on_cancel={JS.push("close_viewer_confirm")}
    />

    <.dialog
      id="viewer-confirm-delete"
      show={@g.current != nil and @g.viewer_confirm == :delete}
      kind="destructive"
      title={@g.current && gettext("Remover %{name}?", name: @g.current.nome)}
      body={gettext("O arquivo vai para a lixeira e some de vez depois de 30 dias.")}
      on_confirm="confirm_viewer_delete"
      on_cancel={JS.push("close_viewer_confirm")}
    />

    <div
      :if={@g.viewer_error && @g.live_action == :viewer}
      id="viewer"
      class="viewer"
      role="dialog"
      aria-modal="true"
      aria-label={gettext("Visualizador de fotos")}
      phx-hook="ViewerNav"
    >
      <header class="viewer__header">
        <.icon_button
          name="chevron-left"
          label={gettext("Voltar")}
          id="viewer-close"
          phx-click="close"
        />
        <div class="viewer__meta">
          <span class="viewer__date truncate">{gettext("Não conseguimos abrir esta foto")}</span>
        </div>
        <span :if={@viewer_counter} class="viewer__counter">{@viewer_counter}</span>
      </header>

      <div class="viewer__stage">
        <.error_card
          title={gettext("Não conseguimos falar com a nuvem agora.")}
          retry_event="retry"
          contact_event="contact"
        />
      </div>

    </div>

    """
  end

  # Filtro de origem calmo: as três leituras continuam na URL, e cada patch
  # preserva a aba corrente (grade ou linha do tempo).
  attr :tab, :atom, required: true, values: [:grid, :timeline]
  attr :zona, :atom, required: true, values: [:tudo, :casa, :praca]

  def gallery_zone_filter(assigns) do
    ~H"""
    <nav class="gallery-zones mb-3" aria-label={gettext("Filtrar por origem")}>
      <.link
        :for={{key, label} <- zone_options()}
        patch={gallery_path(@tab, key)}
        class={["gallery-zones__pill", @zona == key && "gallery-zones__pill--active"]}
        aria-current={if @zona == key, do: "page"}
      >
        {label}
      </.link>
    </nav>
    """
  end

  defp zone_options do
    [
      {:tudo, gettext("Todas")},
      {:casa, gettext("Na casa")},
      {:praca, gettext("Na praça")}
    ]
  end

  # O selo só faz sentido no conjunto inteiro: ali a origem da foto não está
  # dita pelo filtro, e a praça é o que a pessoa precisa reconhecer.
  defp show_praca_badge?(:tudo, %{zona: :praca}), do: true
  defp show_praca_badge?(_zona, _photo), do: false
end
