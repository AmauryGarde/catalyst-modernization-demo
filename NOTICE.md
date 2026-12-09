# Notices

## Vendored and adapted: Balunywa/azure-catalyst-lab (MIT)

`host/`, `roles/`, `scripts/` (except `Deploy-Demo.ps1`-related additions `Set-DemoPower.ps1`), `tests/`,
`lab.settings.json` and `docs/lab/` derive from https://github.com/Balunywa/azure-catalyst-lab at commit
`3d2b49fca7d2b53559541324776031095b38ebc3`, MIT licensed, Copyright (c) 2026 Balunywa. Adaptations: renamed resources
(`cmdemo-*`), repo URL placeholder, removed the sample CMDB output and the single-VM stop script, and the Bicep was
rewritten into `infra/main.bicep`.

## Referenced, not copied

* https://github.com/heisenberg-alt/azure-catalyst (`docs/02-customer-demo-plan.md`): the runbook in
  `docs/01-runbook.md` is independently written from its public content.
* https://github.com/nishanil/caldova-ignite-demo and its upstream sources (puicchan/Caldova-*,
  Caldova-Asset-Manager): **no license is published**. The workstation clones them from GitHub at deploy time for local
  demo use. Do not commit their code to this repository.
* Microsoft's modernize CLI (https://github.com/microsoft/modernize-cli) is installed from its official script.
