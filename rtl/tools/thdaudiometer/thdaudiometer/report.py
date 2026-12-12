"""Run directories, CSV/JSON/Markdown reports and the console list."""
import csv
import datetime
import json
import os
import platform
import sys

from . import __version__

COLUMNS = ["#", "ID", "TYPE", "COND", "VALUE", "UNIT", "LIMIT", "DELTA", "STATUS", "REASON"]


def utc_now():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def stamp():
    return datetime.datetime.now().strftime("%Y%m%d-%H%M%S")


def ensure_dir(path):
    os.makedirs(path, exist_ok=True)
    return path


def fmt_value(value):
    if value is None:
        return "-"
    if isinstance(value, bool):
        return "yes" if value else "no"
    if isinstance(value, float):
        if abs(value) >= 1000:
            return "%.1f" % value
        if abs(value) >= 1:
            return "%.3f" % value
        return "%.4f" % value
    return str(value)


def format_table(rows, title=None):
    body = []
    for i, row in enumerate(rows, 1):
        body.append([
            str(i), str(row.get("id", "")), str(row.get("type", "")),
            str(row.get("cond", "")), fmt_value(row.get("value")),
            str(row.get("unit", "") or ""), str(row.get("limit", "") or ""),
            fmt_value(row.get("delta")) if row.get("delta") is not None else "-",
            str(row.get("status", "")), str(row.get("reason", "") or ""),
        ])
    widths = []
    caps = [4, 20, 12, 30, 12, 6, 14, 10, 8, 70]
    for c, name in enumerate(COLUMNS):
        w = len(name)
        for line in body:
            w = max(w, len(line[c]))
        widths.append(min(w, caps[c]))
    def line(cells):
        return "  ".join(cell[:widths[i]].ljust(widths[i]) for i, cell in enumerate(cells))
    out = []
    if title:
        out.append(title)
    out.append(line(COLUMNS))
    for cells in body:
        out.append(line(cells))
    return "\n".join(out)


def status_counts(rows):
    counts = {}
    for row in rows:
        counts[row.get("status", "?")] = counts.get(row.get("status", "?"), 0) + 1
    parts = ["%s %d" % (k, counts[k]) for k in ("PASS", "FAIL", "WARN", "SKIP", "INVALID", "ERROR")
             if k in counts]
    return "  ".join(parts)


def write_results(run_dir, suite_name, rows, meta=None):
    ensure_dir(run_dir)
    payload = {
        "tool": "thdaudiometer",
        "version": __version__,
        "suite": suite_name,
        "generated_utc": utc_now(),
        "meta": meta or {},
        "summary": status_counts(rows),
        "items": rows,
    }
    with open(os.path.join(run_dir, "results.json"), "w", encoding="utf-8") as fh:
        json.dump(payload, fh, ensure_ascii=False, indent=2)
        fh.write("\n")

    csv_path = os.path.join(run_dir, "results.csv")
    with open(csv_path, "w", encoding="utf-8-sig", newline="") as fh:
        writer = csv.writer(fh)
        writer.writerow(["id", "type", "cond", "value", "unit", "limit_min", "limit_max",
                         "baseline", "delta", "status", "reason", "evidence"])
        for row in rows:
            lim = row.get("limit") or ""
            lo = hi = ""
            if isinstance(lim, str) and ".." in lim:
                lo, hi = lim.split("..", 1)
            elif isinstance(lim, str) and lim.startswith(">="):
                lo = lim[2:].strip()
            elif isinstance(lim, str) and lim.startswith("<="):
                hi = lim[2:].strip()
            writer.writerow([
                row.get("id", ""), row.get("type", ""), row.get("cond", ""),
                row.get("value"), row.get("unit", ""), lo, hi,
                row.get("baseline"), row.get("delta"), row.get("status", ""),
                row.get("reason", ""), (row.get("evidence") or {}).get("sr", ""),
            ])

    with open(os.path.join(run_dir, "report.md"), "w", encoding="utf-8") as fh:
        fh.write(markdown_report(title=suite_name, rows=rows, meta=meta))

    with open(os.path.join(run_dir, "run.json"), "w", encoding="utf-8") as fh:
        json.dump({
            "tool": "thdaudiometer",
            "version": __version__,
            "generated_utc": utc_now(),
            "python": sys.version.split()[0],
            "platform": platform.platform(),
            "cwd": os.getcwd(),
            "suite": suite_name,
            "meta": meta or {},
        }, fh, ensure_ascii=False, indent=2)
        fh.write("\n")
    return payload


def markdown_report(title, rows, meta=None):
    lines = ["# %s" % title, ""]
    gen = utc_now()
    lines.append("- сгенерировано: `%s`" % gen)
    for key, value in (meta or {}).items():
        if isinstance(value, (dict, list)):
            continue
        lines.append("- %s: `%s`" % (key, value))
    lines.append("")
    lines.append("| # | ID | тип | условие | значение | ед. | лимит | Δ | статус | причина |")
    lines.append("|---|---|---|---|---|---|---|---|---|---|")
    for i, row in enumerate(rows, 1):
        lines.append("| %d | %s | %s | %s | %s | %s | %s | %s | %s | %s |" % (
            i, row.get("id", ""), row.get("type", ""), row.get("cond", ""),
            fmt_value(row.get("value")), row.get("unit", "") or "",
            row.get("limit", "") or "",
            fmt_value(row.get("delta")) if row.get("delta") is not None else "",
            row.get("status", ""), row.get("reason", "") or ""))
    lines.append("")
    lines.append("**Итого:** %s" % status_counts(rows))
    lines.append("")
    details = [r for r in rows if r.get("status") in ("FAIL", "WARN", "INVALID", "ERROR")]
    if details:
        lines.append("## Подробности")
        for row in details:
            lines.append("")
            lines.append("### %s — %s" % (row.get("id"), row.get("status")))
            lines.append("")
            lines.append("Причина: %s" % (row.get("reason") or "—"))
            metrics = row.get("metrics") or {}
            if "points" in metrics:
                lines.append("")
                lines.append("| частота, Гц | усиление, дБ |")
                lines.append("|---|---|")
                for p in metrics["points"]:
                    lines.append("| %s | %s |" % (p.get("freq_hz"), fmt_value(p.get("gain_db"))))
                if metrics.get("non_monotonic"):
                    lines.append("")
                    lines.append("Ответ немонотонен: %s" % metrics.get("non_monotonic_points"))
            if "harmonics" in metrics:
                lines.append("")
                lines.append("| H | частота, Гц | dBc | dBFS | алиас | ниже пола |")
                lines.append("|---|---|---|---|---|---|")
                for h in metrics["harmonics"]:
                    lines.append("| %s | %s | %s | %s | %s | %s |" % (
                        h.get("h"), h.get("freq_hz"), h.get("dbc"), h.get("dbfs"),
                        "да" if h.get("aliased") else "нет",
                        "да" if h.get("below_floor") else "нет"))
    lines.append("")
    return "\n".join(lines)


def compare_rows(base_rows, new_rows):
    base = {r.get("id"): r for r in base_rows}
    out = []
    for row in new_rows:
        old = base.get(row.get("id"))
        delta = None
        if old and isinstance(old.get("value"), (int, float)) and isinstance(row.get("value"), (int, float)):
            delta = row["value"] - old["value"]
        out.append({
            "id": row.get("id"),
            "old_value": old.get("value") if old else None,
            "new_value": row.get("value"),
            "delta": delta,
            "old_status": old.get("status") if old else None,
            "new_status": row.get("status"),
        })
    return out
