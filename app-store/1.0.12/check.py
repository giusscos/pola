"""Checks the text lengths in whats-new.md against App Store Connect's limits."""
import pathlib
import re

text = (pathlib.Path(__file__).parent / "whats-new.md").read_text()
for lang, body in re.findall(r"^## (\S+)\n(.*?)(?=^## |\Z)", text, re.S | re.M):
    news, promo = re.findall(r"```\n(.*?)\n```", body, re.S)
    ok = len(news) <= 4000 and len(promo) <= 170
    print(f"{lang:6} What's New {len(news):4}/4000  promo {len(promo):3}/170  {'ok' if ok else 'TOO LONG'}")
