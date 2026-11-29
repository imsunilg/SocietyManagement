"""A small dependency-free PDF writer, enough for payment receipts, reports and sample documents."""
from datetime import datetime

A4 = (595.28, 841.89)
TEAL = (0.043, 0.431, 0.373)
WHITE = (1, 1, 1)
INK = (0.07, 0.12, 0.17)
MUTED = (0.36, 0.43, 0.49)
LINE = (0.87, 0.90, 0.93)
MARGIN = 45

# Helvetica advance widths (per 1000 units) for the characters that differ notably from the average
_NARROW = {c: 278 for c in " .,:;!|/\\ft[]I"} | {c: 222 for c in "ijl'"} | {"r": 333, "-": 333, "(": 333, ")": 333}
_WIDE = {"m": 833, "w": 722, "M": 833, "W": 944} | {c: 667 for c in "ABEKPSVXYCDHNRUGOQ"}


def text_width(text, size, bold=False):
    units = sum(_NARROW.get(c) or _WIDE.get(c) or 556 for c in text)
    return units * size / 1000 * (1.06 if bold else 1)


def wrap(text, width, size, bold=False):
    lines, current = [], ""
    for word in str(text).split():
        candidate = f"{current} {word}".strip()
        if text_width(candidate, size, bold) <= width:
            current = candidate
            continue
        if current:
            lines.append(current)
        while text_width(word, size, bold) > width and len(word) > 1:
            cut = len(word)
            while cut > 1 and text_width(word[:cut], size, bold) > width:
                cut -= 1
            lines.append(word[:cut])
            word = word[cut:]
        current = word
    lines.append(current)
    return lines or [""]


def _escape(text):
    raw = str(text).replace("₹", "Rs ").encode("cp1252", "replace")
    return raw.replace(b"\\", b"\\\\").replace(b"(", b"\\(").replace(b")", b"\\)").replace(b"\r", b" ").replace(b"\n", b" ")


class Document:
    def __init__(self, landscape=False):
        self.width, self.height = (A4[1], A4[0]) if landscape else A4
        self.pages = []
        self.new_page()

    @property
    def inner(self):
        return self.width - 2 * MARGIN

    def new_page(self):
        self.pages.append([])
        self.y = self.height - MARGIN

    def ensure(self, height):
        if self.y - height < MARGIN:
            self.new_page()
            return True
        return False

    def space(self, height):
        self.y -= height

    def _text(self, x, y, text, size, bold, color):
        font = b"/F2" if bold else b"/F1"
        self.pages[-1].append(b"BT %s %.1f Tf %.3f %.3f %.3f rg %.2f %.2f Td (%s) Tj ET"
                              % (font, size, *color, x, y, _escape(text)))

    def _rect(self, x, y, w, h, color, fill=True):
        op = b"rg %.2f %.2f %.2f %.2f re f" if fill else b"RG 0.6 w %.2f %.2f %.2f %.2f re S"
        self.pages[-1].append(b"%.3f %.3f %.3f " % color + op % (x, y, w, h))

    def text(self, text, size=10.5, bold=False, color=INK, align="left"):
        for line in wrap(text, self.inner, size, bold):
            self.ensure(size * 1.45)
            self.y -= size * 1.45
            x = MARGIN if align == "left" else (self.width - text_width(line, size, bold)) / 2
            self._text(x, self.y + size * 0.3, line, size, bold, color)

    def table(self, rows, widths=None, header=True, size=9.5):
        if not rows:
            return
        widths = widths or [1] * len(rows[0])
        scale = self.inner / sum(widths)
        widths = [w * scale for w in widths]

        def draw(row, is_header):
            cells = [wrap("" if v is None else v, w - 12, size, is_header) for v, w in zip(row, widths)]
            height = max(len(c) for c in cells) * size * 1.35 + 9
            x = MARGIN
            for cell, w in zip(cells, widths):
                if is_header:
                    self._rect(x, self.y - height, w, height, TEAL)
                self._rect(x, self.y - height, w, height, LINE, fill=False)
                for n, line in enumerate(cell):
                    self._text(x + 6, self.y - 5 - size - n * size * 1.35 + 1.5, line, size, is_header, WHITE if is_header else INK)
                x += w
            self.y -= height

        def height_of(row):
            return max(len(wrap("" if v is None else v, w - 12, size)) for v, w in zip(row, widths)) * size * 1.35 + 9

        for index, row in enumerate(rows):
            if self.ensure(height_of(row)) and header and index:
                draw(rows[0], True)
            draw(row, header and index == 0)

    def render(self):
        objects = [None, None,
                   b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
                   b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>"]
        kids = []
        for number, operations in enumerate(self.pages, start=1):
            self.pages, saved = [operations], self.pages
            label = f"SocietyConnect  |  Page {number} of {len(saved)}"
            footer_start = len(operations)
            self._text(MARGIN, 24, label, 8, False, MUTED)
            stream = b"\n".join(operations)
            del operations[footer_start:]
            self.pages = saved
            objects.append(b"<< /Length %d >>\nstream\n%s\nendstream" % (len(stream), stream))
            content = len(objects)
            objects.append(b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %.2f %.2f] /Contents %d 0 R "
                           b"/Resources << /Font << /F1 3 0 R /F2 4 0 R >> >> >>" % (self.width, self.height, content))
            kids.append(b"%d 0 R" % len(objects))
        objects[0] = b"<< /Type /Catalog /Pages 2 0 R >>"
        objects[1] = b"<< /Type /Pages /Kids [%s] /Count %d >>" % (b" ".join(kids), len(kids))

        out = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
        offsets = []
        for number, body in enumerate(objects, start=1):
            offsets.append(len(out))
            out += b"%d 0 obj\n%s\nendobj\n" % (number, body)
        xref = len(out)
        out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objects) + 1)
        out += b"".join(b"%010d 00000 n \n" % o for o in offsets)
        out += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF" % (len(objects) + 1, xref)
        return bytes(out)


