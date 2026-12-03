"""Visual Personalities contract for HorneroOS/greeter (R1.4).

Covers the 6 Visual Personalities in components/Signal.js (cozy default for
Cozy + Signal, plus signal, kawaii, quiet, neo, arcade), SDDM theme.conf +
Main.qml wiring, greetd C++/QML wiring (HORNERO_GREETER_PERSONALITY + optional
config fallback), reduced-motion safety, and zero-binding-loop checks.
"""
import configparser
import json
import os
import re
import subprocess
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parent.parent
SIGNAL_JS = REPO_ROOT / "components" / "Signal.js"
SDDM_MAIN = REPO_ROOT / "Main.qml"
GREETD_MAIN = REPO_ROOT / "greetd" / "qml" / "Main.qml"
BACKEND_H = REPO_ROOT / "greetd" / "src" / "backend.h"
BACKEND_CPP = REPO_ROOT / "greetd" / "src" / "backend.cpp"
GREETD_BIN = REPO_ROOT / "greetd" / "build" / "hornero-greetd-greeter"

EXPECTED_IDS = ["cozy", "signal", "kawaii", "quiet", "neo", "arcade"]


def _eval_signal(expr: str):
    script = (
        "const fs=require('fs');const vm=require('vm');"
        f"const src=fs.readFileSync({json.dumps(str(SIGNAL_JS))},'utf8').replace('.pragma library','');"
        "const ctx={};vm.createContext(ctx);vm.runInContext(src,ctx);"
        f"process.stdout.write(JSON.stringify({expr}))"
    )
    out = subprocess.run(
        ["node", "-e", script], capture_output=True, text=True, check=True, timeout=30
    )
    return json.loads(out.stdout)


def test_personalities_enum_and_default():
    data = _eval_signal(
        "{def:ctx.DEFAULT_PERSONALITY, ids:ctx.PERSONALITY_IDS, map:ctx.PERSONALITIES}"
    )
    assert data["def"] == "cozy"
    assert data["ids"] == EXPECTED_IDS
    assert list(data["map"].keys()) == EXPECTED_IDS
    for pid, spec in data["map"].items():
        assert spec["id"] == pid
        assert spec["curveStyle"] in ("smooth", "lively", "snappy")
        assert spec["borderRole"] in ("rule", "ruleStrong")
        assert spec["borderWidth"] in (1, 2)
        assert spec["roundingBias"] > 0
        assert 0.5 <= spec["durationScale"] <= 1.5


@pytest.mark.parametrize(
    ("raw", "expected"),
    [
        ("cozy", "cozy"),
        ("signal", "signal"),
        ("kawaii", "kawaii"),
        ("quiet", "quiet"),
        ("neo", "neo"),
        ("arcade", "arcade"),
        ("  KAWAII  ", "kawaii"),
        ("Signal", "signal"),
        ("", "cozy"),
        ("   ", "cozy"),
        ("unknown-style", "cozy"),
        (None, "cozy"),
    ],
)
def test_normalize_personality_falls_back_to_cozy(raw, expected):
    got = _eval_signal(f"ctx.normalizePersonality({json.dumps(raw)})")
    assert got == expected


