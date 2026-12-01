"""Verificador estático MÍNIMO de Lua (no es un intérprete): tokeniza y comprueba
  * equilibrio de bloques (function/if/for/while/do/repeat ... end/until) y de () {} []
  * que toda `local function f` se defina antes de su primer uso como f(...)
  * uso de globales sospechosas (variables asignadas sin `local`) fuera de la lista permitida
Uso: python tools/lua_check.py fichero.lua [...]  -> código de salida 1 si hay problemas.
"""
import re
import sys

ALLOWED_GLOBALS = {"storage", "game", "script", "commands", "defines", "data", "helpers", "serpent", "log", "table", "string",
                   "math", "pairs", "ipairs", "type", "tostring", "tonumber", "require", "pcall", "select", "next", "error",
                   "setmetatable", "getmetatable", "rawget", "rawset", "print", "unpack", "settings", "remote", "rcon", "mod_gui"}
KEYWORDS = {"and", "break", "do", "else", "elseif", "end", "false", "for", "function", "goto", "if", "in", "local", "nil",
            "not", "or", "repeat", "return", "then", "true", "until", "while"}


def tokenize(src):
    toks, i, n, line = [], 0, len(src), 1
    while i < n:
        c = src[i]
        if c == "\n":
            line += 1; i += 1
        elif c.isspace():
            i += 1
        elif src.startswith("--", i):
            m = re.match(r"--\[(=*)\[", src[i:])
            if m:
                end = src.find("]" + m.group(1) + "]", i)
                end = n if end < 0 else end + len(m.group(1)) + 2
                line += src[i:end].count("\n"); i = end
            else:
                j = src.find("\n", i); i = n if j < 0 else j
        elif c in "\"'":
            j = i + 1
            while j < n and src[j] != c:
                if src[j] == "\\": j += 1
                if j < n and src[j] == "\n": raise SyntaxError(f"línea {line}: cadena sin cerrar")
                j += 1
            if j >= n: raise SyntaxError(f"línea {line}: cadena sin cerrar")
            toks.append(("str", src[i:j + 1], line)); i = j + 1
        elif re.match(r"\[=*\[", src[i:]):
            m = re.match(r"\[(=*)\[", src[i:])
            end = src.find("]" + m.group(1) + "]", i)
            if end < 0: raise SyntaxError(f"línea {line}: cadena larga sin cerrar")
            end += len(m.group(1)) + 2
            toks.append(("str", src[i:end], line)); line += src[i:end].count("\n"); i = end
        elif c.isalpha() or c == "_":
            m = re.match(r"[A-Za-z_][A-Za-z0-9_]*", src[i:]); toks.append(("id", m.group(), line)); i += m.end()
        elif c.isdigit():
            m = re.match(r"0[xX][0-9a-fA-F]+|\d+\.?\d*(?:[eE][+-]?\d+)?", src[i:]); toks.append(("num", m.group(), line)); i += m.end()
        else:
            for op in ("...", "..", "==", "~=", "<=", ">=", "::"):
                if src.startswith(op, i):
                    toks.append(("op", op, line)); i += len(op); break
            else:
                toks.append(("op", c, line)); i += 1
    return toks


