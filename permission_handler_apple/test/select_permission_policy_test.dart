// Tests for the per-flavor `permissions` policy of `bin/select.dart` and its
// consumption by `ios/permission_handler_apple/Package.swift`.
//
// Hermeticity: `select` deletes `$HOME/Library/Caches/org.swift.swiftpm/manifests`
// and, without --derived-data, scans `$HOME/Library/Developer/Xcode/DerivedData`.
// Every process spawned here therefore runs with HOME pointing at a unique
// temporary directory and, for `select`, with a --derived-data inside it.
// SwiftPM gets isolated --cache-path / --config-path / --security-path /
// --scratch-path directories and --manifest-cache none. Fixtures are synthetic.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Macro names `select` accepts; must equal the `.define(...)` names in
/// Package.swift (see the allowlist consistency group).
const _allMacros = <String>{
  'PERMISSION_EVENTS',
  'PERMISSION_EVENTS_FULL_ACCESS',
  'PERMISSION_REMINDERS',
  'PERMISSION_CONTACTS',
  'PERMISSION_CAMERA',
  'PERMISSION_MICROPHONE',
  'PERMISSION_SPEECH_RECOGNIZER',
  'PERMISSION_PHOTOS',
  'PERMISSION_PHOTOS_ADD_ONLY',
  'PERMISSION_LOCATION',
  'PERMISSION_LOCATION_WHENINUSE',
  'PERMISSION_LOCATION_ALWAYS',
  'PERMISSION_NOTIFICATIONS',
  'PERMISSION_MEDIA_LIBRARY',
  'PERMISSION_SENSORS',
  'PERMISSION_BLUETOOTH',
  'PERMISSION_APP_TRACKING_TRANSPARENCY',
  'PERMISSION_CRITICAL_ALERTS',
  'PERMISSION_ASSISTANT',
};

final Directory _packageDir = _findPackageDir();
final File _selectScript = File('${_packageDir.path}/bin/select.dart');
final File _packageSwift = File(
  '${_packageDir.path}/ios/permission_handler_apple/Package.swift',
);

Directory _findPackageDir() {
  var dir = Directory.current.absolute;
  for (var i = 0; i < 5; i++) {
    if (File('${dir.path}/bin/select.dart').existsSync()) return dir;
    dir = dir.parent;
  }
  throw StateError('Run these tests from permission_handler_apple.');
}

/// The Dart executable of the SDK running the tests. `flutter test` runs inside
/// `flutter_tester`, so `Platform.resolvedExecutable` is not `dart`.
String _dartExecutable() {
  var dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 8; i++) {
    final candidate = File('${dir.path}/cache/dart-sdk/bin/dart');
    if (candidate.existsSync()) return candidate.path;
    dir = dir.parent;
  }
  return 'dart';
}

String? _swiftExecutable() {
  if (!Platform.isMacOS) return null;
  final result = Process.runSync('/usr/bin/which', ['swift']);
  return result.exitCode == 0 ? (result.stdout as String).trim() : null;
}

String _plist(Iterable<String> keys) =>
    '''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>
  <string>SyntheticApp</string>
${keys.map((k) => '  <key>$k</key>\n  <string>Synthetic reason.</string>').join('\n')}
</dict>
</plist>
''';

class _Result {
  _Result(this.exitCode, this.stdout, this.stderr);
  final int exitCode;
  final String stdout;
  final String stderr;
}

/// A throwaway HOME plus a synthetic Flutter app inside it.
class _Sandbox {
  _Sandbox() : root = Directory.systemTemp.createTempSync('pha_policy_') {
    for (final dir in [home, derivedData, swiftCache, app]) {
      dir.createSync(recursive: true);
    }
    File('${app.path}/pubspec.yaml').writeAsStringSync('name: synthetic_app\n');
    Directory('${app.path}/ios/Runner.xcodeproj').createSync(recursive: true);
    Directory('${app.path}/ios/Flutter').createSync(recursive: true);
  }

