"""Renders branded charts, dashboards, Excel workbooks and PowerPoint decks from JSON specs.

Branding comes from environment variables (see README): BRAND_NAME, BRAND_PRIMARY, BRAND_ACCENT,
BRAND_DISCLAIMER, NUMBER_LOCALE (en | fr) and CURRENCY_SYMBOL. Optional logos: assets/logo.png (dashboards)
and assets/logo-white.png (PowerPoint title slide).
"""
import io
import os
import textwrap

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
import numpy as np  # noqa: E402
from matplotlib.ticker import FuncFormatter  # noqa: E402
from openpyxl import Workbook  # noqa: E402
from openpyxl.chart import BarChart, LineChart, PieChart, Reference  # noqa: E402
from openpyxl.styles import Alignment, Font, PatternFill  # noqa: E402
from openpyxl.utils import get_column_letter  # noqa: E402
from pptx import Presentation  # noqa: E402
from pptx.dml.color import RGBColor  # noqa: E402
from pptx.util import Inches, Pt  # noqa: E402

# NAVY = brand primary colour, RED = accent colour (comparison series / highlights)
BRAND_NAME = os.environ.get("BRAND_NAME", "Analytics Agent")
NAVY = os.environ.get("BRAND_PRIMARY", "#0F6CBD")
RED = os.environ.get("BRAND_ACCENT", "#F7630C")
LIGHTBLUE, SLATE, STEEL = "#A9CFDD", "#33403F", "#4A9BB5"
NUMBER_LOCALE = os.environ.get("NUMBER_LOCALE", "en").lower()
CURRENCY = os.environ.get("CURRENCY_SYMBOL", "$")
SURFACE, GRID = "#F3F7F9", "#D6E2E8"
STATUS = {"good": "#2E7D4F", "watch": "#E0A030", "bad": "#B3261E"}
PALETTE = [NAVY, RED, STEEL, "#7A8A94", LIGHTBLUE, "#003A52", "#F7C873", "#2E7D4F"]
DISCLAIMER = os.environ.get("BRAND_DISCLAIMER", "")
ASSETS = os.path.join(os.path.dirname(__file__), "assets")

plt.rcParams.update({
    "font.family": "DejaVu Sans",
    "axes.edgecolor": GRID,
    "axes.labelcolor": SLATE,
    "xtick.color": SLATE,
    "ytick.color": SLATE,
    "axes.titleweight": "bold",
})


class SpecError(ValueError):
    pass


def _num(v):
    if v is None or v == "":
        return np.nan
    try:
        return float(v)
    except (TypeError, ValueError):
        raise SpecError(f"Non-numeric value in series: {v!r}")


def fmt_value(v, kind):
    if v is None or (isinstance(v, float) and np.isnan(v)):
        return ""
    kind = (kind or "number").lower()
    if kind == "currency":
        a = abs(v)
        if a >= 1e6:
            return _money(_fr(f"{v / 1e6:,.2f}"), "M")
        if a >= 1e4:
            return _money(_fr(f"{v / 1e3:,.1f}"), "k")
        return _money(_fr(f"{v:,.0f}"), "")
    if kind == "percent":
        return _fr(f"{v:,.1f}") + (" %" if NUMBER_LOCALE == "fr" else "%")
    if kind == "decimal":
        return _fr(f"{v:,.2f}")
    if abs(v) >= 1e6:
        return _fr(f"{v / 1e6:,.2f}") + " M"
    return _fr(f"{v:,.0f}")


def _fr(s):
    # NUMBER_LOCALE=fr: narrow no-break space for thousands, comma for decimals (1 234,5). en: 1,234.5
    if NUMBER_LOCALE != "fr":
        return s
    return s.replace(",", "\u202f").replace(".", ",")


def _money(num, unit):
    # fr: "9,69 M$" / "1 234 $"; en: "$9.69M" / "$1,234"
    if NUMBER_LOCALE == "fr":
        return f"{num} {unit}{CURRENCY}"
    sign = "-" if num.startswith("-") else ""
    return f"{sign}{CURRENCY}{num.lstrip('-')}{unit}"


def _formatter(kind):
    return FuncFormatter(lambda x, _: fmt_value(x, kind))


def _wrap(s, width):
    return "\n".join(textwrap.wrap(str(s), width)) if s else ""


