import 'package:serverpod/serverpod.dart';
import 'package:serverpod_auth_idp_server/core.dart';
import 'package:serverpod_auth_idp_server/providers/email.dart';
import 'package:serverpod_offline_sync_server/serverpod_offline_sync_server.dart'
    show OfflineSyncDatabaseAccess, OfflineSyncSpace;

import '../generated/protocol.dart';
import '../live/live_notifier.dart';

/// Whether [authUserId] signs in with the anonymous provider — a guest (E0)
/// who can still upgrade to an email account without losing progress.
Future<bool> isAnonymousAuthUser(
  Session session,
  UuidValue authUserId, {
  Transaction? transaction,
}) async =>
    await AnonymousAccount.db.count(
      session,
      where: (t) => t.authUserId.equals(authUserId),
      transaction: transaction,
    ) >
    0;

/// Turns the anonymous guest [guestId] into an email account (US0.2).
///
/// The module's `finishRegistration` always creates a **new** `AuthUser`,
/// and refuses to sign anybody in while the caller is already authenticated.
/// Here the email account is created as usual, then merged **into the
/// guest**: the guest's `authUserId` is the one kept, so its `User`, Elo,
/// games and `serverpod_offline_sync` space (bound to that exact id, see
/// `offline_match_result.spy.yaml`) stay attached without any migration.
/// The guest stops being anonymous: its `AnonymousAccount` is removed.
Future<AuthSuccess> upgradeGuestToEmail(
  Session session, {
  required UuidValue guestId,
  required String registrationToken,
  required String password,
}) async {
  final auth = AuthServices.instance;
  final emailIdp = auth.emailIdp;
  final success = await session.db.transaction(
    (transaction) => EmailIdpUtils.withReplacedServerEmailException(() async {
      final created = await emailIdp.utils.accountCreation
          .completeAccountCreation(
            session,
            completeAccountCreationToken: registrationToken,
            password: password,
            transaction: transaction,
          );
      // Même profil que le `finishRegistration` du module : la fusion
      // ci-dessous en reporte l'email sur le profil de l'invité.
      await auth.userProfiles.createUserProfile(
        session,
        created.authUserId,
        UserProfileData(email: created.email),
        transaction: transaction,
      );
      await auth.accountMerger.merge(
        session,
        userToKeepId: guestId,
        userToRemoveId: created.authUserId,
        transaction: transaction,
      );
      await AnonymousAccount.db.deleteWhere(
        session,
        where: (t) => t.authUserId.equals(guestId),
        transaction: transaction,
      );

      final guest = await auth.authUsers.get(
        session,
        authUserId: guestId,
        transaction: transaction,
      );
      return auth.tokenManager.issueToken(
        session,
        authUserId: guestId,
        method: emailIdp.method,
        scopes: guest.scopes,
        transaction: transaction,
      );
    }),
  );
  // Après le commit : les autres appareils de l'invité rechargent son profil
  // (`isGuest` vient de passer à false).
  await notifyUser(session, guestId, profile: true);
  return success;
}

