# Contribuir

Obrigado por considerar uma contribuição. Este projeto é pequeno de propósito: o menor código que funciona e é seguro, com os testes que protegem a regra.

## Antes de abrir um PR

1. Faça fork e clone o repositório; crie uma branch a partir de `main`.
2. Para mudanças de Apex, faça deploy numa org Developer Edition e rode os testes:

   ```bash
   sf project deploy start --source-dir force-app --target-org <sua-org>
   sf org assign permset --name Pix_User --target-org <sua-org>
   sf apex run test --tests PixChargeServiceTest --result-format human --wait 10 --target-org <sua-org> --code-coverage
   ```

3. Para mudanças no painel, rode localmente:

   ```bash
   npm ci
   npm test
   npm run lint
   npm run prettier:verify
   ```

4. Abra um Pull Request descrevendo **o problema**, **o que mudou** e **como você testou**. Se a mudança alterar Apex, cole o resultado do teste (número de testes passando e cobertura). Se alterar o painel, diga quais casos Jest foram adicionados ou ajustados.

A CI do GitHub exige Jest, ESLint e Prettier passando. O job **Testes Apex na org** roda em pushes para `main`, execuções manuais e pull requests do próprio repositório usando o secret `SFDX_AUTH_URL`; em PRs de forks o secret não é disponibilizado e só o painel roda. Se o seu PR alterar Apex e o job da org não tiver rodado, informe o resultado da execução manual. Não adicione `node_modules`, `.sf/`, `.sfdx/`, secrets nem saída de deploy.

## Checklist para novo provedor PIX

O núcleo só deve depender de `IPixProvider`, `PixPayer` e `PixProviderResult`.

- Implemente `getName`, `createCharge(amount, description, idempotencyKey, payer)` e `fetchStatus(providerPaymentId)`.
- cobrança: um pagamento pendente devolve ID do provedor, copia e cola e, se existir, QR e vencimento.
- pagador: use `PixPayer` (que vem do Contato), nunca `UserInfo.getUserEmail()` nem CPF/telefone fixos no código. Recuse dados ausentes ou malformados antes do callout.
- idempotência: envie o header de idempotência quando o provedor exigir e trate uma resposta duplicada sem criar cobrança local duplicada.
- erros: devolva uma mensagem curta e sanitizada (`LastError__c`). Não persista o corpo bruto de erro; ele pode repetir e-mail, documento ou outros dados do pagador. Inclua o request id do provedor quando houver.
- status: mapeie pendente, pago, falhou, expirou, estornado, estorno parcial e chargeback para os valores de `Pix_Charge__c.Status__c`. Leia o status e o valor pagos da resposta do provedor antes de alterar uma Opportunity; não confie no corpo do webhook para afirmar que houve pagamento.
- segredo: token em Named Credential (ou mecanismo equivalente); segredo de assinatura do webhook somente na configuração privada da org. Nunca em Apex, Custom Metadata versionado, README ou testes reais. Use valores fictícios nos testes.
- webhook: cada provedor deve ter endpoint próprio, validar assinatura/autenticação e timestamp antes de enfileirar. Documente o evento que deve ser marcado no painel do provedor. Sem validação, prefira polling a expor rota pública.
- registre o provedor em `PixProviderFactory.fromName`.
- adicione testes Apex para sucesso, erro sanitizado, pagador ausente/inválido, status e webhook. Rode a suíte e cole o resultado no PR. Atualize README e `CHANGELOG.md`.

## Dados reais e segurança

Não envie Access Token, segredo de webhook, certificado, `.env`, `.sf/`, `.sfdx/`, payload real do provedor, e-mail/CPF/CNPJ real ou QR PIX pagável em issue, PR, teste ou screenshot. Use dados fictícios e credenciais de teste da sua própria org. Leia [SECURITY.md](SECURITY.md).

Ao reportar bug, diga o provedor, o status esperado e o recebido, e cole apenas o resultado sanitizado (HTTP/request id), nunca o segredo. Pedidos de recurso devem descrever o fluxo de negócio, não apenas o nome de outro banco.
