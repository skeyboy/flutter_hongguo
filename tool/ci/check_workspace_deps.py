#!/usr/bin/env python3
"""Static guard for the Dart workspace: layer direction, implicit local
dependency, dependency cycle and portable-entry purity.

The root pubspec keeps every version in one place and the members write `any`;
that buys version consistency at the cost of two failure modes pub never
reports:

* an import of a sibling package that no member pubspec declares -- it
  resolves through the workspace package config, so it compiles fine and only
  shows up when a package is lifted out of the repo;
* a dependency edge that reverses the intended layer order, which is how the
  topology in README.md rots one import at a time.

A cycle between members cannot reach `pub get` (pub rejects it), but the same
cycle written as an undeclared import can, so both are checked here.

Usage:
    python3 tool/ci/check_workspace_deps.py [--root DIR]

Exit code 0 when the workspace is clean, 1 with one line per violation.
"""
import argparse
import re
import sys
from pathlib import Path

# Intended topology, mirroring the package table in README.md. A member listed
# here may only depend on the members named in its tuple; a member that is not
# listed is reported rather than silently allowed, so adding a package forces a
# deliberate topology decision.
LAYERS = {
    'hongguo_core': (),
    'hongguo_api': ('hongguo_core',),
    'hongguo_update': (),
    'hongguo_cast': (),
    'hongguo_tv': (),
    'hongguo_app': ('hongguo_core', 'hongguo_api',
                    'hongguo_update', 'hongguo_cast', 'hongguo_tv'),
}

# Libraries a Web build cannot link. `dart:html`/`dart:js*` are the mirror
# image and belong in the platform branches, so only these are refused.
NATIVE_LIBRARIES = ('dart:io', 'dart:ffi', 'dart:isolate', 'dart:mirrors')

# Entries that must stay buildable on every target, including dart2js.
PORTABLE_ENTRIES = ('packages/core/lib/hongguo_core.dart',)

SOURCE_DIRS = ('lib', 'test', 'integration_test')
POLYFILL_LIBRARIES = ('io', 'html', 'js_interop', 'ffi')

DIRECTIVE_RE = re.compile(r"""^\s*(?:import|export|part)\s+(.*)$""")
URI_RE = re.compile(r"""['"]([^'"]+)['"]""")
CONDITIONAL_RE = re.compile(r'if\s*\(\s*dart\.library\.([\w.]+)\s*\)')
PACKAGE_RE = re.compile(r'^package:([\w.]+)/(.*)$')


class Violation:
    """One reason the gate fails, in a stable `kind  subject  detail` shape."""

    def __init__(self, kind, subject, detail):
        self.kind = kind
        self.subject = subject
        self.detail = detail

    def __str__(self):
        return 'FAIL  %-18s %s: %s' % (self.kind, self.subject, self.detail)

    def __eq__(self, other):
        return (self.kind, self.subject, self.detail) == (
            other.kind, other.subject, other.detail)

    def __hash__(self):
        return hash((self.kind, self.subject, self.detail))


def _strip_comment(line):
    """Drop a `#` comment without touching `#` inside a quoted scalar."""
    quote = None
    for index, char in enumerate(line):
        if quote:
            if char == quote:
                quote = None
        elif char in '\'"':
            quote = char
        elif char == '#':
            if index == 0 or line[index - 1] in ' \t':
                return line[:index]
    return line


def read_pubspec(path):
    """Read the subset of a pubspec the gate needs.

    The members use plain block mappings with one-level nesting, so a focused
    indentation reader is more predictable here than pulling a YAML dependency
    into the offline CI image.
    """
    spec = {'name': '', 'workspace': [], 'dependencies': {}, 'dev_dependencies': {}}
    section = None
    for raw in path.read_text(encoding='utf-8').splitlines():
        line = _strip_comment(raw).rstrip()
        if not line.strip():
            continue
        indent = len(line) - len(line.lstrip())
        stripped = line.strip()
        if indent == 0:
            key, _, value = stripped.partition(':')
            key = key.strip()
            section = key if key in (
                'workspace', 'dependencies', 'dev_dependencies',
                'dependency_overrides') else None
            if key == 'name':
                spec['name'] = value.strip()
            if key == 'resolution':
                spec['resolution'] = value.strip()
            continue
        if section == 'workspace':
            if stripped.startswith('-'):
                spec['workspace'].append(stripped[1:].strip().strip('\'"'))
            continue
        if section in ('dependencies', 'dev_dependencies') and indent == 2:
            name, _, _ = stripped.partition(':')
            spec[section][name.strip()] = True
    return spec


