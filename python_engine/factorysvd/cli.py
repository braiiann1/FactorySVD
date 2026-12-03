"""CLI: ``python -m factorysvd analyze <export.json> [--rtol X]``."""
from __future__ import annotations

import argparse
import sys

from .io_schema import SchemaError, load_export, with_previous
from .optimize import solve_max_throughput, solve_min_expansion
from .plan_report import describe_expansion, describe_max
from .matrices import build_model
from .report import analyze


def _kv(items: list[str] | None, what: str) -> dict[str, float]:
    out: dict[str, float] = {}
    for it in items or []:
        name, sep, val = it.partition("=")
        if not sep:
            raise SchemaError(f"{what}: usa ITEM=NÚMERO (recibido {it!r})")
        try:
            out[name] = float(val)
        except ValueError as exc:
            raise SchemaError(f"{what}: valor no numérico en {it!r}") from exc
    return out


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(prog="factorysvd")
    sub = p.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("analyze", help="construye A, calcula el SVD y muestra el informe")
    a.add_argument("export", help="JSON exportado por el mod (script-output/factorysvd/export.json)")
    a.add_argument("--prev", default=None, help="export MÁS ANTIGUO, para calcular tasas observadas")
    a.add_argument("--rtol", type=float, default=None, help="tolerancia relativa del rango (por defecto max(m,n)·eps)")
    o = sub.add_parser("optimize", help="producción máxima posible y/o ampliación mínima para un objetivo")
    o.add_argument("export")
    o.add_argument("--prev", default=None, help="export MÁS ANTIGUO, para calcular tasas observadas")
    o.add_argument("--target", action="append", metavar="ITEM=RATE", help="objetivo de producción neta (ud/s); repetible")
    o.add_argument("--maximize", action="append", metavar="ITEM[=PESO]", help="maximizar este ítem (peso por defecto 1)")
    o.add_argument("--avail", action="append", metavar="ITEM=RATE", help="disponibilidad de una materia prima (ud/s)")
    d = sub.add_parser("diagnose", help="diagnóstico: cuellos de botella, infrautilización, desequilibrios, logística")
    d.add_argument("export")
    d.add_argument("--prev", default=None, help="export MÁS ANTIGUO, para tasas observadas")
    g = sub.add_parser("gui-payload", help="genera el texto (una línea JSON) que se pega en la pestaña AVANZADO de la GUI del mod")
    g.add_argument("export")
    g.add_argument("--prev", default=None, help="export MÁS ANTIGUO, para tasas observadas")
    g.add_argument("--target", action="append", metavar="ITEM=RATE")
    g.add_argument("--maximize", action="append", metavar="ITEM[=PESO]")
    g.add_argument("--avail", action="append", metavar="ITEM=RATE")
    g.add_argument("--max-bytes", type=int, default=60000)
    g.add_argument("--out", default=None, help="escribir en un fichero en vez de en la salida estándar")
    e = sub.add_parser("experiments", help="experimentos de SVD con gráficos y tablas")
    e.add_argument("export", nargs="?", default=None, help="export real a usar (por defecto, el de pruebas)")
    e.add_argument("--out", default="experiments_out")
    args = p.parse_args(argv)
    try:
        if args.cmd == "experiments":
            from .experiments import run_all
            print(run_all(args.export, args.out))
            return 0
        export = load_export(args.export)
        if args.prev:
            export = with_previous(export, load_export(args.prev))
        if args.cmd == "gui-payload":
            from .gui_payload import build_payload, encode
            try:
                text = encode(build_payload(
                    export,
                    targets=_kv(args.target, "--target") or None,
                    maximize={k: (v if v else 1.0) for k, v in _kv([a if "=" in a else a + "=1" for a in args.maximize or []], "--maximize").items()} or None,
                    availability=_kv(args.avail, "--avail") or None), args.max_bytes)
            except (KeyError, ValueError) as exc:
                raise SchemaError(str(exc)) from exc
            if args.out:
                from pathlib import Path
                Path(args.out).write_text(text, encoding="utf-8")
                print(f"payload escrito en {args.out} ({len(text.encode('utf-8'))} bytes)", file=sys.stderr)
            else:
                print(text)
                print(f"({len(text.encode('utf-8'))} bytes)", file=sys.stderr)
            return 0
        if args.cmd == "diagnose":
            from .diagnose import diagnose, format_report
            print(format_report(diagnose(export)))
            return 0
        if args.cmd == "optimize":
            if not args.target and not args.maximize:
                raise SchemaError("indica --target y/o --maximize")
            model = build_model(export)
            avail = _kv(args.avail, "--avail")
            parts = []
            try:
                if args.maximize:
                    d = {k: (v if v else 1.0) for k, v in _kv([a if "=" in a else a + "=1" for a in args.maximize], "--maximize").items()}
                    parts.append(describe_max(model, export, solve_max_throughput(model, d, avail), d, avail))
                if args.target:
                    t = _kv(args.target, "--target")
                    parts.append(describe_expansion(model, export, solve_min_expansion(model, t, avail), t, avail))
            except (KeyError, ValueError) as exc:
                raise SchemaError(str(exc)) from exc
            print("\n\n".join(parts))
            return 0
        _, _, text = analyze(export, args.rtol)
    except SchemaError as exc:
        print(f"Error de datos: {exc}", file=sys.stderr)
        return 2
    print(text)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