def check(path):
    problems = []
    with open(path, encoding="utf-8") as fh:
        toks = tokenize(fh.read())
    stack, pend_do = [], 0
    pairs = {"(": ")", "{": "}", "[": "]"}
    br = []
    for k, (t, v, ln) in enumerate(toks):
        if t == "id":
            if v in ("function", "if", "repeat"):
                stack.append((v, ln))
            elif v in ("for", "while"):
                stack.append((v, ln)); pend_do += 1
            elif v == "do":
                if pend_do > 0: pend_do -= 1          # el `do` de for/while no abre otro bloque
                else: stack.append(("do", ln))
            elif v == "end":
                if not stack or stack[-1][0] == "repeat": problems.append(f"{path}:{ln}: 'end' sin bloque abierto")
                else: stack.pop()
            elif v == "until":
                if not stack or stack[-1][0] != "repeat": problems.append(f"{path}:{ln}: 'until' sin 'repeat'")
                else: stack.pop()
        elif t == "op":
            if v in pairs: br.append((pairs[v], ln))
            elif v in pairs.values():
                if not br or br[-1][0] != v: problems.append(f"{path}:{ln}: '{v}' no coincide")
                else: br.pop()
    problems += [f"{path}:{ln}: bloque '{b}' sin cerrar" for b, ln in stack]
    problems += [f"{path}:{ln}: falta '{c}'" for c, ln in br]
    # compatibilidad con Lua 5.2 (el de Factorio): nada de operadores/funciones exclusivos de 5.3
    for k, (t, v, ln) in enumerate(toks):
        nxt = toks[k + 1][1] if k + 1 < len(toks) else ""
        if t == "op" and (v in ("&", "|") or (v == "/" and nxt == "/") or (v == "<" and nxt == "<") or (v == ">" and nxt == ">")
                          or (v == "~" and nxt not in ("=",))):
            problems.append(f"{path}:{ln}: operador exclusivo de Lua 5.3 ('{v}')")
        if t == "id" and v in ("utf8", "tointeger") or (t == "id" and v == "move" and k and toks[k - 1][1] == "."):
            problems.append(f"{path}:{ln}: '{v}' no existe en Lua 5.2")
        if t == "id" and v in ("pack", "unpack") and k and toks[k - 1][1] == "." and toks[k - 2][1] == "string":
            problems.append(f"{path}:{ln}: string.{v} no existe en Lua 5.2")
    # funciones locales usadas antes de definirse (a nivel de fichero)
    defined = {}
    for k, (t, v, ln) in enumerate(toks):
        if t == "id" and v == "function" and k >= 1 and toks[k - 1][1] == "local" and k + 1 < len(toks):
            defined.setdefault(toks[k + 1][1], ln)
    for k, (t, v, ln) in enumerate(toks):
        if t == "id" and v in defined and k + 1 < len(toks) and toks[k + 1][1] == "(" and ln < defined[v]:
            prev = toks[k - 1][1] if k else ""
            if prev not in (".", ":", "function"):
                problems.append(f"{path}:{ln}: '{v}' se usa antes de su definición (línea {defined[v]})")
    # asignaciones a globales (nombre = ... sin local) fuera de tablas/campos
    local_names = set()
    for k, (t, v, ln) in enumerate(toks):
        if t == "id" and v == "local":
            j = k + 1
            if toks[j][1] == "function": local_names.add(toks[j + 1][1]); continue
            while j < len(toks) and toks[j][0] == "id" and toks[j][1] not in KEYWORDS:
                local_names.add(toks[j][1]); j += 1
                if toks[j][1] == ",": j += 1
                else: break
        elif t == "id" and v == "function" and toks[k + 1][0] == "id" and toks[k + 2][1] in (",", ")"):
            pass
    # parámetros de función y variables de for cuentan como locales
    for k, (t, v, ln) in enumerate(toks):
        if t == "id" and v == "function":
            j = k + 1
            while j < len(toks) and toks[j][1] != "(": j += 1
            j += 1
            while j < len(toks) and toks[j][1] != ")":
                if toks[j][0] == "id": local_names.add(toks[j][1])
                j += 1
        if t == "id" and v == "for":
            j = k + 1
            while j < len(toks) and toks[j][1] not in ("in", "="):
                if toks[j][0] == "id": local_names.add(toks[j][1])
                j += 1
    for k, (t, v, ln) in enumerate(toks):
        if t == "id" and v not in KEYWORDS and k + 1 < len(toks) and toks[k + 1][1] == "=" and (k == 0 or toks[k - 1][1] not in (".", ":", "{", ",", "local")):
            depth_ok = True
            if v not in local_names and v not in ALLOWED_GLOBALS:
                # dentro de un constructor de tabla {a = 1} no es una asignación: comprobar llaves abiertas
                open_braces = sum(1 for tt in toks[:k] if tt[1] == "{") - sum(1 for tt in toks[:k] if tt[1] == "}")
                open_paren = sum(1 for tt in toks[:k] if tt[1] == "(") - sum(1 for tt in toks[:k] if tt[1] == ")")
                if open_braces <= 0 and open_paren <= 0:
                    problems.append(f"{path}:{ln}: asignación a global sospechosa '{v}'")
    return problems


if __name__ == "__main__":
    bad = []
    for p in sys.argv[1:]:
        try: bad += check(p)
        except SyntaxError as e: bad.append(f"{p}: {e}")
    print("\n".join(bad) if bad else "OK: sin problemas detectados (verificación estática mínima, no sustituye ejecutar el mod)")
    sys.exit(1 if bad else 0)
