// SPDX-FileCopyrightText: BaseLabs Holdings LLC
// SPDX-License-Identifier: Apache-2.0

// The wire profile is whole seconds in Z form. Binding observations can
// also supply a numeric offset for a known local time.
export function parseTimestamp(value: unknown, allowOffset = false): number | null {
  if (typeof value !== "string") return null;
  const match = /^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(Z|[+-]\d{2}:\d{2})$/.exec(value);
  if (match === null || match[0] !== value) return null;

  const [, stamp, zone] = match;
  const utc = new Date(stamp + "Z");
  const milliseconds = utc.getTime();
  if (!Number.isFinite(milliseconds) || utc.toISOString() !== stamp + ".000Z") return null;
  if (zone === "Z") return milliseconds;
  if (!allowOffset || zone === "-00:00") return null;

  const hours = Number(zone!.slice(1, 3));
  const minutes = Number(zone!.slice(4, 6));
  if (hours > 23 || minutes > 59) return null;
  const sign = zone![0] === "-" ? -1 : 1;
  return milliseconds - sign * (hours * 60 + minutes) * 60_000;
}
