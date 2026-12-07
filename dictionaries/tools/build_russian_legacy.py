#!/usr/bin/env python3
"""Build a Russian->English Yomichan (term bank v3, plain text) dictionary
tuned for jidoujisho.

Sources
  * English Wiktionary (via kaikki.org / Vuizur Wiktionary-Dictionaries TSV) - CC BY-SA
  * OpenRussian.org export (via russian-word-mcp data file)               - CC BY-SA 4.0
  * pymorphy3 + OpenCorpora dictionaries (extra inflected forms)
  * wordfreq (frequency ranking)

Usage: build_dict.py OPENRUSSIAN_JSON_GZ WIKTIONARY_TSV OUT_DIR
"""
import collections
import gzip
import html
import json
import os
import re
import sys
import zipfile
from datetime import date

import pymorphy3
from wordfreq import zipf_frequency

ACC = '́'
PLACEHOLDER_FORMS = {'нет', '-', '—', '–', ''}
CYR = re.compile(r'^[А-Яа-яЁё][А-Яа-яЁё\- ]*$')


def bare(s):
    return s.replace(ACC, '').replace('̀', '')


def yo2e(s):
    return s.replace('ё', 'е').replace('Ё', 'Е')


_zcache = {}


def zipf(word):
    w = bare(word).lower()
    if w not in _zcache:
        _zcache[w] = max(zipf_frequency(w, 'ru', 'large'),
                         zipf_frequency(yo2e(w), 'ru', 'large'))
    return _zcache[w]


def cap(s):
    return s[:1].upper() + s[1:]


# ---------------------------------------------------------------- labels (PT)
POS_TAG = {
    'noun': 'subst', 'verb': 'verbo', 'adjective': 'adj', 'adv': 'adv',
    'prep': 'prep', 'pron': 'pron', 'conj': 'conj', 'particle': 'partíc',
    'intj': 'interj', 'num': 'num', 'phrase': 'expr', 'prefix': 'prefixo',
    'suffix': 'sufixo', 'name': 'nome', 'proverb': 'provérbio',
    'det': 'det', 'abbrev': 'abrev', 'other': 'outro', 'contraction': 'contr',
    'character': 'letra', 'letter': 'letra', 'symbol': 'símbolo',
    'punct': 'pont', 'postp': 'posp', 'adj': 'adj', 'pred': 'predic',
    'infix': 'infixo', 'interfix': 'interfixo', 'affix': 'afixo',
}
WIKT_POS_NORM = {'adj': 'adjective', 'noun': 'noun', 'verb': 'verb'}

TAGS = {  # name: (category, order, notes)
    'subst': ('partOfSpeech', 0, 'substantivo'),
    'verbo': ('partOfSpeech', 0, 'verbo'),
    'adj': ('partOfSpeech', 0, 'adjetivo'),
    'adv': ('partOfSpeech', 0, 'advérbio'),
    'prep': ('partOfSpeech', 0, 'preposição'),
    'pron': ('partOfSpeech', 0, 'pronome'),
    'conj': ('partOfSpeech', 0, 'conjunção'),
    'partíc': ('partOfSpeech', 0, 'partícula'),
    'interj': ('partOfSpeech', 0, 'interjeição'),
    'num': ('partOfSpeech', 0, 'numeral'),
    'expr': ('partOfSpeech', 0, 'expressão'),
    'nome': ('partOfSpeech', 0, 'nome próprio'),
    'provérbio': ('partOfSpeech', 0, 'provérbio'),
    'det': ('partOfSpeech', 0, 'determinante'),
    'abrev': ('partOfSpeech', 0, 'abreviação'),
    'predic': ('partOfSpeech', 0, 'predicativo'),
    'prefixo': ('partOfSpeech', 0, 'prefixo'),
    'sufixo': ('partOfSpeech', 0, 'sufixo'),
    'outro': ('partOfSpeech', 0, 'outro'),
    'masc': ('expression', 1, 'masculino'),
    'fem': ('expression', 1, 'feminino'),
    'neutro': ('expression', 1, 'neutro'),
    'm/f': ('expression', 1, 'masculino ou feminino'),
    'só pl': ('expression', 1, 'só plural'),
    'anim': ('expression', 2, 'animado (acusativo = genitivo)'),
    'indecl': ('expression', 2, 'indeclinável'),
    'imperf': ('expression', 1, 'aspecto imperfectivo'),
    'perf': ('expression', 1, 'aspecto perfectivo'),
    'imperf/perf': ('expression', 1, 'biaspectual'),
    'forma': ('search', 3, 'forma flexionada — veja a forma base'),
}
for t in set(POS_TAG.values()):
    TAGS.setdefault(t, ('partOfSpeech', 0, t))