def load_members(root):
    """Map every workspace member name to its directory and parsed pubspec."""
    root_spec = read_pubspec(root / 'pubspec.yaml')
    members = {}
    for entry in root_spec['workspace']:
        path = (root / entry).resolve()
        spec = read_pubspec(path / 'pubspec.yaml')
        members[spec['name']] = {'dir': entry, 'path': path, 'spec': spec}
    return members


def local_edges(members, include_dev=True):
    """Declared dependency edges that point at another workspace member."""
    edges = {}
    for name, member in members.items():
        spec = member['spec']
        declared = dict(spec['dependencies'])
        if include_dev:
            declared.update(spec['dev_dependencies'])
        edges[name] = sorted(dep for dep in declared if dep in members and dep != name)
    return edges


def find_cycles(edges):
    """Strongly connected components with more than one node, plus self loops."""
    index_of, low, stack, on_stack = {}, {}, [], set()
    cycles, counter = [], [0]

    def walk(node):
        index_of[node] = low[node] = counter[0]
        counter[0] += 1
        stack.append(node)
        on_stack.add(node)
        for child in edges.get(node, ()):
            if child not in index_of:
                walk(child)
                low[node] = min(low[node], low[child])
            elif child in on_stack:
                low[node] = min(low[node], index_of[child])
        if low[node] == index_of[node]:
            component = []
            while True:
                popped = stack.pop()
                on_stack.discard(popped)
                component.append(popped)
                if popped == node:
                    break
            if len(component) > 1:
                cycles.append(sorted(component))

    sys.setrecursionlimit(max(1000, len(edges) * 20))
    for node in sorted(edges):
        if node not in index_of:
            walk(node)
    return cycles


def package_imports(package_root):
    """Yield (file, line, imported package) for every source file of a package."""
    for folder in SOURCE_DIRS:
        base = package_root / folder
        if not base.is_dir():
            continue
        for path in sorted(base.rglob('*.dart')):
            for number, line in enumerate(
                    path.read_text(encoding='utf-8').splitlines(), 1):
                match = DIRECTIVE_RE.match(line)
                if not match:
                    continue
                for uri in URI_RE.findall(match.group(1)):
                    imported = PACKAGE_RE.match(uri)
                    if imported:
                        yield path, number, imported.group(1)


def declared_violations(root, members):
    """Imports of a sibling package that its own pubspec never declares."""
    violations = []
    for name, member in sorted(members.items()):
        spec = member['spec']
        declared = set(spec['dependencies']) | set(spec['dev_dependencies'])
        for path, number, imported in package_imports(member['path']):
            if imported == name or imported not in members:
                continue
            if imported in declared:
                continue
            relative = path.relative_to(root)
            violations.append(Violation(
                'implicit-dep', '%s:%d' % (relative, number),
                'imports package:%s without declaring it' % imported))
    return violations


def unused_violations(members, edges):
    """Local dependencies no source file imports.

    Only `dependencies` counts: a dev_dependency may legitimately be pulled in
    by generated code or by a single integration test that is not checked in.
    """
    violations = []
    for name, member in sorted(members.items()):
        used = {imported for _, _, imported in package_imports(member['path'])}
        for dep in sorted(member['spec']['dependencies']):
            if dep in members and dep != name and dep not in used:
                violations.append(Violation(
                    'unused-dep', name, 'declares %s but never imports it' % dep))
    return violations


def layer_violations(members, edges):
    """Dependency edges that reverse the topology published in README.md."""
    violations = []
    for name, deps in sorted(edges.items()):
        allowed = LAYERS.get(name)
        if allowed is None:
            violations.append(Violation(
                'unknown-layer', name,
                'not listed in this gate; add it to LAYERS with its allowed deps'))
            continue
        for dep in deps:
            if dep not in allowed:
                violations.append(Violation(
                    'layer-order', '%s → %s' % (name, dep),
                    'allowed: %s' % (', '.join(allowed) or 'no local deps')))
    return violations