def _series(spec):
    series = spec.get("series") or []
    if not series:
        raise SpecError("Chart needs at least one series.")
    cats = [str(c) for c in (spec.get("categories") or [])]
    out = []
    for i, s in enumerate(series):
        vals = [_num(v) for v in (s.get("values") or [])]
        if cats and len(vals) != len(cats):
            raise SpecError(f"Series '{s.get('name', i)}' has {len(vals)} values for {len(cats)} categories.")
        out.append({
            "name": s.get("name") or f"Series {i + 1}",
            "values": np.array(vals, dtype=float),
            "color": s.get("color") or PALETTE[i % len(PALETTE)],
            "axis": (s.get("axis") or "left").lower(),
            "kind": (s.get("kind") or "").lower(),
        })
    if not cats:
        cats = [str(i + 1) for i in range(len(out[0]["values"]))]
    return cats, out


def _bar_colors(spec, cats, default):
    hi = set(str(h) for h in (spec.get("highlight") or []))
    if not hi:
        return default
    return [RED if c in hi else default for c in cats]


def draw_chart(ax, spec, compact=False, standalone=False):
    ctype = (spec.get("type") or "bar").lower()
    vfmt = spec.get("value_format", "number")
    show_values = spec.get("show_values", True)
    fs = 8 if compact else 9
    ax.set_facecolor("white")

    if ctype in ("pie", "donut"):
        cats, ser = _series(spec)
        vals = np.nan_to_num(ser[0]["values"])
        colors = [PALETTE[i % len(PALETTE)] for i in range(len(vals))]
        wedges, _t, _a = ax.pie(
            vals, labels=None, colors=colors, startangle=90, counterclock=False,
            autopct=lambda p: f"{p:.0f}%" if p >= 4 else "",
            pctdistance=0.78 if ctype == "donut" else 0.6,
            wedgeprops={"width": 0.42 if ctype == "donut" else 1, "edgecolor": "white"},
            textprops={"color": "white", "fontsize": fs, "fontweight": "bold"})
        ax.legend(wedges, [f"{c} ({fmt_value(v, vfmt)})" for c, v in zip(cats, vals)], frameon=False, fontsize=fs,
                  **({"loc": "upper center", "bbox_to_anchor": (0.5, 0.0), "ncol": 2} if compact else
                     {"loc": "center left", "bbox_to_anchor": (1, 0.5)}))
        ax.axis("equal")
    else:
        cats, ser = _series(spec)
        x = np.arange(len(cats))
        horizontal = ctype == "barh"
        ax2 = None
        left = [s for s in ser if s["axis"] != "right"]
        right = [s for s in ser if s["axis"] == "right"]

        def kind_of(s):
            if s["kind"]:
                return s["kind"]
            if ctype in ("line", "area"):
                return ctype
            if ctype == "combo":
                return "line" if s["axis"] == "right" else "bar"
            return "bar"

        bars = [s for s in left if kind_of(s) == "bar"]
        stacked = ctype == "stacked_bar"
        n = max(len(bars), 1)
        width = 0.8 if stacked or n == 1 else 0.8 / n
        bottom = np.zeros(len(cats))
        for i, s in enumerate(bars):
            vals = np.nan_to_num(s["values"])
            color = _bar_colors(spec, cats, s["color"]) if len(bars) == 1 else s["color"]
            if horizontal:
                off = 0 if n == 1 else (i - (n - 1) / 2) * width
                rects = ax.barh(x + off, vals, height=width, color=color, label=s["name"])
            elif stacked:
                rects = ax.bar(x, vals, width=width, bottom=bottom, color=color, label=s["name"])
                bottom = bottom + vals
            else:
                off = (i - (n - 1) / 2) * width
                rects = ax.bar(x + off, vals, width=width, color=color, label=s["name"])
            if show_values and not stacked and len(cats) * n <= (12 if compact else 24):
                ax.bar_label(rects, labels=[fmt_value(v, vfmt) for v in vals], padding=2,
                             fontsize=fs - 1, color=NAVY)
        for s in left:
            k = kind_of(s)
            if k in ("line", "area"):
                ax.plot(x, s["values"], color=s["color"], marker="o", linewidth=2.2, markersize=4, label=s["name"])
                if k == "area":
                    ax.fill_between(x, np.nan_to_num(s["values"]), color=s["color"], alpha=0.12)
                if show_values and len(cats) <= 14:
                    for xi, v in zip(x, s["values"]):
                        if not np.isnan(v):
                            ax.annotate(fmt_value(v, vfmt), (xi, v), textcoords="offset points", xytext=(0, 6),
                                        ha="center", fontsize=fs - 1, color=s["color"])
        if right:
            ax2 = ax.twinx()
            y2fmt = spec.get("y2_format", vfmt)
            for s in right:
                col = s["color"] if s["color"] != NAVY else RED
                ax2.plot(x, s["values"], color=col, marker="o", linewidth=2.2, markersize=4, label=s["name"])
                if show_values and len(cats) <= 14:
                    for xi, v in zip(x, s["values"]):
                        if not np.isnan(v):
                            ax2.annotate(fmt_value(v, y2fmt), (xi, v), textcoords="offset points", xytext=(0, 6),
                                         ha="center", fontsize=fs - 1, color=col)
            ax2.yaxis.set_major_formatter(_formatter(y2fmt))
            ax2.set_ylabel(spec.get("y2_label", ""), fontsize=fs)
            for sp in ("top", "left", "bottom"):
                ax2.spines[sp].set_visible(False)
            # Keep bars in the lower part and the right-axis line in the upper band so they don't collide.
            rv = np.concatenate([s["values"] for s in right])
            rv = rv[~np.isnan(rv)]
            if rv.size:
                lo, hi = rv.min(), rv.max()
                span = max(hi - lo, abs(hi) * 0.05, 1e-9)
                ax2.set_ylim(lo - span * 2.2, hi + span * 0.5)
            lv = np.concatenate([np.nan_to_num(s["values"]) for s in left]) if left else np.array([0])
            if lv.size and lv.max() > 0 and lv.min() >= 0:
                ax.set_ylim(0, lv.max() * 1.9)

        labels = [_wrap(c, 12 if not horizontal else 28) for c in cats]
        if horizontal:
            ax.set_yticks(x)
            ax.set_yticklabels(labels, fontsize=fs)
            ax.invert_yaxis()
            ax.xaxis.set_major_formatter(_formatter(vfmt))
            ax.grid(axis="x", color=GRID)
            ax.margins(x=0.12)
        else:
            ax.set_xticks(x)
            rot = 35 if len(cats) > 8 or max((len(c) for c in cats), default=0) > 10 else 0
            ax.set_xticklabels(labels, fontsize=fs, rotation=rot, ha="right" if rot else "center")
            ax.yaxis.set_major_formatter(_formatter(vfmt))
            ax.grid(axis="y", color=GRID)
            if not right:
                ax.margins(y=0.12)
            # Bars keep a zero baseline; line/area-only charts (e.g. on-time % near 90) zoom to the data.
            if bars and all((np.nan_to_num(s["values"]) >= 0).all() for s in left) and not right:
                ax.set_ylim(bottom=0)
        if not horizontal and (spec.get("y_min") is not None or spec.get("y_max") is not None):
            ax.set_ylim(bottom=spec.get("y_min"), top=spec.get("y_max"))
        ax.set_axisbelow(True)
        ax.set_xlabel(spec.get("x_label", ""), fontsize=fs)
        ax.set_ylabel(spec.get("y_label", ""), fontsize=fs)
        for sp in ("top", "right"):
            ax.spines[sp].set_visible(False)
        handles, lbls = ax.get_legend_handles_labels()
        if ax2 is not None:
            h2, l2 = ax2.get_legend_handles_labels()
            handles, lbls = handles + h2, lbls + l2
        if len(handles) > 1:
            ax.legend(handles, lbls, frameon=False, fontsize=fs, loc="lower left",
                      bbox_to_anchor=(0, 1.0), ncol=min(len(handles), 4))

    title = spec.get("title")
    if title and not standalone:
        ax.set_title(_wrap(title, 55 if compact else 80), loc="left", fontsize=11 if compact else 14,
                     color=NAVY, pad=24 if not compact else 20)