def test_personality_radii_and_borders():
    radii = _eval_signal(
        "Object.fromEntries(ctx.PERSONALITY_IDS.map(id => [id, ctx.radii(id)]))"
    )
    # Signal matches the base RFC 0001 RADIUS (3, 5, 8).
    assert radii["signal"] == {"small": 3, "normal": 5, "large": 8}
    # Softer personalities round up; tighter ones sharpen.
    assert radii["kawaii"]["large"] > radii["cozy"]["large"] > radii["signal"]["large"]
    assert radii["signal"]["large"] > radii["neo"]["large"] > radii["arcade"]["large"]
    for pid, r in radii.items():
        assert 1 <= r["small"] < r["normal"] < r["large"], (pid, r)

    borders = _eval_signal(
        "Object.fromEntries(ctx.PERSONALITY_IDS.map(id => [id, {"
        "w: ctx.borderWidth(id, false), "
        "wHC: ctx.borderWidth(id, true), "
        "c: ctx.borderColor(ctx.NIGHT, id, false), "
        "cHC: ctx.borderColor(ctx.NIGHT, id, true)"
        "}]))"
    )
    assert borders["arcade"]["w"] == 2
    assert borders["neo"]["c"] == "#8393A6"  # NIGHT.ruleStrong
    assert borders["arcade"]["c"] == "#8393A6"
    for pid in ("cozy", "signal", "kawaii", "quiet"):
        assert borders[pid]["w"] == 1
        assert borders[pid]["c"] == "#2D3B4B"  # NIGHT.rule
    for pid in EXPECTED_IDS:
        assert borders[pid]["wHC"] >= 1
        assert borders[pid]["cHC"] == "#8393A6"


def test_horizon_wash_and_high_contrast_gate():
    washes = _eval_signal(
        "Object.fromEntries(ctx.PERSONALITY_IDS.map(id => [id, {"
        "night: ctx.horizonWash(ctx.NIGHT, id, false, false), "
        "day: ctx.horizonWash(ctx.DAY, id, false, true), "
        "hc: ctx.horizonWash(ctx.CONTRAST, id, true, false)"
        "}]))"
    )
    for pid in EXPECTED_IDS:
        assert washes[pid]["hc"]["active"] is False
        for mode in ("night", "day"):
            for stop in ("top", "bottom"):
                assert re.fullmatch(r"#[0-9a-fA-F]{8}", washes[pid][mode][stop])
    # Warm personalities have active wash; high-contrast disables every wash.
    for pid in ("cozy", "kawaii", "arcade", "neo", "signal", "quiet"):
        assert washes[pid]["night"]["active"] is True


def test_personality_curves_and_durations_respect_reduced_motion():
    res = _eval_signal(
        "({"
        "cozySettle: ctx.curve('settle', false, 'cozy'),"
        "signalSettle: ctx.curve('settle', false, 'signal'),"
        "neoSettle: ctx.curve('settle', false, 'neo'),"
        "reducedSettle: ctx.curve('settle', true, 'kawaii'),"
        "livelyRef: ctx.CURVE.settleLively,"
        "smoothRef: ctx.CURVE.settle,"
        "stdRef: ctx.CURVE.standard,"
        "durs: Object.fromEntries(ctx.PERSONALITY_IDS.map(id => [id, {"
        "  scan: ctx.duration('scan', false, id),"
        "  scanRed: ctx.duration('scan', true, id),"
        "  fadeMed: ctx.fadeDuration('medium', false, id),"
        "  fadeMedRed: ctx.fadeDuration('medium', true, id),"
        "  fadeQuickRed: ctx.fadeDuration('quick', true, id)"
        "}])),"
        "compatDur: ctx.duration('scan', false),"
        "compatFadeRed: ctx.fadeDuration('medium', true)"
        "})"
    )
    assert res["cozySettle"] == res["livelyRef"]
    assert res["signalSettle"] == res["smoothRef"]
    assert res["neoSettle"] == res["stdRef"]
    assert res["reducedSettle"] == res["stdRef"]
    assert res["compatDur"] == 480
    assert res["compatFadeRed"] == 90

    for pid in EXPECTED_IDS:
        d = res["durs"][pid]
        assert d["scan"] > 0
        assert d["scanRed"] == 0
        assert d["fadeMedRed"] <= 90
        assert d["fadeQuickRed"] <= 90
    assert res["durs"]["arcade"]["scan"] < res["durs"]["signal"]["scan"] < res["durs"]["kawaii"]["scan"]


