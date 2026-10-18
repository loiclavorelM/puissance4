import 'package:puissance4_server/src/auth/guest_upgrade.dart';
import 'package:puissance4_server/src/generated/protocol.dart';
import 'package:puissance4_server/src/profile/user_provisioning.dart';
import 'package:serverpod/serverpod.dart';
import 'package:serverpod_auth_idp_server/core.dart';
import 'package:serverpod_auth_idp_server/providers/anonymous.dart';
import 'package:serverpod_auth_idp_server/providers/email.dart';
import 'package:serverpod_offline_sync_server/serverpod_offline_sync_server.dart'
    show
        OfflineSyncDatabaseAccess,
        OfflineSyncInitialize,
        OfflineSyncSpace,
        offlineSyncDatabaseInterceptor;
import 'package:test/test.dart';

import 'test_tools/serverpod_test_tools.dart';

void main() {
  const verificationCode = 'code-1234';
  const password = 'Motdepasse-123';

  withServerpod(
    'Given a guest creating an email account (US0.2)',
    // Le rate limiter du module d'auth ouvre ses propres transactions en
    // parallèle, ce que le rollback automatique ne supporte pas.
    rollbackDatabase: RollbackDatabase.disabled,
    // Comme le `Serverpod` généré : les parties Normal passent par le moteur
    // de synchro (espaces, `transactionForUser`).
    databaseInterceptor: offlineSyncDatabaseInterceptor,
    (sessionBuilder, endpoints) {
      setUpAll(() {
        Serverpod.instance.initializeOfflineSync(syncTables: syncTables);
      });

      /// Agit dans l'espace de synchro de [authUserId], par une session
      /// interne (celle du test cache la base de synchro derrière son proxy).
      Future<R> inSyncSpace<R>(
        UuidValue authUserId,
        Future<R> Function(Session session, Transaction tx) action,
      ) async {
        final session = await Serverpod.instance.createSession(
          enableLogging: false,
        );
        try {
          return await session.offlineSyncDb.transactionForUser(
            authUserId,
            (tx) => action(session, tx),
          );
        } finally {
          await session.close();
        }
      }

      setUp(() {
        // Même câblage que `server.dart`, avec un code de vérification connu.
        AuthServices.set(
          tokenManagerBuilders: [
            ServerSideSessionsConfig(sessionKeyHashPepper: 'test-pepper'),
          ],
          identityProviderBuilders: [
            EmailIdpConfig(
              secretHashPepper: 'test-pepper',
              registrationVerificationCodeGenerator: () => verificationCode,
            ),
            const AnonymousIdpConfig(),
          ],
          authUsersConfig: const AuthUsersConfig(
            onAfterAuthUserCreated: createUserForAuthUser,
          ),
          accountMergeConfig: const AccountMergeConfig(
            applicationMergeHandler: mergeGameUsers,
          ),
        );
      });

      tearDown(() async {
        final session = sessionBuilder.build();
        await EloHistory.db.deleteWhere(
          session,
          where: (t) => t.id.notEquals(null),
        );
        await Partie.db.deleteWhere(
          session,
          where: (t) => t.id.notEquals(null),
        );
        await OfflineSyncSpace.db.deleteWhere(
          session,
          where: (t) => t.id.notEquals(null),
        );
        await Player.db.deleteWhere(
          session,
          where: (t) => t.id.notEquals(null),
        );
        // Supprime en cascade User, comptes anonymes/email et profils.
        await AuthUser.db.deleteWhere(
          session,
          where: (t) => t.id.notEquals(null),
        );
        await EmailAccountRequest.db.deleteWhere(
          session,
          where: (t) => t.id.notEquals(null),
        );
      });

      TestSessionBuilder signedInAs(UuidValue authUserId) =>
          sessionBuilder.copyWith(
            authentication: AuthenticationOverride.authenticationInfo(
              authUserId.uuid,
              {},
            ),
          );

      /// Déroule le formulaire d'inscription du module pour [email].
      Future<AuthSuccess> register(
        TestSessionBuilder caller,
        String email,
      ) async {
        final requestId = await endpoints.emailIdp.startRegistration(
          caller,
          email: email,
        );
        final token = await endpoints.emailIdp.verifyRegistrationCode(
          caller,
          accountRequestId: requestId,
          verificationCode: verificationCode,
        );
        return endpoints.emailIdp.finishRegistration(
          caller,
          registrationToken: token,
          password: password,
        );
      }

      test('when signed in anonymously then the profile is a guest', () async {
        final guest = await endpoints.anonymousIdp.login(sessionBuilder);

        final profile = await endpoints.profile.getMyProfile(
          signedInAs(guest.authUserId),
        );

        expect(profile.isGuest, isTrue);
      });

      test(
        'when the guest registers then the account keeps the same auth user and progress',
        () async {
          final session = sessionBuilder.build();
          final guest = await endpoints.anonymousIdp.login(sessionBuilder);
          final guestSession = signedInAs(guest.authUserId);
          final guestUser = (await User.db.findFirstRow(
            session,
            where: (t) => t.authUserId.equals(guest.authUserId),
          ))!;
          await User.db.updateRow(session, guestUser.copyWith(elo: 1087));

          final success = await register(guestSession, 'guest@example.com');

          expect(success.authUserId, guest.authUserId);
          final users = await User.db.find(session);
          expect(users, hasLength(1));
          expect(users.single.id, guestUser.id);
          expect(users.single.elo, 1087);
          expect(
            await AnonymousAccount.db.count(
              session,
              where: (t) => t.authUserId.equals(guest.authUserId),
            ),
            0,
          );
          final profile = await endpoints.profile.getMyProfile(guestSession);
          expect(profile.isGuest, isFalse);
          expect(profile.elo, 1087);

          // L'invité se reconnecte désormais par email, sur le même compte.
          final login = await endpoints.emailIdp.login(
            sessionBuilder,
            email: 'guest@example.com',
            password: password,
          );
          expect(login.authUserId, guest.authUserId);
        },
      );

      test(
        'when nobody is signed in then registering creates a new account',
        () async {
          final success = await register(sessionBuilder, 'new@example.com');

          final profile = await endpoints.profile.getMyProfile(
            signedInAs(success.authUserId),
          );
          expect(profile.isGuest, isFalse);
          expect(await User.db.count(sessionBuilder.build()), 1);
        },
      );

      group('when a guest with games signs in to an existing account', () {
        const email = 'account@example.com';
        late UuidValue accountId;
        late User accountUser;
        late UuidValue guestId;
        late User guestUser;
        late Player guestPlayer;
        late Partie guestPartie;
        late Bot bot;

        setUp(() async {
          final session = sessionBuilder.build();
          accountId = (await register(sessionBuilder, email)).authUserId;
          accountUser = (await User.db.findFirstRow(
            session,
            where: (t) => t.authUserId.equals(accountId),
          ))!;
          accountUser = await User.db.updateRow(
            session,
            accountUser.copyWith(elo: 1240),
          );

          guestId = (await endpoints.anonymousIdp.login(
            sessionBuilder,
          )).authUserId;
          guestUser = (await User.db.findFirstRow(
            session,
            where: (t) => t.authUserId.equals(guestId),
          ))!;
          bot = await Bot.db.insertRow(
            session,
            Bot(botName: 'Medium', elo: 1200, pathModel: '', description: ''),
          );
          final botPlayer = await Player.db.insertRow(
            session,
            Player(botId: bot.id),
          );
          // Une partie Classé gagnée par l'invité, avec sa variation d'Elo.
          guestPlayer = await Player.db.insertRow(
            session,
            Player(userId: guestUser.id),
          );
          guestPartie = await Partie.db.insertRow(
            session,
            Partie(
              typePartie: EnumType.classe,
              playerRougeId: guestPlayer.id!,
              playerJauneId: botPlayer.id!,
              winner: EnumOutcome.rouge,
              status: EnumStatut.finished,
              moves: const [3, 3, 4],
            ),
          );
          await EloHistory.db.insertRow(
            session,
            EloHistory(
              userId: guestUser.id!,
              partieId: guestPartie.id!,
              eloVariation: 16,
              newElo: 1016,
            ),
          );
          // Une partie Normal synchronisée dans l'espace de l'invité.
          await inSyncSpace(
            guestId,
            (session, tx) => OfflineMatchResult.db.insertRow(
              session,
              OfflineMatchResult(
                status: EnumStatut.finished,
                result: EnumMatchResult.win,
                botId: bot.id!,
                botName: 'Medium',
                playedAs: EnumColor.rouge,
                moves: const [3, 4, 3],
                playedAt: DateTime.now().toUtc(),
              ),
              transaction: tx,
            ),
          );
        });

        tearDown(() async {
          // Avant le tearDown commun : le Player du bot le retient.
          final session = sessionBuilder.build();
          await EloHistory.db.deleteWhere(
            session,
            where: (t) => t.id.notEquals(null),
          );
          await Partie.db.deleteWhere(
            session,
            where: (t) => t.id.notEquals(null),
          );
          await Player.db.deleteWhere(
            session,
            where: (t) => t.botId.equals(bot.id),
          );
          await Bot.db.deleteRow(session, bot);
        });

        test('then the account is signed in with the guest\'s games', () async {
          final session = sessionBuilder.build();

          final success = await endpoints.emailIdp.login(
            signedInAs(guestId),
            email: email,
            password: password,
          );

          expect(success.authUserId, accountId);
          expect(await AuthUser.db.findById(session, guestId), isNull);
          final users = await User.db.find(session);
          expect(users.map((u) => u.id), [accountUser.id]);
          // L'Elo du compte ne bouge pas ; la partie garde sa variation.
          expect(users.single.elo, 1240);
          expect(
            (await Player.db.findById(session, guestPlayer.id!))!.userId,
            accountUser.id,
          );
          final elo = await EloHistory.db.find(session);
          expect(elo.single.userId, accountUser.id);
          expect(elo.single.partieId, guestPartie.id);

          final history = await endpoints.history.getListHistories(
            signedInAs(accountId),
            typePartie: EnumType.classe,
            limit: 20,
            offset: 0,
          );
          expect(history.map((h) => h.id), [guestPartie.id]);
          expect(history.single.eloVariation, 16);
        });

        test(
          'then the guest\'s Normal games join the account\'s space',
          () async {
            final session = sessionBuilder.build();

            await endpoints.emailIdp.login(
              signedInAs(guestId),
              email: email,
              password: password,
            );

            final normal = await inSyncSpace(
              accountId,
              (session, tx) =>
                  OfflineMatchResult.db.find(session, transaction: tx),
            );
            expect(normal.single.moves, [3, 4, 3]);
            expect(normal.single.result, EnumMatchResult.win);
            expect(
              await OfflineSyncSpace.db.count(
                session,
                where: (t) => t.uuidSpaceId.equals(guestId),
              ),
              0,
            );
          },
        );

        test('with a wrong password then nothing moves', () async {
          final session = sessionBuilder.build();

          await expectLater(
            endpoints.emailIdp.login(
              signedInAs(guestId),
              email: email,
              password: 'Mauvais-mot-de-passe-1',
            ),
            throwsA(isA<EmailAccountLoginException>()),
          );

          expect(await User.db.count(session), 2);
          expect(
            (await Player.db.findById(session, guestPlayer.id!))!.userId,
            guestUser.id,
          );
          expect(
            await isAnonymousAuthUser(session, guestId),
            isTrue,
          );
        });
      });
    },
  );
}
