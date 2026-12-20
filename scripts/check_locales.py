"""Check translation coverage and ICU argument names before Flutter generation."""
import json
from pathlib import Path
import re
import sys


def messages(path):
    with path.open(encoding="utf-8") as stream:
        return {key: value for key, value in json.load(stream).items()
                if not key.startswith("@")}


def parameters(message):
    # Literal words such as one{yesterday} are ICU branches, not parameters.
    return set(re.findall(r"(?<![A-Za-z0-9_=])\{([A-Za-z][A-Za-z0-9_]*)\s*(?=\}|,\s*(?:plural|select|selectordinal)\s*,)", message))


root = Path(__file__).resolve().parents[1] / "lib/l10n"
source = messages(root / "app_en.arb")
paths = sorted(root.glob("app_*.arb"))
errors = []
for path in paths:
    text = messages(path)
    for key, original in source.items():
        if not text.get(key, "").strip() and original.strip():
            errors.append(f"{path.name} missing {key}")
        elif parameters(original) != parameters(text.get(key, "")):
            errors.append(f"{path.name} arguments differ in {key}")
    if len(text.get("colorNames", "").split(",")) != 5:
        errors.append(f"{path.name} needs five annotation color names")
if errors:
    sys.exit("\n".join(errors))
print(f"{len(paths)} locales, {len(source)} message keys, all arguments matched")
