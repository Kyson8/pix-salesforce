# Changelog

Formato inspirado em [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/). Este projeto usa versionamento semântico a partir da v1.0.0.

## [1.0.2] - 2026-12-20

### Corrigido

- `PixChargeController.getActiveProvider` voltou a ter `@AuraEnabled(cacheable=true)`. O `pixQrPanel` chama esse método por `@wire`; sem `cacheable`, a chamada falhava e o painel caía no fallback `Mock`, mesmo com `PIX Settings.Provider__c = MercadoPago`.
- O painel não assume mais `Mock` antes de o provedor carregar nem quando a consulta falha. Sem dados, mostra vazio ou **Indisponível**, sem exibir o botão de simulação.
- Testes adicionados para o provedor ativo configurado e para a falha de carregamento do provedor.

## [1.0.1] - 2026-12-18

### Corrigido

- Removida a flexipage `Opportunity_PIX`, que não era usada por código, documentação operacional, testes nem pela org de desenvolvimento. O componente `pixQrPanel` continua exposto para ser arrastado a qualquer página de Opportunity.
- CI: novo job **Testes Apex na org** faz deploy e executa `PixChargeServiceTest` usando o secret `SFDX_AUTH_URL`; PRs de forks não recebem o secret e só rodam o painel.
- `npm run prettier:verify` agora passa em todos os arquivos versionados.
- Toolchain de desenvolvimento atualizada (ESLint 9 com flat config, `@salesforce/sfdx-lwc-jest` 8, plugins Salesforce e `prettier-plugin-apex` 3) e `npm audit` sem vulnerabilidades conhecidas.
- ESLint corrigiu dois blocos `catch` que tinham variáveis não usadas.

### Alterado

- README e guia de contribuição atualizados para a nova CI e para a remoção da flexipage.
- `@salesforce/eslint-plugin-aura` removido: não há componentes Aura no repositório.

## [1.0.0] - 2026-12-18

Primeira versão comunitária estável.

### Adicionado

- Integração **Mercado Pago via Orders API** (`/v1/orders`): criação, consulta, QR, vencimento, `e2e_id`, pagamento, estorno, estorno parcial, chargeback e expiração.
- Dados do pagador vindo do Contato da Opportunity: e-mail, primeiro/último nome e CPF/CNPJ opcional em `Contact.Pix_Document__c`.
- Validação de e-mail e de documento (11 dígitos para CPF ou 14 para CNPJ) antes de chamar o provedor.
- `Pix_Settings__c.WebhookSecret__c` para a assinatura secreta do webhook, armazenada somente na org.
- Validação HMAC-SHA256 da assinatura `x-signature` do Mercado Pago, com `x-request-id`, `data.id` em minúsculas, `ts` e tolerância de uma hora. Requisições sem assinatura válida recebem 401.
- `SECURITY.md` e `CONTRIBUTING.md` atualizados, com checklist de novo provedor e cuidados com dados do pagador.
- CI no GitHub Actions para testes Jest e ESLint; `package-lock.json`.
- Demonstração real em GIF do fluxo Mock (`docs/demo-mock.gif`).
- README reposicionado: começa pelo Mock e explica que Mercado Pago é um dos provedores possíveis.

### Alterado

- O adaptador Mercado Pago deixou de usar a Payments API legada (`/v1/payments`) e passou para a Orders API (`/v1/orders`).
- O pagador deixou de ser placeholder: não usa mais o e-mail do usuário logado, nome fixo nem CPF `19119119100`.
- O endpoint de webhook deixou de aceitar qualquer POST sem autenticação: lê o `data.id` assinado da query string, valida a assinatura e consulta a order no Mercado Pago antes de agendar conciliação.
- `IPixProvider.createCharge` agora recebe um `PixPayer`.
- Erros do provedor são sanitizados: não salvam o corpo bruto da resposta em `LastError__c`.
- Falhas transitórias de consulta não rebaixam uma cobrança pendente para `Failed`; o erro fica em `LastError__c` para nova tentativa.
- `Pix_User` recebeu Field Level Security de leitura e edição em `Contact.Pix_Document__c`.

### Atualizando de versões de demonstração anteriores

Cobranças Mercado Pago antigas usam IDs numéricos da Payments API e não são conciliadas pelo adaptador novo. Gere uma nova cobrança com Contato vinculado. No painel do Mercado Pago, selecione o evento **Order (Mercado Pago)** e configure o **Webhook Secret** em PIX Settings. O Access Token continua na Named Credential `MercadoPago`.

### Limites conhecidos

- O documento é validado só pelo tamanho, não pelos dígitos verificadores; e-mail é validado apenas por formato básico.
- O fluxo inicia cobranças e consulta status; não inicia estorno/cancelamento pela UI.
- O Webhook Secret fica em Custom Setting acessível a administradores, não criptografado por Classic Encryption.
- Testes de integração usam callouts mockados; a validação contra o sandbox do Mercado Pago precisa das credenciais de quem implanta.
