"""Render the five German handbooks from GFM. Run from any working directory.

Requirements: Python 3.10+, Pandoc 3, ReportLab 4, PyMuPDF and DejaVu Sans/Mono.
  python sccm/docs/render.py
  python sccm/docs/render.py --out preview sccm/docs/Design.md
Use --base for a released or commit-pinned documentation URL, --fonts for
the DejaVu TTF directory. No repository checkout or network used at render time.
"""
import argparse
import json
import re
import subprocess
from html import escape
from pathlib import Path
from urllib.parse import quote, urljoin, urlsplit

import fitz
from reportlab.lib.colors import HexColor
from reportlab.lib.pagesizes import A4
from reportlab.lib.styles import ParagraphStyle
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.platypus import (
    BaseDocTemplate, CondPageBreak, Flowable, Frame, Image, KeepTogether, PageTemplate, Paragraph, Table, TableStyle,
)
from reportlab.platypus.tableofcontents import TableOfContents

DOCS = Path(__file__).resolve().parent
TITLES = {
    'Betrieb-Setup': 'Installation',
    'Betrieb-Operations': 'Betrieb',
    'Betrieb-Management': 'Verwaltung',
    'Betrieb-Client': 'Client Utilities',
    'Design': 'Architektur',
}
BASE = 'https://github.com/slawak/hpc-azure/blob/codex/hpc-sccm-packages/sccm/docs/'
W, H = A4
LEFT, TOP, BOTTOM = 45, 59, 52
WIDTH = W - 2 * LEFT
INK, NAVY, TEAL, MUTED = '#203648', '#10334F', '#006962', '#465F74'
LINE, PALE = '#CEDFE5', '#EFF5F7'


def fonts(directory):
    for name, suffix in [('Sans', ''), ('Bold', '-Bold'), ('Italic', '-Oblique'),
                         ('BI', '-BoldOblique'), ('Mono', 'Mono')]:
        pdfmetrics.registerFont(TTFont(name, str(directory / f'DejaVuSans{suffix}.ttf')))
    pdfmetrics.registerFontFamily('Sans', normal='Sans', bold='Bold', italic='Italic', boldItalic='BI')
    for font in ['Mono', 'Bold']:
        pdfmetrics.registerFontFamily(font, normal=font, bold=font, italic=font, boldItalic=font)


def style(size=10.4, font='Sans', color=INK, **options):
    return ParagraphStyle(
        'body', fontName=font, textColor=HexColor(color), fontSize=size,
        leading=size * 1.4, allowOrphans=0, allowWidows=0, **options,
    )


