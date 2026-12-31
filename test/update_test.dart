import 'package:flutter_test/flutter_test.dart';
import 'package:nexa_screen_share/services/update_service.dart';

void main() {
  group('compareVersions', () {
    test('newer patch wins (the 0.1.0 -> 0.1.1 case)', () {
      expect(compareVersions('0.1.1', '0.1.0'), greaterThan(0));
      expect(compareVersions('v0.1.1', '0.1.0'), greaterThan(0));
    });
    test('equal versions are not an update', () {
      expect(compareVersions('0.1.1', '0.1.1'), 0);
      expect(compareVersions('v0.1.1', '0.1.1+2'), 0);
    });
    test('older and shorter versions', () {
      expect(compareVersions('0.1.0', '0.1.1'), lessThan(0));
      expect(compareVersions('0.2', '0.1.9'), greaterThan(0));
      expect(compareVersions('1.0.0', '0.9.9'), greaterThan(0));
      expect(compareVersions('0.10.0', '0.9.0'), greaterThan(0));
    });
  });

  // Exact shape of https://nexascreenshare.pages.dev/api/latest
  final website = <String, dynamic>{
    'version': '0.1.1',
    'date': '2026-12-31',
    'released': true,
    'assets': [
      {'name': 'Nexa-Screen-Share-0.1.1.apk', 'size': 70681774},
      {'name': 'Nexa-Screen-Share-0.1.1-Setup.exe', 'size': 11358531},
      {'name': 'Nexa-Screen-Share-0.1.1-Windows.zip', 'size': 13189625},
      {'name': 'Nexa-Screen-Share-0.1.1-Mac-Universal.dmg', 'size': 19757481},
    ],
  };

  group('parseWebsiteLatest', () {
    test('0.1.0 sees the 0.1.1 update on every platform', () {
      final android = parseWebsiteLatest(website, 'android', '0.1.0')!;
      expect(android.version, '0.1.1');
      expect(android.fileName, endsWith('.apk'));
      expect(
        android.downloadUrl,
        'https://nexascreenshare.pages.dev/download/android',
      );
      expect(android.sizeBytes, 70681774);

      final windows = parseWebsiteLatest(website, 'windows', '0.1.0')!;
      expect(windows.fileName, endsWith('-Setup.exe'));
      expect(
        windows.downloadUrl,
        'https://nexascreenshare.pages.dev/download/windows',
      );

      final mac = parseWebsiteLatest(website, 'macos', '0.1.0')!;
      expect(mac.fileName, endsWith('.dmg'));
      expect(mac.downloadUrl, 'https://nexascreenshare.pages.dev/download/mac');
    });

    test('windows never gets the portable zip as the update file', () {
      final zipOnly = <String, dynamic>{
        'version': '0.1.2',
        'released': true,
        'assets': [
          {'name': 'Nexa-Screen-Share-0.1.2-Windows.zip', 'size': 10},
        ],
      };
      expect(
        () => parseWebsiteLatest(zipOnly, 'windows', '0.1.1'),
        throwsFormatException,
      );
    });

    test('same or older version is no update', () {
      expect(parseWebsiteLatest(website, 'android', '0.1.1'), isNull);
      expect(parseWebsiteLatest(website, 'android', '0.2.0'), isNull);
    });

    test('unreleased version is no update', () {
      final j = Map<String, dynamic>.from(website)..['released'] = false;
      expect(parseWebsiteLatest(j, 'android', '0.1.0'), isNull);
    });

    test('broken answer throws so GitHub fallback runs', () {
      expect(
        () => parseWebsiteLatest({}, 'android', '0.1.0'),
        throwsFormatException,
      );
      expect(
        () => parseWebsiteLatest(
          {'version': '9.9.9', 'released': true},
          'android',
          '0.1.0',
        ),
        throwsFormatException,
      );
    });
  });

  group('parseGitHubLatest (fallback)', () {
    final github = <String, dynamic>{
      'tag_name': 'v0.1.1',
      'draft': false,
      'body': 'Fixes',
      'assets': [
        {
          'name': 'Nexa-Screen-Share-0.1.1-Windows.zip',
          'size': 13189625,
          'browser_download_url': 'https://example.invalid/win.zip',
        },
        {
          'name': 'Nexa-Screen-Share-0.1.1-Setup.exe',
          'size': 11358531,
          'browser_download_url': 'https://example.invalid/setup.exe',
        },
      ],
    };

    test('windows picks Setup.exe even when the zip is listed first', () {
      final info = parseGitHubLatest(github, 'windows', '0.1.0')!;
      expect(info.version, '0.1.1');
      expect(info.fileName, endsWith('-Setup.exe'));
      expect(info.downloadUrl, 'https://example.invalid/setup.exe');
      expect(info.notes, 'Fixes');
    });

    test('draft and same-version releases are no update', () {
      final draft = Map<String, dynamic>.from(github)..['draft'] = true;
      expect(parseGitHubLatest(draft, 'windows', '0.1.0'), isNull);
      expect(parseGitHubLatest(github, 'windows', '0.1.1'), isNull);
    });
  });
}