  final Directory root;
  Directory get home => Directory('${root.path}/home');
  Directory get app => Directory('${root.path}/app');
  Directory get derivedData => Directory('${root.path}/derived');
  Directory get swiftCache => Directory('${root.path}/swift');

  File get resolved =>
      File('${app.path}/ios/Flutter/permission_handler.resolved.json');
  File get selected =>
      File('${app.path}/ios/Flutter/permission_handler.selected');

  void writePlist(String name, Iterable<String> keys) {
    File('${app.path}/ios/Runner/$name')
      ..createSync(recursive: true)
      ..writeAsStringSync(_plist(keys));
  }

  void writeConfig(String yaml) =>
      File('${app.path}/permission_handler.yaml').writeAsStringSync(yaml);

  Map<String, String> get _env => {
    'HOME': home.path,
    'TMPDIR': root.path,
    'DART_SUPPRESS_ANALYTICS': 'true',
    'CI': 'true',
  };

  Future<_Result> select(List<String> args) async {
    final result = await Process.run(
      _dartExecutable(),
      [
        _selectScript.path,
        '--app=${app.path}',
        '--derived-data=${derivedData.path}',
        ...args,
      ],
      workingDirectory: _packageDir.path,
      environment: _env,
      includeParentEnvironment: false,
    );
    return _Result(
      result.exitCode,
      result.stdout as String,
      result.stderr as String,
    );
  }

  /// Rewrites the generated JSON through [edit]. The file stays newer than the
  /// YAML, so the manifest's staleness guard does not mask the change.
  void editResolved(void Function(Map<String, dynamic> json) edit) {
    final json =
        jsonDecode(resolved.readAsStringSync()) as Map<String, dynamic>;
    edit(json);
    resolved.writeAsStringSync(jsonEncode(json));
  }

  /// Runs `swift package dump-package` against a copy of Package.swift, with
  /// the working directory set to the synthetic app.
  Future<_Result> dumpPackage({
    Map<String, String> environment = const {},
  }) async {
    final pkg = Directory('${root.path}/pkg')..createSync();
    File(
      '${pkg.path}/Package.swift',
    ).writeAsStringSync(_packageSwift.readAsStringSync());
    final result = await Process.run(
      _swiftExecutable()!,
      [
        'package',
        '--manifest-cache',
        'none',
        '--cache-path',
        '${swiftCache.path}/cache',
        '--config-path',
        '${swiftCache.path}/config',
        '--security-path',
        '${swiftCache.path}/security',
        '--scratch-path',
        '${swiftCache.path}/scratch',
        '--package-path',
        pkg.path,
        'dump-package',
      ],
      workingDirectory: app.path,
      environment: {
        ..._env,
        'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
        'PWD': app.path,
        ...environment,
      },
      includeParentEnvironment: false,
    );
    return _Result(
      result.exitCode,
      result.stdout as String,
      result.stderr as String,
    );
  }

  /// C defines (macro name -> value) of the plugin target.
  Future<Map<String, String>> dumpDefines({
    Map<String, String> environment = const {},
  }) async {
    final result = await dumpPackage(environment: environment);
    expect(result.exitCode, 0, reason: result.stderr);
    final json = jsonDecode(result.stdout) as Map<String, dynamic>;
    final target = (json['targets'] as List).single as Map<String, dynamic>;
    final defines = <String, String>{};
    for (final setting in target['settings'] as List) {
      final s = setting as Map<String, dynamic>;
      final define = (s['kind'] as Map<String, dynamic>)['define'];
      if (s['tool'] == 'c' && define is Map<String, dynamic>) {
        // SwiftPM encodes a define as {"_0": "NAME=value"}.
        final parts = (define['_0'] as String).split('=');
        defines[parts.first] = parts.length > 1 ? parts[1] : '';
      }
    }
    return defines;
  }

