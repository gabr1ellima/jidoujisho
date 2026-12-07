#!/usr/bin/env python3
"""Build a Linguify (Yomichan term bank v3, plain text) dictionary for one
language from the English Wiktionary extract made by wiktextract
(kaikki.org JSONL: one JSON entry per line).

Every inflected form gets its own entry pointing to the dictionary form
("→ кни́га  (instr. pl.)"), so tapping any form in a subtitle finds the word.
Definitions keep Wiktionary's sense labels and up to a few example sentences
with translations.

Usage:
  build_wiktionary.py --input ru.jsonl --lang ru --name "Русский" --out out/
      [--supplement supplement_ru_en.tsv] [--pymorphy ru]

Sources: English Wiktionary via wiktextract/kaikki.org (CC BY-SA 4.0 and
GFDL); optional pymorphy3/OpenCorpora forms; wordfreq for ranking.
"""
import argparse
import collections
import json
import math
import os
import re
import sys
import unicodedata
import zipfile
from datetime import date

ACC = '́'
GRAVE = '̀'

# ------------------------------------------------------------------ labels
POS_TAG = {
    'noun': 'subst', 'verb': 'verbo', 'adj': 'adj', 'adv': 'adv',
    'prep': 'prep', 'postp': 'posp', 'pron': 'pron', 'conj': 'conj',
    'particle': 'partíc', 'intj': 'interj', 'num': 'num', 'phrase': 'expr',
    'prep_phrase': 'expr', 'proverb': 'provérbio', 'name': 'nome',
    'det': 'det', 'article': 'art', 'abbrev': 'abrev', 'prefix': 'prefixo',
    'suffix': 'sufixo', 'contraction': 'contr', 'character': 'letra',
    'classifier': 'classif', 'counter': 'classif', 'symbol': 'símbolo',
    'affix': 'afixo', 'interfix': 'interfixo', 'infix': 'infixo',
    'adj_noun': 'adj', 'pred': 'predic', 'romanization': 'roman',
}

TAGS = {  # name: (category, order, notes)
    'subst': ('partOfSpeech', 0, 'substantivo'),
    'verbo': ('partOfSpeech', 0, 'verbo'),
    'adj': ('partOfSpeech', 0, 'adjetivo'),
    'adv': ('partOfSpeech', 0, 'advérbio'),
    'prep': ('partOfSpeech', 0, 'preposição'),
    'posp': ('partOfSpeech', 0, 'posposição'),
    'pron': ('partOfSpeech', 0, 'pronome'),
    'conj': ('partOfSpeech', 0, 'conjunção'),
    'partíc': ('partOfSpeech', 0, 'partícula'),
    'interj': ('partOfSpeech', 0, 'interjeição'),
    'num': ('partOfSpeech', 0, 'numeral'),
    'expr': ('partOfSpeech', 0, 'expressão'),
    'provérbio': ('partOfSpeech', 0, 'provérbio'),
    'nome': ('partOfSpeech', 0, 'nome próprio'),
    'det': ('partOfSpeech', 0, 'determinante'),
    'art': ('partOfSpeech', 0, 'artigo'),
    'abrev': ('partOfSpeech', 0, 'abreviação'),
    'classif': ('partOfSpeech', 0, 'classificador'),
    'masc': ('expression', 1, 'masculino'),
    'fem': ('expression', 1, 'feminino'),
    'neutro': ('expression', 1, 'neutro'),
    'm/f': ('expression', 1, 'masculino ou feminino'),
    'só pl': ('expression', 1, 'só plural'),
    'anim': ('expression', 2, 'animado'),
    'indecl': ('expression', 2, 'indeclinável'),
    'imperf': ('expression', 1, 'aspecto imperfectivo'),
    'perf': ('expression', 1, 'aspecto perfectivo'),
    'imperf/perf': ('expression', 1, 'biaspectual'),
    'coloq': ('archaism', 3, 'coloquial'),
    'gíria': ('archaism', 3, 'gíria'),
    'vulgar': ('archaism', 3, 'vulgar'),
    'arcaico': ('archaism', 3, 'arcaico / obsoleto'),
    'forma': ('search', 3, 'forma flexionada — veja a forma base'),
}
for t in set(POS_TAG.values()):
    TAGS.setdefault(t, ('partOfSpeech', 0, t))

