#!/usr/bin/env python3
"""Parameterized strict acyclic module DAG verifier for common/src and native macOS apps.

Usage:
  check-dag.py --check-common <common_src_dir>
  check-dag.py <src_root> <dag.json>
  check-dag.py --check-common <common_src_dir> <src_root> <dag.json>
"""

import json
import os
import re
import sys

# Strict internal tiering inside common/src/:
# Tier 0 (pure non-UI): mc_json, mc_db, mc_mem
# Tier 1 (graphics/views): mc_view, mc_image
# Tier 2 (higher-level UI & harness): mc_list, mc_test
COMMON_TIERS = {
    "mc_json": 0,
    "mc_db": 0,
    "mc_mem": 0,
    "mc_view": 1,
    "mc_image": 1,
    "mc_list": 2,
    "mc_test": 2,
}

COMMON_HEADERS = {f"{stem}.h" for stem in COMMON_TIERS}
COMMON_UI_HEADERS = {"mc_view.h", "mc_list.h", "mc_image.h", "mc_test.h"}
COMMON_FORBIDDEN_SYS = {"SwiftUI", "AVFoundation", "WebKit"}
# Files in common/src/ that must never pull in AppKit/Cocoa headers.
COMMON_NON_UI_FILES = {"mc_json.h", "mc_json.m", "mc_db.h", "mc_db.m", "mc_mem.h"}

BLOCK_COMMENT_RE = re.compile(r"/\*.*?\*/", re.DOTALL)
IMPORT_RE = re.compile(r'^\s*#\s*(?:import|include)\s+"([^"]+)"', re.MULTILINE)
SYS_IMPORT_RE = re.compile(r'^\s*#\s*(?:import|include)\s+<([^/>]+)[/>]', re.MULTILINE)


def read_stripped(path: str) -> str:
    with open(path, "r", encoding="utf-8") as fh:
        return BLOCK_COMMENT_RE.sub("", fh.read())


def detect_cycles(graph: dict[str, set[str]], label: str = "") -> list[str]:
    """3-color DFS cycle detection."""
    color = {node: 0 for node in graph}
    stack: list[str] = []
    cycles: list[str] = []

    def dfs(u: str) -> None:
        color[u] = 1
        stack.append(u)
        for v in sorted(graph.get(u, ())):
            if v not in color:
                continue
            if color[v] == 1:
                idx = stack.index(v)
                cycle = " -> ".join(stack[idx:] + [v])
                prefix = f"{label}: " if label else ""
                cycles.append(f"{prefix}Cycle detected: {cycle}")
            elif color[v] == 0:
                dfs(v)
        stack.pop()
        color[u] = 2

    for node in sorted(graph):
        if color[node] == 0:
            dfs(node)
    return cycles


def check_common(common_dir: str) -> int:
    if not os.path.isdir(common_dir):
        print(f"FAIL: missing common source directory {common_dir}", file=sys.stderr)
        return 1

    violations: list[str] = []
    existing_files = set(os.listdir(common_dir))
    graph: dict[str, set[str]] = {}

    for root, dirs, files in os.walk(common_dir):
        if root != common_dir:
            rel = os.path.relpath(root, common_dir)
            violations.append(f"common/src must stay flat; unexpected subdirectory '{rel}'")
            continue
        for name in sorted(files):
            if not name.endswith((".h", ".m", ".c")):
                continue
            stem = os.path.splitext(name)[0]
            if stem not in COMMON_TIERS:
                violations.append(f"{os.path.join(root, name)}: unknown common module '{stem}'")
                continue
            graph.setdefault(stem, set())

            path = os.path.join(root, name)
            content = read_stripped(path)

            forbidden_sys = set(COMMON_FORBIDDEN_SYS)
            if name in COMMON_NON_UI_FILES:
                forbidden_sys |= {"AppKit", "Cocoa"}

            for sys_inc in SYS_IMPORT_RE.findall(content):
                if sys_inc in forbidden_sys:
                    violations.append(
                        f"{path}: common file '{name}' must not import system framework <{sys_inc}>"
                    )

            for inc in IMPORT_RE.findall(content):
                if "/" in inc or inc not in existing_files:
                    violations.append(
                        f"{path}: common/src must never import app/external header \"{inc}\""
                    )
                    continue
                target_stem = os.path.splitext(inc)[0]
                if target_stem == stem:
                    continue
                if target_stem not in COMMON_TIERS:
                    violations.append(
                        f"{path}: unknown common dependency '{stem}' -> '{target_stem}' (#import \"{inc}\")"
                    )
                    continue
                graph[stem].add(target_stem)
                if COMMON_TIERS[target_stem] >= COMMON_TIERS[stem]:
                    violations.append(
                        f"{path}: common tier violation '{stem}' (tier {COMMON_TIERS[stem]}) -> "
                        f"'{target_stem}' (tier {COMMON_TIERS[target_stem]}) (#import \"{inc}\")"
                    )

    violations.extend(detect_cycles(graph, label="common/src"))

    if violations:
        for v in violations:
            print(f"DAG VIOLATION: {v}", file=sys.stderr)
        return 1

    ordered = sorted(graph.keys(), key=lambda s: (COMMON_TIERS[s], s))
    summary = ", ".join(f"{m}->[{','.join(sorted(graph[m]))}]" for m in ordered)
    print(f"COMMON DAG OK ({len(ordered)} modules, 0 cycles): {summary}")
    return 0