CASE_PT = {'nom': 'nom.', 'gen': 'gen.', 'dat': 'dat.', 'acc': 'acus.',
           'inst': 'instr.', 'prep': 'prep.'}
GEN_PT = {'m': 'masc.', 'f': 'fem.', 'n': 'neutro', 'pl': 'pl.'}
PERSON_PT = {'sg1': 'я', 'sg2': 'ты', 'sg3': 'он/она́', 'pl1': 'мы',
             'pl2': 'вы', 'pl3': 'они́'}


def or_tag_label(tag, aspect):
    p = tag.split('_')
    if p[0] in ('sg', 'pl') and len(p) == 2:
        return f"{CASE_PT[p[1]]} {'sing.' if p[0] == 'sg' else 'pl.'}"
    if p[0] == 'decl':
        g = GEN_PT[p[1]]
        return f"{CASE_PT[p[2]]} {g}" if p[1] != 'pl' else f"{CASE_PT[p[2]]} pl."
    if p[0] == 'short':
        return f"forma curta {GEN_PT[p[1]]}"
    if p[0] == 'past':
        return f"passado {GEN_PT[p[1]]}"
    if p[0] == 'presfut':
        tense = 'futuro' if aspect == 'perfective' else 'presente'
        return f"{tense}, {PERSON_PT[p[1]]}"
    if p[0] == 'imperative':
        return f"imperativo {'sing.' if p[1] == 'sg' else 'pl.'}"
    return {'comparative': 'comparativo', 'superlative': 'superlativo'}.get(tag, tag)


PM_CASE = {'nomn': 'nom.', 'gent': 'gen.', 'gen2': 'gen. partitivo', 'datv': 'dat.',
           'accs': 'acus.', 'ablt': 'instr.', 'loct': 'prep.', 'loc2': 'locativo',
           'voct': 'vocativo', 'gen1': 'gen.', 'acc2': 'acus.', 'loc1': 'prep.'}
PM_GEN = {'masc': 'masc.', 'femn': 'fem.', 'neut': 'neutro'}
PM_PERS = {('sing', '1per'): 'я', ('sing', '2per'): 'ты', ('sing', '3per'): 'он/она́',
           ('plur', '1per'): 'мы', ('plur', '2per'): 'вы', ('plur', '3per'): 'они́'}


def pm_label(tag):
    g = tag.grammemes
    parts = []
    pos = tag.POS
    if pos == 'INFN':
        return 'infinitivo'
    if pos == 'GRND':
        return 'gerúndio (дееприча́стие)' + (' passado' if 'past' in g else '')
    if pos in ('PRTF', 'PRTS'):
        voice = 'ativo' if 'actv' in g else 'passivo'
        tense = 'passado' if 'past' in g else 'presente'
        parts.append(f"particípio {voice} {tense}" + (' (curto)' if pos == 'PRTS' else ''))
    elif pos == 'COMP':
        return 'comparativo'
    elif pos == 'VERB':
        if 'impr' in g:
            return 'imperativo ' + ('pl.' if 'plur' in g else 'sing.')
        if 'past' in g:
            if 'plur' in g:
                return 'passado pl.'
            return 'passado ' + next((PM_GEN[x] for x in PM_GEN if x in g), '')
        for (n, p), lab in PM_PERS.items():
            if n in g and p in g:
                return ('futuro, ' if 'futr' in g else 'presente, ') + lab
    elif pos == 'ADJS':
        parts.append('forma curta')
    for c, lab in PM_CASE.items():
        if c in g:
            parts.append(lab)
            break
    if 'plur' in g:
        parts.append('pl.')
    elif 'sing' in g:
        gen = next((PM_GEN[x] for x in PM_GEN if x in g), None)
        parts.append(gen if gen and pos not in ('NOUN',) else 'sing.')
    return ' '.join(parts).strip() or str(tag)