/// Signs the anonymous guest [guestId] in to an email account that already
/// exists (T0.2.3): the guest's history moves into that account.
///
/// Unlike [upgradeGuestToEmail], the email account is the one kept — it is
/// the player's real identity, with its own username, Elo and friends. The
/// guest's games join it (`mergeGameUsers`), the account's Elo stays as is
/// (it is the rating the account earned; the guest's Ranked games keep their
/// own Elo change in the history), and the guest's auth user goes away.
///
/// Normal games live in the guest's `serverpod_offline_sync` space, bound to
/// the guest's `authUserId`; a synced row can't change space, so they are
/// copied into the account's personal space first (CRDT-tracked, so the
/// account's devices pull them) and removed again if the merge fails. Only
/// what the guest's device has already synced is carried over — the app
/// syncs before showing the form.
Future<AuthSuccess> signGuestInToEmail(
  Session session, {
  required UuidValue guestId,
  required String email,
  required String password,
}) async {
  final auth = AuthServices.instance;
  final emailIdp = auth.emailIdp;
  // Mêmes erreurs que le `login` du module (identifiants, trop d'essais,
  // compte bloqué), avant de toucher à quoi que ce soit.
  final accountId = await session.db.transaction(
    (transaction) => EmailIdpUtils.withReplacedServerEmailException(
      () => emailIdp.utils.authentication.authenticate(
        session,
        email: email,
        password: password,
        transaction: transaction,
      ),
    ),
  );
  if (accountId == guestId) {
    // Ne peut pas arriver (un invité n'a pas d'email), mais `merge` refuse
    // de fusionner un compte avec lui-même.
    return emailIdp.login(session, email: email, password: password);
  }

  final copiedIds = await _copyOfflineGames(
    session,
    fromAuthUserId: guestId,
    toAuthUserId: accountId,
  );
  final AuthSuccess success;
  try {
    success = await session.db.transaction((transaction) async {
      await AnonymousAccount.db.deleteWhere(
        session,
        where: (t) => t.authUserId.equals(guestId),
        transaction: transaction,
      );
      await auth.accountMerger.merge(
        session,
        userToKeepId: accountId,
        userToRemoveId: guestId,
        transaction: transaction,
      );
      final account = await auth.authUsers.get(
        session,
        authUserId: accountId,
        transaction: transaction,
      );
      // `issueToken` refuse d'émettre pour un autre utilisateur que
      // l'appelant (l'invité, qui vient d'être supprimé) : c'est justement
      // le changement de compte voulu ici.
      return auth.tokenManager.createToken(
        session,
        authUserId: accountId,
        method: emailIdp.method,
        scopes: account.scopes,
        transaction: transaction,
      );
    });
  } catch (_) {
    await _deleteOfflineGames(session, accountId, copiedIds);
    rethrow;
  }

  await _deleteSyncSpace(session, guestId);
  await notifyUser(
    session,
    accountId,
    profile: true,
    history: true,
    dashboard: true,
  );
  await notifyLeaderboardChanged(session);
  return success;
}

/// Copies the finished Normal games of [fromAuthUserId]'s personal sync
/// space into [toAuthUserId]'s, and returns the new rows' ids.
Future<List<UuidValue>> _copyOfflineGames(
  Session session, {
  required UuidValue fromAuthUserId,
  required UuidValue toAuthUserId,
}) async {
  final space = await OfflineSyncSpace.db.findFirstRow(
    session,
    where: (t) => t.uuidSpaceId.equals(fromAuthUserId),
  );
  if (space == null) return const [];
  final games = await OfflineMatchResult.db.find(
    session,
    where: (t) =>
        t.spaceId.equals(space.id) & t.status.equals(EnumStatut.finished),
  );
  if (games.isEmpty) return const [];

  return _inSyncSpace(session, toAuthUserId, (syncSession, tx) async {
    final copies = await OfflineMatchResult.db.insert(syncSession, [
      for (final game in games)
        OfflineMatchResult(
          status: game.status,
          result: game.result,
          botId: game.botId,
          botName: game.botName,
          playedAs: game.playedAs,
          moves: game.moves,
          playedAt: game.playedAt,
          reconciled: game.reconciled,
        ),
    ], transaction: tx);
    return [for (final copy in copies) copy.id!];
  });
}

/// Undoes [_copyOfflineGames] (CRDT deletes, so a device that already
/// pulled the copies drops them too).
Future<void> _deleteOfflineGames(
  Session session,
  UuidValue authUserId,
  List<UuidValue> ids,
) async {
  if (ids.isEmpty) return;
  await _inSyncSpace(
    session,
    authUserId,
    (syncSession, tx) => OfflineMatchResult.db.deleteWhere(
      syncSession,
      where: (t) => t.id.inSet(ids.toSet()),
      transaction: tx,
    ),
  );
}