def discover_modules(src_root: str, split_dirs: set[str]) -> list[tuple[str, str]]:
    found: list[tuple[str, str]] = []
    for entry in sorted(os.listdir(src_root)):
        full = os.path.join(src_root, entry)
        if not os.path.isdir(full):
            continue
        if entry in split_dirs:
            has_loose = False
            for sub in sorted(os.listdir(full)):
                sub_full = os.path.join(full, sub)
                if os.path.isdir(sub_full):
                    found.append((f"{entry}/{sub}", sub_full))
                elif sub.endswith((".h", ".m", ".c")):
                    has_loose = True
            if has_loose:
                found.append((entry, full))
        else:
            found.append((entry, full))
    return found


def resolve_import_target(inc: str, current_mod: str, split_dirs: set[str]) -> tuple[str, str]:
    """Returns (target_module, target_file_stem) for a non-common quoted include."""
    parts = inc.split("/")
    stem = os.path.splitext(parts[-1])[0]
    if len(parts) == 1:
        return current_mod, stem
    if parts[0] in split_dirs:
        if len(parts) == 2 and parts[1].endswith((".h", ".m", ".c")):
            return parts[0], stem
        return f"{parts[0]}/{parts[1]}", stem
    return parts[0], stem


def parse_file_tier_spec(raw_spec, top_no_cross: set[int]) -> tuple[dict[str, int], set[int]]:
    if isinstance(raw_spec, dict) and "tiers" in raw_spec and isinstance(raw_spec["tiers"], dict):
        tiers = {k: int(v) for k, v in raw_spec["tiers"].items()}
        no_cross = {int(t) for t in raw_spec.get("no_cross_import_tiers", [])} | top_no_cross
        return tiers, no_cross
    if isinstance(raw_spec, dict):
        tiers = {k: int(v) for k, v in raw_spec.items() if isinstance(v, int)}
        raw_nc = raw_spec.get("no_cross_import_tiers", [])
        no_cross = ({int(t) for t in raw_nc} if isinstance(raw_nc, list) else set()) | top_no_cross
        return tiers, no_cross
    return {}, top_no_cross


