# Estado e roadmap

O Tainá está na versão **0.16.0** e continua em **alfa**. O próximo marco é o 1.0.0, dedicado ao Cofre web. Não há uma data prometida.

<div class="hero__badges" aria-label="Situação resumida">
  <span class="badge badge--brand">Versão 0.16.0</span>
  <span class="badge">Cofre web em desenvolvimento</span>
  <span class="badge">Pilotos ainda não verificados</span>
</div>

## Como ler este estado

**Implementado** significa que o recurso existe no código. **Verificado** indica um ensaio com ambiente e resultado registrados. **Validado em uso** exige observação com pessoas ou comunidades. Uma etapa não substitui a seguinte.

## O que o Cofre web já implementa

- Contas, convites por link e QR, recuperação de acesso, dispositivos e papéis de morador e zelador.
- Arquivos e pastas na casa ou na praça, envio, download, prévias, cotas, lixeira e restauração.
- Galeria com miniaturas, linha do tempo, filtros de visibilidade e ações de publicação.
- Pedidos e concessões de acesso, Mural e Saúde da comunidade.
- Backups locais, agendamento e retenção configuráveis, além de restauração fria pelo fluxo de deploy.

O código também contém uma API e um aplicativo Flutter. Eles não fazem parte do produto web entregue pelo 1.0.0.

## O que foi verificado

As evidências abaixo vêm do ensaio público mais recente e não cobrem automaticamente todas as mudanças posteriores. Instalação e restauração em uma máquina virtual não comprovam uso comunitário, instalação por uma pessoa não técnica ou desempenho num Raspberry Pi 5.

| Prova | Situação registrada | O que ainda falta |
| --- | --- | --- |
| Instalação em VM | Passou com uma pessoa técnica em pouco menos de 20 minutos, sem TLS ou Tailscale. | Observar pessoas não técnicas seguindo somente o guia atualizado. |
| Recursos limitados | A VM restrita funcionou bem em avaliação qualitativa. Não é benchmark. | Manter resultados reproduzíveis e medir os cenários previstos. |
| Backup e restauração locais | Passaram em ensaio técnico. | Ensaio por pessoa não técnica, incluindo restauração fria. |
| Atualização e retorno à versão anterior | Não verificados. | Ensaiar atualização, integridade dos dados e retorno. |
| Miniaturas JPEG e HEIC | A comprovação no container publicado continua pendente. | Testar a geração real na versão empacotada. |
| Raspberry Pi 5 | Nenhum resultado medido; o equipamento ainda não foi comprado. | Executar os cenários quando o hardware estiver disponível. |
| Pilotos em comunidades | Não verificados. | Validar com duas ou três comunidades, uma usando semanalmente. |

O [ensaio em VM](/guias/ensaio-mvp-vm-macos/) registra os resultados disponíveis. O [roadmap canônico](/estado/roadmap/) contém o recorte completo e suas datas de revisão.

## Para fechar o 1.0.0

O trabalho principal é terminar a comprovação dos fluxos web e tornar instalação, recuperação e publicação compreensíveis para pessoas não técnicas. Melhorias recentes na galeria e nos uploads precisam ser consideradas numa nova rodada de verificação, não tratadas retroativamente como validação em campo.

## Direção para o 1.1.0

1. Aplicativo para iOS e Android, incluindo espelho unidirecional do rolo da câmera para a casa.
2. Backup cifrado fora da caixa, kits de recuperação e um fluxo guiado para restaurar uma instalação perdida.
3. Interface local para consultar métricas do sistema.

Essas frentes são planejamento, não disponibilidade atual nem compromisso de data.

## Fora do escopo atual

Criptografia de ponta a ponta, sincronização bidirecional, propagação de exclusões, chat e governança por assembleia não fazem parte do 1.0.0. Busca, compartilhamento por link, federação e outras ideias dependem de aprendizado com os pilotos e de capacidade de manutenção.

Acompanhe as [mudanças por versão](/evolucao/) e saiba [quem mantém e como participar](/transparencia/).