PM_POS = {'NOUN': 'noun', 'ADJF': 'adjective', 'ADJS': 'adjective', 'COMP': 'adjective',
          'VERB': 'verb', 'INFN': 'verb', 'PRTF': 'verb', 'PRTS': 'verb', 'GRND': 'verb',
          'NUMR': 'num', 'ADVB': 'adv', 'NPRO': 'pron', 'PRED': 'pred', 'PREP': 'prep',
          'CONJ': 'conj', 'PRCL': 'particle', 'INTJ': 'intj'}


# Wiktionary and OpenCorpora disagree on some parts of speech (наш is a
# determiner/pronoun in Wiktionary but an adjective in OpenCorpora, один a
# numeral vs adjective, names are nouns). Which pymorphy POS may supply forms.
POS_COMPAT = {
    'pron': {'pron', 'adjective', 'num', 'noun'},
    'det': {'adjective', 'pron', 'num'},
    'num': {'num', 'adjective', 'noun'},
    'name': {'noun', 'adjective'},
    'other': {'pron', 'adjective', 'num', 'adv', 'noun'},
    'noun': {'noun'},
    'verb': {'verb'},
    'adjective': {'adjective'},
    'adv': {'adv', 'adjective'},
    'pred': {'pred', 'adv'},
}


# ---------------------------------------------------------------- load sources
def load_wiktionary(path):
    """Return {lemma: {'pos_blocks': [(pos, [senses])], 'stressed': {bare: stressed}}}"""
    out = {}
    for line in open(path, encoding='utf-8'):
        line = line.rstrip('\n')
        if '\t' not in line:
            continue
        keys, body = line.split('\t', 1)
        keys = keys.split('|')
        lemma = keys[0]
        if not CYR.match(lemma):
            continue
        stressed = {}
        for k in keys[1:]:
            if ACC in k and CYR.match(bare(k)) and not re.search('[ѣіъ]$|ѣ|і', k):
                stressed.setdefault(bare(k), k)
        blocks = []
        for m in re.finditer(r'<i>([^<]+)</i><br><ol>(.*?)</ol>', body, re.S):
            pos = m.group(1).strip()
            senses = [html.unescape(re.sub(r'<[^>]+>', '', s)).strip()
                      for s in re.findall(r'<li>(.*?)</li>', m.group(2), re.S)]
            senses = [s for s in senses if s]
            if senses:
                blocks.append((pos, senses))
        if blocks:
            out[lemma] = {'pos_blocks': blocks, 'stressed': stressed}
    return out


def inflect_phrase(morph, words):
    """Forms of a multi-word expression, inflecting only what clearly inflects:
    a leading verb (иметь в виду -> имею в виду), or a leading
    adjective + noun pair in agreement (северное сияние -> северного сияния).
    Everything else in the phrase stays as written."""
    out = set()
    first = words[0].lower()
    rest = ' '.join(words[1:])
    parses = morph.parse(first)
    p1 = next((p for p in parses if p.normal_form == first and p.tag.POS == 'INFN'), None)
    if p1 is None:
        p1 = next((p for p in parses if p.tag.POS == 'ADJF' and 'nomn' in p.tag), None)
    if p1 is None:
        return out
    if p1.tag.POS == 'INFN':
        for f in p1.lexeme:
            if f.tag.POS in ('VERB', 'INFN', 'GRND'):
                out.add(f.word + ' ' + rest)
        return out
    if p1.tag.POS == 'ADJF' and len(words) >= 2:
        second = words[1].lower()
        p2 = next((p for p in morph.parse(second)
                   if p.tag.POS == 'NOUN' and 'nomn' in p.tag), None)
        if p2 is None:
            return out
        tail = ' '.join(words[2:])
        for nf in p2.lexeme:
            case, number = nf.tag.case, nf.tag.number
            if not case or not number or case in ('gen2', 'loc2', 'voct', 'acc2'):
                continue
            want = {case, number}
            if number == 'sing' and p2.tag.gender:
                want.add(p2.tag.gender)
            if case == 'accs' and 'anim' in p2.tag:
                want.add('anim')
            af = p1.inflect(want)
            if af is None:
                continue
            phrase = af.word + ' ' + nf.word + ((' ' + tail) if tail else '')
            out.add(phrase)
        return out
    return out