def test_theme_conf_and_sddm_main_wire_personality():
    cp = configparser.ConfigParser()
    cp.optionxform = str
    cp.read(REPO_ROOT / "theme.conf", encoding="utf-8")
    assert cp["General"]["personality"] == "cozy"

    main = SDDM_MAIN.read_text(encoding="utf-8")
    assert 'Signal.normalizePersonality(config.personality || "cozy")' in main
    for token in (
        "personalityId",
        "personalityRadii",
        "personalityBorderWidth",
        "personalityBorderColor",
        "horizonWash",
        "horizonGlowWash",
    ):
        assert token in main, token
    assert "Signal.curve(" in main


def test_greetd_wires_env_config_and_qml():
    backend_h = BACKEND_H.read_text(encoding="utf-8")
    backend_cpp = BACKEND_CPP.read_text(encoding="utf-8")
    greetd_qml = GREETD_MAIN.read_text(encoding="utf-8")

    assert "Q_PROPERTY(QString personality READ personality CONSTANT)" in backend_h
    assert "HORNERO_GREETER_PERSONALITY" in backend_cpp
    assert 'QStringLiteral("cozy")' in backend_cpp
    assert "Signal.normalizePersonality(backend.personality" in greetd_qml
    for token in (
        "personalityId",
        "personalityRadii",
        "personalityBorderWidth",
        "personalityBorderColor",
        "horizonWash",
        "horizonGlowWash",
    ):
        assert token in greetd_qml, token


def test_no_acyclic_or_self_referential_personality_bindings():
    for path in (SDDM_MAIN, GREETD_MAIN):
        text = path.read_text(encoding="utf-8")
        # Each derived personality property must be readonly and cannot reference itself
        # (ignoring Signal.<fn>(...) helper calls).
        for prop in (
            "personalityId",
            "personality",
            "personalityRadii",
            "personalityBorderWidth",
            "personalityBorderColor",
            "horizonWash",
        ):
            m = re.search(rf"readonly property \w+ {prop}:\s*(.+)", text)
            assert m, (path.name, prop)
            rhs_no_signal = re.sub(r"\bSignal\.\w+", "", m.group(1))
            assert not re.search(rf"\b{prop}\b", rhs_no_signal), (path.name, prop, m.group(1))


@pytest.mark.skipif(
    not GREETD_BIN.exists(),
    reason="greetd binary not built (cmake -S greetd -B greetd/build)",
)
@pytest.mark.parametrize("personality", ["cozy", "kawaii", "arcade", "invalid-name"])
def test_greetd_offscreen_has_zero_binding_loops(tmp_path, personality):
    shot = tmp_path / f"greetd-{personality}.png"
    env = {
        **os.environ,
        "QT_QPA_PLATFORM": "offscreen",
        "HORNERO_GREETER_PERSONALITY": personality,
    }
    proc = subprocess.run(
        [str(GREETD_BIN), "--screenshot", str(shot)],
        env=env,
        capture_output=True,
        text=True,
        timeout=20,
    )
    assert proc.returncode == 0, proc.stderr
    assert shot.is_file() and shot.stat().st_size > 0
    assert "Binding loop detected" not in proc.stderr, proc.stderr


def test_all_personalities_and_modes_respect_reduced_motion_caps():
    res = _eval_signal(
        "({"
        "keys: Object.keys(ctx.DURATION),"
        "modes: ['night', 'day', 'contrast'].map(mode => ({"
        "  mode,"
        "  sig: mode === 'contrast' ? ctx.palette(true, false) : ctx.palette(false, mode === 'day'),"
        "  personalities: ctx.PERSONALITY_IDS.map(pid => ({"
        "    pid,"
        "    radii: ctx.radii(pid),"
        "    bw: ctx.borderWidth(pid, mode === 'contrast'),"
        "    bc: ctx.borderColor(mode === 'contrast' ? ctx.CONTRAST : (mode === 'day' ? ctx.DAY : ctx.NIGHT), pid, mode === 'contrast'),"
        "    durations: Object.keys(ctx.DURATION).map(k => ({"
        "      k,"
        "      spatial: ctx.duration(k, true, pid),"
        "      fade: ctx.fadeDuration(k, true, pid),"
        "      fullFade: ctx.fadeDuration(k, false, pid)"
        "    }))"
        "  }))"
        "}))"
        "})"
    )
    for m in res["modes"]:
        for p in m["personalities"]:
            assert 1 <= p["radii"]["small"] < p["radii"]["normal"] < p["radii"]["large"], (m["mode"], p["pid"])
            assert p["bw"] >= 1
            if m["mode"] == "contrast":
                assert p["bc"] == m["sig"]["ruleStrong"]
            for d in p["durations"]:
                assert d["spatial"] == 0, (m["mode"], p["pid"], d["k"])
                assert 0 < d["fade"] <= 90, (m["mode"], p["pid"], d["k"])
                assert d["fullFade"] > 0, (m["mode"], p["pid"], d["k"])