FORM_TAG_PT = {
    'nominative': 'nom.', 'genitive': 'gen.', 'dative': 'dat.',
    'accusative': 'acus.', 'instrumental': 'instr.', 'prepositional': 'prep.',
    'locative': 'loc.', 'vocative': 'voc.', 'partitive': 'partitivo',
    'singular': 'sing.', 'plural': 'pl.', 'dual': 'dual',
    'masculine': 'masc.', 'feminine': 'fem.', 'neuter': 'neutro',
    'animate': 'anim.', 'inanimate': 'inanim.',
    'first-person': '1ª p.', 'second-person': '2ª p.', 'third-person': '3ª p.',
    'present': 'presente', 'past': 'passado', 'future': 'futuro',
    'imperative': 'imperativo', 'infinitive': 'infinitivo',
    'participle': 'particípio', 'active': 'ativo', 'passive': 'passivo',
    'adverbial': 'gerúndio', 'gerund': 'gerúndio', 'short-form': 'forma curta',
    'comparative': 'comparativo', 'superlative': 'superlativo',
    'subjunctive': 'subjuntivo', 'conditional': 'condicional',
    'indicative': 'indicativo', 'preterite': 'pretérito',
    'imperfect': 'imperfeito', 'pluperfect': 'mais-que-perfeito',
    'perfect': 'perfeito', 'definite': 'definido', 'indefinite': 'indefinido',
    'strong': 'forte', 'weak': 'fraco', 'mixed': 'misto',
    'diminutive': 'diminutivo', 'augmentative': 'aumentativo',
    'formal': 'formal', 'informal': 'informal', 'negative': 'negativo',
    'perfective': 'perf.', 'imperfective': 'imperf.',
}
SKIP_FORM_TAGS = {
    'canonical', 'romanization', 'form-of', 'table-tags', 'inflection-template',
    'class', 'auxiliary', 'error-unrecognized-form', 'abbreviation',
    'alternative', 'obsolete', 'archaic', 'dated', 'pre-reform',
    'transliteration', 'Cyrillic', 'Latin', 'Arabic', 'Glagolitic',
}
STYLE_TAGS = {
    'colloquial': 'coloq', 'informal': 'coloq', 'slang': 'gíria',
    'vulgar': 'vulgar', 'offensive': 'vulgar', 'obsolete': 'arcaico',
    'archaic': 'arcaico',
}


def bare(s):
    return unicodedata.normalize('NFC', s.replace(ACC, '').replace(GRAVE, ''))


def yo2e(s):
    return s.replace('ё', 'е').replace('Ё', 'Е')


def form_label(tags):
    out = [FORM_TAG_PT.get(t, t) for t in tags if t not in SKIP_FORM_TAGS]
    return ' '.join(out)


class Freq:
    def __init__(self, lang):
        self.lang = lang
        self.cache = {}
        try:
            from wordfreq import zipf_frequency
            zipf_frequency('test', lang)
            self.fn = zipf_frequency
        except Exception as e:  # language not supported
            print('wordfreq unavailable for', lang, e, file=sys.stderr)
            self.fn = None

    def __call__(self, word):
        if self.fn is None:
            return 0.0
        w = bare(word).lower()
        if w not in self.cache:
            try:
                z = self.fn(w, self.lang)
                if 'ё' in w:
                    z = max(z, self.fn(yo2e(w), self.lang))
            except Exception:
                z = 0.0
            self.cache[w] = z
        return self.cache[w]


def sense_text(sense):
    glosses = sense.get('raw_glosses') or sense.get('glosses') or []
    if not glosses:
        return None
    text = glosses[-1] if len(glosses) > 1 and not sense.get('raw_glosses') else glosses[0]
    text = re.sub(r'\s+', ' ', text).strip()
    return text or None


NOT_EXAMPLE = re.compile(
    r'^(Holonyms?|Meronyms?|Hypernyms?|Hyponyms?|Synonyms?|Antonyms?|'
    r'Coordinate terms?|Troponyms?|Near-synonyms?|See also|Derived terms?)\s*:', re.I)


def example_lines(sense, limit):
    out = []
    for ex in sense.get('examples', []) or []:
        if len(out) >= limit:
            break
        text = (ex.get('text') or '').strip()
        tr = (ex.get('english') or ex.get('translation') or '').strip()
        if (not text or len(text) > 160 or ex.get('type') == 'quotation'
                or NOT_EXAMPLE.match(text)):
            continue
        out.append(f'   ‣ {text}' + (f' — {tr}' if tr else ''))
    return out