def _footer(fig, text, y=0.012):
    note = f"{text}  ·  {DISCLAIMER}" if text else DISCLAIMER
    fig.text(0.01, y, _wrap(note, 170), fontsize=7.5, color=SLATE, va="bottom")


def _png(fig):
    buf = io.BytesIO()
    fig.savefig(buf, format="png", dpi=150, facecolor=fig.get_facecolor(), bbox_inches="tight", pad_inches=0.25)
    plt.close(fig)
    return buf.getvalue()


def chart_png(spec):
    fig, ax = plt.subplots(figsize=(11, 6.4))
    fig.patch.set_facecolor("white")
    draw_chart(ax, spec, standalone=True)
    y = 0.985
    if spec.get("title"):
        fig.text(0.01, y, _wrap(spec["title"], 80), fontsize=15, fontweight="bold", color=NAVY, va="top")
        y -= 0.065 * (1 + _wrap(spec["title"], 80).count("\n"))
    if spec.get("subtitle"):
        fig.text(0.01, y, spec["subtitle"], fontsize=10, color=SLATE, va="top")
        y -= 0.05
    fig.tight_layout(rect=[0, 0.05, 1, y - 0.03])
    _footer(fig, spec.get("footer"))
    return _png(fig)


def dashboard_png(spec):
    charts = spec.get("charts") or []
    kpis = spec.get("kpis") or []
    if not charts and not kpis:
        raise SpecError("Dashboard needs kpis and/or charts.")
    if len(charts) > 6:
        raise SpecError("Dashboard supports at most 6 charts.")
    ncols = 2 if len(charts) <= 4 else 3
    nrows = -(-len(charts) // ncols) if charts else 0
    height = 2.2 + (1.3 if kpis else 0) + 4.1 * nrows
    fig = plt.figure(figsize=(16 if ncols == 3 else 14, height))
    fig.patch.set_facecolor(SURFACE)

    def y(inches_from_top):
        return 1 - inches_from_top / height

    fig.text(0.015, y(0.45), spec.get("title", f"{BRAND_NAME} dashboard"), fontsize=18,
             fontweight="bold", color=NAVY, va="center")
    if spec.get("subtitle"):
        fig.text(0.015, y(0.85), spec["subtitle"], fontsize=10, color=SLATE, va="center")
    logo = os.path.join(ASSETS, "logo.png")
    if os.path.exists(logo):
        img = plt.imread(logo)
        lax = fig.add_axes([0.85, y(0.95), 0.13, 0.7 / height])
        lax.imshow(img)
        lax.axis("off")
    cursor = 1.2
    if kpis:
        k = min(len(kpis), 6)
        w = 0.97 / k
        for i, kp in enumerate(kpis[:6]):
            kax = fig.add_axes([0.015 + i * w, y(cursor + 1.05), w - 0.012, 1.05 / height])
            kax.set_xticks([])
            kax.set_yticks([])
            kax.set_facecolor("white")
            for sp in kax.spines.values():
                sp.set_color(GRID)
            kax.text(0.06, 0.78, str(kp.get("label", "")), fontsize=9.5, color=SLATE, transform=kax.transAxes,
                     va="center")
            kax.text(0.06, 0.45, str(kp.get("value", "")), fontsize=19, fontweight="bold", color=NAVY,
                     transform=kax.transAxes, va="center")
            if kp.get("delta"):
                col = STATUS.get(str(kp.get("status", "")).lower(), RED)
                kax.text(0.06, 0.15, str(kp["delta"]), fontsize=9, color=col, fontweight="bold",
                         transform=kax.transAxes, va="center")
        cursor += 1.3
    if charts:
        gs = fig.add_gridspec(nrows, ncols, left=0.05, right=0.97, bottom=1.15 / height, top=y(cursor + 0.55),
                              hspace=0.6, wspace=0.3)
        for i, c in enumerate(charts):
            ax = fig.add_subplot(gs[i // ncols, i % ncols])
            draw_chart(ax, c, compact=True)
    _footer(fig, spec.get("footer"), y=0.15 / height)
    return _png(fig)


NUMBER_FORMATS = {
    "currency": '"$"#,##0.00',
    "currency0": '"$"#,##0',
    "percent": '0.0"%"',
    "ratio_percent": "0.0%",
    "number": "#,##0",
    "decimal": "#,##0.00",
    "date": "yyyy-mm-dd",
}


def excel_bytes(spec):
    sheets = spec.get("sheets") or []
    if not sheets:
        raise SpecError("Workbook needs at least one sheet.")
    wb = Workbook()
    wb.remove(wb.active)
    used = set()
    for sh in sheets:
        name = str(sh.get("name") or f"Sheet{len(used) + 1}")
        for ch in '[]:*?/\\':
            name = name.replace(ch, " ")
        name = name[:31] or "Sheet"
        base, n = name, 2
        while name in used:
            name = f"{base[:28]}_{n}"
            n += 1
        used.add(name)
        ws = wb.create_sheet(name)
        cols = [str(c) for c in (sh.get("columns") or [])]
        rows = sh.get("rows") or []
        if not cols:
            raise SpecError(f"Sheet '{name}' has no columns.")
        if len(rows) > 20000:
            raise SpecError("At most 20,000 rows per sheet.")
        start = 1
        if sh.get("title"):
            ws.cell(row=1, column=1, value=sh["title"]).font = Font(bold=True, size=13)
            ws.cell(row=2, column=1, value=DISCLAIMER).font = Font(italic=True, size=9, color="3A3A40")
            start = 4
        for j, c in enumerate(cols, 1):
            cell = ws.cell(row=start, column=j, value=c)
            cell.font = Font(bold=True, color="FFFFFF")
            cell.fill = PatternFill("solid", fgColor="0B2545")
            cell.alignment = Alignment(horizontal="center", vertical="center", wrap_text=True)
        for i, r in enumerate(rows, start + 1):
            if isinstance(r, dict):
                r = [r.get(c) for c in cols]
            for j, v in enumerate(list(r)[:len(cols)], 1):
                ws.cell(row=i, column=j, value=v)
        fmts = sh.get("number_formats") or {}
        for j, c in enumerate(cols, 1):
            f = fmts.get(c)
            if f:
                code = NUMBER_FORMATS.get(f, f)
                for i in range(start + 1, start + 1 + len(rows)):
                    ws.cell(row=i, column=j).number_format = code
            width = max([len(c)] + [len(str(ws.cell(row=i, column=j).value or "")) for i in
                                    range(start + 1, min(start + 1 + len(rows), start + 200))])
            ws.column_dimensions[get_column_letter(j)].width = min(max(10, width + 2), 50)
        ws.freeze_panes = ws.cell(row=start + 1, column=1)
        if rows:
            ws.auto_filter.ref = f"A{start}:{get_column_letter(len(cols))}{start + len(rows)}"
        ch = sh.get("chart")
        if ch and rows:
            _excel_chart(ws, ch, cols, start, len(rows))
    buf = io.BytesIO()
    wb.save(buf)
    return buf.getvalue()


def _excel_chart(ws, ch, cols, header_row, nrows):
    ctype = (ch.get("type") or "bar").lower()
    cat = ch.get("category_column") or cols[0]
    vals = ch.get("value_columns") or [c for c in cols if c != cat][:1]
    if cat not in cols or any(v not in cols for v in vals):
        raise SpecError("Excel chart columns must match sheet columns.")
    chart = {"line": LineChart, "pie": PieChart}.get(ctype, BarChart)()
    if isinstance(chart, BarChart):
        chart.type = "bar" if ctype == "barh" else "col"
        chart.grouping = "stacked" if ctype == "stacked_bar" else "clustered"
        if ctype == "stacked_bar":
            chart.overlap = 100
    chart.title = ch.get("title")
    chart.height, chart.width = 9, 18
    ci = cols.index(cat) + 1
    for k, v in enumerate(vals):
        vi = cols.index(v) + 1
        data = Reference(ws, min_col=vi, min_row=header_row, max_row=header_row + nrows)
        chart.add_data(data, titles_from_data=True)
        s = chart.series[-1]
        color = PALETTE[k % len(PALETTE)].lstrip("#")
        try:
            if isinstance(chart, LineChart):
                s.graphicalProperties.line.solidFill = color
            elif not isinstance(chart, PieChart):
                s.graphicalProperties.solidFill = color
        except Exception:
            pass
    chart.set_categories(Reference(ws, min_col=ci, min_row=header_row + 1, max_row=header_row + nrows))
    ws.add_chart(chart, f"{get_column_letter(len(cols) + 2)}{header_row}")


def _rgb(h):
    return RGBColor.from_string(h.lstrip("#").upper())


def pptx_bytes(spec):
    slides = spec.get("slides") or []
    if not slides:
        raise SpecError("Deck needs at least one slide.")
    if len(slides) > 20:
        raise SpecError("At most 20 slides.")
    prs = Presentation()
    prs.slide_width, prs.slide_height = Inches(13.333), Inches(7.5)
    blank = prs.slide_layouts[6]

    s = prs.slides.add_slide(blank)
    s.background.fill.solid()
    s.background.fill.fore_color.rgb = _rgb(NAVY)
    logo = os.path.join(ASSETS, "logo-white.png")
    if os.path.exists(logo):
        s.shapes.add_picture(logo, Inches(0.8), Inches(0.8), height=Inches(0.7))
    _text(s, spec.get("title", BRAND_NAME), 0.8, 2.6, 11.5, 1.6, 40, "#FFFFFF", bold=True)
    _text(s, spec.get("subtitle", ""), 0.8, 4.2, 11.5, 1.0, 18, LIGHTBLUE)
    _text(s, DISCLAIMER, 0.8, 6.7, 11.5, 0.4, 11, "#8C8C8C")

    for i, sl in enumerate(slides, 1):
        s = prs.slides.add_slide(blank)
        bar = s.shapes.add_shape(1, 0, 0, prs.slide_width, Inches(0.12))
        bar.fill.solid()
        bar.fill.fore_color.rgb = _rgb(RED)
        bar.line.fill.background()
        _text(s, sl.get("title", ""), 0.5, 0.3, 12.3, 0.9, 26, NAVY, bold=True)
        has_chart = bool(sl.get("chart"))
        bullets = sl.get("bullets") or []
        table = sl.get("table")
        if has_chart:
            img = chart_png(sl["chart"])
            cw = 8.4 if bullets else 12.3
            pic = s.shapes.add_picture(io.BytesIO(img), Inches(0.5), Inches(1.35), width=Inches(cw))
            max_h = Inches(5.5)
            if pic.height > max_h:
                ratio = max_h / pic.height
                pic.height = max_h
                pic.width = int(pic.width * ratio)
        x0 = 9.1 if has_chart else 0.5
        w = 3.8 if has_chart else 12.3
        y = 1.4
        if bullets:
            tb = s.shapes.add_textbox(Inches(x0), Inches(y), Inches(w), Inches(4.5))
            tf = tb.text_frame
            tf.word_wrap = True
            for k, b in enumerate(bullets[:8]):
                p = tf.paragraphs[0] if k == 0 else tf.add_paragraph()
                p.text = f"• {b}"
                p.font.size = Pt(15 if has_chart else 18)
                p.font.color.rgb = _rgb(NAVY)
                p.space_after = Pt(8)
            y += 0.6 * min(len(bullets), 8) + 0.4
        if table and not has_chart:
            _table(s, table, x0, y, w)
        if sl.get("notes"):
            s.notes_slide.notes_text_frame.text = sl["notes"]
        _text(s, f"{DISCLAIMER}   |   {i + 1}", 0.5, 7.0, 12.3, 0.35, 9, "#8C8C8C")
    buf = io.BytesIO()
    prs.save(buf)
    return buf.getvalue()


def _text(slide, text, x, y, w, h, size, color, bold=False):
    if not text:
        return
    tb = slide.shapes.add_textbox(Inches(x), Inches(y), Inches(w), Inches(h))
    tf = tb.text_frame
    tf.word_wrap = True
    p = tf.paragraphs[0]
    p.text = str(text)
    p.font.size = Pt(size)
    p.font.bold = bold
    p.font.color.rgb = _rgb(color)


def _table(slide, table, x, y, w):
    cols = table.get("columns") or []
    rows = (table.get("rows") or [])[:15]
    if not cols:
        return
    shape = slide.shapes.add_table(len(rows) + 1, len(cols), Inches(x), Inches(y), Inches(w),
                                   Inches(0.35 * (len(rows) + 1)))
    t = shape.table
    for j, c in enumerate(cols):
        cell = t.cell(0, j)
        cell.text = str(c)
        cell.fill.solid()
        cell.fill.fore_color.rgb = _rgb(NAVY)
        para = cell.text_frame.paragraphs[0]
        para.font.color.rgb = _rgb("#FFFFFF")
        para.font.bold = True
        para.font.size = Pt(12)
    for i, r in enumerate(rows, 1):
        if isinstance(r, dict):
            r = [r.get(c) for c in cols]
        for j, v in enumerate(list(r)[:len(cols)]):
            cell = t.cell(i, j)
            cell.text = "" if v is None else str(v)
            cell.fill.solid()
            cell.fill.fore_color.rgb = _rgb(SURFACE if i % 2 else "#FFFFFF")
            cell.text_frame.paragraphs[0].font.size = Pt(11)
