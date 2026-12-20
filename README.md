# PIX Salesforce

Cobrança PIX no **Salesforce Sales Cloud**: Opportunity → gera PIX → cliente paga → CRM marca como pago e a Opportunity vira **Closed Won**.

[![CI](https://github.com/Kyson8/pix-salesforce/actions/workflows/ci.yml/badge.svg)](https://github.com/Kyson8/pix-salesforce/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

**Comece pelo Mock.** Ele funciona dentro da sua org, sem conta em banco, PSP ou API paga. O **Mercado Pago** é um provedor real via Orders API, configurado por você com as próprias credenciais.

![Demonstração real do componente com o provedor Mock: gerar PIX, simular pagamento e ver a cobrança paga](docs/demo-mock.gif)

> Projeto comunitário de referência. O núcleo é neutro de provedor (`IPixProvider`); hoje há duas implementações: **Mock** e **Mercado Pago**. Outros bancos/PSPs podem ser adicionados sem alterar o painel ou a conciliação.

## O que está incluído

- **Mock local** para demo, desenvolvimento e testes: gera um código PIX de teste, simula o pagamento e não sai da org.
- **Mercado Pago real** via [Orders API](https://www.mercadopago.com.br/developers/pt/docs/checkout-api-orders/overview): cria a order PIX em `/v1/orders`, consulta `/v1/orders/{id}` e usa o valor, vencimento, QR, _end-to-end id_ e status retornados pelo provedor.
- **Pagador real** vindo do Contato ligado à Opportunity: e-mail, nome e CPF/CNPJ opcional (11 ou 14 dígitos). Não usa o e-mail do usuário do Salesforce nem CPF fixo.
- **Webhook assinado** do Mercado Pago: valida `x-signature` com HMAC-SHA256, exige o segredo configurado e rejeita assinaturas ausentes, alteradas ou fora da janela de uma hora.
- **Conciliação idempotente**: a order é consultada de novo no provedor antes de qualquer mudança; pagamento duplicado não vira duas transações, e estorno/chargeback não reabrem a Opportunity.
- **Segurança por padrão**: objetos PIX são privados e só o Apex do pacote os acessa; o token fica numa Named Credential; erros não gravam o corpo bruto da resposta do provedor.
- **Painel Lightning** na Opportunity com QR, PIX copia e cola, gerar, sincronizar e simular (Mock).
- **Testes e documentação**: 45 testes Apex, 15 testes Jest do painel, ESLint, Prettier e CI no GitHub.

## Arquitetura

```mermaid
flowchart LR
    Opp[Opportunity + Contact] --> Panel[pixQrPanel · LWC]
    Panel --> Service[PixChargeService / PixReconcileService]
    Service --> Contract[IPixProvider]
    Contract --> Mock[Mock local]
    Contract --> MP[Mercado Pago · Orders API]
    MP -->|Webhook assinado| Hook[PixWebhookRest]
    Hook --> Queue[PixReconcileQueueable]
    Queue --> Service
```

`IPixProvider` tem três operações: criar cobrança, consultar status e informar o nome. O Mercado Pago fica isolado em `MercadoPagoPixProvider`; `PixProviderFactory` escolhe o provedor. Para adicionar outro banco/PSP, implemente o contrato e registre-o na factory — veja o [checklist em CONTRIBUTING.md](CONTRIBUTING.md).

## Pré-requisitos

- [Salesforce CLI](https://developer.salesforce.com/tools/salesforcecli) (`sf`)
- Uma org Developer Edition ou sandbox
- Para o painel e o lint: Node.js e npm (opcional se você só quer implantar o Apex)

## Quick start com Mock

```bash
git clone https://github.com/Kyson8/pix-salesforce.git
cd pix-salesforce
sf org login web --alias pix-de --set-default
sf project deploy start --source-dir force-app --target-org pix-de
sf org assign permset --name Pix_User --target-org pix-de
sf apex run --file scripts/apex/smoke_pix.apex --target-org pix-de
```

O smoke espera `Paid` na cobrança e `Closed Won` na Opportunity. Ele cria uma Opportunity `Smoke PIX Mock` já paga — não use esse registro para testar **Gerar PIX** na UI.

### Na UI

1. Em **Object Manager → Opportunity → Lightning Record Pages**, edite uma página existente ou crie uma nova e arraste o componente **PIX QR Panel** (`pixQrPanel`) para ela. O repositório não traz uma página pronta; o componente já está exposto para `Opportunity`.
2. Abra uma Opportunity **nova**, com **Amount > 0** e sem cobrança PIX ativa.
3. Clique em **Gerar PIX** → **Copiar código** → **Simular pagamento** (o botão só aparece para Mock).
4. A cobrança fica **Paga** e a Opportunity vai para **Closed Won**.

O Mock não consulta banco nenhum e não precisa de Contato. Ele existe para você entender e testar o fluxo inteiro antes de conectar um PSP real.

## Ativar o Mercado Pago

O repositório não inclui token, segredo nem credencial. Toda a configuração fica na sua org.

### 1. No painel do Mercado Pago

1. Crie uma aplicação em [Suas integrações](https://www.mercadopago.com.br/developers/panel/app) e registre uma chave Pix na conta.
2. Pegue o **Access Token** do ambiente escolhido (Teste ou Produção). Comece pelo ambiente de Teste e valide com uma conta de teste.
3. Em **Webhooks → Configurar notificações**, selecione o evento **Order (Mercado Pago)**, informe a URL HTTPS e copie a **assinatura secreta**. Ela é diferente do Access Token.

### 2. Na org: Named Credential

Crie uma Named Credential chamada exatamente **`MercadoPago`**:

- **URL:** `https://api.mercadopago.com`
- **Password:** o Access Token da aplicação
- **Allow Merge Fields in HTTP Header:** ligado
- **Generate Authorization Header:** desligado

O Apex envia `Authorization: Bearer {!$Credential.Password}`; se a credencial também gerar o cabeçalho, ele é duplicado. O token nunca vai para o Git, para a Custom Setting ou para este README.

### 3. Na org: PIX Settings

Em **Setup → Custom Settings → PIX Settings → Manage Records**, crie ou edite o registro da organização:

- **Provider:** `MercadoPago`
- **Webhook Secret:** a assinatura secreta copiada do painel do Mercado Pago

Sem provedor configurado, o sistema usa **Mock**. O campo **Webhook Secret** aceita apenas a assinatura do webhook; não coloque o Access Token nele. Ele fica só na org e não deve ser concedido a usuários comuns.

### 4. Pagador na Opportunity

A Opportunity precisa de um **Contato vinculado**, e esse Contato precisa de **e-mail**. O Salesforce já é o dono desse dado; o fluxo apenas lê o Contato no momento de gerar a cobrança.

- O campo de Contato **PIX Document** (`Pix_Document__c`) recebe CPF (11 dígitos) ou CNPJ (14 dígitos). Formatação como pontos, barra e hífen é ignorada. Se você informar um documento com outro tamanho, a cobrança é recusada antes de chamar o Mercado Pago.
- O documento é opcional porque a documentação do Mercado Pago exige apenas o e-mail do pagador. Preencha quando o seu fluxo pedir CPF/CNPJ.
- Adicione o campo **PIX Document** ao layout de Contato (ou preencha via API/Data Loader). O permission set **Pix_User** inclui acesso de leitura e edição ao campo; quem mantém os contatos precisa dessa permissão ou de uma equivalente no perfil.

O projeto valida os tamanhos do documento e o e-mail antes do callout. Ele **não** valida os dígitos verificadores de CPF/CNPJ; use um documento válido nos testes e em produção.

### 5. Gerar e sincronizar

Com o Provider `MercadoPago`, clique em **Gerar PIX** na Opportunity. O código QR e o copia e cola vêm do Mercado Pago. O botão **Sincronizar** consulta a order e atualiza o status local:

| Status da order no Mercado Pago               | Status da cobrança aqui |
| --------------------------------------------- | ----------------------- |
| `created`, `action_required`, `processing`    | Pendente                |
| `processed`                                   | Pago                    |
| `failed`                                      | Falhou                  |
| `refunded` (ou detalhe `refunded`)            | Estornado               |
| `partially_refunded` (detalhe)                | Estorno parcial         |
| `charged_back`                                | Chargeback              |
| `expired` no detalhe (`canceled` ou `failed`) | Expirado                |
| `canceled` sem ser expiração                  | Falhou                  |

A criação usa `POST /v1/orders` com `processing_mode: automatic`, valor total em string, `external_reference` estável por Opportunity/tentativa e `X-Idempotency-Key`. A consulta usa `GET /v1/orders/{id}`. O código do provedor fica em `MercadoPagoPixProvider`; o núcleo não conhece detalhes do Mercado Pago.

### Capturas do fluxo Mercado Pago

As imagens abaixo são ilustrativas. Na primeira, o nome da Opportunity foi omitido pelo recorte. Nas telas de cobrança, o identificador, a data/hora e o texto do copia e cola são fictícios, e o QR aponta para este repositório — não é um código PIX pagável.

**Antes de gerar — Provedor Mercado Pago ativo:**

![Painel PIX mostrando Provedor Mercado Pago antes de gerar uma cobrança](docs/screenshots/mercadopago-orders/00-antes-de-gerar.png)

**Cobrança criada — aguardando pagamento:**

![Painel PIX com cobrança Mercado Pago pendente e QR fictício](docs/screenshots/mercadopago-orders/01-pendente.png)

**Cobrança conciliada — Paga:**

![Painel PIX mostrando cobrança Mercado Pago paga](docs/screenshots/mercadopago-orders/02-pago.png)

Em 20/12/2026 o fluxo Orders API também foi exercitado manualmente contra o Mercado Pago: a cobrança foi criada, o status foi sincronizado como **Pago** e a Opportunity foi para **Closed Won**. Os testes automatizados do repositório continuam usando callouts simulados; essa validação manual não é executada pelo CI.

### Webhook (opcional, mas recomendado)

O endpoint Apex REST é:

```text
/services/apexrest/pix/webhook/mercadopago
```

Para recebê-lo pela internet, exponha esse caminho por um **Salesforce Site** ou Experience Cloud em HTTPS e permita a classe `PixWebhookRest` ao usuário convidado desse site. O repositório não cria o site nem altera sua exposição pública. Sem webhook, **Sincronizar** continua funcionando.

O que o handler faz:

1. Lê `data.id` da query string e os headers `x-signature` e `x-request-id`.
2. Monta a mensagem assinada como o Mercado Pago documenta: `id:<data.id>;request-id:<x-request-id>;ts:<ts>;`, com `data.id` em minúsculas e partes ausentes omitidas.
3. Valida o HMAC-SHA256 com **Webhook Secret** e aceita o timestamp dentro de **uma hora** para os dois lados.
4. Só então procura uma cobrança `MercadoPago` com aquele ID de order e enfileira a conciliação.
5. A rotina enfileirada consulta a order de verdade com o token da org. Um POST forjado não marca nada como pago; sem assinatura válida a resposta é **401**.

Respostas: `401` sem assinatura válida ou com o segredo ausente, `400` sem `data.id`, `202` para order desconhecida (assinatura válida), `200` para order conhecida enfileirada. O corpo do webhook não é usado como fonte de verdade.

## Atualizando da demonstração anterior

Se você já tinha implantado a versão anterior do adaptador Mercado Pago, ela usava a Payments API (`/v1/payments`, considerada legada pelo Mercado Pago) com IDs numéricos e pagador fictício. Esta versão usa a Orders API (`/v1/orders`, IDs `ORD...`) e o Contato real.

- Cobranças antigas de demonstração do Mercado Pago não são conciliadas pelo adaptador novo. Gere uma nova cobrança com um Contato vinculado e o Provider `MercadoPago`.
- No painel do Mercado Pago, troque o evento do webhook para **Order (Mercado Pago)** e configure a assinatura secreta em **PIX Settings → Webhook Secret**.
- O Access Token continua na mesma Named Credential. Se ele já foi exposto em algum lugar, revogue e gere outro.

A API de Pagamentos continua funcionando para quem já a usa, mas o Mercado Pago recomenda Orders API para novas integrações. Veja também o [guia oficial de migração](https://www.mercadopago.com.br/developers/pt/docs/checkout-api-orders/resources/migrate-payments-to-orders).

## Testes

```bash
# Apex: usa a org autenticada como pix-de
sf apex run test --tests PixChargeServiceTest --result-format human --wait 10 --target-org pix-de --code-coverage

# Painel Lightning, sem org
npm ci
npm test
npm run lint
npm run prettier:verify
```

Última execução local em 20/12/2026: **45 testes Apex passando, 88% de cobertura da org**, **15 testes Jest passando**, ESLint sem erros, Prettier verificado e `npm audit` sem vulnerabilidades. Os testes do Mercado Pago usam callout mockado e cobrem criação, pagador CPF/CNPJ, ausência de documento, erro sem vazamento de dados, status, estorno parcial, chargeback e assinatura do webhook. A validação ponta a ponta contra o sandbox do Mercado Pago depende das suas credenciais e não é executada pelo CI.

A CI tem dois jobs. **Testes do painel** roda Jest, ESLint e Prettier em pushes e pull requests, sem org ou segredo. **Testes Apex na org** autentica uma org de teste pelo secret `SFDX_AUTH_URL`, faz deploy do código e roda `PixChargeServiceTest` em pushes para `main`, execuções manuais (`workflow_dispatch`) e pull requests de branches do próprio repositório. PRs de forks não recebem secrets; nesses casos só o job do painel roda. O secret nunca é impresso nos logs e deve usar uma org de teste dedicada, nunca produção.

## Estrutura

| Peça                                       | Papel                                                            |
| ------------------------------------------ | ---------------------------------------------------------------- |
| `Pix_Charge__c` / `Pix_Transaction__c`     | Cobrança e liquidação idempotente                                |
| `Pix_Settings__c`                          | Provider ativo e Webhook Secret (configuração da org)            |
| `IPixProvider` / `PixPayer`                | Contrato de provedor e dados do pagador                          |
| `MockPixProvider`                          | Demo local, sem chamadas externas                                |
| `MercadoPagoPixProvider`                   | Orders API, status, QR e validação da assinatura do webhook      |
| `PixChargeService` / `PixReconcileService` | Regras de cobrança, pagamento, divergência, estorno e chargeback |
| `PixWebhookRest` / `PixReconcileQueueable` | Recepção assinada e sincronização assíncrona                     |
| `pixQrPanel`                               | Painel Lightning na Opportunity                                  |
| `Contact.Pix_Document__c`                  | CPF/CNPJ do pagador (opcional)                                   |
| `docs/demo-mock.gif`                       | Demonstração real do Mock gravada do componente                  |

## Fora do v1

- Iniciar estorno, cancelamento ou emissão de novos códigos por API externa; o projeto **detecta** estorno/chargeback ao sincronizar.
- Outros provedores além de Mock e Mercado Pago. O contrato está aberto, mas cada banco/PSP tem requisitos próprios de credenciais, assinatura de webhook e homologação.
- PIX Automático, pagamentos recorrentes, saque/payout, WhatsApp, boleto, AppExchange e empacotamento gerenciado.
- Validação de dígitos verificadores de CPF/CNPJ, KYC, antifraude ou conformidade contábil.
- Criptografia adicional do segredo do webhook em repouso. Ele fica em uma Custom Setting acessível a administradores da org; restrinja o acesso administrativo e rotacione o segredo se necessário. O token não fica nesse campo.

## Contribuir e segurança

Leia [CONTRIBUTING.md](CONTRIBUTING.md) e [SECURITY.md](SECURITY.md). Nunca envie token, segredo de webhook, XML/NF-e ou dados pessoais reais em issue, PR ou teste.

Licença [MIT](LICENSE).
