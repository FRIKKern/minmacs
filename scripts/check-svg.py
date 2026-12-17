"""Check every SVG referenced by the README, without fetching anything."""

from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET

SVG = "{http://www.w3.org/2000/svg}"


def check(path):
    raw = path.read_text(encoding="utf8")
    if re.search(r"<!DOCTYPE|<!ENTITY|<\?xml-stylesheet", raw, re.I):
        raise ValueError("external XML declarations are not allowed")
    if re.search(r"(?:https?|ftp|file):", raw.replace('xmlns="http://www.w3.org/2000/svg"', ''), re.I):
        raise ValueError("external URL")
    root = ET.fromstring(raw)
    if root.tag != SVG + "svg":
        raise ValueError("expected an SVG root")
    x, y, width, height = map(int, root.get("viewBox", "").split())
    if (x, y) != (0, 0) or width <= 0 or height <= 0:
        raise ValueError("expected a 0 0 W H viewBox with positive dimensions")
    if path.name in {"hero.svg", "hero-light.svg", "hero-dark.svg"} and width != 830:
        raise ValueError("expected a 0 0 830 H viewBox for the hero")
    for tag in ("title", "desc"):
        if not root.findtext(SVG + tag, "").strip():
            raise ValueError("missing " + tag)

    css = []
    refs = set()
    ids = {el.get("id") for el in root.iter()}
    for el in root.iter():
        tag = el.tag.split("}")[-1].lower()
        if tag in ("script", "foreignobject", "set") or tag.startswith("animate"):
            raise ValueError("unexpected element " + tag)
        if tag == "style":
            css.append(el.text or "")
        for key, value in el.attrib.items():
            name = key.split("}")[-1].lower()
            if name.startswith("on") or name == "base":
                raise ValueError("unexpected attribute " + name)
            if name in ("href", "src"):
                if not value.startswith("#"):
                    raise ValueError("external reference " + value[:64])
                refs.add(value[1:])
            if name == "style" or "url" in value.lower():
                css.append(value)

    # XML entities have already been decoded. Only internal paint servers,
    # clip paths and the embedded WOFF2 fonts may be referenced.
    styles = re.sub(r"/\*.*?\*/", "", "\n".join(css), flags=re.S)
    if re.search(r"@import|https?:|\\", styles, re.I):
        raise ValueError("external or escaped CSS reference")
    for url in re.findall(r"url\s*\(([^)]*)\)", styles, re.I):
        url = url.strip().strip("\"'")
        if url.startswith("#"):
            refs.add(url[1:])
        elif not re.fullmatch(r"data:font/woff2;base64,[a-zA-Z0-9+/]+=*", url):
            raise ValueError("unexpected CSS URL " + url[:64])
    if refs - ids:
        raise ValueError("missing SVG targets " + str(refs - ids))
    for count in re.findall(r"steps\s*\(([^,)]*)", styles, re.I):
        if not re.fullmatch(r"[1-9]\d*", count.strip()):
            raise ValueError("invalid step count " + count)
    compact = re.sub(r"\s+", "", styles)
    if "@media(prefers-reduced-motion:reduce){*{animation:none!important}" not in compact:
        raise ValueError("missing reduced-motion freeze")


for filename in sys.argv[1:]:
    try:
        check(Path(filename))
    except (ET.ParseError, ValueError) as error:
        sys.exit(f"{filename}: {error}")
