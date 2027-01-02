// SPDX-FileCopyrightText: BaseLabs Holdings LLC
// SPDX-License-Identifier: Apache-2.0

import { types } from 'node:util';
import { maximum, type Bounds } from './bounds.ts';
import { encode } from './canonical.ts';
import type { Value } from './value.ts';

export function tagged(value: unknown, depth = 0): Value {
  if (depth > 64) throw new TypeError('invalid_type');
  if (value === null) return {t:'null'};
  if (typeof value === 'string') return {t:'str', v:value};
  if (typeof value === 'boolean') return {t:'bool', v:value};
  if (typeof value === 'number' && Number.isFinite(value)) return {t:Number.isSafeInteger(value) ? 'int' : 'float', v:value};
  if (Array.isArray(value)) return {t:'arr',v:Array.from(value, x => tagged(x, depth+1))};
  if (value && typeof value === 'object' && [Object.prototype,null].includes(Object.getPrototypeOf(value))) {
    return {t:'obj',v:Object.entries(value).map(([k,v])=>[k,tagged(v,depth+1)])};
  }
  throw new TypeError('invalid_type');
}
// Capture one bounded JSON value without invoking caller-owned object behavior.
export function snapshotJson(input: unknown, bounds: Bounds = maximum()): ReturnType<typeof encodeValue> {
  let nodes = 0;
  let bytes = 0;
  return encodeValue(walk(input, 0), bounds);

  function walk(value: unknown, depth: number): Value {
    if (++nodes > bounds.nodes) throw new SnapshotError('ceiling:nodes');
    if (value === null) return {t: 'null'};
    if (typeof value === 'boolean') return {t: 'bool', v: value};
    if (typeof value === 'number' && Number.isFinite(value)) {
      return {t: Number.isSafeInteger(value) ? 'int' : 'float', v: value};
    }
    if (typeof value === 'string') {
      measure(value, 'string');
      return {t: 'str', v: value};
    }
    if (typeof value !== 'object' || types.isProxy(value)) {
      throw new SnapshotError('invalid_type');
    }
    if (depth >= bounds.depth) throw new SnapshotError('ceiling:depth');

    const proto = Object.getPrototypeOf(value);
    if (Array.isArray(value)) {
      if (proto !== Array.prototype) throw new SnapshotError('invalid_type');
      if (value.length > bounds.items) throw new SnapshotError('ceiling:items');
      if (Reflect.ownKeys(value).length !== value.length + 1) {
        throw new SnapshotError('invalid_type');
      }
      const items: Value[] = [];
      for (let index = 0; index < value.length; index++) {
        items.push(walk(dataProperty(value, String(index)), depth + 1));
      }
      return {t: 'arr', v: items};
    }
    if (proto !== Object.prototype && proto !== null) throw new SnapshotError('invalid_type');

    const keys = Reflect.ownKeys(value);
    if (keys.length > bounds.members) throw new SnapshotError('ceiling:members');
    const members: [string, Value][] = [];
    for (const key of keys) {
      if (typeof key !== 'string') throw new SnapshotError('invalid_type');
      measure(key, 'key');
      members.push([key, walk(dataProperty(value, key), depth + 1)]);
    }
    return {t: 'obj', v: members};
  }

  function measure(value: string, field: 'key' | 'string'): void {
    const size = Buffer.byteLength(value);
    if (size > bounds[field]) throw new SnapshotError(`ceiling:${field}`);
    bytes += size;
    if (bytes > bounds.bytes) throw new SnapshotError('ceiling:bytes');
  }
}

export class SnapshotError extends Error {
  readonly subject: readonly (string | number)[];

  constructor(code: string, subject: readonly (string | number)[] = []) {
    super(code);
    this.subject = subject;
  }
}

function dataProperty(value: object, key: string): unknown {
  const property = Object.getOwnPropertyDescriptor(value, key);
  if (!property?.enumerable || !Object.hasOwn(property, 'value')) {
    throw new SnapshotError('invalid_type');
  }
  return property.value;
}

function encodeValue(value: Value, bounds: Bounds): {ok: true; v: Value} | {ok: false; e: string} {
  const encoded = encode(value, bounds);
  return encoded.ok ? {ok: true, v: value} : encoded;
}

export function plain(value: Value): any {
  if (value.t === 'null') return null;
  if (value.t === 'arr') return value.v.map(plain);
  if (value.t === 'obj') return Object.fromEntries(value.v.map(([k,v])=>[k,plain(v)]));
  return value.v;
}
export function jsonValue(value: unknown): any {
  if (value instanceof Set) return [...value].sort();
  if (value instanceof Uint8Array) return Buffer.from(value).toString('base64url');
  if (Array.isArray(value)) return value.map(jsonValue);
  if (value && typeof value === 'object') return Object.fromEntries(Object.entries(value).map(([k,v])=>[k,jsonValue(v)]));
  return value;
}
