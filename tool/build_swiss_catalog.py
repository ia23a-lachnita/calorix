#!/usr/bin/env python3
"""Builds the offline Swiss Food Composition Database 7.1 catalog asset.

Standard library only; run with: python3 -I tool/build_swiss_catalog.py
"""
import argparse
import hashlib
import json
import re
import sys
import zipfile
import xml.etree.ElementTree as ET
from pathlib import Path

VERSION = 'swiss-fcdb-7.1-v1'
SOURCE_NAME = 'Swiss Food Composition Database'
SOURCE_VERSION = '7.1'
SOURCE_URL = 'https://naehrwertdaten.ch'

DEFAULT_EN = '/home/agent-runner/.local/share/ravlo-alerts-dec22/swissdb/v7.1-en.xlsx'
DEFAULT_DE = '/home/agent-runner/.local/share/ravlo-alerts-dec22/swissdb/v7.1-de.xlsx'
DEFAULT_PORTIONS = 'tool/swiss_foods/portions.txt'
DEFAULT_COMBINATIONS = 'tool/swiss_foods/combinations.txt'
DEFAULT_OUT = 'assets/catalog/swiss_foods_v7_1.json'
DEFAULT_BUILTINS = 'lib/features/tier1/manual_nutrient_catalog_data.dart'

NS = '{http://schemas.openxmlformats.org/spreadsheetml/2006/main}'
REL_NS = '{http://schemas.openxmlformats.org/officeDocument/2006/relationships}'
PKG_REL_NS = '{http://schemas.openxmlformats.org/package/2006/relationships}'

# Section headings in portions.txt mapped to the picker's group headings.
SECTION_GROUPS = {
    'Bread with toppings': 'Bread with toppings',
    'Bread': 'Bread',
    'Toppings and spreads': 'Toppings',
    'Sandwiches and take-away': 'Sandwiches and take-away',
    'Pizza and savoury tarts': 'Dishes',
    'Dishes': 'Dishes',
    'Breakfast and dairy': 'Breakfast and dairy',
    'Sweet': 'Sweets and snacks',
    'Snacks': 'Sweets and snacks',
    'Fruit': 'Fruit',
    'Drinks': 'Drinks',
    'Built-in foods with portions': 'Basics',
}

GROUP_ORDER = [
    'Bread with toppings',
    'Bread',
    'Sandwiches and take-away',
    'Dishes',
    'Basics',
    'Breakfast and dairy',
    'Toppings',
    'Fruit',
    'Sweets and snacks',
    'Drinks',
]

UNKNOWN_TOKENS = {'', 'n.d.', 'k.a.', 'na', 'n/a', '-'}
ZERO_TOKENS = {'traces', 'trace', 'tr.', 'tr', 'spuren', 'sp.'}


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, 'rb') as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b''):
            digest.update(chunk)
    return digest.hexdigest()


def _first_sheet_path(archive):
    names = set(archive.namelist())
    if 'xl/workbook.xml' in names and 'xl/_rels/workbook.xml.rels' in names:
        workbook = ET.fromstring(archive.read('xl/workbook.xml'))
        sheet = workbook.find('.//' + NS + 'sheets/' + NS + 'sheet')
        if sheet is not None:
            rid = sheet.get(REL_NS + 'id')
            rels = ET.fromstring(archive.read('xl/_rels/workbook.xml.rels'))
            for rel in rels.findall(PKG_REL_NS + 'Relationship'):
                if rel.get('Id') == rid:
                    target = rel.get('Target', '')
                    if target.startswith('/'):
                        return target.lstrip('/')
                    if not target.startswith('xl/'):
                        target = 'xl/' + target
                    if target in names:
                        return target
    if 'xl/worksheets/sheet1.xml' in names:
        return 'xl/worksheets/sheet1.xml'
    raise ValueError('No first worksheet found')


