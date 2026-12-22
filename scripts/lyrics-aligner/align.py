#!/usr/bin/env python3
"""Alineador de letras de Salsamanía (etapa 4: forced alignment con stable-ts).

Contrato: lee un JSON por stdin y escribe otro por stdout.

  entrada: {"audioPath": "/tmp/vocals_16k.wav", "language": "es", "lines": ["Primera línea", "Segunda línea"]}
  salida:  {"lines": [{"index": 0, "start": 12.41, "end": 15.02,
                       "words": [{"w": "primera", "s": 12.41, "e": 12.90, "p": 0.91}]}], "ok": true}

Las líneas se pasan por separado (no como texto corrido) para conservar los cortes del LRC.
"""
import json
import os
import sys


def main() -> int:
    request = json.load(sys.stdin)
    lines = [line.strip() for line in request["lines"]]
    # Todo lo que escriban las bibliotecas va a stderr: stdout es solo para el JSON.
    stdout = sys.stdout
    sys.stdout = sys.stderr
    try:
        import stable_whisper

        model = stable_whisper.load_model(os.environ.get("SALSAMANIA_ALIGN_MODEL", "small"))
        # original_split=True respeta los saltos de línea del texto: un segmento por línea.
        result = model.align(request["audioPath"], "\n".join(lines), language=request.get("language") or "es", original_split=True)
        segments = [segment for segment in result.segments if segment.text.strip()]
        if len(segments) != len(lines):
            raise RuntimeError(f"se esperaban {len(lines)} líneas y salieron {len(segments)}")
        output = {
            "ok": True,
            "lines": [
                {
                    "index": index,
                    "start": round(segment.start, 3),
                    "end": round(segment.end, 3),
                    "words": [
                        {"w": word.word.strip().lower(), "s": round(word.start, 3), "e": round(word.end, 3), "p": round(float(word.probability or 0), 3)}
                        for word in (segment.words or [])
                    ],
                }
                for index, segment in enumerate(segments)
            ],
        }
    except Exception as error:  # noqa: BLE001 — cualquier fallo se informa por el contrato
        print(f"alineador: {error}", file=sys.stderr)
        output = {"ok": False, "lines": []}
    sys.stdout = stdout
    json.dump(output, sys.stdout, ensure_ascii=False)
    return 0


if __name__ == "__main__":
    sys.exit(main())
