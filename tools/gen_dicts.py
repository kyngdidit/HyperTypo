#!/usr/bin/env python3
"""Генерация словарей HyperTypo из wordfreq: dict_*.txt (слова по убыванию частоты) и bigrams_*.tsv.
Запуск: pip install wordfreq && python3 tools/gen_dicts.py (из папки Resources)."""
import math, re
from collections import defaultdict
from wordfreq import top_n_list, word_frequency
EN=re.compile(r"^[a-z]+('[a-z]+)?$"); RU=re.compile(r"^[а-яё]+$")
def words(lang,n,rx): return [w for w in top_n_list(lang,n) if rx.match(w)]
for lang,n,rx,keep in (('en',120000,EN,50000),('ru',250000,RU,120000)):
    ws=words(lang,n,rx)
    open(f'dict_{lang}.txt','w').write('\n'.join(ws[:keep])+'\n')
    cnt=defaultdict(float); tot=defaultdict(float)
    for w in ws:
        f=word_frequency(w,lang)**0.5   # сглаживаем частоты
        s='^'+w+'$'
        for i in range(len(s)-1):
            cnt[s[i:i+2]]+=f; tot[s[i]]+=f
    # условная лог-вероятность P(b|a)
    lp={bg:round(math.log(c/tot[bg[0]]),2) for bg,c in cnt.items() if c/tot[bg[0]]>1e-5}
    # данные — простой текст «биграмма<TAB>число», а не исполняемый Lua
    with open(f'bigrams_{lang}.tsv','w') as fh:
        fh.write(''.join(f'{k}\t{v}\n' for k,v in sorted(lp.items())))
    print(lang,len(ws[:keep]),len(lp))