def read_first_sheet(path):
    """Returns the rows of the first sheet as lists of trimmed strings."""
    with zipfile.ZipFile(path) as archive:
        shared = []
        if 'xl/sharedStrings.xml' in archive.namelist():
            root = ET.fromstring(archive.read('xl/sharedStrings.xml'))
            for item in root.findall(NS + 'si'):
                shared.append(''.join(t.text or '' for t in item.iter(NS + 't')))
        sheet = ET.fromstring(archive.read(_first_sheet_path(archive)))
    rows = []
    for row in sheet.findall('.//' + NS + 'sheetData/' + NS + 'row'):
        values = {}
        for cell in row.findall(NS + 'c'):
            ref = cell.get('r') or ''
            match = re.match(r'^([A-Z]+)', ref)
            column = match.group(1) if match else str(len(values) + 1)
            kind = cell.get('t')
            value = cell.find(NS + 'v')
            if kind == 's' and value is not None:
                text = shared[int(value.text)]
            elif kind == 'inlineStr':
                text = ''.join(t.text or '' for t in cell.iter(NS + 't'))
            elif value is not None:
                text = value.text or ''
            else:
                text = ''
            values[column] = text.strip()
        width = max((_column_index(column) for column in values), default=0)
        line = [''] * width
        for column, text in values.items():
            line[_column_index(column) - 1] = text
        rows.append(line)
    return rows


def _column_index(letters):
    value = 0
    for character in letters:
        value = value * 26 + (ord(character) - ord('A') + 1)
    return value


def _header(rows):
    # The header is the third row of the first sheet.
    if len(rows) < 3:
        raise ValueError('Worksheet has no header row')
    return {name: index for index, name in enumerate(rows[2]) if name}


def _cell(row, index):
    return row[index] if index < len(row) else ''


def parse_number(text):
    """None for unknown values, 0.0 for traces, otherwise a number."""
    cleaned = (text or '').strip()
    lowered = cleaned.lower()
    if lowered in UNKNOWN_TOKENS:
        return None
    if lowered in ZERO_TOKENS:
        return 0.0
    if cleaned.startswith('<') or cleaned.startswith('>'):
        # "<0.1" style values are below the detection limit and count as 0.
        return 0.0
    cleaned = cleaned.replace(',', '.')
    return float(cleaned)


def _compact(value):
    if value is None:
        return None
    if value == 0:
        return 0
    if float(value).is_integer():
        return int(value)
    return value


def _find_column(headers, names, required=True):
    for name in names:
        if name in headers:
            return headers[name]
    if required:
        raise ValueError('Missing column: ' + names[0])
    return None


def _split_synonyms(text):
    return [part.strip() for part in (text or '').split(';') if part.strip()]


def read_records(path, lang):
    """Reads one language file into {id: {name, synonyms, category, values}}."""
    rows = read_first_sheet(path)
    headers = _header(rows)
    id_col = _find_column(headers, ['ID'])
    name_col = _find_column(headers, ['Name'])
    syn_col = _find_column(headers, ['Synonyms', 'Synonyme'], required=False)
    cat_col = _find_column(headers, ['Category', 'Kategorie'])
    if lang == 'en':
        kcal_name = 'Energy, kilocalories (kcal)'
        fat_name = 'Fat, total (g)'
        carbs_name = 'Carbohydrates, available (g)'
        protein_name = 'Protein (g)'
    else:
        kcal_name = 'Energie, Kilokalorien (kcal)'
        fat_name = 'Fett, total (g)'
        carbs_name = 'Kohlenhydrate, verfügbar (g)'
        protein_name = 'Protein (g)'
    kcal_col = _find_column(headers, [kcal_name])
    fat_col = _find_column(headers, [fat_name])
    carbs_col = _find_column(headers, [carbs_name])
    protein_col = _find_column(headers, [protein_name])

    records = {}
    blank_rows = 0
    for row in rows[3:]:
        raw_id = _cell(row, id_col).strip()
        if not raw_id:
            blank_rows += 1
            continue
        if not raw_id.isdigit():
            raise ValueError('Invalid record id: ' + raw_id)
        if raw_id in records:
            raise ValueError('Duplicate record id: ' + raw_id)
        records[raw_id] = {
            'name': _cell(row, name_col),
            'synonyms': _split_synonyms(_cell(row, syn_col)) if syn_col is not None else [],
            'category': _cell(row, cat_col),
            'kcal': parse_number(_cell(row, kcal_col)),
            'f': parse_number(_cell(row, fat_col)),
            'c': parse_number(_cell(row, carbs_col)),
            'p': parse_number(_cell(row, protein_col)),
        }
    return records, blank_rows