SUMMARY_LINE = re.compile(r'^(Formas|Presente|Passado|Futuro|Imperativo|Gerúndio|'
                          r'Particípios?|Comparativo|Curta|Formas curtas)\b[^:]*:')


def load_rows(path):
    z = zipfile.ZipFile(path)
    out = []
    for n in z.namelist():
        if n.startswith('term_bank'):
            out += json.loads(z.read(n))
    return out


def merge_base(rows, path, keys):
    """Merge an older dictionary into the new rows: its inflection summaries
    (Formas / Presente / Passado…) go on the matching new entries, and words
    and forms that only it has are added as they are."""
    base = load_rows(path)
    new_terms = {r[0] for r in rows}
    lemma_index = {}
    for r in rows:
        if 'forma' not in r[2].split():
            lemma_index.setdefault((r[0], bare(r[1] or r[0]), r[2].split()[0]), r)
            lemma_index.setdefault((r[0], None, r[2].split()[0]), r)
    summaries = added_terms = 0
    for b in base:
        tags = b[2].split()
        pos = tags[0] if tags else ''
        if 'forma' not in tags:
            lines = [d for d in b[5] if isinstance(d, str) and SUMMARY_LINE.match(d)]
            target = lemma_index.get((b[0], bare(b[1] or b[0]), pos)) or \
                lemma_index.get((b[0], None, pos))
            if target is not None:
                # gender / aspect / animacy the new data lacks (блин → masc)
                target_tags = target[2].split()
                extra = [t for t in tags[1:] if t not in target_tags and t != 'forma']
                if extra:
                    target[2] = ' '.join(target_tags[:1] + extra + target_tags[1:])
                if lines and not any(SUMMARY_LINE.match(d) for d in target[5]):
                    target[5] = target[5] + lines
                    summaries += 1
                if not target[1] and b[1]:
                    target[1] = b[1]
                continue
        if b[0] not in new_terms:
            rows.append(list(b))
            added_terms += 1
    print(f'base merge: {summaries} summaries, {added_terms} rows only in the base')


def read_tsv_bz2(path):
    import bz2
    with bz2.open(path, 'rt', encoding='utf-8', errors='replace') as fh:
        for line in fh:
            yield line.rstrip('\n').split('\t')


