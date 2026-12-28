#!/usr/bin/env python3
"""Checks that every text key used in the app exists in Arabic and English, with matching placeholders."""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SHELL = ROOT / "Packages/NebulaKit/Sources/AppShell"
ENTRY = re.compile(r'^"((?:[^"\\]|\\.)+)" = "((?:[^"\\]|\\.)*)";$')


def load(language):
    entries = {}
    for number, line in enumerate((SHELL / f"Resources/{language}.lproj/Localizable.strings").read_text("utf-8").splitlines(), 1):
        if not line.strip():
            continue
        match = ENTRY.match(line)
        if not match:
            sys.exit(f"{language}: line {number} cannot be read")
        if match[1] in entries:
            sys.exit(f"{language}: {match[1]} appears twice")
        entries[match[1]] = match[2]
    return entries


english, arabic = load("en"), load("ar")
problems = [f"missing in Arabic: {key}" for key in english.keys() - arabic.keys()]
problems += [f"missing in English: {key}" for key in arabic.keys() - english.keys()]
placeholder = re.compile(r"%[@d]")
for key in english.keys() & arabic.keys():
    if placeholder.findall(english[key]) != placeholder.findall(arabic[key]):
        problems.append(f"placeholders differ: {key}")
    if not arabic[key].strip() or not english[key].strip():
        problems.append(f"empty: {key}")

source = "\n".join(path.read_text("utf-8") for path in SHELL.rglob("*.swift"))
used = set(re.findall(r'"([a-z][A-Za-z]*(?:\.[A-Za-z0-9_]+)+)"', source))
known_roots = {key.split(".")[0] for key in english}
for key in sorted(used):
    if key.split(".")[0] in known_roots and key not in english and re.search(r't(?:\.optional)?\([^)]*"' + re.escape(key) + '"', source):
        problems.append(f"used but not translated: {key}")

# Keys built from enum cases: every case of these types needs a text.
CASES = {
    "phase": ("AgentCore/AgentTask.swift", "TaskPhase"), "step": ("AgentCore/TaskGraph.swift", "StepState"),
    "failure": ("AgentCore/Failures.swift", "FailureClass"), "permission": ("AgentCore/Tool.swift", "PermissionKind"),
    "unsupported": ("AgentPlanner/IntentRouter.swift", "UnsupportedRequest"), "voice": ("VoiceEngine/SpeechPlan.swift", "VoiceState"),
    "route": ("ModelRuntime/ModelRouter.swift", "RoutingReason"), "tier": ("ModelRuntime/ModelCatalog.swift", "ModelTier"),
    "capability": ("ModelRuntime/ModelCatalog.swift", "ModelCapability"), "verification": ("AgentCore/Tool.swift", "VerificationMethod"),
    "cancellation": ("AgentCore/Tool.swift", "CancellationBehavior"), "thermal": ("ModelRuntime/ResourceGovernor.swift", "ThermalLevel"),
}
for prefix, (path, name) in CASES.items():
    text = (SHELL.parent / path).read_text("utf-8")
    body = text[text.index(f"enum {name}"):]
    depth = end = 0
    for end, character in enumerate(body):
        depth += (character == "{") - (character == "}")
        if character == "}" and depth == 0:
            break
    body = re.sub(r"///?.*", "", body[:end])
    for line in re.findall(r"^\s*case ([^\n:.(]+(?:,\n[^\n:.]+)*)$", body, re.M):
        for case in re.split(r"[,\s]+", line.strip()):
            if case and f"{prefix}.{case}" not in english:
                problems.append(f"no text for {name}.{case}")
for tool in re.findall(r'static let \w+ = "([a-z]+\.[a-z_]+)"', (SHELL.parent / "AgentPlanner/IntentRouter.swift").read_text("utf-8")):
    if f"tool.{tool}" not in english:
        problems.append(f"no name for tool {tool}")

if problems:
    sys.exit("\n".join(sorted(problems)))
print(f"{len(english)} texts, complete in both languages")
