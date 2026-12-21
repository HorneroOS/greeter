"""ES/EN copy: both tables complete, every key the QML uses exists, the
language follows the locale, and the voice rules hold."""
import json
import re
import subprocess
from collections import Counter
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parent.parent
STRINGS = REPO_ROOT / "components" / "Strings.js"
QML = [
    REPO_ROOT / "Main.qml",
    *sorted((REPO_ROOT / "components").rglob("*.qml")),
    *sorted((REPO_ROOT / "greetd" / "qml").rglob("*.qml")),
]


def _run(expr):
    script = (
        "const fs=require('fs');const vm=require('vm');"
        f"const src=fs.readFileSync({json.dumps(str(STRINGS))},'utf8').replace('.pragma library','');"
        "const ctx={};vm.createContext(ctx);vm.runInContext(src,ctx);"
        f"process.stdout.write(JSON.stringify({expr}))"
    )
    out = subprocess.run(["node", "-e", script], capture_output=True, encoding="utf-8", check=True, timeout=30)
    return json.loads(out.stdout)


@pytest.fixture(scope="module")
def tables():
    return _run("{en:ctx.EN,es:ctx.ES}")


def test_both_languages_define_every_key(tables):
    assert set(tables["en"]) == set(tables["es"])


def test_no_blank_translations(tables):
    for lang, table in tables.items():
        for key, text in table.items():
            assert isinstance(text, str) and text.strip(), (lang, key)


def test_placeholders_match(tables):
    # Translators can reorder Qt arguments, but not drop or repeat one.
    def slots(text):
        return Counter(re.findall(r"%L?(?:[0-9]+|n)", text))

    for key, english in tables["en"].items():
        assert slots(english) == slots(tables["es"][key]), key


def test_every_key_used_by_the_qml_exists(tables):
    calls = re.compile(r"""(?:\btr\s*\(|\bStrings\.t\s*\([^,]+,)\s*['"]([^'"]+)['"]\s*(\+?)""")
    power = {"suspend", "restart", "shutdown"}
    used = set()
    for path in QML:
        text = path.read_text(encoding="utf-8")
        for key, following in calls.findall(text):
            if following == "+" and key in {"greeting.", "greetingPlain.", "confirm."}:
                continue
            used.add(key)
        # SDDM passes the kind directly. greetd uses a model for its buttons.
        power.update(re.findall(r"""\brequestPower\s*\(\s*['"]([\w-]+)['"]""", text))
        if re.search(r"\brequestPower\s*\(\s*modelData\.kind\s*\)", text):
            power.update(re.findall(r"""['"]kind['"]\s*:\s*['"]([\w-]+)['"]""", text))
    # Keys built at runtime: greeting.<daypart>, greetingPlain.<daypart>,
    # confirm.<kind> and the power labels.
    for part in ("morning", "afternoon", "evening", "night"):
        used |= {f"greeting.{part}", f"greetingPlain.{part}"}
    for kind in power:
        used |= {f"confirm.{kind}", kind}
    missing = used - set(tables["en"])
    assert not missing, missing


def test_language_follows_locale_unless_forced():
    got = _run("[ctx.pick('auto','es_AR'),ctx.pick('auto','es'),ctx.pick('auto','en_US'),"
               "ctx.pick('auto',''),ctx.pick('en','es_AR'),ctx.pick('es','en_GB'),ctx.pick('fr','es_ES')]")
    assert got == ["es", "es", "en", "en", "en", "es", "es"]


def test_missing_keys_fall_back_visibly():
    assert _run("[ctx.t('es','login'),ctx.t('de','login'),ctx.t('es','no.such.key')]") == [
        "Ingresar", "Log in", "no.such.key"]


def test_daypart_windows_match_the_shell_microcopy():
    got = _run("[0,4,5,11,12,17,18,22,23].map(ctx.daypart)")
    assert got == ["night", "night", "morning", "morning", "afternoon", "afternoon",
                   "evening", "evening", "night"]


def test_voice_rules(tables):
    # Shell microcopy rules: no exclamation marks, no emoji, short greetings.
    for lang, table in tables.items():
        for key, text in table.items():
            assert "!" not in text and "¡" not in text, (lang, key)
            assert all(ord(ch) < 0x2190 or ch in "…·−" for ch in text), (lang, key)
            if key.startswith("greeting"):
                assert len(text) <= 48, (lang, key)


def test_spanish_uses_voseo(tables):
    es = tables["es"]
    assert es["noResponse"].endswith("Probá de nuevo.")
    assert es["secondary"].startswith("INICIÁ")
    # Common regressions in greeter prompts. Match whole words and keep
    # accents significant: "tu sesión" and "iniciá" are both valid.
    non_voseo = re.compile(
        r"\b(tú|vosotros|vosotras|vuestr[oa]s?|quieres|queréis|puedes|podéis|tienes|tenéis|"
        r"escribe|escribid|pruebes|probad|iniciad|consultad|revisa|revisad|acomódate|acomodaos|"
        r"ingresa|ingresad|intenta|intentad)\b|"
        # Limit ambiguous imperatives to prompts, e.g. not "modo de prueba".
        r"(?:^|[.:?]\s+|primero\s+)(prueba|consulta|inicia)\b",
        re.IGNORECASE,
    )
    for key, text in es.items():
        assert not non_voseo.search(text), (key, text)