/// Runs [action] in a transaction acting in [authUserId]'s personal sync
/// space, so that the writes are CRDT-tracked and reach their devices.
///
/// Through its own internal session: `transactionForUser` lives on the
/// sync-wrapped database, which a caller's session may hide behind another
/// wrapper (the test proxy, for one).
Future<R> _inSyncSpace<R>(
  Session session,
  UuidValue authUserId,
  Future<R> Function(Session syncSession, Transaction transaction) action,
) async {
  final syncSession = await session.serverpod.createSession(
    enableLogging: false,
  );
  try {
    return await syncSession.offlineSyncDb.transactionForUser(
      authUserId,
      (tx) => action(syncSession, tx),
    );
  } finally {
    await syncSession.close();
  }
}

/// Purges the personal sync space of a merged-away guest: its rows were
/// copied, and nobody can sync it any more.
Future<void> _deleteSyncSpace(Session session, UuidValue authUserId) async {
  try {
    await OfflineSyncSpace.db.deleteWhere(
      session,
      where: (t) => t.uuidSpaceId.equals(authUserId),
    );
  } catch (e, stackTrace) {
    // Les parties sont déjà copiées : l'espace orphelin ne gêne personne.
    session.log(
      'Espace de synchro de $authUserId non supprimé',
      level: LogLevel.warning,
      exception: e,
      stackTrace: stackTrace,
    );
  }
}

/// `AccountMergeConfig.applicationMergeHandler`, run by [AccountMerger.merge]
/// before the merged-away `AuthUser` (and with it, by cascade, its `User`)
/// is deleted: the removed player's game data moves to the kept one.
///
/// - [upgradeGuestToEmail]: the removed user was created in the same
///   transaction and holds nothing yet.
/// - [signGuestInToEmail] (T0.2.3): the removed user is the guest. Its games
///   (`Player`) and their Elo changes join the account; the account keeps
///   its own username, Elo and friends (a guest can't have friends), and its
///   own dashboard if it has one. Normal games are copied beforehand, they
///   don't belong to the `User`.
Future<void> mergeGameUsers(
  Session session, {
  required UuidValue userToKeepId,
  required UuidValue userToRemoveId,
  required Transaction transaction,
}) async {
  final users = await User.db.find(
    session,
    where: (t) => t.authUserId.inSet({userToKeepId, userToRemoveId}),
    transaction: transaction,
  );
  final kept = users.where((u) => u.authUserId == userToKeepId).firstOrNull;
  final removed = users
      .where((u) => u.authUserId == userToRemoveId)
      .firstOrNull;
  if (removed == null) return;
  if (kept == null) {
    throw StateError('Fusion impossible : pas de User pour $userToKeepId.');
  }
  final from = removed.id!;
  final to = kept.id!;

  await Player.db.updateWhere(
    session,
    where: (t) => t.userId.equals(from),
    columnValues: (t) => [t.userId(to)],
    transaction: transaction,
  );
  await EloHistory.db.updateWhere(
    session,
    where: (t) => t.userId.equals(from),
    columnValues: (t) => [t.userId(to)],
    transaction: transaction,
  );
  await AssistantConversation.db.updateWhere(
    session,
    where: (t) => t.userId.equals(from),
    columnValues: (t) => [t.userId(to)],
    transaction: transaction,
  );
  await AssistantRequestLog.db.updateWhere(
    session,
    where: (t) => t.userId.equals(from),
    columnValues: (t) => [t.userId(to)],
    transaction: transaction,
  );
  final hasDashboard =
      await UserDashboard.db.count(
        session,
        where: (t) => t.userId.equals(to),
        transaction: transaction,
      ) >
      0;
  if (!hasDashboard) {
    await UserDashboard.db.updateWhere(
      session,
      where: (t) => t.userId.equals(from),
      columnValues: (t) => [t.userId(to)],
      transaction: transaction,
    );
  }
  // Le reste (amitiés, tableau de bord en double) part en cascade avec lui.
  await User.db.deleteRow(session, removed, transaction: transaction);
}