def parse_portions(path, known_swiss_ids=None, known_builtin_ids=None):
    """Parses the hand-checked portion table."""
    rows = []
    section = None
    with open(path, encoding='utf-8') as handle:
        for line_number, raw in enumerate(handle, 1):
            line = raw.rstrip('\r\n').strip()
            if not line:
                continue
            if line.startswith('#'):
                match = re.match(r'^#\s*---\s*(.+?)\s*$', line)
                if match:
                    section = match.group(1)
                continue
            parts = line.split('|')
            if len(parts) < 4:
                raise ValueError('Malformed portion row %d: %s' % (line_number, line))
            raw_id = parts[0].strip()
            if not raw_id:
                raise ValueError('Missing id in portion row %d' % line_number)
            if raw_id.startswith('usda:'):
                if known_builtin_ids is not None and raw_id not in known_builtin_ids:
                    raise ValueError('Unknown built-in id: ' + raw_id)
                entry_id = raw_id
            else:
                entry_id = 'ch:' + raw_id
                if known_swiss_ids is not None and raw_id not in known_swiss_ids:
                    raise ValueError('Unknown Swiss id: ' + raw_id)
            en = parts[1].strip()
            de = parts[2].strip()
            portions = []
            first = None
            for token in parts[3].split(','):
                token = token.strip()
                if not token:
                    continue
                starred = token.startswith('*')
                if starred:
                    token = token[1:].strip()
                if '=' not in token:
                    raise ValueError('Malformed portion in row %d: %s' % (line_number, line))
                label, grams_text = token.rsplit('=', 1)
                grams = parse_number(grams_text)
                if grams is None:
                    raise ValueError('Malformed portion grams in row %d' % line_number)
                if starred:
                    if first is not None:
                        raise ValueError('Two default portions in row %d' % line_number)
                    first = len(portions)
                portions.append([label.strip(), _compact(grams)])
            if not portions:
                raise ValueError('No portions in row %d' % line_number)
            if first is None:
                first = 0
            role = parts[4].strip() if len(parts) > 4 else ''
            if role and role not in ('bread', 'topping'):
                raise ValueError('Unknown role in row %d: %s' % (line_number, role))
            hides = []
            if len(parts) > 5 and parts[5].strip():
                for item in parts[5].split(','):
                    item = item.strip()
                    if not item:
                        continue
                    hides.append(item if ':' in item else 'ch:' + item)
            group = SECTION_GROUPS.get(section, 'Basics')
            rows.append({
                'id': entry_id,
                'en': en,
                'de': de,
                'portions': portions,
                'first': first,
                'role': role,
                'hides': hides,
                'group': group,
            })
    return rows



def parse_combinations(path, known_ids):
    """Parses foods put together from single foods."""
    rows = []
    section = None
    seen = set()
    with open(path, encoding='utf-8') as handle:
        for line_number, raw in enumerate(handle, 1):
            line = raw.strip()
            if not line:
                continue
            if line.startswith('#'):
                match = re.match(r'^#\s*---\s*(.+?)\s*$', line)
                if match:
                    section = match.group(1)
                continue
            cells = [cell.strip() for cell in line.split('|')]
            if len(cells) not in (5, 6) or not all(cells[:5]):
                raise ValueError('Malformed combination row %d' % line_number)

            def full_id(value):
                value = value.strip()
                value = value if ':' in value else 'ch:' + value
                if value not in known_ids:
                    raise ValueError('Unknown id in combination row %d: %s' % (line_number, value))
                return value

            if cells[0] in seen:
                raise ValueError('Combination listed twice: ' + cells[0])
            seen.add(cells[0])
            parts = []
            for token in cells[4].split(','):
                part_id, grams_text = token.split('=')
                grams = parse_number(grams_text)
                if not grams or grams <= 0:
                    raise ValueError('Malformed grams in combination row %d' % line_number)
                parts.append([full_id(part_id), _compact(grams)])
            if len(parts) < 2:
                raise ValueError('A combination needs two parts, row %d' % line_number)
            rows.append({
                'id': 'mix:' + cells[0],
                'en': cells[1],
                'de': cells[2],
                'label': cells[3],
                'parts': parts,
                'hides': [full_id(item) for item in cells[5].split(',')] if len(cells) > 5 else [],
                'group': SECTION_GROUPS[section],
            })
    return rows


