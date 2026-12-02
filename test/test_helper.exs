# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

Code.require_file("support/scratch.exs", __DIR__)
Code.require_file("support/shipped_documents.exs", __DIR__)
Code.require_file("support/architecture_scan.exs", __DIR__)
Code.require_file("support/blueprint_fixture.exs", __DIR__)
Code.require_file("support/deployment_fixture.exs", __DIR__)
Code.require_file("support/ed25519_strict_fixture.exs", __DIR__)
Code.require_file("support/federation_fixture.exs", __DIR__)

ExUnit.start()
