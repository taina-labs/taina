# Privacidade e limites

O Tainá guarda os dados na caixa escolhida pela comunidade, sem depender de uma nuvem central do projeto para usá-los no dia a dia. Isso não elimina a confiança em quem hospeda, cuida ou conecta essa caixa.

## A casa protege por regra do programa

Arquivos locais não são cifrados. A casa limita o que cada pessoa consegue abrir pela interface do Tainá. Um zelador não recebe acesso automático à casa de outra pessoa. Porém, quem tem acesso root, isto é, controle total do sistema operacional da caixa, pode ler os arquivos no disco.

HTTPS protege a comunicação entre navegador e caixa contra leitura no caminho. HTTPS não cifra os arquivos no disco e não é criptografia de ponta a ponta.

## Dados que ficam na caixa e serviços externos

O Tainá não envia telemetria, métricas ou logs para um serviço central do projeto. Esses dados ficam na caixa. Este site é estático, não inclui ferramenta de análise de visitas e não usa cookies. O provedor que entrega o site ainda pode processar dados técnicos da conexão, conforme suas próprias regras.

As escolhas de hospedagem e conexão têm limites diferentes:

- **Servidor alugado:** o provedor controla o computador físico e pode ter acesso administrativo à máquina virtual. Consulte os termos do fornecedor escolhido.
- **Tailscale:** segundo o guia de acesso remoto, o serviço de coordenação vê metadados como nomes dos aparelhos e horários de conexão. O conteúdo dos arquivos não passa legível pelo plano de controle. A comunidade escolhe se aceita essa dependência.
- **Backup externo cifrado:** é uma direção para o 1.1.0 e ainda não está disponível. A intenção é cifrar a cópia antes do envio para protegê-la contra o provedor externo. Volume agregado e horários continuariam visíveis. Isso não protegeria os arquivos locais nem impediria root de ler a caixa.

Veja os detalhes no [guia de acesso remoto](/guias/acesso-remoto/) e no [roadmap](/estado/roadmap/).

## O que não faz parte do plano atual

Criptografia de ponta a ponta, ou E2E, não está no escopo atual. Não a tratamos como um recurso prometido para depois.

O Tainá não promete conformidade total com a LGPD. A comunidade que opera a caixa precisa entender suas responsabilidades e as regras do provedor escolhido. Ainda falta trabalho formal, como definir processos de atendimento a pedidos, resposta a incidentes e documentos de privacidade revisados.

Para conversar sobre privacidade ou apontar uma informação incorreta, escreva para [zoey.spessanha@zeetech.io](mailto:zoey.spessanha@zeetech.io).
