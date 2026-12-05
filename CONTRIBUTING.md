# Contribuir

1. Fork e clone o repositório  
2. Crie uma branch a partir de `main`  
3. Faça deploy numa DE e rode o Mock:

```bash
sf project deploy start --source-dir force-app --target-org <sua-org>
sf org assign permset --name Pix_User --target-org <sua-org>
sf apex run --file scripts/apex/smoke_pix.apex --target-org <sua-org>
sf apex run test --tests PixChargeServiceTest --wait 10 --target-org <sua-org>
```

4. Abra um Pull Request descrevendo o que mudou e por quê  

Não envie tokens, certificados ou Named Credentials no PR.