def workspace_violations(root, members):
    """Members that are missing or silent about joining the workspace."""
    violations = []
    for entry in read_pubspec(root / 'pubspec.yaml')['workspace']:
        if not (root / entry / 'pubspec.yaml').is_file():
            violations.append(Violation(
                'workspace', entry, 'listed in the root workspace but has no pubspec'))
    for name, member in sorted(members.items()):
        if member['spec'].get('resolution') != 'workspace':
            violations.append(Violation(
                'workspace', name,
                "pubspec must declare `resolution: workspace`"))
    return violations


def _resolve_uri(root, members, current, uri):
    """Absolute path a directive points at, or None for a host package/library."""
    if uri.startswith('package:'):
        matched = PACKAGE_RE.match(uri)
        if not matched or matched.group(1) not in members:
            return None
        return members[matched.group(1)]['path'] / 'lib' / matched.group(2)
    if ':' in uri.split('/')[0]:
        return None
    return (current.parent / uri).resolve()


def _referenced_uris(line):
    """(default uri, guarded uris) of one directive.

    `import 'a.dart' if (dart.library.io) 'b.dart'` means the default branch is
    the portable one and `b.dart` only links where dart:io exists, so a Web
    build follows `a.dart` and the guarded branch is not part of the check.
    """
    body = DIRECTIVE_RE.match(line).group(1)
    uris = URI_RE.findall(body)
    if not uris:
        return None, ()
    guards = CONDITIONAL_RE.findall(body)
    if not guards:
        return uris[0], ()
    return uris[0], tuple(uris[1:])


def native_imports(path):
    """Lines of one file that would pull a native-only library into a Web build."""
    found = []
    for number, line in enumerate(
            path.read_text(encoding='utf-8').splitlines(), 1):
        if not DIRECTIVE_RE.match(line):
            continue
        default, _ = _referenced_uris(line)
        if default in NATIVE_LIBRARIES:
            found.append((number, default))
    return found


def portable_violations(root, members, entries=PORTABLE_ENTRIES):
    """Walk a portable entry and report the first hop that requires dart:io."""
    violations = []
    for entry in entries:
        start = root / entry
        if not start.is_file():
            violations.append(Violation('portable-entry', entry, 'missing'))
            continue
        seen, queue = set(), [start]
        while queue:
            current = queue.pop()
            if current in seen or not current.is_file():
                continue
            seen.add(current)
            for number, library in native_imports(current):
                violations.append(Violation(
                    'portable-entry', '%s:%d' % (current.relative_to(root), number),
                    'reached from %s and needs %s' % (entry, library)))
            for number, line in enumerate(
                    current.read_text(encoding='utf-8').splitlines(), 1):
                if not DIRECTIVE_RE.match(line):
                    continue
                default, _ = _referenced_uris(line)
                if not default:
                    continue
                target = _resolve_uri(root, members, current, default)
                if target is not None and target not in seen:
                    queue.append(target)
    return violations


def collect(root):
    """Every violation in a stable order."""
    # Resolve once: `/var` and `/private/var` are the same folder on macOS, and
    # every path this walks is reported relative to the root.
    root = Path(root).resolve()
    members = load_members(root)
    edges = local_edges(members)
    violations = []
    violations.extend(workspace_violations(root, members))
    violations.extend(declared_violations(root, members))
    violations.extend(layer_violations(members, edges))
    violations.extend(unused_violations(members, edges))
    for cycle in find_cycles(edges):
        violations.append(Violation(
            'cycle', ' ↔ '.join(cycle), 'local dependency cycle'))
    violations.extend(portable_violations(root, members))
    return members, edges, violations


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--root', default=str(Path(__file__).resolve().parents[2]),
                        help='workspace root (default: the repository root)')
    arguments = parser.parse_args(argv)
    root = Path(arguments.root).resolve()
    members, edges, violations = collect(root)

    print('workspace %s: %d packages, %d local edges'
          % (root.name, len(members), sum(len(deps) for deps in edges.values())))
    for name in sorted(edges):
        print('  %-14s → %s' % (name, ', '.join(edges[name]) or '-'))
    for violation in violations:
        print(violation)
    if violations:
        print('%d violation(s)' % len(violations))
        return 1
    print('ok: topology, declarations and portable entries are consistent')
    return 0


if __name__ == '__main__':
    sys.exit(main())
