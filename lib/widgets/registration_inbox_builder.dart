import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/widgets.dart';

import '../services/registration_privacy.dart';

class RegistrationInboxBuilder extends StatefulWidget {
  const RegistrationInboxBuilder({
    super.key,
    required this.load,
    required this.builder,
  });

  final Future<RegistrationInbox> Function() load;
  final AsyncWidgetBuilder<RegistrationInbox> builder;

  @override
  State<RegistrationInboxBuilder> createState() =>
      _RegistrationInboxBuilderState();
}

class _RegistrationInboxBuilderState extends State<RegistrationInboxBuilder>
    with WidgetsBindingObserver {
  var _snapshot = const AsyncSnapshot<RegistrationInbox>.waiting();
  late final StreamSubscription<RemoteMessage> _messages;
  ModalRoute<dynamic>? _route;
  Timer? _timer;
  bool _loading = false;
  bool _refreshAgain = false;
  bool _foreground = true;

  bool get _active => mounted && _foreground && _route?.isCurrent == true;

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    binding.addObserver(this);
    _foreground =
        binding.lifecycleState == null ||
        binding.lifecycleState == AppLifecycleState.resumed;
    _messages = FirebaseMessaging.onMessage.listen((message) {
      if (message.data['type'] == 'registration_update') _refresh();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    final visibleRoute = route?.isCurrent == true ? route : null;
    if (_route == visibleRoute) return;
    _route = visibleRoute;
    _timer?.cancel();
    if (_active) _refresh();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _timer?.cancel();
    if (_foreground) _refresh();
  }

  Future<void> _refresh() async {
    if (!_active) return;
    _timer?.cancel();
    if (_loading) {
      _refreshAgain = true;
      return;
    }
    _loading = true;
    try {
      final inbox = await widget.load();
      if (_active) {
        setState(
          () => _snapshot = AsyncSnapshot.withData(ConnectionState.done, inbox),
        );
      }
    } catch (error) {
      if (_active) {
        setState(
          () =>
              _snapshot = AsyncSnapshot.withError(ConnectionState.done, error),
        );
      }
    } finally {
      _loading = false;
      final again = _refreshAgain;
      _refreshAgain = false;
      if (_active) {
        if (again) {
          unawaited(_refresh());
        } else {
          // A push can be delayed or disabled. Read the same secure inbox.
          _timer = Timer(const Duration(seconds: 30), _refresh);
        }
      }
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _messages.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _snapshot);
}
