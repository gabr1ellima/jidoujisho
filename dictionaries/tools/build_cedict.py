#!/usr/bin/env python3
"""Build a Linguify Chinese→English dictionary (Yomichan term bank v3, plain
text) from CC-CEDICT. Both simplified and traditional headwords; the reading
is pinyin with tone marks. Ranked by wordfreq (zh) when available.

Usage: build_cedict.py --input cedict_ts.u8 --out out/
Source: CC-CEDICT (MDBG), CC BY-SA 4.0.
"""
import argparse, json, os, re, zipfile
from datetime import date

TONES = {'a': 'āáǎàa', 'e': 'ēéěèe', 'i': 'īíǐìi', 'o': 'ōóǒòo', 'u': 'ūúǔùu', 'ü': 'ǖǘǚǜü'}


def syllable(s):
    m = re.match(r'^([a-zü:]+)([1-5])$', s, re.I)
    if not m:
        return s.replace('u:', 'ü')
    base, tone = m.group(1).replace('u:', 'ü').replace('v', 'ü'), int(m.group(2))
    low = base.lower()
    if 'a' in low: i = low.index('a')
    elif 'e' in low: i = low.index('e')
    elif 'ou' in low: i = low.index('o')
    else:
        i = max((low.rfind(c) for c in 'iouü'), default=-1)
        if i < 0:
            return base
    ch = low[i]
    mark = TONES[ch][tone - 1]
    if base[i].isupper():
        mark = mark.upper()
    return base[:i] + mark + base[i + 1:]


def pinyin(p):
    return ' '.join(syllable(s) for s in p.split())


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--input', required=True)
    ap.add_argument('--out', required=True)
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    try:
        from wordfreq import zipf_frequency
        zipf_frequency('学习', 'zh')
        freq = lambda w: zipf_frequency(w, 'zh')
    except Exception:
        freq = lambda w: 0.0
    rx = re.compile(r'^(\S+) (\S+) \[([^\]]*)\] /(.*)/\s*$')
    rows, seen = [], set()
    for line in open(a.input, encoding='utf-8'):
        if line.startswith('#'):
            continue
        m = rx.match(line)
        if not m:
            continue
        trad, simp, py, defs = m.groups()
        senses = [d.strip() for d in defs.split('/') if d.strip()]
        tags = []
        if all(d.startswith(('variant of', 'old variant of', 'see ')) for d in senses):
            tags.append('variante')
        clean = []
        for d in senses:
            if d.startswith('CL:'):
                d = 'classificador: ' + re.sub(r'\[([^\]]+)\]', lambda mm: f' ({pinyin(mm.group(1))})', d[3:])
            d = re.sub(r'\[([^\]]+)\]', lambda mm: f' ({pinyin(mm.group(1))})', d)
            clean.append(d)
        reading = pinyin(py)
        if trad != simp:
            clean.append(f'tradicional: {trad}')
        score = int(freq(simp) * 1000)
        if py[:1].isupper():
            tags.append('nome')
            score -= 300
        for term in dict.fromkeys([simp, trad]):
            k = (term, reading, clean[0])
            if k in seen:
                continue
            seen.add(k)
            defs_out = clean if term == simp else [d for d in clean if not d.startswith('tradicional:')] + [f'simplificado: {simp}']
            rows.append([term, reading, ' '.join(tags), '', score, defs_out, len(rows) + 1, ''])
    print('rows', len(rows))
    index = {
        'title': 'Linguify 中文–English (CC-CEDICT)',
        'revision': f'linguify-zh-en-{date.today().isoformat()}',
        'format': 3, 'sequenced': True,
        'author': 'Linguify, from CC-CEDICT (MDBG)',
        'attribution': 'CC-CEDICT, https://cc-cedict.org — CC BY-SA 4.0. Ranking: wordfreq.',
        'description': 'Chinese (simplified and traditional) → English with pinyin tone marks.',
        'sourceLanguage': 'zh', 'targetLanguage': 'en',
    }
    tags = [['nome', 'partOfSpeech', 0, 'nome próprio', 0], ['variante', 'search', 3, 'variante', 0]]
    out = os.path.join(a.out, 'Linguify-zh-en.zip')
    with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        z.writestr('index.json', json.dumps(index, ensure_ascii=False, indent=1))
        z.writestr('tag_bank_1.json', json.dumps(tags, ensure_ascii=False))
        for i in range(0, len(rows), 10000):
            z.writestr(f'term_bank_{i // 10000 + 1}.json', json.dumps(rows[i:i + 10000], ensure_ascii=False, separators=(',', ':')))
    print('wrote', out, os.path.getsize(out))


if __name__ == '__main__':
    main()