def money(value):
    # Indian digit grouping; "Rs" because the built-in PDF fonts have no rupee glyph
    number = f"{float(value or 0):.2f}"
    sign, number = ("-", number[1:]) if number.startswith("-") else ("", number)
    whole, fraction = number.split(".")
    if len(whole) > 3:
        head, tail = whole[:-3], whole[-3:]
        groups = []
        while len(head) > 2:
            groups.insert(0, head[-2:])
            head = head[:-2]
        whole = ",".join(([head] if head else []) + groups + [tail])
    return f"Rs {sign}{whole}.{fraction}"


def day(value):
    try:
        return datetime.fromisoformat(str(value)).strftime("%d %b %Y")
    except ValueError:
        return str(value or "")


def simple(title, lines):
    doc = Document()
    doc.text(title, 18, True)
    doc.space(8)
    for line in lines:
        doc.text(line)
        doc.space(4)
    return doc.render()


def receipt(data):
    society = data["society"]
    address = ", ".join(str(v) for v in (society.get("address"), society.get("city"), society.get("pincode")) if v)
    doc = Document()
    doc.text(society["name"], 18, True, align="center")
    doc.text(address, color=MUTED, align="center")
    if society.get("registration_no"):
        doc.text(f"Registration no. {society['registration_no']}", color=MUTED, align="center")
    doc.space(22)
    doc.text("Payment receipt", 14, True)
    doc.space(6)
    doc.table([["Receipt no.", data["receipt_no"]], ["Date", day(data["paid_at"])], ["Flat", data["flat_no"]],
               ["Received from", data.get("paid_by") or "-"], ["Payment method", data["method"].replace("_", " ").title()],
               ["Reference", data.get("reference_no") or "-"], ["Amount received", money(data["amount"])]],
              widths=[3, 8], header=False, size=10.5)
    if data["allocations"]:
        doc.space(14)
        doc.text("Adjusted against", 12, True)
        doc.space(4)
        doc.table([["Bill no.", "Month", "Amount"]] + [[a["bill_no"], a["period"], money(a["amount"])] for a in data["allocations"]],
                  widths=[5, 3, 3])
    used = sum(a["amount"] for a in data["allocations"])
    if data["amount"] - used > 0.009:
        doc.space(6)
        doc.text(f"Advance credit carried forward: {money(data['amount'] - used)}", bold=True)
    doc.space(30)
    doc.text("This is a computer generated receipt and does not need a signature.", 9, color=MUTED)
    return doc.render()


def report(title, subtitle, columns, rows, summary):
    formats = {"money": money, "date": day, "datetime": lambda v: str(v or "")[:16].replace("T", " ")}
    doc = Document(landscape=True)
    doc.text(title, 17, True)
    doc.text(subtitle, color=MUTED)
    doc.space(10)
    if summary:
        doc.text("    ".join(f"{k}: {v if k in ('Flats', 'People inside') else money(v)}" for k, v in summary.items()), 11, True)
        doc.space(8)
    body = [[c["label"] for c in columns]]
    for row in rows:
        body.append([formats.get(c["type"], str)(row.get(c["key"])) if row.get(c["key"]) is not None else "-" for c in columns])
    if rows:
        doc.table(body)
    else:
        doc.text("No data for this period.")
    return doc.render()
