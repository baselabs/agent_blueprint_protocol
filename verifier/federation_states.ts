// SPDX-FileCopyrightText: BaseLabs Holdings LLC
// SPDX-License-Identifier: Apache-2.0

export const TERMINAL_STATES = ["completed", "failed", "canceled", "rejected"] as const;

export type TerminalState = (typeof TERMINAL_STATES)[number];