def add_tatoeba(rows, folder, lang, per_word):
    """Add short example sentences from Tatoeba (with the English and, when
    there is one, the Portuguese translation) to entries without examples."""
    def path(name):
        p = os.path.join(folder, name)
        return p if os.path.exists(p) else None

    sentences_path = path(f'{lang}_sentences.tsv.bz2')
    if not sentences_path:
        print('tatoeba: no sentences', file=sys.stderr)
        return
    translations = {}
    for other in ('eng', 'por'):
        links, texts = path(f'{lang}-{other}_links.tsv.bz2'), path(f'{other}_sentences.tsv.bz2')
        if not links or not texts:
            continue
        pairs = {}
        for cols in read_tsv_bz2(links):
            if len(cols) >= 2:
                pairs.setdefault(cols[0], cols[1])
        wanted = set(pairs.values())
        text = {}
        for cols in read_tsv_bz2(texts):
            if len(cols) >= 3 and cols[0] in wanted:
                text[cols[0]] = cols[2]
        translations[other] = {k: text[v] for k, v in pairs.items() if v in text}
    eng = translations.get('eng', {})
    por = translations.get('por', {})
    candidates = []
    for cols in read_tsv_bz2(sentences_path):
        if len(cols) >= 3 and cols[0] in eng and 8 <= len(cols[2]) <= 90:
            candidates.append((len(cols[2]), cols[0], cols[2]))
    candidates.sort()
    print('tatoeba candidates:', len(candidates))

    # word / phrase -> lemma rows (forms point to their dictionary form)
    lemma_rows = collections.defaultdict(list)
    for r in rows:
        if 'forma' not in r[2].split():
            lemma_rows[r[0].lower()].append(r)
    to_lemma = collections.defaultdict(set)
    for r in rows:
        term = r[0].lower()
        if 'forma' in r[2].split():
            head = r[5][0] if r[5] and isinstance(r[5][0], str) else ''
            m = re.match(r'→ (.+?)(?:  \(|$)', head)
            if m:
                for alt in m.group(1).split(' / '):
                    to_lemma[term].add(bare(alt).lower())
        else:
            to_lemma[term].add(term)
    used = collections.Counter()
    has_examples = {id(r) for rs in lemma_rows.values() for r in rs
                    if any('‣' in d for d in r[5] if isinstance(d, str))}
    word_rx = re.compile(r"[\w'’-]+", re.U)
    added = 0
    for _, sid, text in candidates:
        tokens = [t.lower().strip("-'’") for t in word_rx.findall(bare(text))]
        grams = set()
        for n in (1, 2, 3):
            for i in range(len(tokens) - n + 1):
                grams.add(' '.join(tokens[i:i + n]))
        line = f'‣ {text} — {eng[sid]}' + (f' / {por[sid]}' if sid in por else '')
        for g in grams:
            for lemma in to_lemma.get(g, ()):
                if used[lemma] >= per_word:
                    continue
                for r in lemma_rows.get(lemma, [])[:1]:
                    if id(r) in has_examples:
                        continue
                    if used[lemma] == 0:
                        r[5] = r[5] + ['Exemplos (Tatoeba):\n' + line]
                    else:
                        r[5][-1] += '\n' + line
                    used[lemma] += 1
                    added += 1
    print('tatoeba examples added:', added, 'words:', len(used))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--input', required=True)
    ap.add_argument('--lang', required=True, help='ISO code, e.g. ru')
    ap.add_argument('--name', required=True, help='native language name')
    ap.add_argument('--out', required=True)
    ap.add_argument('--supplement')
    ap.add_argument('--pymorphy', help='ru or uk: add attested forms')
    ap.add_argument('--max-examples', type=int, default=3)
    ap.add_argument('--base', help='older Linguify zip to merge (forms, summaries, extra words)')
    ap.add_argument('--tatoeba-dir', help='folder with Tatoeba exports')
    ap.add_argument('--tatoeba-lang', help='Tatoeba code of the language, e.g. rus')
    ap.add_argument('--tatoeba-max', type=int, default=2)
    args = ap.parse_args()
    os.makedirs(args.out, exist_ok=True)
    freq = Freq(args.lang)

    # lemma key -> record
    lemmas = collections.OrderedDict()
    form_of = collections.defaultdict(set)   # form -> {(lemma, label)}

    def rec(word, pos):
        key = (word, pos)
        if key not in lemmas:
            lemmas[key] = {'word': word, 'pos': pos, 'readings': [], 'senses': [],
                           'tags': set(), 'forms': collections.defaultdict(set),
                           'style': set()}
        return lemmas[key]

    n = 0
    with open(args.input, encoding='utf-8') as fh:
        for line in fh:
            n += 1
            try:
                e = json.loads(line)
            except Exception:
                continue
            if e.get('lang_code') and e['lang_code'] != args.lang:
                continue
            word = e.get('word')
            if not word:
                continue
            pos = e.get('pos', 'other')
            senses = e.get('senses') or []
            lemma_senses = [s for s in senses
                            if not s.get('form_of') and 'form-of' not in (s.get('tags') or [])
                            and 'no-gloss' not in (s.get('tags') or [])]
            for s in senses:
                for f in s.get('form_of') or []:
                    if f.get('word') and f['word'] != word:
                        form_of[word].add((f['word'], form_label(s.get('tags') or [])))
            if not lemma_senses:
                continue

            r = rec(word, pos)
            forms = e.get('forms') or []
            for f in forms:
                ft = f.get('tags') or []
                form = (f.get('form') or '').strip()
                if not form or form in ('-', '—'):
                    continue
                if 'canonical' in ft:
                    if form not in r['readings'] and bare(form) == bare(word):
                        r['readings'].append(form)
                    for t in ft:
                        if t in ('masculine', 'feminine', 'neuter', 'animate',
                                 'perfective', 'imperfective', 'indeclinable',
                                 'plural-only'):
                            r['tags'].add(t)
                    continue
                if 'romanization' in ft or 'transliteration' in ft:
                    if args.lang in ('th', 'zh', 'ja', 'ko', 'km', 'lo', 'my'):
                        if form not in r['readings']:
                            r['readings'].append(form)
                    continue
                if any(t in SKIP_FORM_TAGS for t in ft) or f.get('source') == 'linkage':
                    continue
                if set(ft) <= {'perfective', 'imperfective'}:
                    continue  # aspect partner (идти / пойти), not a form
                if ' ' in form and ' ' not in word and len(form.split()) > 2:
                    continue  # analytic forms like "буду читать" are fine, longer skip
                r['forms'][form].add(form_label(ft))
            for t in e.get('tags') or []:
                if t in ('masculine', 'feminine', 'neuter', 'animate', 'perfective',
                         'imperfective', 'indeclinable'):
                    r['tags'].add(t)

            examples_left = args.max_examples
            styles_per_sense = []
            for s in lemma_senses:
                text = sense_text(s)
                if not text:
                    continue
                styles_per_sense.append({STYLE_TAGS[t] for t in (s.get('tags') or [])
                                         if t in STYLE_TAGS})
                exs = example_lines(s, 1 if examples_left > 0 else 0)
                examples_left -= len(exs)
                r['senses'].append('\n'.join([text] + exs))
            # a register tag on the entry only when every sense has it
            # (блин "pancake" is not slang; the glosses keep "(slang)")
            if styles_per_sense:
                common = set.intersection(*styles_per_sense)
                r['style'] |= common
    print(f'read {n} lines, {len(lemmas)} lemma records, {len(form_of)} form-of words')

    # supplement (term, stressed, pos, gloss)
    if args.supplement and os.path.exists(args.supplement):
        added = 0
        for line in open(args.supplement, encoding='utf-8'):
            if line.startswith('#') or not line.strip():
                continue
            parts = line.rstrip('\n').split('\t')
            if len(parts) < 4:
                continue
            term, stressed, pos, gloss = parts[:4]
            pos = {'adjective': 'adj'}.get(pos, pos)
            if (term, pos) in lemmas and lemmas[(term, pos)]['senses']:
                continue
            r = rec(term, pos)
            r['readings'] = [stressed]
            r['senses'] = [g.strip() for g in gloss.split(';;') if g.strip()]
            added += 1
        print('supplement entries:', added)

    # attested extra forms from pymorphy (Russian/Ukrainian)
    if args.pymorphy:
        try:
            import pymorphy3
            morph = pymorphy3.MorphAnalyzer(lang=args.pymorphy)
            pm_pos = {'NOUN': 'noun', 'ADJF': 'adj', 'ADJS': 'adj', 'COMP': 'adj',
                      'VERB': 'verb', 'INFN': 'verb', 'PRTF': 'verb', 'PRTS': 'verb',
                      'GRND': 'verb', 'NUMR': 'num', 'NPRO': 'pron', 'ADVB': 'adv'}
            compat = {'pron': {'pron', 'adj', 'num', 'noun'}, 'det': {'adj', 'pron'},
                      'num': {'num', 'adj', 'noun'}, 'name': {'noun'},
                      'noun': {'noun'}, 'verb': {'verb'}, 'adj': {'adj'},
                      'adv': {'adv', 'adj'}}
            added = 0
            for r in lemmas.values():
                w = r['word']
                if ' ' in w or r['pos'] not in compat:
                    continue
                low = w.lower()
                known = {bare(f).lower() for f in r['forms']} | {low}
                stressed = {bare(f): f for f in r['forms']}
                for p in morph.parse(low):
                    if p.normal_form != low or pm_pos.get(p.tag.POS) not in compat[r['pos']]:
                        continue
                    for f in p.lexeme:
                        if f.word in known or freq(f.word) < 1.0:
                            continue
                        known.add(f.word)
                        form = f.word[:1].upper() + f.word[1:] if w[:1].isupper() else f.word
                        r['forms'][stressed.get(form, form)].add(str(f.tag.cyr_repr) if False else 'forma')
                        added += 1
                    break
            print('pymorphy forms:', added)
        except Exception as e:
            print('pymorphy skipped:', e, file=sys.stderr)

    # ------------------------------------------------------------- rows
    rows = []
    seen = set()

    def tags_for(r):
        t = [POS_TAG.get(r['pos'], r['pos'])]
        g = r['tags']
        if 'masculine' in g and 'feminine' in g:
            t.append('m/f')
        elif 'masculine' in g:
            t.append('masc')
        elif 'feminine' in g:
            t.append('fem')
        elif 'neuter' in g:
            t.append('neutro')
        if 'plural-only' in g:
            t.append('só pl')
        if 'animate' in g:
            t.append('anim')
        if 'indeclinable' in g:
            t.append('indecl')
        if 'perfective' in g and 'imperfective' in g:
            t.append('imperf/perf')
        elif 'perfective' in g:
            t.append('perf')
        elif 'imperfective' in g:
            t.append('imperf')
        t += sorted(r['style'])
        return t

    def keys(term):
        out = [term]
        if args.lang == 'ru' and ('ё' in term or 'Ё' in term):
            out.append(yo2e(term))
        b = bare(term)
        if b != term:
            out = [b] + [k for k in out if k != term]
        return list(dict.fromkeys(out))

    def add(term, reading, tags, defs, score):
        k = (term, reading, defs[0])
        if k in seen:
            return
        seen.add(k)
        rows.append([term, reading, ' '.join(tags), '', int(score), defs, len(rows) + 1, ''])

    lemma_reading = {}
    for r in lemmas.values():
        if not r['senses']:
            continue
        reading = ' / '.join(dict.fromkeys(r['readings'])) if r['readings'] else ''
        lemma_reading.setdefault(r['word'], reading or r['word'])
        tags = tags_for(r)
        score = int(freq(r['word']) * 1000)
        defs = list(dict.fromkeys(r['senses']))
        for k in keys(r['word']):
            add(k, reading if reading != k else '', tags, defs, score + 500)
        short = [d.split('\n')[0] for d in defs[:4]]
        head_word = reading or r['word']
        for form, labels in r['forms'].items():
            fb = bare(form)
            if fb == bare(r['word']):
                continue
            if freq.fn is not None and freq(fb) < 1.0 and freq(r['word']) < 3.0:
                continue
            label = '; '.join(sorted(l for l in labels if l and l != 'forma'))
            head = f'→ {head_word}' + (f'  ({label})' if label else '')
            fscore = (int(freq(fb) * 1000) + score) // 2
            for k in keys(form):
                add(k, form if form != k else '', tags + ['forma'], [head] + short, fscore)

    # form-of entries whose lemma has a record
    by_word = collections.defaultdict(list)
    for r in lemmas.values():
        if r['senses']:
            by_word[r['word']].append(r)
    for form, targets in form_of.items():
        for lemma, label in targets:
            for r in by_word.get(lemma, [])[:2]:
                head_word = lemma_reading.get(lemma, lemma)
                head = f'→ {head_word}' + (f'  ({label})' if label else '')
                short = [d.split('\n')[0] for d in list(dict.fromkeys(r['senses']))[:4]]
                score = (int(freq(form) * 1000) + int(freq(lemma) * 1000)) // 2
                for k in keys(form):
                    add(k, '', tags_for(r) + ['forma'], [head] + short, score)

    if args.base and os.path.exists(args.base):
        merge_base(rows, args.base, keys)
    if args.tatoeba_dir and args.tatoeba_lang:
        add_tatoeba(rows, args.tatoeba_dir, args.tatoeba_lang, args.tatoeba_max)
    for i, row in enumerate(rows):
        row[6] = i + 1

    print('rows', len(rows))
    today = date.today().isoformat()
    index = {
        'title': f'Linguify {args.name}–English',
        'revision': f'linguify-{args.lang}-en-{today}',
        'format': 3,
        'sequenced': True,
        'author': 'Linguify, from English Wiktionary (wiktextract / kaikki.org)',
        'attribution': 'Wiktionary contributors (CC BY-SA 4.0, GFDL), via wiktextract/kaikki.org; '
                       'OpenRussian.org (CC BY-SA 4.0, Russian); OpenCorpora/pymorphy3 forms; '
                       'Tatoeba example sentences (CC BY 2.0 FR); wordfreq. Distributed under CC BY-SA 4.0.',
        'description': f'{args.name} → English, with inflected forms, sense labels and example sentences. '
                       'Plain text, made for Linguify (jidoujisho).',
        'sourceLanguage': args.lang,
        'targetLanguage': 'en',
    }
    out = os.path.join(args.out, f'Linguify-{args.lang}-en.zip')
    with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        z.writestr('index.json', json.dumps(index, ensure_ascii=False, indent=1))
        z.writestr('tag_bank_1.json', json.dumps(
            [[n_, c, o, notes, 0] for n_, (c, o, notes) in TAGS.items()], ensure_ascii=False))
        for i in range(0, len(rows), 10000):
            z.writestr(f'term_bank_{i // 10000 + 1}.json',
                       json.dumps(rows[i:i + 10000], ensure_ascii=False, separators=(',', ':')))
    print('wrote', out, os.path.getsize(out))


if __name__ == '__main__':
    main()