def main():
    or_path, wikt_path, out_dir = sys.argv[1:4]
    os.makedirs(out_dir, exist_ok=True)
    OR = json.load(gzip.open(or_path))['lemmas']
    WK = load_wiktionary(wikt_path)
    morph = pymorphy3.MorphAnalyzer()

    # lemma records: key = (bare lemma, pos)
    lemmas = collections.OrderedDict()

    def rec(b, pos):
        k = (b, pos)
        if k not in lemmas:
            lemmas[k] = {'bare': b, 'pos': pos, 'readings': [], 'senses': [],
                         'or_en': [], 'info': {}, 'forms': collections.defaultdict(set),
                         'tags': []}
        return lemmas[k]

    for l in OR:
        stressed = l['w'][0]
        b = bare(stressed)
        r = rec(b, l['pos'])
        if stressed not in r['readings']:
            r['readings'].append(stressed)
        r['or_en'].append((stressed, l['en']))
        for k, v in (l.get('i') or {}).items():
            r['info'].setdefault(k, v)
        for tag, forms in l['f'].items():
            for f in forms:
                if bare(f) in PLACEHOLDER_FORMS and bare(f) != b:
                    continue  # OpenRussian uses e.g. "нет" for missing forms
                r['forms'][f].add(or_tag_label(tag, l.get('i', {}).get('aspect')))

    for lemma, d in WK.items():
        for pos, senses in d['pos_blocks']:
            npos = WIKT_POS_NORM.get(pos, pos)
            key = (lemma, npos)
            if key not in lemmas and npos not in ('noun', 'verb', 'adjective'):
                # OpenRussian lumps adverbs, pronouns, etc. into "other"
                o = lemmas.get((lemma, 'other'))
                if o is not None and not o.get('wikt_merged'):
                    key = (lemma, 'other')
            r = lemmas.get(key) or rec(lemma, npos)
            r['wikt_merged'] = True
            if r['pos'] == 'other':
                r['pos'] = npos  # more precise POS from Wiktionary
            r['senses'].extend(senses)
            if not r['readings']:
                st = d['stressed'].get(lemma)
                if st:
                    r['readings'].append(st)

    # curated supplement (slang, profanity, abbreviations, expressions)
    sup_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'supplement_ru_en.tsv')
    added_sup = 0
    if os.path.exists(sup_path):
        for line in open(sup_path, encoding='utf-8'):
            if line.startswith('#') or not line.strip():
                continue
            term, stressed, pos, gloss = line.rstrip('\n').split('\t')
            r = rec(term, pos)
            if r['senses'] or r['or_en']:
                continue
            r['readings'] = [stressed]
            r['senses'] = [g.strip() for g in gloss.split(';;') if g.strip()]
            added_sup += 1
    print('supplement entries:', added_sup)

    # reflexive/passive -ся verbs missing as separate entries
    # (производиться, рассматриваться): point them to the base verb
    added_refl = 0
    for (b, pos), r in list(lemmas.items()):
        if pos != 'verb' or ' ' in b or not (r['senses'] or r['or_en']):
            continue
        refl = b + ('сь' if b[-1:] in 'аеёиоуыэюя' else 'ся')
        ex = lemmas.get((refl, 'verb'))
        if (ex is not None and (ex['senses'] or any(en.strip() for _, en in ex['or_en']))) \
                or zipf(refl) < 1.5:
            continue
        if not any(p.normal_form == refl and p.tag.POS == 'INFN' for p in morph.parse(refl)):
            continue
        base = r['readings'][0] if r['readings'] else b
        senses = (r['senses'] or [en for _, en in r['or_en']])[:4]
        n = rec(refl, 'verb')
        if not n['readings']:
            n['readings'] = [base + ('сь' if refl.endswith('сь') else 'ся')]
        if not n['info'] and r['info'].get('aspect'):
            n['info'] = {'aspect': r['info'].get('aspect')}
        n['senses'] = [f"reflexive or passive of {base}: " + senses[0]] + senses[1:]
        added_refl += 1
    print('reflexive verbs added:', added_refl)

    # extra forms from pymorphy (only forms attested in the wordfreq corpus)
    added_pm = 0
    for r in lemmas.values():
        b = r['bare']
        if ' ' in b:
            continue
        low = b.lower()
        known = {bare(f).lower() for f in r['forms']}
        known.add(low)
        st_map = WK.get(b, {}).get('stressed', {})
        allowed = POS_COMPAT.get(r['pos'], {r['pos']})
        for p in morph.parse(low):
            if p.normal_form != low or PM_POS.get(p.tag.POS) not in allowed:
                continue
            for f in p.lexeme:
                w = f.word
                if w in known:
                    continue
                if zipf(w) < 1.0:
                    continue
                known.add(w)
                form = cap(w) if b[:1].isupper() else w
                form = st_map.get(form, form)
                r['forms'][form].add(pm_label(f.tag))
                added_pm += 1
            break
    print('pymorphy forms added:', added_pm)

    # inflected forms of multi-word expressions (имею в виду, северного сияния)
    added_mw = 0
    for r in lemmas.values():
        b = r['bare']
        words = b.split(' ')
        if len(words) < 2 or len(words) > 4 or r['forms']:
            continue
        for phrase in inflect_phrase(morph, words):
            if phrase != b and phrase not in r['forms']:
                r['forms'][phrase].add('forma da expressão')
                added_mw += 1
    print('multi-word forms added:', added_mw)

    # ---------------------------------------------------------------- rows
    rows = []
    seq = 0
    stats = collections.Counter()

    def tags_for(r):
        t = [POS_TAG.get(r['pos'], r['pos'])]
        i = r['info']
        g = i.get('gender')
        if g:
            t.append({'m': 'masc', 'f': 'fem', 'n': 'neutro', 'both': 'm/f', 'pl': 'só pl'}[g])
        if i.get('animate') == 'yes':
            t.append('anim')
        if i.get('indeclinable') == 'yes':
            t.append('indecl')
        a = i.get('aspect')
        if a:
            t.append({'imperfective': 'imperf', 'perfective': 'perf', 'both': 'imperf/perf'}[a])
        return t

    def summary(r):
        """One-line grammar summary with key forms (stressed)."""
        fm = collections.defaultdict(list)
        for f, labs in r['forms'].items():
            for lab in labs:
                fm[lab].append(f)

        def g(lab):
            v = fm.get(lab)
            return ', '.join(sorted(set(v))) if v else None
        lines = []
        if r['pos'] == 'noun':
            parts = [(k, g(k)) for k in ('gen. sing.', 'nom. pl.', 'gen. pl.')]
            parts = [f"{k} {v}" for k, v in parts if v]
            if parts:
                lines.append('Formas: ' + ' · '.join(parts))
        elif r['pos'] == 'verb':
            asp = r['info'].get('aspect')
            tense = 'Futuro' if asp == 'perfective' else 'Presente'
            pres = [g(f"{'futuro' if asp == 'perfective' else 'presente'}, {p}") for p in ('я', 'ты', 'они́')]
            if all(pres):
                lines.append(f"{tense}: я {pres[0]} · ты {pres[1]} · они́ {pres[2]}")
            past = [g(f"passado {x}") for x in ('masc.', 'fem.', 'pl.')]
            if all(past):
                lines.append('Passado: ' + ', '.join(past))
            imp = g('imperativo sing.')
            if imp:
                lines.append('Imperativo: ' + imp)
            partner = (r['info'].get('partner') or '').strip()
            if partner and partner not in PLACEHOLDER_FORMS:
                other = {'imperfective': 'perf.', 'perfective': 'imperf.'}.get(asp, '')
                lines.append(f"Par de aspecto: {partner}" + (f" ({other})" if other else ''))
        elif r['pos'] == 'adjective':
            short = [g(f"forma curta {x}") for x in ('masc.', 'fem.', 'neutro', 'pl.')]
            short = [s for s in short if s]
            if short:
                lines.append('Forma curta: ' + ', '.join(short))
            comp = g('comparativo')
            if comp:
                lines.append('Comparativo: ' + comp)
        return lines

    def lemma_senses(r):
        if r['senses']:
            out = [s for s in dict.fromkeys(r['senses']) if s.strip()]
            # keep OpenRussian's gloss when Wiktionary misses that meaning
            # (e.g. это: Wiktionary here only has the interjection)
            text = ' '.join(out).lower()
            for stressed, en in r['or_en']:
                first = re.split(r'[,;(]', en)[0].strip().lower()
                first = re.sub(r'^to ', '', first)
                if first and not re.search(r'\b' + re.escape(first) + r'\b', text):
                    out.insert(0, en.strip())
            return out
        out = []
        ens = [(st, en.strip()) for st, en in r['or_en'] if en.strip()]
        for stressed, en in ens:
            pre = f"{stressed}: " if len(ens) > 1 else ''
            out.append(pre + en)
        return out

    term_rows_keys = set()

    def add_row(term, reading, tags, defs, score, termtags=''):
        key = (term, reading, defs[0])
        if key in term_rows_keys:
            return
        term_rows_keys.add(key)
        rows.append([term, reading, ' '.join(tags), '', int(score), defs, len(rows) + 1, termtags])

    def variants(term):
        """Search keys for a written form: itself and е-for-ё."""
        out = [term]
        if 'ё' in term or 'Ё' in term:
            out.append(yo2e(term))
        # no Capitalised copies: jidoujisho's term index is case-insensitive,
        # so "Книга" already finds "книга" (copies would show up twice)
        return out

    for r in lemmas.values():
        senses = lemma_senses(r)
        if not senses:
            stats['no_senses'] += 1
            continue
        reading = ' / '.join(r['readings']) if r['readings'] else r['bare']
        tags = tags_for(r)
        # rank by how common the dictionary form itself is (summing all forms
        # would let homographs like при/переть inflate a rare lemma)
        lscore = int(zipf(r['bare']) * 1000)
        defs = senses + summary(r)
        for t in variants(r['bare']):
            add_row(t, reading, tags, defs, lscore + 500)
            stats['lemma_rows'] += 1
        stats['lemmas'] += 1
        short_senses = senses[:6]
        for form, labs in r['forms'].items():
            fb = bare(form)
            if fb == r['bare'] or not fb:
                continue
            lab = '; '.join(sorted(labs))
            head = f"→ {reading}  ({lab})"
            # rank a form by its own frequency and by how common its lemma is,
            # so rare homographs (при = imperative of переть) sink to the bottom
            fscore = (int(zipf(fb) * 1000) + lscore) // 2
            for t in variants(fb):
                add_row(t, form, tags + ['forma'], [head] + short_senses, fscore)
                stats['form_rows'] += 1

    print(dict(stats), 'rows', len(rows))

    # ---------------------------------------------------------------- write zip
    today = date.today().isoformat()
    index = {
        'title': 'Русский–English (Wiktionary + OpenRussian)',
        'revision': f'ru-en-jdj-{today}',
        'format': 3,
        'sequenced': True,
        'author': 'Gerado a partir do English Wiktionary (kaikki.org), OpenRussian.org, OpenCorpora/pymorphy3 e wordfreq',
        'attribution': 'Wiktionary (CC BY-SA / GFDL), OpenRussian.org (CC BY-SA 4.0), OpenCorpora (CC BY-SA), wordfreq (CC BY-SA 4.0). Este dicionário é distribuído sob CC BY-SA 4.0.',
        'description': 'Dicionário russo→inglês com acento tônico, formas flexionadas (toque em qualquer forma e veja a forma base), gênero, aspecto e formas principais. Feito para o jidoujisho: só texto simples, sem structured-content.',
        'sourceLanguage': 'ru',
        'targetLanguage': 'en',
    }
    tag_rows = [[n, c, o, notes, 0] for n, (c, o, notes) in TAGS.items()]
    zpath = os.path.join(out_dir, 'Russo-Ingles_jidoujisho.zip')
    with zipfile.ZipFile(zpath, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        z.writestr('index.json', json.dumps(index, ensure_ascii=False, indent=1))
        z.writestr('tag_bank_1.json', json.dumps(tag_rows, ensure_ascii=False))
        chunk = 10000
        for i in range(0, len(rows), chunk):
            z.writestr(f'term_bank_{i // chunk + 1}.json',
                       json.dumps(rows[i:i + chunk], ensure_ascii=False, separators=(',', ':')))
    print('wrote', zpath, os.path.getsize(zpath))


if __name__ == '__main__':
    main()
