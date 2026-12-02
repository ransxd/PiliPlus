import 'package:PiliPlus/http/sponsor_block_router.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SponsorBlockServerRouter', () {
    test(
      'buildServerList builds official mirrors without duplicating primary',
      () {
        final list = SponsorBlockServerRouter.buildServerList(
          primary: 'https://www.bsbsb.top/',
          followOfficialMirrors: true,
          customMirrors: const [
            'https://mirror.example.com/',
            'https://bsbsb.cc',
          ],
        );
        expect(list, [
          'https://www.bsbsb.top',
          'https://bsbsb.cc',
          'http://103.236.70.57:9876',
          'https://mirror.example.com',
        ]);
      },
    );

    test('buildServerList excludes official mirrors when followOfficialMirrors is false', () {
      final list = SponsorBlockServerRouter.buildServerList(
        primary: 'https://bsbsb.top',
        followOfficialMirrors: false,
        customMirrors: const ['http://127.0.0.1:9876/'],
      );
      expect(list, [
        'https://bsbsb.top',
        'http://127.0.0.1:9876',
      ]);
    });

    test('isValidServerAddress validates http and https URLs', () {
      expect(
        SponsorBlockServerRouter.isValidServerAddress('https://bsbsb.top'),
        isTrue,
      );
      expect(
        SponsorBlockServerRouter.isValidServerAddress(
          'http://103.236.70.57:9876/',
        ),
        isTrue,
      );
      expect(
        SponsorBlockServerRouter.isValidServerAddress('ftp://bsbsb.top'),
        isFalse,
      );
      expect(
        SponsorBlockServerRouter.isValidServerAddress('not a url'),
        isFalse,
      );
      expect(SponsorBlockServerRouter.isValidServerAddress('   '), isFalse);
    });

    test('failover skips open nodes and recovers after backoff expires', () {
      var now = DateTime(2026, 12, 1, 12, 0, 0);
      final router = SponsorBlockServerRouter(now: () => now);
      const addresses = [
        'https://bsbsb.top',
        'https://bsbsb.cc',
        'http://103.236.70.57:9876',
      ];

      expect(router.selectCandidates(addresses), addresses);

      router.recordFailure('https://bsbsb.top');
      expect(
        router.selectCandidates(addresses),
        ['https://bsbsb.cc', 'http://103.236.70.57:9876'],
      );

      router.recordSuccess('https://bsbsb.cc');
      expect(
        router.selectCandidates(addresses),
        ['https://bsbsb.cc', 'http://103.236.70.57:9876'],
      );

      // Advance past 5-minute backoff so primary becomes available again.
      now = now.add(const Duration(minutes: 6));
      final candidatesAfterRecovery = router.selectCandidates(addresses);
      expect(candidatesAfterRecovery.first, 'https://bsbsb.cc');
      expect(candidatesAfterRecovery, contains('https://bsbsb.top'));

      final statuses = router.getStatusList(addresses);
      expect(statuses[0].healthState, ServerNodeHealthState.recovering);
      expect(statuses[1].active, isTrue);
      expect(statuses[1].healthState, ServerNodeHealthState.available);
    });

    test(
      'selectCandidates picks earliest-expiring node when all nodes are open',
      () {
        var now = DateTime(2026, 12, 1, 12, 0, 0);
        final router = SponsorBlockServerRouter(now: () => now);
        const addresses = ['https://a.test', 'https://b.test'];

        router.recordFailure('https://a.test');
        now = now.add(const Duration(seconds: 10));
        router.recordFailure('https://b.test');

        expect(router.selectCandidates(addresses), ['https://a.test']);
      },
    );

    test(
      'isRetryableStatus distinguishes transient failures from 4xx responses',
      () {
        expect(SponsorBlockServerRouter.isRetryableStatus(null), isTrue);
        expect(SponsorBlockServerRouter.isRetryableStatus(-1), isTrue);
        expect(SponsorBlockServerRouter.isRetryableStatus(502), isTrue);
        expect(SponsorBlockServerRouter.isRetryableStatus(429), isTrue);
        expect(SponsorBlockServerRouter.isRetryableStatus(404), isFalse);
        expect(SponsorBlockServerRouter.isRetryableStatus(400), isFalse);
        expect(SponsorBlockServerRouter.isRetryableStatus(200), isFalse);
      },
    );
  });
}
