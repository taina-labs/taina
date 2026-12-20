# Guias para cada momento

Encontre instruções para participar de uma comunidade, cuidar de uma caixa ou contribuir com o projeto. Documentos técnicos e históricos ficam na [Biblioteca](/biblioteca/).

## Já participo de uma comunidade

<div class="card-grid card-grid--2 portal-cards">
  <a class="feature-card portal-card" href="/guias/comecar/">
    <span class="feature-card__tag">Primeiros passos</span>
    <h3 class="feature-card__title">Começar a usar o Tainá</h3>
    <p class="feature-card__body">Aceite um convite, envie e baixe arquivos, publique na praça e peça acesso.</p>
  </a>
  <a class="feature-card portal-card" href="/demonstracao/">
    <span class="feature-card__tag">Visão geral</span>
    <h3 class="feature-card__title">Como funciona</h3>
    <p class="feature-card__body">Veja as três jornadas principais do Cofre web.</p>
  </a>
</div>

O acesso acontece no endereço da caixa da sua comunidade. Se o convite não funcionar ou você não conseguir entrar, fale com quem enviou o convite ou com a pessoa zeladora. Este site não tem acesso à sua conta.

Consulte o [glossário](/glossario/) para entender as palavras usadas na interface.

## Quero avaliar ou cuidar de uma caixa

O Tainá exige um computador para rodar continuamente, armazenamento, acesso à rede e alguém responsável por atualizações e cópias de segurança. Cada instalação atende uma comunidade.

**A instalação e a operação ainda precisam ser validadas por pessoas não técnicas.** Se você quer avaliar o projeto para uma comunidade, escreva para [zoey.spessanha@zeetech.io](mailto:zoey.spessanha@zeetech.io) e conte como vocês guardam arquivos hoje.

A [referência técnica atual de deploy](https://github.com/taina-labs/taina/blob/main/deploy/README.md) descreve o fluxo Compose no repositório do código. Ela é voltada a quem já tem experiência com Docker e administração de sistemas.

Não apague volumes, pastas ou dados para tentar reinstalar sem uma cópia verificada e ajuda experiente. Uma cópia no mesmo disco não protege contra a perda do aparelho.

### Documentos operacionais em revisão

Os textos abaixo continuam públicos para consulta e correção, mas contêm instruções antigas. **Não os use como receita de instalação ou recuperação até que os avisos sejam resolvidos.**

- [Instalação](/guias/instalacao/): precisa ser reconciliado com o deploy Compose atual.
- [Acesso remoto](/guias/acesso-remoto/): contém referências à CLI antiga e ao antigo PWA.
- [Hardware](/guias/compras-hardware/): preços, comandos e recomendações precisam ser revistos; não há medição no Raspberry Pi 5.
- [Backup e restauração](/guias/runbook-backup-restore/): contém comandos antigos; a restauração substitui os dados atuais.
- [Recuperação de senha](/guias/runbook-senha/): precisa ser conferido contra o adaptador de deploy atual.

O [ensaio do MVP em VM](/guias/ensaio-mvp-vm-macos/) registra evidências e pendências de validação. O [estado do projeto](/estado/) resume o que esses resultados significam.

## Quero contribuir

- [Código do Tainá no GitHub](https://github.com/taina-labs/taina): aplicação web, API, aplicativo e deploy.
- [Arquitetura atual](/biblioteca/arquitetura-atual/): decisões vigentes e fronteiras técnicas.
- [Roadmap](/estado/roadmap/): escopo atual, próximos marcos e ideias sem compromisso.
- [Guia de contribuição](/biblioteca/contribuir/) e [código de conduta](/biblioteca/codigo-de-conduta/).
- [Como contribuir pelo GitHub](/biblioteca/contribuir-no-github/), com uma animação dos passos.

Não é necessário programar nem ter conta no GitHub. Revisar um guia, apontar uma divergência ou participar de um teste também ajuda. Veja [quem mantém o projeto e outros canais](/transparencia/).