  void dispose() => root.deleteSync(recursive: true);
}

/// Builds a permission_handler.yaml; `null` permissions omits the key.
String _config(Map<String, Map<String, String>?> flavors, {String? strict}) {
  final b = StringBuffer();
  if (strict != null) b.writeln('strict: $strict');
  b.writeln('flavors:');
  flavors.forEach((name, permissions) {
    b.writeln('  $name:');
    b.writeln('    info-plist: ios/Runner/Info-$name.plist');
    if (permissions != null) {
      if (permissions.isEmpty) {
        b.writeln('    permissions: {}');
      } else {
        b.writeln('    permissions:');
        permissions.forEach((k, v) => b.writeln('      $k: $v'));
      }
    }
  });
  return b.toString();
}

Map<String, dynamic> _readResolved(_Sandbox sb) =>
    jsonDecode(sb.resolved.readAsStringSync()) as Map<String, dynamic>;

void main() {
  late _Sandbox sb;

  setUp(() => sb = _Sandbox());
  tearDown(() => sb.dispose());

  group('select permissions policy', () {
    test(
      'without a policy writes no permissions entry (backward compatible)',
      () async {
        sb.writePlist('Info-dev.plist', ['NSCameraUsageDescription']);
        sb.writeConfig(_config({'dev': null}));

        final result = await sb.select(['dev']);

        expect(result.exitCode, 0, reason: result.stderr);
        final flavor = (_readResolved(sb)['flavors'] as Map)['dev'] as Map;
        expect(flavor.containsKey('permissions'), isFalse);
        expect(sb.selected.readAsStringSync().trim(), 'dev');
        expect(
          result.stdout,
          contains('Permissions that will be compiled in:'),
        );
        expect(result.stdout, contains('NSCameraUsageDescription'));
        expect(result.stdout, isNot(contains('Explicit permission overrides')));
      },
    );

    test('an empty permissions mapping behaves like no policy', () async {
      sb.writePlist('Info-dev.plist', []);
      sb.writeConfig(_config({'dev': <String, String>{}}));

      final result = await sb.select(['dev']);

      expect(result.exitCode, 0, reason: result.stderr);
      final flavor = (_readResolved(sb)['flavors'] as Map)['dev'] as Map;
      expect(flavor.containsKey('permissions'), isFalse);
    });

    test('records true and false as JSON booleans and reports them', () async {
      sb.writePlist('Info-dev.plist', []);
      sb.writeConfig(
        _config({
          'dev': {
            'PERMISSION_CRITICAL_ALERTS': 'true',
            'PERMISSION_CONTACTS': 'false',
          },
        }),
      );

      final result = await sb.select(['dev']);

      expect(result.exitCode, 0, reason: result.stderr);
      final flavor = (_readResolved(sb)['flavors'] as Map)['dev'] as Map;
      expect(flavor['permissions'], {
        'PERMISSION_CRITICAL_ALERTS': true,
        'PERMISSION_CONTACTS': false,
      });
      expect(result.stdout, contains('PERMISSION_CRITICAL_ALERTS: true'));
      expect(result.stdout, contains('PERMISSION_CONTACTS: false'));
    });

    test('keeps each flavor\'s policy separate', () async {
      sb.writePlist('Info-dev.plist', []);
      sb.writePlist('Info-prod.plist', []);
      sb.writePlist('Info-plain.plist', []);
      sb.writeConfig(
        _config({
          'dev': {'PERMISSION_CAMERA': 'true'},
          'prod': {'PERMISSION_CAMERA': 'false', 'PERMISSION_SENSORS': 'true'},
          'plain': null,
        }),
      );

      final result = await sb.select(['prod']);

      expect(result.exitCode, 0, reason: result.stderr);
      final flavors = _readResolved(sb)['flavors'] as Map;
      expect((flavors['dev'] as Map)['permissions'], {
        'PERMISSION_CAMERA': true,
      });
      expect((flavors['prod'] as Map)['permissions'], {
        'PERMISSION_CAMERA': false,
        'PERMISSION_SENSORS': true,
      });
      expect((flavors['plain'] as Map).containsKey('permissions'), isFalse);
      expect(sb.selected.readAsStringSync().trim(), 'prod');
    });

    test(
      'only clears caches inside the redirected HOME and --derived-data',
      () async {
        sb.writePlist('Info-dev.plist', []);
        sb.writeConfig(_config({'dev': null}));
        final manifests = Directory(
          '${sb.home.path}/Library/Caches/org.swift.swiftpm/manifests',
        )..createSync(recursive: true);
        final sourcePackages = Directory(
          '${sb.derivedData.path}/SourcePackages',
        )..createSync(recursive: true);

        final result = await sb.select(['dev']);

        expect(result.exitCode, 0, reason: result.stderr);
        expect(manifests.existsSync(), isFalse);
        expect(sourcePackages.existsSync(), isFalse);
        expect(result.stdout, contains('Cleared 2 cache location(s)'));
      },
    );

    group('rejects an invalid policy', () {
      Future<void> expectRejected(String yaml, Matcher message) async {
        sb.writePlist('Info-dev.plist', []);
        sb.writeConfig(yaml);

        final result = await sb.select(['dev']);

        expect(result.exitCode, isNot(0));
        expect(result.stderr, message);
        expect(sb.resolved.existsSync(), isFalse);
        expect(sb.selected.existsSync(), isFalse);
      }

      test('unknown permission name', () async {
        await expectRejected(
          _config({
            'dev': {'PERMISSION_TELEPORT': 'true'},
          }),
          allOf(
            contains('unknown permission'),
            contains('PERMISSION_TELEPORT'),
          ),
        );
      });

      test('permission name in the wrong case', () async {
        await expectRejected(
          _config({
            'dev': {'permission_camera': 'true'},
          }),
          contains('unknown permission'),
        );
      });

      test('non-string permission key', () async {
        await expectRejected(
          _config({
            'dev': {'42': 'true'},
          }),
          contains('unknown permission'),
        );
      });

      for (final bad in ['"false"', '"true"', 'yes', '1', '0', 'null', '[]']) {
        test('non-boolean value $bad', () async {
          await expectRejected(
            _config({
              'dev': {'PERMISSION_CAMERA': bad},
            }),
            contains('must be true or false'),
          );
        });
      }

      for (final bad in [
        '[PERMISSION_CAMERA]',
        'true',
        '"PERMISSION_CAMERA"',
      ]) {
        test('permissions that is not a mapping: $bad', () async {
          await expectRejected(
            'flavors:\n  dev:\n    info-plist: ios/Runner/Info-dev.plist\n'
            '    permissions: $bad\n',
            contains('not a mapping'),
          );
        });
      }

      for (final bad in ['', ' null', ' ~']) {
        test('explicitly null permissions (`permissions:$bad`)', () async {
          await expectRejected(
            'flavors:\n  dev:\n    info-plist: ios/Runner/Info-dev.plist\n'
            '    permissions:$bad\n',
            contains('not a mapping'),
          );
        });
      }

      test('an invalid flavor other than the selected one', () async {
        sb.writePlist('Info-prod.plist', []);
        await expectRejected(
          _config({
            'dev': {'PERMISSION_CAMERA': 'true'},
            'prod': {'PERMISSION_CAMERA': '"no"'},
          }),
          contains('of flavor "prod"'),
        );
      });
    });
  });

  group('macro allowlist consistency', () {
    test('select.dart allowlist matches the Package.swift defines', () {
      final selectSource = _selectScript.readAsStringSync();
      final block = RegExp(
        r'const _permissionMacros = \{([^}]*)\}',
      ).firstMatch(selectSource)!.group(1)!;
      final selectNames = RegExp(
        r"'(PERMISSION_\w+)'",
      ).allMatches(block).map((m) => m.group(1)!).toSet();

      final swiftSource = _packageSwift.readAsStringSync();
      final defineNames = RegExp(
        r'\.define\("(PERMISSION_\w+)"',
      ).allMatches(swiftSource).map((m) => m.group(1)!).toSet();
      final setBlock = RegExp(
        r'let supportedPermissionNames: Set<String> = \[([^\]]*)\]',
      ).firstMatch(swiftSource)!.group(1)!;
      final swiftAllowlist = RegExp(
        r'"(PERMISSION_\w+)"',
      ).allMatches(setBlock).map((m) => m.group(1)!).toSet();

      expect(selectNames, _allMacros);
      expect(defineNames, selectNames);
      expect(swiftAllowlist, selectNames);
    });

    test('every supported name is accepted by select', () async {
      sb.writePlist('Info-dev.plist', []);
      sb.writeConfig(
        _config({
          'dev': {for (final name in _allMacros) name: 'false'},
        }),
      );

      final result = await sb.select(['dev']);

      expect(result.exitCode, 0, reason: result.stderr);
      final flavor = (_readResolved(sb)['flavors'] as Map)['dev'] as Map;
      expect((flavor['permissions'] as Map).keys.toSet(), _allMacros);
    });
  });

  final swiftSkip = _swiftExecutable() == null
      ? 'swift is only available on macOS with Xcode tools'
      : null;

  group(
    'Package.swift manifest (swift package dump-package)',
    skip: swiftSkip,
    () {
      const plistKeys = [
        'NSCameraUsageDescription',
        'NSContactsUsageDescription',
      ];

      /// Writes plist + config, runs `select`, and returns the manifest defines.
      Future<Map<String, String>> evaluate({
        required String yaml,
        required String flavor,
        List<String> keys = plistKeys,
        Map<String, String> environment = const {},
        Map<String, List<String>> otherPlists = const {},
      }) async {
        sb.writePlist('Info-$flavor.plist', keys);
        otherPlists.forEach(sb.writePlist);
        sb.writeConfig(yaml);
        final selected = await sb.select([flavor]);
        expect(selected.exitCode, 0, reason: selected.stderr);
        return sb.dumpDefines(environment: environment);
      }

      test(
        'no policy: plist keys enable, notifications on, rest off',
        () async {
          final defines = await evaluate(
            yaml: _config({'dev': null}),
            flavor: 'dev',
          );

          expect(defines.keys.toSet(), _allMacros);
          expect(defines['PERMISSION_CAMERA'], '1');
          expect(defines['PERMISSION_CONTACTS'], '1');
          expect(defines['PERMISSION_NOTIFICATIONS'], '1');
          expect(defines['PERMISSION_CRITICAL_ALERTS'], '0');
          expect(defines['PERMISSION_MICROPHONE'], '0');
        },
      );

      test('no plist keys and no policy: only notifications is on', () async {
        final defines = await evaluate(
          yaml: _config({'dev': null}),
          flavor: 'dev',
          keys: const [],
        );

        expect(
          {
            for (final e in defines.entries)
              if (e.value == '1') e.key,
          },
          {'PERMISSION_NOTIFICATIONS'},
        );
      });

      test('true enables critical alerts without a plist key', () async {
        final defines = await evaluate(
          yaml: _config({
            'dev': {'PERMISSION_CRITICAL_ALERTS': 'true'},
          }),
          flavor: 'dev',
          keys: const [],
        );

        expect(defines['PERMISSION_CRITICAL_ALERTS'], '1');
      });

      test('false disables contacts despite its plist key', () async {
        final defines = await evaluate(
          yaml: _config({
            'dev': {'PERMISSION_CONTACTS': 'false'},
          }),
          flavor: 'dev',
        );

        expect(defines['PERMISSION_CONTACTS'], '0');
        expect(defines['PERMISSION_CAMERA'], '1');
      });

      test('false disables notifications despite its default', () async {
        final defines = await evaluate(
          yaml: _config({
            'dev': {'PERMISSION_NOTIFICATIONS': 'false'},
          }),
          flavor: 'dev',
          keys: const [],
        );

        expect(defines['PERMISSION_NOTIFICATIONS'], '0');
      });

      test(
        'environment overrides an explicit false and an explicit true',
        () async {
          final defines = await evaluate(
            yaml: _config({
              'dev': {
                'PERMISSION_CONTACTS': 'false',
                'PERMISSION_CRITICAL_ALERTS': 'true',
              },
            }),
            flavor: 'dev',
            environment: {
              'PERMISSION_CONTACTS': '1',
              'PERMISSION_CRITICAL_ALERTS': '0',
            },
          );

          expect(defines['PERMISSION_CONTACTS'], '1');
          expect(defines['PERMISSION_CRITICAL_ALERTS'], '0');
        },
      );

      test(
        'an empty environment value is unset, so the policy applies',
        () async {
          final defines = await evaluate(
            yaml: _config({
              'dev': {'PERMISSION_CONTACTS': 'false'},
            }),
            flavor: 'dev',
            environment: {'PERMISSION_CONTACTS': ''},
          );

          expect(defines['PERMISSION_CONTACTS'], '0');
        },
      );

      test(
        'the selected flavor\'s policy applies, not another flavor\'s',
        () async {
          final dev = await evaluate(
            yaml: _config({
              'dev': {
                'PERMISSION_CAMERA': 'false',
                'PERMISSION_SENSORS': 'true',
              },
              'prod': {'PERMISSION_CAMERA': 'true'},
            }),
            flavor: 'dev',
            otherPlists: {'Info-prod.plist': <String>[]},
          );
          final prodSelect = await sb.select(['prod']);
          expect(prodSelect.exitCode, 0, reason: prodSelect.stderr);
          final prod = await sb.dumpDefines();

          expect(dev['PERMISSION_CAMERA'], '0');
          expect(dev['PERMISSION_SENSORS'], '1');
          expect(dev['PERMISSION_CONTACTS'], '1');
          expect(prod['PERMISSION_CAMERA'], '1');
          expect(prod['PERMISSION_SENSORS'], '0');
          expect(
            prod['PERMISSION_CONTACTS'],
            '0',
          ); // prod's plist declares nothing
        },
      );

      test(
        'PERMISSION_HANDLER_FLAVOR selects without a recorded selection',
        () async {
          await evaluate(
            yaml: _config({
              'dev': {'PERMISSION_CONTACTS': 'false'},
            }),
            flavor: 'dev',
          );
          sb.selected.deleteSync();

          final defines = await sb.dumpDefines(
            environment: {'PERMISSION_HANDLER_FLAVOR': 'dev'},
          );

          expect(defines['PERMISSION_CONTACTS'], '0');
        },
      );

      test('every supported macro can be forced on', () async {
        final defines = await evaluate(
          yaml: _config({
            'dev': {for (final name in _allMacros) name: 'true'},
          }),
          flavor: 'dev',
          keys: const [],
        );

        expect(defines.keys.toSet(), _allMacros);
        expect(defines.values.toSet(), {'1'});
      });

      group('fails manifest evaluation (nonzero exit)', () {
        Future<void> prepare() async {
          sb.writePlist('Info-dev.plist', plistKeys);
          sb.writeConfig(
            _config({
              'dev': {'PERMISSION_CONTACTS': 'false'},
            }),
          );
          final selected = await sb.select(['dev']);
          expect(selected.exitCode, 0, reason: selected.stderr);
        }

        Future<void> expectInvalidOverrides(Object? permissions) async {
          await prepare();
          sb.editResolved((json) {
            ((json['flavors'] as Map)['dev'] as Map)['permissions'] =
                permissions;
          });

          final result = await sb.dumpPackage();

          expect(result.exitCode, isNot(0));
          expect(result.stderr, contains('invalid permission overrides'));
        }

        test('numeric 1 is not accepted as a boolean', () async {
          await expectInvalidOverrides({'PERMISSION_CONTACTS': 1});
        });

        test('numeric 0 is not accepted as a boolean', () async {
          await expectInvalidOverrides({'PERMISSION_CONTACTS': 0});
        });

        test('string "true" is not accepted as a boolean', () async {
          await expectInvalidOverrides({'PERMISSION_CONTACTS': 'true'});
        });

        test('null is not accepted as a boolean', () async {
          await expectInvalidOverrides({'PERMISSION_CONTACTS': null});
        });

        test('an unknown permission name', () async {
          await expectInvalidOverrides({'PERMISSION_TELEPORT': true});
        });

        test('a permissions value that is not a mapping', () async {
          await expectInvalidOverrides(['PERMISSION_CONTACTS']);
        });

        test('a valid boolean in the same file is still accepted', () async {
          await prepare();
          sb.editResolved((json) {
            ((json['flavors'] as Map)['dev'] as Map)['permissions'] = {
              'PERMISSION_CONTACTS': true,
            };
          });

          final defines = await sb.dumpDefines();

          expect(defines['PERMISSION_CONTACTS'], '1');
        });

        for (final strict in ['true', 'false']) {
          test('no selected flavor with overrides (strict: $strict)', () async {
            sb.writePlist('Info-dev.plist', plistKeys);
            sb.writeConfig(
              _config({
                'dev': {'PERMISSION_CONTACTS': 'false'},
              }, strict: strict),
            );
            final selected = await sb.select(['dev']);
            expect(selected.exitCode, 0, reason: selected.stderr);
            sb.selected.deleteSync();

            final result = await sb.dumpPackage();

            expect(result.exitCode, isNot(0));
            expect(result.stderr, contains('declares permission overrides'));
            expect(result.stderr, contains('no flavor is selected'));
          });
        }

        test('an unknown selected flavor when a policy exists', () async {
          await prepare();

          final result = await sb.dumpPackage(
            environment: {'PERMISSION_HANDLER_FLAVOR': 'ghost'},
          );

          expect(result.exitCode, isNot(0));
          expect(result.stderr, contains('Flavor "ghost" is not declared'));
        });

        test('a missing flavor Info.plist when a policy exists', () async {
          await prepare();
          File('${sb.app.path}/ios/Runner/Info-dev.plist').deleteSync();

          final result = await sb.dumpPackage();

          expect(result.exitCode, isNot(0));
          expect(result.stderr, contains('which does not exist'));
        });

        test(
          'no selected flavor, no overrides, strict: false still merges',
          () async {
            sb.writePlist('Info-dev.plist', plistKeys);
            sb.writeConfig(_config({'dev': null}, strict: 'false'));
            final selected = await sb.select(['dev']);
            expect(selected.exitCode, 0, reason: selected.stderr);
            sb.selected.deleteSync();

            final result = await sb.dumpPackage();

            expect(result.exitCode, 0, reason: result.stderr);
            expect(result.stderr, contains('Falling back to merging'));
          },
        );

        test(
          'no selected flavor, no overrides, strict: true compiles nothing in',
          () async {
            sb.writePlist('Info-dev.plist', plistKeys);
            sb.writeConfig(_config({'dev': null}, strict: 'true'));
            final selected = await sb.select(['dev']);
            expect(selected.exitCode, 0, reason: selected.stderr);
            sb.selected.deleteSync();

            final defines = await sb.dumpDefines();

            expect(defines['PERMISSION_CAMERA'], '0');
            expect(defines['PERMISSION_CONTACTS'], '0');
          },
        );
      });
    },
  );
}
