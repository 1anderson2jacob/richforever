// A strict reader for AKForeverRecipes' generated data files (Data/<Profession>.lua). They are
// Lua source, but only of one shape: comments, `local _, ns = ...`, then
//   ns.Data.Register({ meta }, function(R, I)
//   I(id, "name", "icon")      -- reagent names, ignored
//   R({ recipe })              -- one per recipe
//   end)
// The files are downloaded from GitHub daily, so they are never executed: this reads table
// constructors of literals (strings, numbers, booleans, nested tables) and the calls above, and
// throws on anything else, so an unexpected change fails the review instead of being guessed at.

export type LuaLiteral = string | number | boolean | LuaLiteral[] | { [k: string]: LuaLiteral };

export interface AkDataFile {
  meta: { [k: string]: LuaLiteral };
  recipes: { [k: string]: LuaLiteral }[];
}

type Tok =
  | { t: 'name'; v: string; at: number }
  | { t: 'str'; v: string; at: number }
  | { t: 'num'; v: number; at: number }
  | { t: 'sym'; v: string; at: number }
  | { t: 'eof'; at: number };

const ESCAPES: Record<string, string> = { n: '\n', t: '\t', r: '\r', '\\': '\\', '"': '"', "'": "'", '\n': '\n' };

function tokenize(src: string): Tok[] {
  const out: Tok[] = [];
  let i = 0;
  while (i < src.length) {
    const ch = src[i]!;
    if (ch === ' ' || ch === '\t' || ch === '\r' || ch === '\n') {
      i++;
    } else if (src.startsWith('--', i)) {
      const block = /^--\[(=*)\[/.exec(src.slice(i, i + 16));
      if (block) {
        const close = `]${block[1]}]`;
        const end = src.indexOf(close, i);
        if (end < 0) throw new Error(`unclosed block comment at ${i}`);
        i = end + close.length;
      } else {
        const nl = src.indexOf('\n', i);
        i = nl < 0 ? src.length : nl + 1;
      }
    } else if (ch === '"' || ch === "'") {
      const at = i;
      let s = '';
      i++;
      for (;;) {
        if (i >= src.length) throw new Error(`unclosed string at ${at}`);
        const c = src[i]!;
        if (c === ch) {
          i++;
          break;
        }
        if (c === '\n') throw new Error(`newline in string at ${at}`);
        if (c === '\\') {
          const e = src[i + 1] ?? '';
          if (e in ESCAPES) {
            s += ESCAPES[e];
            i += 2;
          } else if (/\d/.test(e)) {
            const m = /^\d{1,3}/.exec(src.slice(i + 1))!;
            s += String.fromCharCode(Number(m[0]));
            i += 1 + m[0].length;
          } else {
            throw new Error(`unknown escape \\${e} at ${i}`);
          }
        } else {
          s += c;
          i++;
        }
      }
      out.push({ t: 'str', v: s, at });
    } else if (/\d/.test(ch) || (ch === '.' && /\d/.test(src[i + 1] ?? ''))) {
      const m = /^(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?/.exec(src.slice(i))!;
      out.push({ t: 'num', v: Number(m[0]), at: i });
      i += m[0].length;
    } else if (/[A-Za-z_]/.test(ch)) {
      const m = /^[A-Za-z_][A-Za-z0-9_]*/.exec(src.slice(i))!;
      out.push({ t: 'name', v: m[0], at: i });
      i += m[0].length;
    } else if (src.startsWith('...', i)) {
      out.push({ t: 'sym', v: '...', at: i });
      i += 3;
    } else if ('{}()[]=,;.-'.includes(ch)) {
      out.push({ t: 'sym', v: ch, at: i });
      i++;
    } else {
      throw new Error(`unexpected character ${JSON.stringify(ch)} at ${i}`);
    }
  }
  out.push({ t: 'eof', at: src.length });
  return out;
}

class Reader {
  private p = 0;
  constructor(private readonly toks: Tok[]) {}

  peek(): Tok {
    return this.toks[this.p]!;
  }

  next(): Tok {
    return this.toks[this.p++]!;
  }

  is(t: Tok['t'], v?: string | number): boolean {
    const k = this.peek();
    return k.t === t && (v === undefined || ('v' in k && k.v === v));
  }

  expect(t: Tok['t'], v?: string): Tok {
    const k = this.next();
    if (k.t !== t || (v !== undefined && (!('v' in k) || k.v !== v))) {
      throw new Error(`expected ${v ?? t} at ${k.at}, got ${'v' in k ? JSON.stringify(k.v) : k.t}`);
    }
    return k;
  }

  /** A literal: string, number (with an optional minus), true/false, or a table constructor. */
  value(): LuaLiteral {
    const k = this.peek();
    if (k.t === 'str' || k.t === 'num') {
      this.p++;
      return k.v;
    }
    if (k.t === 'sym' && k.v === '-') {
      this.p++;
      return -(this.expect('num') as { v: number }).v;
    }
    if (k.t === 'name' && (k.v === 'true' || k.v === 'false')) {
      this.p++;
      return k.v === 'true';
    }
    if (k.t === 'sym' && k.v === '{') return this.table();
    throw new Error(`expected a literal at ${k.at}, got ${'v' in k ? JSON.stringify(k.v) : k.t}`);
  }

  /** `{ a, b }` -> array; `{ k = v, ["k"] = v, [1] = v }` -> object. Mixed tables are refused. */
  table(): LuaLiteral {
    this.expect('sym', '{');
    const arr: LuaLiteral[] = [];
    const obj: { [k: string]: LuaLiteral } = {};
    let keyed = false;
    while (!this.is('sym', '}')) {
      if (this.is('sym', '[')) {
        this.next();
        const k = this.value();
        if (typeof k !== 'string' && typeof k !== 'number') throw new Error(`bad table key at ${this.peek().at}`);
        this.expect('sym', ']');
        this.expect('sym', '=');
        obj[String(k)] = this.value();
        keyed = true;
      } else if (this.peek().t === 'name' && this.toks[this.p + 1]?.t === 'sym' && (this.toks[this.p + 1] as { v: string }).v === '=') {
        const k = (this.next() as { v: string }).v;
        this.next();
        obj[k] = this.value();
        keyed = true;
      } else {
        arr.push(this.value());
      }
      if (this.is('sym', ',') || this.is('sym', ';')) this.next();
      else break;
    }
    this.expect('sym', '}');
    if (keyed && arr.length) throw new Error('table mixes array and keyed entries');
    return keyed ? obj : arr;
  }
}

function isObject(v: LuaLiteral): v is { [k: string]: LuaLiteral } {
  return typeof v === 'object' && !Array.isArray(v);
}

/** Read one Data/<Profession>.lua. Throws on anything outside the shape described above. */
export function parseAkDataFile(src: string): AkDataFile {
  const r = new Reader(tokenize(src));
  // local _, ns = ...
  r.expect('name', 'local');
  r.expect('name', '_');
  r.expect('sym', ',');
  r.expect('name', 'ns');
  r.expect('sym', '=');
  r.expect('sym', '...');
  // ns.Data.Register(meta, function(R, I)
  r.expect('name', 'ns');
  r.expect('sym', '.');
  r.expect('name', 'Data');
  r.expect('sym', '.');
  r.expect('name', 'Register');
  r.expect('sym', '(');
  const meta = r.value();
  if (!isObject(meta)) throw new Error('Register: meta is not a keyed table');
  r.expect('sym', ',');
  r.expect('name', 'function');
  r.expect('sym', '(');
  r.expect('name', 'R');
  r.expect('sym', ',');
  r.expect('name', 'I');
  r.expect('sym', ')');
  const recipes: { [k: string]: LuaLiteral }[] = [];
  while (!r.is('name', 'end')) {
    const fn = r.expect('name') as { v: string; at: number };
    r.expect('sym', '(');
    if (fn.v === 'R') {
      const rec = r.value();
      if (!isObject(rec)) throw new Error(`R at ${fn.at}: not a keyed table`);
      recipes.push(rec);
    } else if (fn.v === 'I') {
      // I(id, "name", "icon"): reagent names, not needed.
      r.value();
      while (r.is('sym', ',')) {
        r.next();
        r.value();
      }
    } else {
      throw new Error(`unexpected call ${fn.v} at ${fn.at}`);
    }
    r.expect('sym', ')');
  }
  r.expect('name', 'end');
  r.expect('sym', ')');
  r.expect('eof');
  return { meta, recipes };
}
