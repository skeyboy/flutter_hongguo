import sys
import tempfile
import unittest
from pathlib import Path

CI = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(CI))
import check_workspace_deps as guard  # noqa: E402


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding='utf-8')


def pubspec(name, dependencies=(), dev_dependencies=(), resolution=True):
    lines = ['name: %s' % name, 'publish_to: none']
    if resolution:
        lines.append('resolution: workspace')
    lines.append('environment:\n  sdk: \'>=3.13.0 <4.0.0\'')
    for section, values in (('dependencies', dependencies),
                            ('dev_dependencies', dev_dependencies)):
        if not values:
            continue
        lines.append('%s:' % section)
        for value in values:
            if value in ('flutter', 'dio', 'crypto', 'test'):
                lines.append('  %s: any' % value)
            else:
                lines.append('  %s:\n    path: ../%s'
                             % (value, value.split('_')[-1]))
    return '\n'.join(lines) + '\n'


class WorkspaceGuardTest(unittest.TestCase):
    """core ← api ← app, with a leaf package that depends on nothing."""

    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.root = Path(self.folder.name)
        self.members = ['packages/core', 'packages/api', 'packages/app',
                        'packages/tv']

    def path(self, relative):
        return self.root / relative

    def member(self, directory, name, dependencies=(), sources=None,
               dev_dependencies=()):
        write(self.path(directory) / 'pubspec.yaml',
              pubspec(name, dependencies, dev_dependencies))
        for relative, text in (sources or {}).items():
            write(self.path(directory) / relative, text)

    def root_pubspec(self, members=None):
        listing = members or self.members
        write(self.path('pubspec.yaml'),
              'name: fixture\nworkspace:\n' + ''.join('  - %s\n' % m for m in listing))

    def build(self):
        self.member('packages/core', 'hongguo_core', ['crypto'], {
            'lib/hongguo_core.dart': "export 'src/a.dart';\n",
            'lib/src/a.dart': "import 'dart:typed_data';\n",
        })
        self.member('packages/api', 'hongguo_api', ['dio', 'hongguo_core'], {
            'lib/hongguo_api.dart': "export 'src/b.dart';\n",
            'lib/src/b.dart':
                "import 'package:hongguo_core/hongguo_core.dart';\n",
        })
        self.member('packages/app', 'hongguo_app', ['hongguo_api'], {
            'lib/main.dart':
                "import 'package:hongguo_api/hongguo_api.dart';\n"
                'void main() {}\n',
        })
        self.member('packages/tv', 'hongguo_tv', ['flutter'], {
            'lib/hongguo_tv.dart': "import 'package:flutter/widgets.dart';\n",
        })
        self.root_pubspec()

    def violations(self):
        return guard.collect(self.root)[2]

    def kinds(self):
        return [violation.kind for violation in self.violations()]

    def test_clean_workspace_reports_nothing(self):
        self.build()
        self.assertEqual([str(v) for v in self.violations()], [])

    def test_layer_order_is_enforced_for_declared_edges(self):
        self.build()
        self.member('packages/tv', 'hongguo_tv', ['flutter', 'hongguo_api'], {
            'lib/hongguo_tv.dart': "import 'package:hongguo_api/hongguo_api.dart';\n",
        })
        self.assertEqual(self.kinds(), ['layer-order'])
        self.assertIn('hongguo_tv → hongguo_api', str(self.violations()[0]))

    def test_import_without_declaration_is_reported(self):
        self.build()
        write(self.path('packages/app/lib/main.dart'),
              "import 'package:hongguo_api/hongguo_api.dart';\n"
              "import 'package:hongguo_core/hongguo_core.dart';\n")
        self.assertEqual(self.kinds(), ['implicit-dep'])
        self.assertIn('packages/app/lib/main.dart:2', str(self.violations()[0]))

    def test_declared_but_unused_local_dependency_is_reported(self):
        self.build()
        self.member('packages/app', 'hongguo_app', ['hongguo_api', 'hongguo_core'], {
            'lib/main.dart': 'void main() {}\n',
        })
        self.assertEqual(self.kinds(), ['unused-dep', 'unused-dep'])
        self.assertEqual(self.violations()[0].subject, 'hongguo_app')

    def test_cycle_is_reported(self):
        self.build()
        self.member('packages/core', 'hongguo_core', ['crypto', 'hongguo_api'], {
            'lib/hongguo_core.dart': "import 'package:hongguo_api/hongguo_api.dart';\n",
        })
        self.assertIn('cycle', self.kinds())

    def test_portable_entry_cannot_reach_dart_io(self):
        self.build()
        write(self.path('packages/core/lib/src/a.dart'),
              "export 'io_bound.dart';\n")
        write(self.path('packages/core/lib/src/io_bound.dart'),
              "import 'dart:io';\n")
        self.assertEqual(self.kinds(), ['portable-entry'])
        self.assertIn('dart:io', str(self.violations()[0]))

    def test_conditional_io_import_keeps_the_entry_portable(self):
        self.build()
        write(self.path('packages/core/lib/src/a.dart'),
              "import 'portable.dart'\n"
              "    if (dart.library.io) 'io_bound.dart';\n")
        write(self.path('packages/core/lib/src/portable.dart'),
              "import 'dart:typed_data';\n")
        write(self.path('packages/core/lib/src/io_bound.dart'),
              "import 'dart:io';\n")
        self.assertEqual([str(v) for v in self.violations()], [])

    def test_member_without_workspace_resolution_is_reported(self):
        self.build()
        write(self.path('packages/core/pubspec.yaml'),
              pubspec('hongguo_core', ['crypto'], resolution=False))
        self.assertEqual(self.kinds(), ['workspace'])

    def test_unknown_member_forces_a_topology_decision(self):
        self.build()
        self.member('packages/extra', 'hongguo_extra')
        self.root_pubspec(self.members + ['packages/extra'])
        self.assertEqual(self.kinds(), ['unknown-layer'])

    def test_parser_reads_trailing_comments_and_nested_paths(self):
        spec = self.path('pubspec.yaml')
        write(spec, 'name: sample\n'
                    '# 导出选目录（PC）与系统分享（移动端）\n'
                    'dependencies:\n'
                    '  dio: 5.11.1  # pinned at the root\n'
                    '  hongguo_core:\n'
                    '    path: ../core\n'
                    'dev_dependencies:\n'
                    '  test: any\n')
        parsed = guard.read_pubspec(spec)
        self.assertEqual(parsed['name'], 'sample')
        self.assertEqual(sorted(parsed['dependencies']), ['dio', 'hongguo_core'])
        self.assertEqual(list(parsed['dev_dependencies']), ['test'])


class RepoWorkspaceTest(unittest.TestCase):
    """The checked-in workspace must satisfy its own gate."""

    def test_repository_is_clean(self):
        root = Path(__file__).resolve().parents[3]
        members, _, violations = guard.collect(root)
        self.assertIn('hongguo_core', members)
        self.assertEqual([str(violation) for violation in violations], [])


if __name__ == '__main__':
    unittest.main()
