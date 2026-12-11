import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:serverpod_auth_idp_flutter/serverpod_auth_idp_flutter.dart';

import '../../../client.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_palette.dart';
import '../../offline/viewmodel/offline_sync_provider.dart';
import '../../profile/viewmodel/profile_provider.dart';
import 'auth_form_theme.dart';

/// "Créer un compte" for a guest signed in anonymously (US0.2), pushed from
/// the settings. The module's own sign-up form: the server attaches the new
/// email account to the guest's auth user (`EmailIdpEndpoint`), so the
/// player keeps their Elo, games and history.
///
/// With [signIn], "Se connecter à mon compte" (T0.2.3): the module's login
/// form instead, and the server moves the guest's games into that existing
/// account, which becomes the signed-in user (`AuthViewModel` then reloads
/// the app for it).
class CreateAccountScreen extends ConsumerStatefulWidget {
  const CreateAccountScreen({super.key, this.signIn = false});

  final bool signIn;

  @override
  ConsumerState<CreateAccountScreen> createState() =>
      _CreateAccountScreenState();
}

class _CreateAccountScreenState extends ConsumerState<CreateAccountScreen> {
  /// The guest, to tell an upgrade (same id) from a sign-in to another
  /// account once authenticated.
  final _guestId = client.auth.authInfo?.authUserId;

  @override
  void initState() {
    super.initState();
    // Le serveur ne reprend que les parties Normal déjà synchronisées :
    // on pousse celles de l'appareil pendant que le joueur remplit le
    // formulaire.
    unawaited(ref.read(offlineSyncSessionHolderProvider).syncIfOpen());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.of(context);

    void onAuthenticated() {
      final switched = client.auth.authInfo?.authUserId != _guestId;
      if (switched) {
        // Autre compte : `AuthViewModel` recharge toute l'app pour lui, les
        // Réglages de l'invité n'ont plus lieu d'être.
        messenger.showSnackBar(SnackBar(content: Text(l10n.guestSignedIn)));
        Navigator.of(context).popUntil((route) => route.isFirst);
        return;
      }
      // Même authUserId : rien ne change côté auth, seul `isGuest` bascule.
      ref.invalidate(myProfileProvider);
      messenger.showSnackBar(SnackBar(content: Text(l10n.accountCreated)));
      Navigator.of(context).pop();
    }

    void onError(Object error) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.authError('$error'))));
    }

    return Scaffold(
      backgroundColor: context.colors.background,
      appBar: AppBar(
        backgroundColor: context.colors.background,
        foregroundColor: context.colors.text,
        title: Text(widget.signIn ? l10n.guestSignIn : l10n.createAccount),
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    widget.signIn
                        ? l10n.guestSignInIntro
                        : l10n.createAccountIntro,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: context.colors.textSecondary,
                      fontSize: 15,
                    ),
                  ),
                  const SizedBox(height: 24),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(24),
                    decoration: BoxDecoration(
                      color: context.colors.card,
                      borderRadius: BorderRadius.circular(28),
                    ),
                    child: AuthFormTheme(
                      child: EmailSignInWidget(
                        client: client,
                        startScreen: widget.signIn
                            ? EmailFlowScreen.login
                            : EmailFlowScreen.startRegistration,
                        onAuthenticated: onAuthenticated,
                        onError: onError,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