def test_sddm_components_wire_personality_and_high_contrast():
    for comp in ("ChannelStrip.qml", "ChoiceList.qml", "SignalButton.qml", "SignalField.qml", "SignalSelect.qml"):
        text = (REPO_ROOT / "components" / comp).read_text(encoding="utf-8")
        assert "property string personalityId" in text, comp
        assert "property bool highContrast" in text, comp
        for call in re.findall(r"Signal\.(?:duration|fadeDuration)\([^)]*\)", text):
            assert "personalityId" in call, (comp, call)


@pytest.mark.skipif(
    not GREETD_BIN.exists(),
    reason="greetd binary not built (cmake -S greetd -B greetd/build)",
)
@pytest.mark.parametrize(
    "extra_env",
    [
        {"HORNERO_GREETER_PERSONALITY": "arcade", "HORNERO_GREETER_REDUCED_MOTION": "true", "HORNERO_GREETER_COLOR_SCHEME": "day"},
        {"HORNERO_GREETER_PERSONALITY": "kawaii", "HORNERO_GREETER_HIGH_CONTRAST": "true", "HORNERO_GREETER_LARGE_TEXT": "true"},
        {"HORNERO_GREETER_PERSONALITY": "quiet", "HORNERO_GREETER_REDUCED_MOTION": "true", "HORNERO_GREETER_LANGUAGE": "es"},
    ],
)
def test_greetd_offscreen_accessibility_and_reduced_motion_modes(tmp_path, extra_env):
    shot = tmp_path / "greetd-a11y.png"
    env = {**os.environ, "QT_QPA_PLATFORM": "offscreen", **extra_env}
    proc = subprocess.run(
        [str(GREETD_BIN), "--screenshot", str(shot)],
        env=env,
        capture_output=True,
        text=True,
        timeout=20,
    )
    assert proc.returncode == 0, proc.stderr
    assert shot.is_file() and shot.stat().st_size > 0
    assert "Binding loop detected" not in proc.stderr, proc.stderr
    assert "QQmlApplicationEngine failed to load component" not in proc.stderr, proc.stderr
    assert "QQmlApplicationEngine failed to load component" not in proc.stderr, proc.stderr


@pytest.mark.skipif(
    not GREETD_BIN.exists(),
    reason="greetd binary not built (cmake -S greetd -B greetd/build)",
)
def test_greetd_reads_optional_config_file(tmp_path):
    cfg = tmp_path / "hornero-greeter.conf"
    cfg.write_text("[General]\npersonality=neo\n", encoding="utf-8")
    shot = tmp_path / "greetd-cfg.png"
    env = {k: v for k, v in os.environ.items() if k != "HORNERO_GREETER_PERSONALITY"}
    env["QT_QPA_PLATFORM"] = "offscreen"
    env["HORNERO_GREETER_CONFIG"] = str(cfg)
    proc = subprocess.run(
        [str(GREETD_BIN), "--screenshot", str(shot)],
        env=env,
        capture_output=True,
        text=True,
        timeout=20,
    )
    assert proc.returncode == 0, proc.stderr
    assert shot.is_file() and shot.stat().st_size > 0
    assert "Binding loop detected" not in proc.stderr, proc.stderr