def check_app(src_root: str, config_path: str) -> int:
    if not os.path.isdir(src_root):
        print(f"FAIL: missing source directory {src_root}", file=sys.stderr)
        return 1
    if not os.path.isfile(config_path):
        print(f"FAIL: missing DAG config {config_path}", file=sys.stderr)
        return 1

    with open(config_path, "r", encoding="utf-8") as fh:
        cfg = json.load(fh)

    layers: list[str] = list(cfg.get("layers", []))
    allowed_deps: dict[str, set[str]] = {
        k: set(v) for k, v in cfg.get("allowed_deps", {}).items()
    }
    split_dirs: set[str] = set(cfg.get("split_dirs", []))
    global_forbidden_sys: set[str] = set(cfg.get("global_forbidden_system", []))
    forbidden_sys_map: dict[str, set[str]] = {
        k: set(v) for k, v in cfg.get("forbidden_system", {}).items()
    }
    top_no_cross: set[int] = {int(t) for t in cfg.get("no_cross_import_tiers", [])}
    raw_file_tiers: dict = cfg.get("file_tiers", {})
    file_tiers_map: dict[str, tuple[dict[str, int], set[int]]] = {
        mod: parse_file_tier_spec(spec, top_no_cross)
        for mod, spec in raw_file_tiers.items()
    }

    layer_index = {m: i for i, m in enumerate(layers)}
    discovered = discover_modules(src_root, split_dirs)
    graph: dict[str, set[str]] = {m: set() for m, _ in discovered}
    intra_graphs: dict[str, dict[str, set[str]]] = {}
    violations: list[str] = []

    for mod, mod_dir in discovered:
        if mod not in allowed_deps:
            violations.append(f"Unknown module '{mod}' not declared in DAG ({config_path})")
            continue

        forbidden_sys = global_forbidden_sys | forbidden_sys_map.get(mod, set())
        forbids_appkit = "AppKit" in forbidden_sys
        has_tiers = mod in file_tiers_map
        tiers, no_cross_tiers = file_tiers_map.get(mod, ({}, set()))
        if has_tiers:
            intra_graphs.setdefault(mod, {})

        for root, _, files in os.walk(mod_dir):
            # When split_dirs matched loose files in a split parent, do not walk into child modules.
            if mod in split_dirs and root != mod_dir:
                continue
            for name in sorted(files):
                if not name.endswith((".h", ".m", ".c")):
                    continue
                path = os.path.join(root, name)
                src_stem = os.path.splitext(name)[0]
                if has_tiers:
                    if src_stem not in tiers:
                        violations.append(
                            f"{path}: file stem '{src_stem}' not declared in file_tiers for '{mod}'"
                        )
                    else:
                        intra_graphs[mod].setdefault(src_stem, set())

                content = read_stripped(path)

                for sys_inc in SYS_IMPORT_RE.findall(content):
                    if sys_inc in forbidden_sys:
                        violations.append(
                            f"{path}: module '{mod}' must not import system framework <{sys_inc}>"
                        )

                for inc in IMPORT_RE.findall(content):
                    inc_base = os.path.basename(inc)
                    if inc in COMMON_HEADERS or ("/" not in inc and inc_base in COMMON_HEADERS):
                        if forbids_appkit and inc_base in COMMON_UI_HEADERS:
                            violations.append(
                                f"{path}: non-UI module '{mod}' (forbids AppKit) must not import "
                                f"UI common header \"{inc}\""
                            )
                        continue

                    target_mod, target_stem = resolve_import_target(inc, mod, split_dirs)
                    if target_mod == mod:
                        if has_tiers and target_stem != src_stem:
                            if src_stem in tiers and target_stem not in tiers:
                                violations.append(
                                    f"{path}: intra-module import target '{target_stem}' not declared "
                                    f"in file_tiers for '{mod}' (#import \"{inc}\")"
                                )
                            elif src_stem in tiers and target_stem in tiers:
                                intra_graphs[mod][src_stem].add(target_stem)
                                src_tier = tiers[src_stem]
                                dst_tier = tiers[target_stem]
                                if dst_tier > src_tier:
                                    violations.append(
                                        f"{path}: file tier violation in '{mod}': '{src_stem}' (tier {src_tier}) -> "
                                        f"'{target_stem}' (tier {dst_tier}) (#import \"{inc}\")"
                                    )
                                elif dst_tier == src_tier and src_tier in no_cross_tiers:
                                    violations.append(
                                        f"{path}: forbidden peer cross-import in '{mod}' tier {src_tier}: "
                                        f"'{src_stem}' -> '{target_stem}' (#import \"{inc}\")"
                                    )
                        continue

                    graph[mod].add(target_mod)
                    if target_mod not in allowed_deps[mod]:
                        violations.append(
                            f"{path}: forbidden dependency '{mod}' -> '{target_mod}' (#import \"{inc}\")"
                        )
                    elif (
                        target_mod in layer_index
                        and mod in layer_index
                        and layer_index[target_mod] >= layer_index[mod]
                    ):
                        violations.append(
                            f"{path}: topological layer violation '{mod}' -> '{target_mod}' (#import \"{inc}\")"
                        )

    violations.extend(detect_cycles(graph))
    for mod, sub_graph in sorted(intra_graphs.items()):
        violations.extend(detect_cycles(sub_graph, label=f"module '{mod}'"))

    if violations:
        for v in violations:
            print(f"DAG VIOLATION: {v}", file=sys.stderr)
        return 1

    ordered = [m for m in layers if m in graph] + sorted(m for m in graph if m not in layer_index)
    summary = ", ".join(f"{m}->[{','.join(sorted(graph[m]))}]" for m in ordered)
    print(f"DAG OK ({len(ordered)} modules, 0 cycles): {summary}")
    return 0


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print(
            "Usage:\n"
            "  check-dag.py --check-common <common_src_dir>\n"
            "  check-dag.py <src_root> <dag.json>",
            file=sys.stderr,
        )
        return 2

    rc = 0
    idx = 1
    if argv[idx] == "--check-common":
        if idx + 1 >= len(argv):
            print("FAIL: --check-common requires <common_src_dir>", file=sys.stderr)
            return 2
        rc = check_common(argv[idx + 1])
        idx += 2
        if rc != 0 or idx >= len(argv):
            return rc

    if idx + 1 >= len(argv):
        print("FAIL: expected <src_root> <dag.json>", file=sys.stderr)
        return 2

    return check_app(argv[idx], argv[idx + 1])


if __name__ == "__main__":
    sys.exit(main(sys.argv))