class Code(Flowable):
    """Wrap with a gutter mark and keep short command sequences together."""
    size, leading, padding = 8.6, 12, 9

    def __init__(self, rows):
        super().__init__()
        self.rows = rows
        self.spaceAfter = 9

    @classmethod
    def from_text(cls, source):
        columns = int((WIDTH - 36) / pdfmetrics.stringWidth('0', 'Mono', cls.size))
        rows = []
        for line in source.expandtabs(4).splitlines():
            continuation = False
            while len(line) > columns:
                cut = line.rfind(' ', columns // 2, columns)
                cut = cut + 1 if cut >= 0 else columns
                rows.append((continuation, line[:cut]))
                line, continuation = line[cut:], True
            rows.append((continuation, line))
        return cls(rows)

    def wrap(self, width, height):
        return width, len(self.rows) * self.leading + 2 * self.padding

    def split(self, width, height):
        n = min(len(self.rows)-4, int((height-2*self.padding) // self.leading))
        if n < 4 or len(self.rows) <= 12:
            return []
        return [Code(self.rows[:n]), Code(self.rows[n:])]

    def draw(self):
        canvas = self.canv
        size = len(self.rows)*self.leading + 2*self.padding
        canvas.setFillColor(HexColor(PALE))
        canvas.rect(0, 0, WIDTH, size, stroke=0, fill=1)
        canvas.setFillColor(HexColor(TEAL))
        canvas.rect(0, 0, 2, size, stroke=0, fill=1)
        canvas.setFont('Mono', self.size)
        y = size - self.padding - self.size
        for continuation, line in self.rows:
            if continuation:
                canvas.setFillColor(HexColor(TEAL))
                canvas.drawString(6, y, '↳')
            canvas.setFillColor(HexColor(MUTED if line.lstrip().startswith('#') else NAVY))
            canvas.drawString(18, y, line)
            y -= self.leading


class Handbook(BaseDocTemplate):
    def __init__(self, output, source, base):
        self.label = TITLES.get(source.stem, source.stem)
        self.source = source
        self.url = urljoin(base.rstrip('/')+'/', source.name)
        self.contents = TableOfContents()
        self.contents.levelStyles = [style(9.8, color=NAVY, spaceBefore=4, rightIndent=26)]
        self.contents.dotsMinLevel = 0
        super().__init__(str(output), pagesize=A4, title='HPC Pack 2019 · '+self.label,
                         author='HPC Pack 2019 | Configuration Manager')
        frame = Frame(LEFT, BOTTOM, WIDTH, H-TOP-BOTTOM, leftPadding=0, rightPadding=0,
                      topPadding=0, bottomPadding=0)
        self.addPageTemplates(PageTemplate('body', frames=[frame], onPage=self.decorate))

    def decorate(self, canvas, document):
        canvas.saveState()
        canvas.setStrokeColor(HexColor(LINE))
        canvas.setLineWidth(0.7)
        for y in [H-42, 38]:
            canvas.line(LEFT, y, W-LEFT, y)
        canvas.setFillColor(HexColor(TEAL))
        canvas.rect(LEFT, H-42, 56, 2, stroke=0, fill=1)
        canvas.setFont('Bold', 9)
        canvas.drawString(LEFT, H-32, 'HPC PACK 2019   /   8364')
        canvas.setFillColor(HexColor(NAVY))
        canvas.drawRightString(W-LEFT, H-32, 'Configuration Manager   ·   '+self.label)
        canvas.setFont('Sans', 8.3)
        canvas.setFillColor(HexColor(TEAL))
        canvas.drawString(LEFT, 23, 'Markdown-Quelle auf GitHub')
        canvas.linkURL(self.url, (LEFT, 18, LEFT+129, 34), relative=0)
        canvas.setFillColor(HexColor(MUTED))
        canvas.drawRightString(W-LEFT, 23, f'Seite {document.page}')
        canvas.restoreState()

    def afterFlowable(self, flowable):
        if not hasattr(flowable, 'heading'):
            return
        level, key = flowable.heading
        title = flowable.getPlainText()
        self.canv.bookmarkHorizontalAbsolute(key, self.frame._y + flowable.height + 12)
        self.canv.addOutlineEntry(title, key, level=min(level-1, 2))
        if level == 2:
            self.notify('TOCEntry', (0, escape(title), self.page, key))

    def inline(self, tokens, size, dark=False):
        result = []
        for item in tokens:
            kind, data = item['t'], item.get('c')
            if kind == 'Str':
                result.append(escape(data, quote=False))
            elif kind in ('Space', 'SoftBreak'):
                result.append(' ')
            elif kind == 'LineBreak':
                result.append('<br/>')
            elif kind in ('Strong', 'Emph', 'Strikeout'):
                tag = {'Strong':'b', 'Emph':'i', 'Strikeout':'strike'}[kind]
                result.append(f'<{tag}>{self.inline(data,size,dark)}</{tag}>')
            elif kind == 'Code':
                result.append(f'<font name="Mono" size="{size*0.91:.2f}">{escape(data[1])}</font>')
            elif kind == 'Link':
                label = self.inline(data[1], size, dark)
                target = urljoin(self.url, data[2][0])
                if urlsplit(target).scheme != 'https':
                    raise ValueError(f'Unsupported URL {target}')
                href = escape(quote(target, safe=":/?#[]@!$&'()*+,;=%"))
                color = '#FFFFFF' if dark else TEAL
                result.append(f'<link color="{color}" href="{href}"><u>{label}</u></link>')
            elif kind == 'RawInline' and re.fullmatch(r'<br\s*/?>', data[1], re.I):
                result.append('<br/>')
            else:
                raise ValueError(f'Unsupported GFM inline {item!r}')
        return ''.join(result)

    def table(self, data):
        # Pandoc 3: header rows and body rows. GFM tables have no row or column spans.
        rows = list(data[3][1])
        for body in data[4]:
            rows.extend(body[2] + body[3])
        cells = []
        count = len(data[2])
        size = 9.4 if count <= 3 else 8.8
        for index, row in enumerate(rows):
            formatted = []
            for cell in row[1]:
                content = '<br/>'.join(self.inline(piece['c'], size, not index) for piece in cell[4])
                face = style(size, 'Bold', '#FFFFFF') if not index else style(size)
                formatted.append(Paragraph(content, face))
            cells.append(formatted)
        # Distribute space by typical cell length, with a minimum share for short columns.
        weights = []
        for col in zip(*cells):
            lengths = [len(c.getPlainText()) for c in col]
            weights.append((sum(lengths)/len(lengths) + 10) ** 0.53)
        widths = [WIDTH*(0.30/count + 0.70*weight/sum(weights)) for weight in weights]
        look = TableStyle([
            ('BACKGROUND',(0,0),(-1,0),HexColor(NAVY)),
            ('ROWBACKGROUNDS',(0,1),(-1,-1),[HexColor(PALE),HexColor('#FBFCFD')]),
            ('LINEBELOW',(0,1),(-1,-1),0.45,HexColor(LINE)),
            ('VALIGN',(0,0),(-1,-1),'TOP'),
            ('TOPPADDING',(0,0),(-1,-1),5), ('BOTTOMPADDING',(0,0),(-1,-1),5),
        ])
        return Table(cells, colWidths=widths, style=look, repeatRows=1, spaceAfter=10)

    def blocks(self, blocks, indent=0):
        with_toc = sum(b['t']=='Header' and b['c'][0]==2 for b in blocks) >= 3
        for index, block in enumerate(blocks):
            kind, data = block['t'], block.get('c')
            if kind == 'Header':
                level, attr, title = data
                if level == 2 and with_toc:
                    yield Paragraph('Inhalt', style(14, 'Bold', TEAL, keepWithNext=True, spaceBefore=10))
                    yield self.contents
                    with_toc = False
                size = {1:22, 2:15, 3:12}.get(level, 11)
                keep = True
                needed = 98 if level==2 else 76
                # Large tables should start below their heading and flow onto the
                # next page. Keep at least the column headings and first row.
                if index + 1 < len(blocks) and blocks[index+1]['t']=='Table':
                    table = self.table(blocks[index+1]['c'])
                    if table.wrap(WIDTH, H-TOP-BOTTOM)[1] > 315:
                        keep = False
                        needed += sum(table._rowHeights[:2])
                if level > 1:
                    yield CondPageBreak(needed)
                label = self.inline(title, size)
                heading = Paragraph(label, style(size, 'Bold', TEAL if level==2 else NAVY,
                                    keepWithNext=keep, spaceBefore=10, spaceAfter=6))
                heading.heading = (level, attr[0] or f'section-{index}')
                yield heading
            elif kind in ('Plain', 'Para'):
                if len(data)==1 and data[0]['t']=='Image':
                    name = data[0]['c'][2][0]
                    file = (self.source.parent / name).resolve()
                    if file.parent != self.source.parent or file.suffix.lower() != '.png':
                        raise ValueError(f'Expected a local PNG in the source directory: {name}')
                    image = Image(str(file))
                    image._restrictSize(WIDTH, H-TOP-BOTTOM-70)
                    yield image
                else:
                    yield Paragraph(self.inline(data, 10.4), style(
                        leftIndent=indent, spaceAfter=7, bulletIndent=indent-17,
                        bulletFontName='Bold', bulletFontSize=9.4, bulletColor=HexColor(TEAL)))
            elif kind in ('BulletList', 'OrderedList'):
                numbered = kind == 'OrderedList'
                start, items = (data[0][0], data[1]) if numbered else (1, data)
                for number, item in enumerate(items, start):
                    parts = list(self.blocks(item, indent+20))
                    parts[0].bulletText = f'{number}.' if numbered else '•'
                    yield from parts
            elif kind == 'Table':
                yield self.table(data)
            elif kind == 'CodeBlock':
                yield Code.from_text(data[1])
            elif kind == 'BlockQuote':
                yield from self.blocks(data, indent+18)
            elif kind == 'HorizontalRule':
                yield CondPageBreak(90)
            else:
                raise ValueError(f'Unsupported GFM block {kind}')


def render(source, destination, base):
    raw = subprocess.check_output(['pandoc', '--from=gfm', '--to=json', str(source)])
    blocks = json.loads(raw)['blocks']
    if not blocks or blocks[0]['t'] != 'Header' or blocks[0]['c'][0] != 1:
        raise ValueError('The document must begin with a level one heading.')
    output = (destination or source.parent) / source.with_suffix('.pdf').name
    output.parent.mkdir(parents=True, exist_ok=True)
    doc = Handbook(output, source, base)
    story = list(doc.blocks(blocks))
    # Keep a short concluding section intact, especially commands followed by
    # their acceptance criteria. Longer sections can still break between pages.
    last = max(i for i, part in enumerate(story) if hasattr(part, 'heading'))
    if last and len(story)-last <= 8 and source.stem != 'Betrieb-Management':
        story[last:] = [KeepTogether(story[last:])]
    doc.multiBuild(story)
    with fitz.open(output) as pdf:
        links = 0
        for page in pdf:
            area = fitz.Rect(LEFT-1, TOP-4, W-LEFT+1, H-BOTTOM+4)
            if not page.get_text(clip=area).strip():
                raise ValueError(f'Empty body in {output} page {page.number+1}')
            for word in page.get_text('words'):
                if word[0] < LEFT-3 or word[2] > W-LEFT+3:
                    raise ValueError(f'Text outside margins in {output} page {page.number+1}: {word[4]}')
            links += len(page.get_links())
        print(f'{output} | {len(pdf)} pages | {links} link areas')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('sources', type=Path, nargs='*')
    parser.add_argument('--out', type=Path)
    parser.add_argument('--base', default=BASE)
    parser.add_argument('--fonts', type=Path, default=Path('/usr/share/fonts/truetype/dejavu'))
    args = parser.parse_args()
    fonts(args.fonts)
    for path in args.sources or [DOCS / f'{name}.md' for name in TITLES]:
        render(path.resolve(), args.out, args.base)


if __name__ == '__main__':
    main()