def builtin_ids(path):
    text = Path(path).read_text(encoding='utf-8')
    return set(re.findall(r'"id":\s*"(usda:\d+)"', text))


def build(en_path, de_path, portions_path, builtins_path=None, combinations_path=None):
    en_records, en_blank = read_records(en_path, 'en')
    de_records, de_blank = read_records(de_path, 'de')
    if set(en_records) != set(de_records):
        missing_de = sorted(set(en_records) - set(de_records))
        missing_en = sorted(set(de_records) - set(en_records))
        raise ValueError('English and German ids differ: %s %s' % (missing_de[:5], missing_en[:5]))

    records = []
    skipped_no_kcal = 0
    for raw_id in sorted(en_records, key=int):
        en = en_records[raw_id]
        de = de_records[raw_id]
        if en['kcal'] is None:
            skipped_no_kcal += 1
            continue
        syn = []
        for word in en['synonyms'] + de['synonyms']:
            if word not in syn:
                syn.append(word)
        category = en['category'].split('/')[0].strip() if en['category'] else ''
        records.append({
            'id': 'ch:' + raw_id,
            'en': en['name'],
            'de': de['name'],
            'syn': syn,
            'cat': category,
            'kcal': _compact(en['kcal']),
            'p': _compact(en['p']),
            'c': _compact(en['c']),
            'f': _compact(en['f']),
        })

    known_builtin = builtin_ids(builtins_path) if builtins_path and Path(builtins_path).exists() else None
    portions = parse_portions(
        portions_path,
        known_swiss_ids=set(en_records),
        known_builtin_ids=known_builtin,
    )

    known = {record['id'] for record in records} | (known_builtin or set())
    mixes = parse_combinations(combinations_path, known) if combinations_path else []

    payload = {
        'version': VERSION,
        'source': {
            'name': SOURCE_NAME,
            'version': SOURCE_VERSION,
            'url': SOURCE_URL,
            'sha256': {
                'en': sha256_file(en_path),
                'de': sha256_file(de_path),
            },
        },
        'records': records,
        'portions': portions,
        'mixes': mixes,
    }
    report = {
        'records': len(records),
        'skipped_without_kcal': skipped_no_kcal,
        'blank_rows_en': en_blank,
        'blank_rows_de': de_blank,
        'portions': len(portions),
        'mixes': len(mixes),
    }
    return payload, report


def main(argv=None):
    parser = argparse.ArgumentParser(description='Build the Swiss food catalog asset.')
    parser.add_argument('--en', default=DEFAULT_EN)
    parser.add_argument('--de', default=DEFAULT_DE)
    parser.add_argument('--portions', default=DEFAULT_PORTIONS)
    parser.add_argument('--combinations', default=DEFAULT_COMBINATIONS)
    parser.add_argument('--builtins', default=DEFAULT_BUILTINS)
    parser.add_argument('--out', default=DEFAULT_OUT)
    args = parser.parse_args(argv)

    payload, report = build(args.en, args.de, args.portions, args.builtins,
                            args.combinations)
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    text = json.dumps(payload, ensure_ascii=False, separators=(',', ':')) + '\n'
    out.write_text(text, encoding='utf-8')
    print('Wrote %s' % out)
    print('Records: %(records)d' % report)
    print('Skipped (no kcal): %(skipped_without_kcal)d' % report)
    print('Blank rows skipped: %(blank_rows_en)d en, %(blank_rows_de)d de' % report)
    print('Portion rows: %(portions)d' % report)
    print('Combinations: %(mixes)d' % report)
    print('Groups: ' + ', '.join(GROUP_ORDER))
    return 0


if __name__ == '__main__':
    sys.exit(main())