def test_all_personalities_and_modes_respect_reduced_motion_caps():
    res = _eval_signal(
        "({"
        "keys: Object.keys(ctx.DURATION),"
        "modes: ['night', 'day', 'contrast'].map(mode => ({"
        "  mode,"
        "  sig: mode === 'contrast' ? ctx.palette(true, false) : ctx.palette(false, mode === 'day'),"
        "  personalities: ctx.PERSONALITY_IDS.map(pid => ({"
        "    pid,"
        "    radii: ctx.radii(pid),"
        "    bw: ctx.borderWidth(pid, mode === 'contrast'),"
        "    bc: ctx.borderColor(mode === 'contrast' ? ctx.CONTRAST : (mode === 'day' ? ctx.DAY : ctx.NIGHT), pid, mode === 'contrast'),"
        "    durations: Object.keys(ctx.DURATION).map(k => ({"
        "      k,"
        "      spatial: ctx.duration(k, true, pid),"
        "      fade: ctx.fadeDuration(k, true, pid),"
        "      fullFade: ctx.fadeDuration(k, false, pid)"
        "    }))"
        "  }))"
        "}))"
        "})"
    )
    for m in res["modes"]:
        for p in m["personalities"]:
            assert 1 <= p["radii"]["small"] < p["radii"]["normal"] < p["radii"]["large"], (m["mode"], p["pid"])
            assert p["bw"] >= 1
            if m["mode"] == "contrast":
                assert p["bc"] == m["sig"]["ruleStrong"]
            for d in p["durations"]:
                assert d["spatial"] == 0, (m["mode"], p["pid"], d["k"])
                assert 0 < d["fade"] <= 90, (m["mode"], p["pid"], d["k"])
                assert d["fullFade"] > 0, (m["mode"], p["pid"], d["k"])


def test_sddm_components_wire_personality_and_high_contrast():
    for comp in ("ChannelStrip.qml", "ChoiceList.qml", "SignalButton.qml", "SignalField.qml", "SignalSelect.qml"):
        text = (REPO_ROOT / "components" / comp).read_text(encoding="utf-8")
        assert "property string personalityId" in text, comp
        assert "property bool highContrast" in text, comp
        for call in re.findall(r"Signal\.(?:duration|fadeDuration)\([^)]*\)", text):
            assert "personalityId" in call, (comp, call)


@pytest.mark.skipif(
    not GREETD_BIN.exists(),
    reason="greetd binary not built (cmake -S greetd -B greetd/build)",
)
@pytest.mark.parametrize(
    "extra_env",
    [
        {"HORNERO_GREETER_PERSONALITY": "arcade", "HORNERO_GREETER_REDUCED_MOTION": "true", "HORNERO_GREETER_COLOR_SCHEME": "day"},
        {"HORNERO_GREETER_PERSONALITY": "kawaii", "HORNERO_GREETER_HIGH_CONTRAST": "true", "HORNERO_GREETER_LARGE_TEXT": "true"},
        {"HORNERO_GREETER_PERSONALITY": "quiet", "HORNERO_GREETER_REDUCED_MOTION": "true", "HORNERO_GREETER_LANGUAGE": "es"},
    ],
)
def test_greetd_offscreen_accessibility_and_reduced_motion_modes(tmp_path, extra_env):
    shot = tmp_path / "greetd-a11y.png"
    env = {**os.environ, "QT_QPA_PLATFORM": "offscreen", **extra_env}
    proc = subprocess.run(
        [str(GREETD_BIN), "--screenshot", str(shot)],
        env=env,
        capture_output=True,
        text=True,
        timeout=20,
    )
    assert proc.returncode == 0, proc.stderr
    assert shot.is_file() and shot.stat().st_size > 0
    assert "Binding loop detected" not in proc.stderr, proc.stderr
    assert "QQmlApplicationEngine failed to load component" not in proc.stderr, proc.stderr
