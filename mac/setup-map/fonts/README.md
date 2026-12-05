# Fonts embedded in system-template.html

The System Map page uses IBM Plex Sans (400, 500, 600, 700) and IBM Plex Mono (400, 500),
like the Nov 7, 2026 page it replaces. They are embedded in the template as base64
`@font-face` rules, so the page looks the same offline (the AI-Vault copy in Obsidian) and
makes no request to Google Fonts or anyone else.

- Source: the official repository https://github.com/IBM/plex, the "Latin1" split web fonts
  (about 20 KB each), for example
  `packages/plex-sans/fonts/split/woff2/IBMPlexSans-Regular-Latin1.woff2` and
  `packages/plex-mono/fonts/split/woff2/IBMPlexMono-Regular-Latin1.woff2`.
  Downloaded 2026-12-05 (Plex Sans 3.393, Plex Mono 2.327).
- Licence: SIL Open Font License 1.1, copied here as `OFL.txt`. It allows embedding and
  redistribution with the licence.
- Characters outside Latin-1 (arrows, some symbols) fall back to the system font.

To refresh them, download the six `.woff2` files into a new empty folder and run, from the
repo root (replace FONT_DIR):

```
python3 - FONT_DIR <<'PY'
import base64, re, sys
d = sys.argv[1]
faces = [("IBM Plex Sans", w, f"IBMPlexSans-{n}-Latin1.woff2") for w, n in
         [(400, "Regular"), (500, "Medium"), (600, "SemiBold"), (700, "Bold")]]
faces += [("IBM Plex Mono", w, f"IBMPlexMono-{n}-Latin1.woff2") for w, n in [(400, "Regular"), (500, "Medium")]]
css = "".join("@font-face{font-family:\"%s\";font-weight:%d;font-style:normal;font-display:swap;"
              "src:url(data:font/woff2;base64,%s) format(\"woff2\")}\n"
              % (f, w, base64.b64encode(open(f"{d}/{n}", "rb").read()).decode()) for f, w, n in faces)
p = "mac/setup-map/system-template.html"; s = open(p).read()
s = re.sub(r"(/\* fonts:start[^\n]*\*/\n).*?(/\* fonts:end \*/)", lambda m: m.group(1) + css + m.group(2), s, flags=re.S)
open(p, "w").write(s)
PY
```
