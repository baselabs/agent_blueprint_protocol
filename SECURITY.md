# Security policy

<!-- SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
     SPDX-License-Identifier: Apache-2.0 -->

Use this policy to report vulnerabilities in Agent Blueprint Protocol. The
[compatibility page](documentation/topics/releases/stability.md#security-support)
lists the releases that receive security fixes.

Reports are handled on a best-effort basis; there is no guaranteed response time.

## Reporting a vulnerability

Report privately through GitHub: open the repository's
[Security tab](https://github.com/baselabs/agent_blueprint_protocol/security)
and choose **Report a vulnerability**
([direct link](https://github.com/baselabs/agent_blueprint_protocol/security/advisories/new)).
Do not open a public issue containing an exploit, credential, private key,
production data, tenant data, or unreleased vulnerability detail.

A report should identify the affected commit or package version, the violated
protocol property, a minimal value-free reproduction, and the expected
fail-closed result.

## Security boundary

See the [security model](documentation/topics/verification/security-model.md)
for the checks the verifier performs and the decisions the host owns.
