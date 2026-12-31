#!/usr/bin/env python3
"""Tests for tool/build_swiss_catalog.py with a tiny generated xlsx."""
import hashlib
import json
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_swiss_catalog as builder  # noqa: E402


def _column(index):
    letters = ''
    index += 1
    while index:
        index, remainder = divmod(index - 1, 26)
        letters = chr(65 + remainder) + letters
    return letters


def _sheet_xml(rows):
    out = ['<?xml version="1.0" encoding="UTF-8"?>',
           '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">',
           '<sheetData>']
    for row_index, row in enumerate(rows, 1):
        out.append('<row r="%d">' % row_index)
        for col_index, value in enumerate(row):
            if value is None or value == '':
                continue
            ref = '%s%d' % (_column(col_index), row_index)
            if isinstance(value, (int, float)):
                out.append('<c r="%s"><v>%s</v></c>' % (ref, value))
            else:
                out.append('<c r="%s" t="inlineStr"><is><t>%s</t></is></c>'
                           % (ref, str(value).replace('&', '&amp;').replace('<', '&lt;')))
        out.append('</row>')
    out.extend(['</sheetData>', '</worksheet>'])
    return ''.join(out)


def write_xlsx(path, rows):
    with zipfile.ZipFile(path, 'w', zipfile.ZIP_DEFLATED) as archive:
        archive.writestr('[Content_Types].xml',
                         '<?xml version="1.0" encoding="UTF-8"?>'
                         '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
                         '<Default Extension="xml" ContentType="application/xml"/></Types>')
        archive.writestr('xl/workbook.xml',
                          '<?xml version="1.0" encoding="UTF-8"?>'
                          '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
                          'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
                          '<sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>')
        archive.writestr('xl/_rels/workbook.xml.rels',
                          '<?xml version="1.0" encoding="UTF-8"?>'
                          '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
                          '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" '
                          'Target="worksheets/sheet1.xml"/></Relationships>')
        archive.writestr('xl/worksheets/sheet1.xml', _sheet_xml(rows))


EN_HEADER = [
    'Name', 'ID', 'Energy, kilocalories (kcal)', 'Fat, total (g)',
    'Carbohydrates, available (g)', 'Protein (g)', 'Synonyms', 'Category',
]
DE_HEADER = [
    'ID', 'Name', 'Synonyme', 'Kategorie', 'Protein (g)',
    'Kohlenhydrate, verfügbar (g)', 'Fett, total (g)',
    'Energie, Kilokalorien (kcal)',
]


def en_row(raw_id, name, kcal, fat, carbs, protein, syn='', cat='Cat/Sub'):
    return [name, raw_id, kcal, fat, carbs, protein, syn, cat]


def de_row(raw_id, name, syn, cat, protein, carbs, fat, kcal):
    return [raw_id, name, syn, cat, protein, carbs, fat, kcal]


class BuildSwissCatalogTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        en_rows = [
            ['Swiss food composition database'],
            [],
            EN_HEADER,
            en_row('1000', 'Bread', 250, 'tr.', '44,5', 9, 'Loaf', 'Bread, flakes and breakfast cereals/Bread'),
            en_row('829', 'Dark bread', 234, '<0.1', 'n.d.', 10, '', 'Bread/Crumb'),
            en_row('50', 'No energy', '', '1', '2', '3', '', 'Misc'),
        ]
        de_rows = [
            ['Schweizer Nährwertdatenbank'],
            [],
            DE_HEADER,
            de_row('829', 'Ruchbrot', 'Schwarzbrot;Graubrot', 'Brote/Brotwaren', '10', 'k.A.', 'Sp.', 234),
            de_row('1000', 'Brot', 'Brotlaib', 'Brote/Brotwaren', '9', '44.5', 'tr.', 250),
            de_row('50', 'Ohne Energie', '', 'Verschiedenes', '3', '2', '1', 'n.d.'),
        ]
        self.en = self.root / 'en.xlsx'
        self.de = self.root / 'de.xlsx'
        write_xlsx(self.en, en_rows)
        write_xlsx(self.de, de_rows)
        self.portions = self.root / 'portions.txt'
        self.portions.write_text(
            '# header\n'
            '# --- Bread\n'
            '829|Dark bread|Ruchbrot|1 thin slice=30,*1 slice=45|bread\n'
            '1000|Bread|Brot|*1 slice=40|bread\n'
            '# --- Toppings and spreads\n'
            'usda:1|Butter|Butter|thin layer=5,*1 layer=10|topping|829\n',
            encoding='utf-8')
        self.combinations = self.root / 'combinations.txt'
        self.combinations.write_text(
            '# --- Bread with toppings\n'
            'butter|Bread with butter|Butterbrot|1 slice|829=45,usda:1=10|1000\n',
            encoding='utf-8')
        self.builtins = self.root / 'builtins.dart'
        self.builtins.write_text(
            'const manualFoodCatalogRawJson = r"""{"version":"x","records":[{"id": "usda:1"}]}""";',
            encoding='utf-8')
    def tearDown(self):
        self.tmp.cleanup()

    def test_builds_compact_deterministic_catalog(self):
        payload, report = builder.build(
            str(self.en), str(self.de), str(self.portions), str(self.builtins))
        self.assertEqual(payload['version'], 'swiss-fcdb-7.1-v1')
        self.assertEqual(payload['source']['url'], 'https://naehrwertdaten.ch')
        self.assertEqual(payload['source']['sha256']['en'],
                         hashlib.sha256(self.en.read_bytes()).hexdigest())
        self.assertEqual(payload['source']['sha256']['de'],
                         hashlib.sha256(self.de.read_bytes()).hexdigest())
        # Numeric id order and the row without kcal skipped.
        self.assertEqual([r['id'] for r in payload['records']], ['ch:829', 'ch:1000'])
        self.assertEqual(report['records'], 2)
        self.assertEqual(report['skipped_without_kcal'], 1)
        self.assertEqual(report['portions'], 3)

        dark = payload['records'][0]
        self.assertEqual(dark['en'], 'Dark bread')
        self.assertEqual(dark['de'], 'Ruchbrot')
        # Synonyms of both languages, deduplicated in order.
        self.assertEqual(dark['syn'], ['Schwarzbrot', 'Graubrot'])
        self.assertEqual(dark['cat'], 'Bread')
        self.assertEqual(dark['kcal'], 234)
        # traces, <0.1 and empty all differ: 0, 0, None.
        self.assertEqual(dark['p'], 10)
        self.assertEqual(dark['c'], None)
        self.assertEqual(dark['f'], 0)
        bread = payload['records'][1]
        self.assertEqual(bread['f'], 0)
        self.assertEqual(bread['c'], 44.5)
        self.assertEqual(bread['syn'], ['Loaf', 'Brotlaib'])

        text = json.dumps(payload, ensure_ascii=False, separators=(',', ':')) + '\n'
        again, _ = builder.build(
            str(self.en), str(self.de), str(self.portions), str(self.builtins))
        self.assertEqual(text, json.dumps(again, ensure_ascii=False, separators=(',', ':')) + '\n')

    def test_portion_rows_keep_file_order_and_fields(self):
        payload, _ = builder.build(
            str(self.en), str(self.de), str(self.portions), str(self.builtins))
        rows = payload['portions']
        self.assertEqual([r['id'] for r in rows], ['ch:829', 'ch:1000', 'usda:1'])
        self.assertEqual(rows[0]['portions'], [['1 thin slice', 30], ['1 slice', 45]])
        self.assertEqual(rows[0]['first'], 1)
        self.assertEqual(rows[0]['role'], 'bread')
        self.assertEqual(rows[0]['hides'], [])
        self.assertEqual(rows[0]['group'], 'Bread')
        self.assertEqual(rows[2]['hides'], ['ch:829'])
        self.assertEqual(rows[2]['role'], 'topping')
        self.assertEqual(rows[2]['group'], 'Toppings')

    def test_unknown_portion_id_fails(self):
        self.portions.write_text('9999|Missing|Fehlt|*1 piece=10|\n', encoding='utf-8')
        with self.assertRaises(ValueError):
            builder.build(
                str(self.en), str(self.de), str(self.portions), str(self.builtins))

    def test_unknown_builtin_id_fails(self):
        self.portions.write_text('usda:999|Missing|Fehlt|*1 piece=10|\n', encoding='utf-8')
        with self.assertRaises(ValueError):
            builder.build(
                str(self.en), str(self.de), str(self.portions), str(self.builtins))

    def test_combinations_keep_parts_and_hidden_ids(self):
        def mixes():
            payload, _ = builder.build(
                str(self.en), str(self.de), str(self.portions), str(self.builtins),
                str(self.combinations))
            return payload['mixes']

        self.assertEqual(mixes(), [{
            'id': 'mix:butter',
            'en': 'Bread with butter',
            'de': 'Butterbrot',
            'label': '1 slice',
            'parts': [['ch:829', 45], ['usda:1', 10]],
            'hides': ['ch:1000'],
            'group': 'Bread with toppings',
        }])
        for row in ['a|B|C|1 slice|829=45', 'a|B|C|1 slice|829=45,9=1',
                    'a|B|C|1 slice|829=45,usda:1=0', 'a|B|C|829=45,usda:1=5']:
            self.combinations.write_text(
                '# --- Bread with toppings\n' + row + '\n', encoding='utf-8')
            with self.assertRaises(ValueError, msg=row):
                mixes()

    def test_cli_writes_json(self):
        out = self.root / 'out.json'
        code = builder.main([
            '--en', str(self.en), '--de', str(self.de),
            '--portions', str(self.portions), '--builtins', str(self.builtins),
            '--combinations', str(self.combinations),
            '--out', str(out),
        ])
        self.assertEqual(code, 0)
        data = json.loads(out.read_text(encoding='utf-8'))
        self.assertEqual(data['version'], 'swiss-fcdb-7.1-v1')
        raw = out.read_text(encoding='utf-8')
        self.assertNotIn('\n  ', raw)
        self.assertTrue(raw.endswith('\n'))

    def test_missing_header_column_fails(self):
        write_xlsx(self.en, [['t'], [], ['ID', 'Name']])
        with self.assertRaises(ValueError):
            builder.read_records(str(self.en), 'en')


if __name__ == '__main__':
    unittest.main()

